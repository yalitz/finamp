import CallKit
import Foundation
import Observation
import SwiftUI
import WatchConnectivity


final class PhoneConnection: NSObject, WCSessionDelegate {
    static let shared = PhoneConnection()

    // For the log: when this run of the app began (an app woken in the background can run on for hours).
    private let launchedAt = ContinuousClock.now
    // The time of the last account the phone gave that the watch took (`apply`).
    private static let phoneAccountAtKey = "phoneAccountAt"

    func activate() {
        let info = Bundle.main.infoDictionary
        WatchLog.info("launch \(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))")
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        callObserver.setDelegate(self, queue: .main)
        let stored = WCSession.default.receivedApplicationContext
        WatchLog.fine("context at launch: \(stored.keys.sorted().joined(separator: ", "))")
        apply(stored)
        DownloadStore.shared.resumeQueued()
        WatchMode.shared.resume()
    }

    // Woken in the background by WatchConnectivity (a context, a download's file or failure, sent while the app was
    // closed): the app stays awake until the session is active and has handed everything to the delegate methods
    // below, which apply it as they do with the app open. Apple, `WKWatchConnectivityRefreshBackgroundTask`: complete
    // the task only once the session is activated and `hasContentPending` is false. Ends early when the system's time
    // for it runs out (the task is cancelled).
    func takePendingContent() async {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        WatchLog.info("woken in the background for data from the iPhone (\(Self.describe(session)))")
        while session.activationState != .activated || session.hasContentPending {
            do { try await Task.sleep(for: ConnectionPolicy.pendingContentPoll) } catch { return }
        }
        // The delegate methods hand what they received to the main queue: what they queued runs before the task ends.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        // And what they changed in the downloads is on disk before watchOS suspends the app.
        DownloadStore.flushIndex()
    }

    // The watch mode helper's updates, applied as the phone's are.
    func applyWatchMode(_ values: [String: Any]) { apply(values, fromPhone: false) }

    // Remote pages use the settings and playback state last sent by the iPhone. The Artists choice is Remote's own,
    // already shown by `RemoteLibraryOptions.show()`, and the phone never sends it.
    func takePhoneState() {
        PhoneSettings.shared.offline = nil
        apply(WCSession.default.receivedApplicationContext)
    }

    private var libraryUpdates = LibraryUpdateTimes()

    // The bridge stamps each dated value (`accountAt`, `offlineAt`, …) when it changes; a context replayed later keeps
    // those times, so an older value never undoes a newer one. A value without a time (Watch Mode's own) applies in the
    // order it arrives, unless a timed value for the same key was taken since the times were last forgotten.
    struct LibraryUpdateTimes {
        private var latest: [String: Double] = [:]

        mutating func accept(_ key: String, at time: Double?) -> Bool {
            guard let time else { return latest[key] == nil }
            if let previous = latest[key], time <= previous { return false }
            latest[key] = time
            return true
        }
    }

    // The times order one source's updates. The iPhone and the watch itself each count their own, so they start
    // over when the source switches.
    func forgetUpdateTimes() {
        libraryUpdates = LibraryUpdateTimes()
    }

    private func apply(_ values: [String: Any], fromPhone: Bool = true) {
        if fromPhone && WatchMode.shared.isOn { return }
        // The bridge's time of a dated value (`accountAt` for `account`, …).
        func stamp(_ key: String) -> Double? { values[key + "At"] as? Double }
        func current(_ key: String) -> Bool {
            libraryUpdates.accept(key, at: stamp(key))
        }
        if let account = values["account"] as? String {
            // The phone's account time is also kept across launches: the context replayed at launch can be older than
            // an account a live update gave before the app quit, and must not delete that account's downloads.
            let time = stamp("account")
            let kept = UserDefaults.standard.double(forKey: Self.phoneAccountAtKey)
            let olderThanKept = fromPhone && (time ?? .infinity) < kept
            if !olderThanKept, current("account") {
                // An older context must not delete downloads belonging to the current account.
                if fromPhone {
                    if let time { UserDefaults.standard.set(time, forKey: Self.phoneAccountAtKey) }
                    WatchMode.shared.phoneAccount(account)
                }
                AccountStore.shared.apply(account)
            } else if account != AccountStore.shared.account {
                // An older snapshot of another account (a context arriving after the new account's live update) must
                // not put that account's playing track, hearts or colours back over the current one's.
                return
            }
        }
        if let state = values["nowPlaying"] as? [String: Any] {
            NowPlayingStore.shared.update(from: state)
        }
        if let offline = values["offline"] as? Bool, current("offline") { PhoneSettings.shared.offline = offline }
        // The library's choices are the watch's own: from the phone (Remote Mode), only what the watch follows of
        // Finamp's (`RemoteLibraryOptions`); Watch Mode sends its own.
        if !fromPhone, let album = values["albumArtists"] as? Bool {
            PhoneSettings.shared.albumArtists = album
        }
        if let options = values["listOptions"] as? [String: Any] {
            if fromPhone {
                if current("listOptions") { LibraryFilterStore.shared.followPhone(options) }
            } else {
                LibraryFilterStore.shared.applyPushed(options)
            }
        }
        if let volume = values["volume"] as? Double { PhoneVolume.shared.pushed(volume) }
        ThemeStore.shared.applyAccent(values["accent"])
        // Finamp's Enable Vibration comes with its accent (`watch_accent.dart`).
        if let vibration = (values["accent"] as? [String: Any])?["enableVibration"] as? Bool { Haptics.enabled = vibration }
        if let system = values["systemVolume"] as? Double {
            DeviceVolume.shared.pushed(system)
        }
        if let airPlay = values["airPlay"] as? Bool { PhoneVolume.shared.airPlay = airPlay }
        if let route = values["outputRoute"] as? [String: Any] {
            PhoneVolume.shared.route = (route["route"] as? String ?? "", route["routeType"] as? String ?? "")
        }
        // Dated as the library's values: an older context can't put back a heart a newer push changed.
        if values["favorites"] != nil, current("favorites") { FavoriteState.shared.applyPushed(values["favorites"]) }
        // Finamp's own colours of covers the watch showed, pushed as Playback's are, the moment Finamp has them.
        if let covers = values["coverColors"] as? [String: [String: Any]] {
            for (artworkKey, colors) in covers {
                let cover = LibraryItem(id: "", name: "", subtitle: "", artworkKey: artworkKey,
                                        blurHash: colors["blurHash"] as? String ?? "")
                ArtworkStore.shared.remember(ItemColors(colors), for: cover)
            }
        }
    }


    // When the crown's newest value was set (`PhoneVolume.wanted`).
    private var wantedAt = ContinuousClock.now
    private var volumeInFlight = false

    // From a crown turn. One message in flight: sending every crown tick would queue stale values and delay the volume.
    func setVolume(_ volume: Double) {
        PhoneVolume.shared.wanted = volume
        wantedAt = .now
        guard !volumeInFlight else { return }
        volumeInFlight = true
        Task {
            await sendVolumes()
            volumeInFlight = false
        }
    }

    // What one send of a volume came to.
    private enum VolumeTry {
        // The phone answered `true`.
        case accepted
        // It may have arrived: no answer in time, or an answer the watch didn't expect.
        case uncertain
        // The phone answered with an error of its own (e.g. Finamp still starting).
        case refused(String)
        case failed
    }

    // Sends the crown's newest value until the phone confirms it, for up to `ConnectionPolicy.Volume.giveUpAfter` from
    // the newest turn (an exact value: applying it twice changes nothing, and the phone applies requests in the order
    // they arrive, so the last to reach it wins). Confirmed only by the phone's `true` to that send, or by reading the
    // phone's volume when it may have arrived (a slow answer isn't a lost message: a phone waking Finamp takes up to
    // 3 s), never by a pushed volume, which may be old. A newer turn is sent instead of checking an older one. If
    // nothing gets through, the crown shows the phone's last known volume again.
    private func sendVolumes() async {
        let volumes = PhoneVolume.shared
        // The status shows for one send still unanswered after a second, and from the first failure until it's settled;
        // not for a crown that keeps turning while every send is answered.
        var retrying: Int?
        var outcome = PhoneActivity.Outcome.neutral
        var refusal: String?
        defer { if let retrying { PhoneActivity.shared.end(retrying, outcome) } }
        // Remote's volume, for the source it was turned in: a send still waiting when Watch Mode comes on, or the
        // account changes, is dropped.
        let source = AccountStore.shared.source
        do {
            while let volume = volumes.wanted {
                guard !WatchMode.shared.isOn, AccountStore.shared.source == source else {
                    volumes.wanted = nil
                    return
                }
                let deadline = wantedAt + ConnectionPolicy.Volume.giveUpAfter
                guard ContinuousClock.now < deadline else {
                    WatchLog.warning("setVolume: gave up, \(ConnectionPolicy.Volume.giveUpAfter) after the newest turn")
                    if retrying == nil { retrying = PhoneActivity.shared.begin() }
                    volumes.wanted = nil
                    if outcome == .answered, let refusal { PhoneMessage.shared.text = refusal }
                    return
                }
                guard WCSession.default.isReachable else {
                    outcome = .connectionFailed
                    if retrying == nil { retrying = PhoneActivity.shared.begin() }
                    try await waitForPhone(until: min(.now + ConnectionPolicy.Volume.retryAfterError, deadline))
                    continue
                }
                let attempt = PhoneActivity.shared.begin()
                let result: VolumeTry
                do {
                    result = try await sendVolume(volume, before: deadline)
                } catch {
                    PhoneActivity.shared.end(attempt, .neutral)
                    throw error
                }
                if case .accepted = result {
                    PhoneActivity.shared.end(attempt, .answered)
                } else {
                    // A failed try ends quietly; the failure shows only if the whole change gives up.
                    PhoneActivity.shared.end(attempt, .neutral)
                    if retrying == nil { retrying = PhoneActivity.shared.begin() }
                }
                switch result {
                case .accepted:
                    outcome = .answered
                    volumes.observed(volume, accepted: true)
                    if volumes.wanted == volume { volumes.wanted = nil }
                case .uncertain:
                    outcome = .connectionFailed
                    // A newer turn is waiting: send that rather than check this one.
                    guard volumes.wanted == volume else { continue }
                    let check = PhoneActivity.shared.begin()
                    let read: (volume: Double?, answered: Bool)
                    do {
                        read = try await readVolume(before: deadline)
                    } catch {
                        PhoneActivity.shared.end(check, .neutral)
                        throw error
                    }
                    PhoneActivity.shared.end(check, read.answered ? .answered : .neutral)
                    if read.answered { outcome = .answered }
                    if let actual = read.volume {
                        volumes.observed(actual)
                        if abs(actual - volume) < 0.005, volumes.wanted == volume { volumes.wanted = nil }
                    }
                    if volumes.wanted == volume {
                        try await waitForPhone(until: min(.now + ConnectionPolicy.Volume.retryAfterError, deadline))
                    }
                case .refused(let message):
                    outcome = .answered
                    refusal = message
                    try await waitForPhone(until: min(.now + ConnectionPolicy.Volume.retryAfterError, deadline))
                case .failed:
                    outcome = .connectionFailed
                    try await waitForPhone(until: min(.now + ConnectionPolicy.Volume.retryAfterError, deadline))
                }
            }
        } catch {
            // Cancelled: no verdict on the connection; the crown shows the phone's volume again.
            volumes.wanted = nil
            outcome = .neutral
        }
    }

    // One send of `volume`, handed to WatchConnectivity only before `deadline`.
    private func sendVolume(_ volume: Double, before deadline: ContinuousClock.Instant) async throws -> VolumeTry {
        let left = deadline - .now
        do {
            let reply = try await request("setVolume", ["volume": volume], replyTimeout: min(ConnectionPolicy.Volume.noAnswerAfter, left),
                                          quiet: true, patience: .clock(left))
            return reply["result"] as? Bool == true ? .accepted : .uncertain
        } catch is CancellationError {
            throw CancellationError()
        } catch PhoneError.phone(let message) {
            return .refused(message)
        } catch PhoneError.starting {
            return .refused(PhoneError.starting.localizedDescription)
        } catch {
            return Self.mayHaveArrived(error) ? .uncertain : .failed
        }
    }

    // After a pushed volume that may be an older one still on its way (`PhoneVolume.pushed`): the phone's volume now,
    // read quietly; not taken if the crown turned meanwhile, since that change's answer brings the volume.
    func recheckVolume() async {
        let turnedAt = wantedAt
        guard let read = try? await readVolume(before: .now + ConnectionPolicy.Volume.noAnswerAfter),
              let volume = read.volume, wantedAt == turnedAt else { return }
        PhoneVolume.shared.observed(volume)
    }

    // The phone's volume read now (the Output sheet's request), before `deadline`. `answered`: the phone replied,
    // even if with an error.
    private func readVolume(before deadline: ContinuousClock.Instant) async throws -> (volume: Double?, answered: Bool) {
        let left = deadline - .now
        guard left > .zero else { return (nil, false) }
        do {
            let reply = try await request("output", [:], replyTimeout: min(ConnectionPolicy.Volume.noAnswerAfter, left),
                                          quiet: true, patience: .clock(left))
            guard let volume = (reply["result"] as? [String: Any])?["volume"] as? Double else { return (nil, true) }
            return (volume, true)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return (nil, Self.outcome(of: error) == .answered)
        }
    }

    // Errors after which the message may still have reached the phone.
    private static func mayHaveArrived(_ error: Error) -> Bool {
        switch error {
        case PhoneError.noAnswer, PhoneError.unexpectedReply: true
        case let error as WCError: error.code == .messageReplyTimedOut || error.code == .messageReplyFailed
        default: false
        }
    }

    // Until `until`, or as soon as the phone comes back in reach (if it was out of reach).
    private func waitForPhone(until: ContinuousClock.Instant) async throws {
        let wasReachable = WCSession.default.isReachable
        while ContinuousClock.now < until {
            if !wasReachable && WCSession.default.isReachable { return }
            await ReachabilitySignal.shared.wait(upTo: min(ConnectionPolicy.reachabilityPoll, until - ContinuousClock.now))
            try Task.checkCancellation()
            if !WCSession.default.isReachable { noteWaitingForPhone() }
        }
    }

    // A connection stuck on "not reachable" (`ConnectionPolicy.Recovery`): how long requests have waited for the phone,
    // in the app's running time, since it was last reachable, and whether the connection was already restarted.
    @MainActor private var stuckFor = Duration.zero
    @MainActor private var stuckLastNoted: ContinuousClock.Instant?
    @MainActor private var restartedWhileStuck = false

    // Called by every loop that waits for the phone to come in reach.
    @MainActor private func noteWaitingForPhone() {
        // Only time on screen counts: off screen (wrist down, or woken in the background by an update from the
        // phone) "not reachable" is the normal state, and the restart would fire there again and again.
        guard scene == "active" else {
            stuckLastNoted = nil
            return
        }
        let now = ContinuousClock.now
        // As in `request`: a long gap is the app suspended (wrist down), not time spent waiting on screen.
        if let last = stuckLastNoted { stuckFor += min(now - last, ConnectionPolicy.maxAwakeStep) }
        stuckLastNoted = now
        guard !restartedWhileStuck, stuckFor >= ConnectionPolicy.Recovery.restartAfter, WCSession.isSupported() else {
            return
        }
        restartedWhileStuck = true
        let session = WCSession.default
        WatchLog.warning("connection: not reachable for \(stuckFor.ms) ms of waiting; restarting it (\(Self.describe(session)))")
        session.delegate = self
        session.activate()
    }

    // For the log: "in reach, but nothing answers" (dozens of requests can fail in minutes while the session says
    // reachable, and single lines don't show it). Logged at the 3rd in a row, then every 10th, with when the
    // phone was last heard on each path; and once when answers come back.
    @MainActor private var unanswered = 0
    @MainActor private var unansweredSince: Date?
    @MainActor private var lastAnswer: Date?
    @MainActor private var lastLiveUpdate: Date?
    @MainActor private var lastContext: Date?

    @MainActor private var lastHeard: String {
        "last answer \(Self.ago(lastAnswer)), last live update \(Self.ago(lastLiveUpdate)), last context \(Self.ago(lastContext))"
    }

    @MainActor private func noteUnanswered(_ session: WCSession) {
        if unanswered == 0 { unansweredSince = Date() }
        unanswered += 1
        guard unanswered == 3 || unanswered % 10 == 0 else { return }
        WatchLog.warning("connection: in reach, but \(unanswered) requests in a row got no answer, for \(Int(-(unansweredSince ?? Date()).timeIntervalSinceNow)) s (\(lastHeard); \(Self.describe(session)))")
    }

    // The phone answered one of the watch's requests. Only answers count: a live update or a context shows that the
    // phone reaches the watch, not that the watch's requests reach the phone (the phone's updates can keep arriving
    // while every request from the watch times out; if each one ended "not answering", the recovery would never get
    // past its first restart).
    @MainActor private func noteAnswered() {
        if unanswered >= 3, let since = unansweredSince {
            WatchLog.info("connection: answers again after \(unanswered) unanswered requests in \(Int(-since.timeIntervalSinceNow)) s")
        }
        unanswered = 0
        unansweredSince = nil
        lastAnswer = Date()
        silentSince = nil
        answers += 1
        guard notAnswering else { return }
        notAnswering = false
        recoveryTask?.cancel()
        recoveryTask = nil
        PhoneActivity.shared.setNotAnswering(false)
        WatchLog.info("connection: the iPhone answers again, after \(Int(-(notAnsweringSince ?? Date()).timeIntervalSinceNow)) s of not answering")
        notAnsweringSince = nil
    }

    // MARK: In reach, but not answering (`ConnectionPolicy.Health`)

    // When the oldest request was sent since the phone last answered one; nil while nothing is waiting.
    @MainActor private var silentSince: ContinuousClock.Instant?
    @MainActor private var answers = 0
    @MainActor private var notAnswering = false
    @MainActor private var notAnsweringSince: Date?
    @MainActor private var recoveryTask: Task<Void, Never>?
    @MainActor private var probing = false
    @MainActor private var probeWhenReached = false
    private let callObserver = CXCallObserver()

    // A request is about to be handed to WatchConnectivity.
    @MainActor private func noteSent() {
        guard silentSince == nil else { return }
        let since = ContinuousClock.now
        silentSince = since
        Task { @MainActor in
            try? await Task.sleep(for: ConnectionPolicy.Health.probeAfter)
            guard silentSince == since else { return }
            // This timer is spent: the next request arms a fresh one, also when this check can't go out (off screen).
            silentSince = nil
            await probe("no answer for \((ContinuousClock.now - since).ms) ms")
        }
    }

    // Off screen or out of reach nothing is expected to arrive: that time doesn't count.
    @MainActor private func stopCountingSilence() { silentSince = nil }

    // The basic request: `nowPlaying`, which the phone answers at once without its server.
    @MainActor private func probe(_ reason: String) async {
        let session = WCSession.default
        // Not while the watch plays by itself: the phone isn't needed then, and this state ends in closing the app.
        guard !WatchMode.shared.isOn else { return }
        guard !probing, scene == "active", session.activationState == .activated, session.isReachable else { return }
        probing = true
        defer { probing = false }
        let before = answers
        do {
            let reply = try await request(
                "nowPlaying", [:], replyTimeout: ConnectionPolicy.Health.probeAnswer, quiet: true,
                patience: .clock(ConnectionPolicy.Health.probeSendWithin), probe: true)
            if let state = reply["result"] as? [String: Any] { NowPlayingStore.shared.update(from: state) }
        } catch {
            // Only a basic request that went out and got nothing back counts.
            if case PhoneError.expired = error { return }
            guard !WatchMode.shared.isOn, Self.outcome(of: error) == .connectionFailed, answers == before, scene == "active", session.isReachable
            else { return }
            guard !notAnswering else {
                unansweredChecks += 1
                return
            }
            notAnswering = true
            notAnsweringSince = Date()
            unansweredChecks = 0
            PhoneActivity.shared.setNotAnswering(true)
            WatchLog.warning("connection: the iPhone is in reach and not answering (\(reason); the basic request got no answer in \(ConnectionPolicy.Health.probeAnswer.ms) ms; \(lastHeard); \(Self.describe(session)))")
            recoveryTask?.cancel()
            recoveryTask = Task { @MainActor in await recover() }
        }
    }

    // Recovery while not answering. What is known to end it is a fresh status update from the watch to the iPhone
    // (Finamp leaving the front and returning; a notification), which an app can't send; so the session is activated
    // again, the basic request keeps asking, and a command tapped meanwhile is held back (`holdBack`). The user is
    // told nothing beyond the sign under the clock.
    @MainActor private func recover() async {
        let session = WCSession.default
        var attempts = 0
        func activateAgain() {
            attempts += 1
            WatchLog.info("connection: recovery: activating the session again (\(attempts))")
            session.delegate = self
            session.activate()
        }
        activateAgain()
        while notAnswering, !Task.isCancelled, !WatchMode.shared.isOn {
            try? await Task.sleep(for: ConnectionPolicy.Health.probeEvery)
            guard notAnswering, !Task.isCancelled, !WatchMode.shared.isOn else { break }
            // Only a basic request that went out and came back empty counts: not time off screen or out of reach.
            // Every such request counts, not only this loop's own: with the wrist raised for a few seconds at a
            // time, this loop's checks are all skipped, off screen or behind another check, and the app would never
            // get past the first restart.
            await probe("still not answering")
            guard notAnswering, !Task.isCancelled, !WatchMode.shared.isOn, scene == "active" else { continue }
            if attempts < 1 + unansweredChecks / 2 { activateAgain() }
        }
    }

    // Basic requests unanswered since the state began, whoever sent them.
    @MainActor private var unansweredChecks = 0

    // A command while the phone isn't answering: not sent; the sign under the clock is all that shows.
    @MainActor private func holdBack(_ method: String) -> Bool {
        guard notAnswering else { return false }
        WatchLog.fine("\(method): held back, the iPhone isn't answering")
        return true
    }

    @MainActor private func callEnded() {
        Task { @MainActor in
            try? await Task.sleep(for: ConnectionPolicy.Health.probeAfterCall)
            if scene == "active", WCSession.default.isReachable {
                await probe("a phone call just ended")
            } else {
                probeWhenReached = true
            }
        }
    }

    @MainActor private func phoneReachedAgain() {
        PhoneUpdates.shared.mayHaveChanged()
        if restartedWhileStuck {
            WatchLog.info("connection: reachable again \(stuckFor.ms) ms after it got stuck")
        }
        stuckFor = .zero
        stuckLastNoted = nil
        restartedWhileStuck = false
        // Back in reach after a call, or while the phone wasn't answering: ask at once.
        if probeWhenReached || notAnswering {
            let reason = probeWhenReached ? "a phone call ended while the app was off screen" : "in reach again while not answering"
            probeWhenReached = false
            Task { @MainActor in await probe(reason) }
        }
    }


    // MARK: Play and pause from the watch's play button

    // When this launch of the app started: its presses carry it, so the phone can tell them from an earlier launch's
    // (an older one arriving late is ignored) and its echo of those isn't taken for one of these.
    let playLaunch = Date().timeIntervalSince1970
    // The newest press (counted per launch): the state it chose, the queue entry it was made for, and when.
    private(set) var playSeq = 0
    private var wantedPlaying: (playing: Bool, entry: String)?
    private var wantedPlayingAt = ContinuousClock.now
    private var playInFlight = false

    // A press of the play button, as the state it chose (play or pause, not a toggle): sent until the phone confirms
    // it, the newest only and one at a time, as the crown's volume. Quick presses can then neither get lost (a slow
    // phone doesn't hold them back), pile up, nor undo each other (a toggle sent twice would). Returns its number.
    // It carries the queue entry it was made for: the phone drops it if another one plays by the time it arrives.
    func wantPlaying(_ playing: Bool, for entry: String) -> Int {
        playSeq += 1
        wantedPlaying = (playing, entry)
        wantedPlayingAt = .now
        if !playInFlight {
            playInFlight = true
            Task {
                await sendPlayIntents()
                playInFlight = false
            }
        }
        return playSeq
    }

    private func sendPlayIntents() async {
        // The status shows from the first failure until a press gets through or is given up.
        var failing: Int?
        var outcome = PhoneActivity.Outcome.neutral
        var refusal: String?
        defer { if let failing { PhoneActivity.shared.end(failing, outcome) } }
        while let (playing, entry) = wantedPlaying {
            let seq = playSeq
            let deadline = wantedPlayingAt + ConnectionPolicy.PlayIntent.giveUpAfter
            // Made for a track that's no longer playing: dropped (the watch already shows the new one's state).
            guard NowPlayingStore.shared.nowPlaying.queueEntryID == entry else {
                outcome = .neutral
                wantedPlaying = nil
                return
            }
            guard ContinuousClock.now < deadline else {
                WatchLog.warning("setPlaying: gave up, \(ConnectionPolicy.PlayIntent.giveUpAfter) after the newest press")
                wantedPlaying = nil
                NowPlayingStore.shared.pressGaveUp()
                if outcome == .answered, let refusal { PhoneMessage.shared.text = refusal }
                return
            }
            do {
                // No press is handed over or waited for past the give-up: the time left bounds both (by the clock, so
                // a watch that slept doesn't send an old press), and it isn't held back while the phone is slow.
                let left = deadline - .now
                let args: [String: Any] = ["playing": playing, "seq": seq, "launch": playLaunch, "queueEntryId": entry]
                let reply = try await request("setPlaying", args, replyTimeout: min(ConnectionPolicy.PlayIntent.answerWithin, left),
                                              quiet: true, patience: .clock(left), holdBack: false)
                // Only an answer naming this press counts; anything else is sent again.
                guard let answer = reply["result"] as? [String: Any], answer["seq"] as? Int == seq else {
                    throw PhoneError.unexpectedReply
                }
                NowPlayingStore.shared.pressAnswered(seq, state: answer["state"] as? [String: Any])
                outcome = .answered
                refusal = nil
                if let token = failing { PhoneActivity.shared.end(token, .answered); failing = nil }
                if playSeq == seq { wantedPlaying = nil }
            } catch is CancellationError {
                outcome = .neutral
                wantedPlaying = nil
                return
            } catch {
                // The phone answered: a refusal of its own, or "still starting".
                switch error {
                case PhoneError.phone, PhoneError.starting:
                    outcome = .answered
                    refusal = error.localizedDescription
                default:
                    outcome = .connectionFailed
                    refusal = nil
                }
                if failing == nil { failing = PhoneActivity.shared.begin() }
                // A newer press goes at once; the same one again after a pause (the phone applies it only once).
                if playSeq == seq {
                    try? await Task.sleep(until: min(ContinuousClock.now + ConnectionPolicy.PlayIntent.retryAfterError, deadline), clock: .continuous)
                }
            }
        }
    }


    // Every wait and timeout here comes from `ConnectionPolicy`.
    private lazy var scheduler = Scheduler { [weak self] in
        let session = WCSession.default
        if session.activationState == .activated && session.isReachable { return true }
        self?.noteWaitingForPhone()
        return false
    }

    func sourceChanged() {
        scheduler.cancelReads()
        guard WatchMode.shared.isOn else { return }
        scheduler.cancelRemote()
        stopCountingSilence()
        guard notAnswering else { return }
        notAnswering = false
        notAnsweringSince = nil
        unansweredChecks = 0
        recoveryTask?.cancel()
        recoveryTask = nil
        PhoneActivity.shared.setNotAnswering(false)
    }

    func request(
        _ method: String, _ args: [String: Any], replyTimeout: Duration? = nil, quiet: Bool = false,
        patience override: ConnectionPolicy.Patience? = nil, probe: Bool = false, holdBack mayHoldBack: Bool = true,
        onWatch: Bool = false, priority requested: Priority? = nil
    ) async throws -> [String: Any] {
        let priority = probe ? Priority.probe : (requested ?? ConnectionPolicy.priority(method))
        let patience = override ?? ConnectionPolicy.patience(method, priority: priority)
        let timeout = replyTimeout ?? ConnectionPolicy.Reply.timeout(for: method)
        let source = AccountStore.shared.source
        // A queue change invalidates even a still-running request with the very same offset.
        let queue = method == "queue" ? QueueCache.currentKey : []
        let local = WatchMode.shared.isOn || onWatch
        // The watch's own library choices go with every request to the phone, which lists by them: taken now, before
        // the scheduler compares requests, so a request joins another only when it would list the same.
        var args = args
        if !local {
            args["library"] = RemoteLibraryOptions.shared.sent
            // The account it is for: the phone refuses a request for another, which would act for that one.
            if let account = AccountStore.shared.account, !account.isEmpty { args["account"] = account }
        }
        let context = Scheduler.Context(source: source, local: local, probe: probe, timeout: timeout, queue: queue)
        let deadline: ContinuousClock.Instant? = switch patience {
        case .clock(let limit): .now + limit
        case .awake: nil
        }
        return try await scheduler.run(method, args, context: context, priority: priority,
                                       quiet: quiet, deadline: deadline) { [self] in
            guard AccountStore.shared.source == source else { throw CancellationError() }
            let reply = try await exchange(method, args, replyTimeout: timeout, patience: patience,
                                           notAfter: deadline, probe: probe, mayHoldBack: mayHoldBack, local: local)
            guard AccountStore.shared.source == source else { throw CancellationError() }
            return reply
        }
    }

    private func exchange(
        _ method: String, _ args: [String: Any], replyTimeout: Duration, patience: ConnectionPolicy.Patience,
        notAfter: ContinuousClock.Instant?, probe: Bool, mayHoldBack: Bool, local: Bool
    ) async throws -> [String: Any] {
        let session = WCSession.default
        if let notAfter, ContinuousClock.now >= notAfter { throw PhoneError.expired }
        // Commands (the ones that wait by the clock) are held back while the phone isn't answering.
        if local { return try await WatchModeHelper.shared.handle(method, args) }
        if case .clock = patience, !probe, mayHoldBack, holdBack(method) {
            throw PhoneError.notAnswering
        }
        let start = ContinuousClock.now
        var awake = Duration.zero
        var last = start
        // Activation and reachability arrive asynchronously after launch, and come back after a dropout.
        waiting: while session.activationState != .activated || !session.isReachable {
            if WatchMode.shared.isOn { throw CancellationError() }
            switch patience {
            case .awake(let limit): if awake >= limit { break waiting }
            case .clock: if let notAfter, ContinuousClock.now >= notAfter { break waiting }
            }
            await ReachabilitySignal.shared.wait(upTo: ConnectionPolicy.reachabilityPoll)
            try Task.checkCancellation()
            let now = ContinuousClock.now
            awake += min(now - last, ConnectionPolicy.maxAwakeStep)
            last = now
            noteWaitingForPhone()
        }
        let waited = ContinuousClock.now - start
        guard session.activationState == .activated, session.isReachable else {
            throw PhoneError.notReachable
        }
        if let notAfter, ContinuousClock.now >= notAfter { throw PhoneError.expired }

        if !probe { noteSent() }
        // A reply that never comes must still end in an error, not in endless placeholders
        let number = SentNumber()
        // A source switch cancels the old page, and Watch Mode coming on cancels a command still waiting for its reply
        // (`sourceChanged`). Never replay a write against the local player.
        do {
            let reply = try await withThrowingTaskGroup(of: [String: Any].self) { group in
                group.addTask { try await Self.send(method, args, notAfter: notAfter, number: number) }
                group.addTask {
                    let limit = ContinuousClock.now + replyTimeout
                    let deadline = method == "setPlaying" || method == "setVolume" ? min(limit, notAfter ?? limit) : limit
                    try await Task.sleep(until: deadline, clock: .continuous)
                    throw PhoneError.noAnswer
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            WatchLog.fine("\(method) #\(number.value): ok in \((ContinuousClock.now - start).ms) ms (waited \(waited.ms) ms)")
            noteAnswered()
            return reply
        } catch {
            let outcome = Self.outcome(of: error)
            if outcome == .answered {
                noteAnswered()
            } else if outcome == .connectionFailed, session.isReachable {
                // Sent, the phone in reach, and still nothing came back.
                noteUnanswered(session)
            }
            throw error
        }
    }

    // Shown only as the warning under the clock, never as a message (`PhoneMessage.show`).
    static func isConnectionFailure(_ error: Error) -> Bool { outcome(of: error) == .connectionFailed }

    // What a failed request says about the connection (`PhoneActivity`).
    static func outcome(of error: Error) -> PhoneActivity.Outcome {
        switch error {
        // Not sent, or sent and not answered.
        case PhoneError.notReachable, PhoneError.noAnswer, PhoneError.expired, PhoneError.notAnswering:
            return .connectionFailed
        // The phone answered: an error of its own, or a reply the watch didn't expect.
        case PhoneError.phone, PhoneError.serverUnreachable, PhoneError.starting, PhoneError.unexpectedReply:
            return .answered
        case let error as WCError:
            switch error.code {
            case .notReachable, .messageReplyTimedOut, .messageReplyFailed, .deliveryFailed, .transferTimedOut,
                 .sessionNotActivated, .sessionInactive, .genericError:
                return .connectionFailed
            // Payload, parameter, pairing or installation errors aren't a dropout.
            default:
                return .neutral
            }
        default:
            return .neutral
        }
    }

    // For the log: the kind of failure, never its text (a phone message can hold names).
    static func describe(_ error: Error) -> String {
        switch error {
        case let error as PhoneError:
            switch error {
            case .notReachable: return "not reachable"
            case .phone: return "phone error"
            case .serverUnreachable: return "server unreachable"
            case .starting: return "Finamp still starting"
            case .noAnswer: return "no answer"
            case .unexpectedReply: return "unexpected reply"
            case .expired: return "not sent in time"
            case .notAnswering: return "held back, the phone isn't answering"
            }
        case is CancellationError: return "cancelled"
        default:
            let error = error as NSError
            return "\(error.domain) \(error.code)"
        }
    }

    // For the log: how long ago the phone was last heard on one path.
    private static func ago(_ date: Date?) -> String { date.map { "\(Int(-$0.timeIntervalSinceNow)) s ago" } ?? "not since launch" }

    nonisolated private static func describe(_ session: WCSession) -> String {
        "session \(session.activationState.rawValue), reachable \(session.isReachable), scene \(scene)"
    }

    // For the log: where the app is (active, inactive, background), as SwiftUI last reported it. A request can wait or
    // fail while the app runs off screen, and the same line means something else there.
    // Read from WatchConnectivity's own threads too (`describe`), so behind a lock.
    nonisolated private static let sceneLock = NSLock()
    nonisolated(unsafe) private static var sceneName = "starting"
    @MainActor func noteScene(_ name: String) {
        Self.sceneLock.lock()
        let before = Self.sceneName
        Self.sceneName = name
        Self.sceneLock.unlock()
        // Back on screen (not the launch itself): the lists and pages shown ask again.
        if name == "active", before != "active", before != "starting" { PhoneUpdates.shared.mayHaveChanged() }
        if name != "active" { stopCountingSilence() }
        closeIfOffScreen()
        // On screen with a session that never finished activating (an app woken in the background can stay without
        // one for hours, until a relaunch): `Recovery.closeAfter` ends it; this line names it.
        if name == "active", WCSession.isSupported(), WCSession.default.activationState != .activated {
            WatchLog.warning("connection: on screen and the session not activated, \((ContinuousClock.now - launchedAt).ms) ms after launch (\(Self.describe(WCSession.default)))")
        }
    }

    // Dimmed: the wrist is down on a watch with an always-on display.
    @MainActor private var dimmed = false
    @MainActor func noteDimmed(_ dimmed: Bool) {
        self.dimmed = dimmed
        closeIfOffScreen()
    }

    // Off screen: in the background, or inactive and dimmed (the wrist down). Inactive alone is not: Control Center or
    // a notification over the app leaves it inactive with the screen on.
    @MainActor private func closeIfOffScreen() {
        let scene = Self.scene
        if scene == "background" || (scene == "inactive" && dimmed) { closeWhileOffScreen() }
    }

    // In reach and not answering, and the wrist went down: close now, while nothing is on screen, so the next time
    // Finamp is opened it starts fresh. After an iPhone restart a session can stay silent for hours, and on devices
    // only a relaunch has ended it. Only on firm evidence: a second basic request unanswered after the session was
    // activated again (`ConnectionPolicy.Health.closeAfterUnanswered`; one unanswered request alone has been a false
    // alarm), or a connection still out of reach after its restart. Never in Watch Mode, never with the screen on, so
    // the user never sees it close. No notice: the screen is off.
    @MainActor private func closeWhileOffScreen() {
        let stuck = restartedWhileStuck && stuckFor >= ConnectionPolicy.Recovery.closeAfter && !WCSession.default.isReachable
        let silent = notAnswering && unansweredChecks >= ConnectionPolicy.Health.closeAfterUnanswered
        guard silent || stuck, !WatchMode.shared.isOn else { return }
        WatchLog.warning(notAnswering
            ? "connection: closing while off screen (not answering for \(Int(-(notAnsweringSince ?? Date()).timeIntervalSinceNow)) s, \(unansweredChecks) basic requests unanswered)"
            : "connection: closing while off screen (not reachable for \(stuckFor.ms) ms of waiting, restarted once; \(Self.describe(WCSession.default)))")
        WatchLog.shared.flush(wait: true)
        DownloadStore.flushIndex()
        exit(0)
    }
    nonisolated private static var scene: String {
        sceneLock.lock()
        defer { sceneLock.unlock() }
        return sceneName
    }
    private var scene: String { Self.scene }

    // For the log: every request handed to WatchConnectivity carries the next number ("n"), in the order they are
    // handed over, so Finamp on the iPhone can log which never arrived.
    nonisolated private static let numberLock = NSLock()
    nonisolated(unsafe) private static var lastNumber = 0
    nonisolated private final class SentNumber: @unchecked Sendable { var value = 0 }

    nonisolated private static func send(
        _ method: String, _ args: [String: Any], notAfter: ContinuousClock.Instant? = nil, number: SentNumber
    ) async throws -> [String: Any] {
        let gate = ReplyGate()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard gate.start(continuation) else { return }
                if let notAfter, ContinuousClock.now >= notAfter {
                    gate.finish(.failure(PhoneError.expired))
                    return
                }
                numberLock.lock()
                defer { numberLock.unlock() }
                lastNumber += 1
                number.value = lastNumber
                WCSession.default.sendMessage(
                    ["method": method, "args": args, "n": lastNumber],
                    replyHandler: { reply in
                        if let message = reply["error"] as? String {
                            let code = reply["code"] as? String
                            gate.finish(.failure(code == "server" ? PhoneError.serverUnreachable
                                : code == "starting" ? PhoneError.starting : PhoneError.phone(message)))
                        } else {
                            gate.finish(.success(reply))
                        }
                    },
                    errorHandler: { error in gate.finish(.failure(error)) }
                )
            }
        } onCancel: {
            // The timeout cancels the request; WatchConnectivity may still answer much later
            gate.finish(.failure(CancellationError()))
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        defer { ReachabilitySignal.shared.fire() }
        if let error {
            WatchLog.warning("session activation failed: \((error as NSError).domain) \((error as NSError).code)")
        } else {
            WatchLog.info("session activated (\(Self.describe(session)))")
        }
    }

    // The phone's live updates: it sends one at a time and waits for this empty reply before the next (`WatchBridge`).
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        replyHandler([:])
        // A download the iPhone is fetching or sending is still moving (`WatchBridge`'s file relay): not a push.
        if let description = message["watchFileProgress"] as? String {
            DispatchQueue.main.async { DownloadStore.shared.phoneProgress(description) }
            return
        }
        WatchLog.fine("push: \(message.keys.sorted().joined(separator: ", "))")
        DispatchQueue.main.async {
            // Not an answer: it doesn't end "not answering" (`noteAnswered`).
            self.lastLiveUpdate = Date()
            self.apply(message)
        }
    }

    // A downloaded file the iPhone fetched for the watch: set aside before returning, as WatchConnectivity deletes it
    // then (`DownloadStore.keep`).
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let description = file.metadata?["watchFile"] as? String else { return }
        let received = DownloadStore.keep(file.fileURL, as: description)
        let requested = file.metadata?["url"] as? String, account = file.metadata?["account"] as? String
        DispatchQueue.main.async {
            DownloadStore.shared.phoneSent(description, file: received, requested: requested, account: account)
        }
    }

    // A download the iPhone couldn't fetch or send (queued by WatchConnectivity, so it arrives even after a drop).
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let description = userInfo["watchFile"] as? String, let detail = userInfo["failed"] as? String else { return }
        let retry = userInfo["retry"] as? Bool ?? false
        let url = userInfo["url"] as? String, account = userInfo["account"] as? String
        DispatchQueue.main.async {
            DownloadStore.shared.phoneFailed(description, detail: detail, retry: retry, url: url, account: account)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        WatchLog.fine("context: \(applicationContext.keys.sorted().joined(separator: ", "))")
        DispatchQueue.main.async {
            // Not an answer: it doesn't end "not answering" (`noteAnswered`).
            self.lastContext = Date()
            self.apply(applicationContext)
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        WatchLog.fine("reachable \(session.isReachable)")
        ReachabilitySignal.shared.fire()
        guard session.isReachable else {
            DispatchQueue.main.async { self.stopCountingSilence() }
            return
        }
        DispatchQueue.main.async {
            self.phoneReachedAgain()
        }
    }
}

// Resumes continuation exactly once on reply, error, or cancellation.
nonisolated private final class ReplyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[String: Any], Error>?
    private var result: Result<[String: Any], Error>?

    // Cancellation can arrive before the continuation is installed.
    func start(_ continuation: CheckedContinuation<[String: Any], Error>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let result {
            continuation.resume(with: result)
            return false
        }
        self.continuation = continuation
        return true
    }

    func finish(_ result: Result<[String: Any], Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard self.result == nil else { return }
        self.result = result
        continuation?.resume(with: result)
        continuation = nil
    }
}

// Phone calls, as the watch sees them (CallKit's observer: only that a call rings, connects and ends, never who).
// After one ends the connection is checked at once (`ConnectionPolicy.Health.probeAfterCall`).
extension PhoneConnection: CXCallObserverDelegate {
    nonisolated func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        let state = call.hasEnded ? "ended" : call.hasConnected ? "connected" : call.isOutgoing ? "dialling" : "ringing"
        WatchLog.info("phone call \(state) (\(Self.describe(WCSession.default)))")
        guard call.hasEnded else { return }
        DispatchQueue.main.async { self.callEnded() }
    }
}

// What the phone holds may have changed while the watch wasn't looking: the watch came back on screen, or the phone back
// in reach. Lists and pages on screen ask again, quietly (`refreshOnPhoneUpdate`); a heart changes live
// (`FavoriteState`) and anything else (a new album, a renamed playlist) on the next look.
@MainActor @Observable
final class PhoneUpdates {
    static let shared = PhoneUpdates()
    private(set) var generation = 0

    func mayHaveChanged() { generation += 1 }
}

extension View {
    // Runs `refresh` once each time `PhoneUpdates` counts a possible change, when shown then or when next shown; never
    // for the first load, which the page does itself.
    func refreshOnPhoneUpdate(_ refresh: @escaping () async -> Void) -> some View {
        modifier(PhoneUpdateRefresh(refresh: refresh))
    }
}

private struct PhoneUpdateRefresh: ViewModifier {
    let refresh: () async -> Void
    @State private var seen = PhoneUpdates.shared.generation

    func body(content: Content) -> some View {
        content.task(id: PhoneUpdates.shared.generation) {
            let now = PhoneUpdates.shared.generation
            guard now != seen else { return }
            seen = now
            await refresh()
        }
    }
}

// Wakes the requests waiting for the phone (`PhoneConnection.send`, `waitForPhone`) as soon as WatchConnectivity says
// the session activated or its reachability changed, instead of each checking many times a second.
nonisolated final class ReachabilitySignal: @unchecked Sendable {
    static let shared = ReachabilitySignal()
    private let lock = NSLock()
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]

    func fire() {
        lock.lock()
        let woken = waiting
        waiting = [:]
        lock.unlock()
        for continuation in woken.values { continuation.resume() }
    }

    // Returns when fired, or after `limit`, whichever comes first.
    func wait(upTo limit: Duration) async {
        guard limit > .zero else { return }
        let id = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            waiting[id] = continuation
            lock.unlock()
            Task.detached { [self] in
                try? await Task.sleep(for: limit)
                resume(id)
            }
        }
    }

    private func resume(_ id: UUID) {
        lock.lock()
        let continuation = waiting.removeValue(forKey: id)
        lock.unlock()
        continuation?.resume()
    }
}
