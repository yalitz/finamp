import AVKit
import CallKit
import Flutter
import ImageIO
import MediaPlayer
import UIKit
import WatchConnectivity

// Relays watch requests to WatchHandler and forwards updates.

private var watchChannel: FlutterMethodChannel?
private let watchBridge = WatchBridge()

extension AppDelegate {
    func setupWatchChannel() {
        // Must match WatchHandler even in builds with a different bundle ID.
        watchChannel = FlutterMethodChannel(
            name: "com.unicornsonlsd.finamp-ios/watch",
            binaryMessenger: flutterEngine.binaryMessenger
        )
        watchChannel?.setMethodCallHandler { call, result in
            // Relay only state updates; queries such as watchState must be answered here.
            switch call.method {
            case "nowPlaying" where call.arguments is [String: Any],
                 "account" where call.arguments is String,
                 "offline" where call.arguments is Bool,
                 "listOptions" where call.arguments is [String: Any],
                 "volume" where call.arguments is Double,
                 "airPlay" where call.arguments is Bool,
                 "coverColors" where call.arguments is [String: Any],
                 "favorites" where call.arguments is [String: Any],
                 "outputRoute" where call.arguments is [String: Any],
                 "accent" where call.arguments is [String: Any]:
                watchBridge.push(key: call.method, value: call.arguments!)
                result(nil)
            // Not a push: Finamp's translations of the bridge's own texts (`watch_texts.dart`), kept here.
            case "watchTexts":
                if let texts = call.arguments as? [String: String] { watchBridge.texts = texts }
                result(nil)
            // Asked once by `WatchHandler`, right after it starts to listen.
            case "watchState":
                result(watchBridge.isWatchAppAvailable)
                watchBridge.finampListens()
            default:
                result(FlutterMethodNotImplemented)
            }
        }
        watchBridge.activate()
    }
}

private final class WatchBridge: NSObject, WCSessionDelegate {
    // The names of this bridge's own calls into Finamp, and Finamp's into it, which the watch may never send: the
    // watch's state comes from WatchConnectivity and its log lines through `transferUserInfo`, and `watchFileAccess`
    // answers with the server's login header, which must never reach the watch. A message naming one could stop the
    // pushes, write to Finamp's log or read the header. Kept complete by `test/watch_protocol_test.dart`.
    static let ownCalls: Set<String> = ["watchState", "watchLog", "watchTexts", "watchFileAccess"]

    // Finamp's translations, sent by Flutter. Read and replaced on the main queue.
    var texts: [String: String] = [:]

    func text(_ key: String, _ fallback: String, values: [String: String] = [:]) -> String {
        var text = texts[key] ?? fallback
        for (key, value) in values { text = text.replacingOccurrences(of: "{\(key)}", with: value) }
        return text
    }

    // WatchConnectivity receives requests off the main queue.
    private func replyError(_ key: String, _ fallback: String, code: String,
                            reply: @escaping ([String: Any]) -> Void) {
        DispatchQueue.main.async {
            reply(["error": self.text(key, fallback), "code": code])
        }
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        // The iPhone's system volume, for the watch's crown when it sets the device's volume (`DeviceVolume` on the
        // watch): observed here; set only by `setSystemVolume` (`SystemVolume`), when the watch asks.
        systemVolume = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.initial, .new]) { [weak self] session, _ in
            let volume = Double(session.outputVolume)
            DispatchQueue.main.async {
                guard let self else { return }
                // Sent only with Finamp's watch app installed: it changes with every press of the buttons, and an iPhone
                // whose watch doesn't have the app sends the watch nothing. Kept for a watch app installed later.
                guard self.isWatchAppAvailable else {
                    self.context["systemVolume"] = volume
                    return
                }
                self.log("fine", "system volume \(Int((volume * 100).rounded()))%")
                self.push(key: "systemVolume", value: volume)
            }
        }
        // For the log: iOS limits what Finamp may do in the background, so the watch's lines need to say where it was.
        for (name, text) in [
            (UIApplication.didEnterBackgroundNotification, "Finamp went to the background"),
            (UIApplication.willEnterForegroundNotification, "Finamp came to the foreground"),
        ] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.isWatchAppAvailable else { return }
                self.log("info", text)
            }
        }
        callObserver.setDelegate(self, queue: .main)
        // A shared state still waiting for its turn goes before Finamp can be suspended or closed.
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.contextDue else { return }
                self.sendContext(now: true)
            }
        }
    }

    // Phone calls: that one rings, connects and ends (CallKit's observer tells nothing else, no number or name). The
    // watch has stopped getting answers right after calls, so they are logged.
    //
    // And music during a call: iOS pauses Finamp when a call rings and lets it play again when the call is declined or
    // over. But when the call is taken on another device (the watch), iOS hands the audio back at once and the music
    // plays through the conversation (playing again a quarter of a second after the call is taken; Apple's Music app
    // does the same). `CallPause` (below) decides when to pause and play again. Only with Finamp's watch app installed:
    // the pause needs Finamp's now playing, which Finamp sends this bridge only then (`_startPushing`,
    // watch_helper.dart); without it Finamp behaves as it always has.
    private let callObserver = CXCallObserver()
    private var systemVolume: NSKeyValueObservation?
    private var callPause = CallPause()

    private var isPlaying: Bool { (context["nowPlaying"] as? [String: Any])?["playing"] as? Bool == true }

    private var canAskPause: Bool {
        let session = WCSession.default
        return session.activationState == .activated && session.isPaired
    }

    fileprivate func callChanged(_ call: CXCall) {
        let command = callPause.callChanged(
            call.uuid, ended: call.hasEnded, connected: call.hasConnected,
            isPlaying: isPlaying, canAsk: canAskPause, now: Date()
        )
        send(command)
    }

    // On every now-playing update from Finamp.
    private func pauseForCall() {
        send(callPause.nowPlayingChanged(isPlaying: isPlaying, canAsk: canAskPause, now: Date()))
    }

    private func send(_ command: CallPause.Command?) {
        guard let command else { return }
        switch command {
        case .pause: log("info", "music playing during a phone call taken on another device: paused until it ends")
        case .playAfterCall: log("info", "the call is over: playing again")
        case .playAfterEarlyEnd: log("info", "the call was over before the pause: playing again")
        }
        watchChannel?.invokeMethod("control", arguments: ["action": command == .pause ? "pause" : "play"])
    }

    // updateApplicationContext replaces entire context; keep all keys.
    private var context: [String: Any] = [:]
    // The account the watch's file transfers belong to (`watchFile`).
    private static let watchFilesAccountKey = "watchFilesAccount"

    func push(key: String, value: Any) {
        guard WCSession.isSupported() else { return }
        // Another account: its playing track is never shown under the one before it.
        if key == "account", context["account"] as? String != value as? String {
            context["nowPlaying"] = nil
            waitingLive["nowPlaying"] = nil
        }
        // Its downloads for the watch too, fetched with the account's own authorization: against the account that
        // started them, kept across launches (every launch starts with no context, so its first push isn't a change).
        if key == "account", let account = value as? String {
            if UserDefaults.standard.string(forKey: Self.watchFilesAccountKey) != account { watchFiles.cancelAll() }
            UserDefaults.standard.set(account, forKey: Self.watchFilesAccountKey)
        }
        // Context and live messages travel independently. Each library value keeps its own phone time
        // so an old snapshot cannot undo a newer change or switch the watch back to an earlier account.
        let dated = ["account", "offline", "listOptions", "favorites"].contains(key)
        if dated { context[key + "At"] = Date().timeIntervalSince1970 }
        context[key] = value
        if key == "nowPlaying" { pauseForCall() }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired else { return }
        sendContext(now: false)
        if session.isReachable {
            if dated { waitingLive[key + "At"] = context[key + "At"] }
            waitingLive[key] = value
            sendWaitingLive()
        }
    }

    // The shared state (application context) backs up the live updates: it reaches the watch app whatever happens to
    // a live update, and is what a watch app starting up reads first. Sending it with every live update doubled the
    // phone's traffic, so while the watch is in reach it goes at most every `contextEvery` with the latest values, and
    // at once when the watch is out of reach, when a live update fails, when the watch goes out of reach with a newer
    // one unsent, and before Finamp is suspended or closed.
    private static let contextEvery: TimeInterval = 3
    private var contextDue = false
    private var contextTimerSet = false

    private func sendContext(now: Bool) {
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, !context.isEmpty else { return }
        if now || !session.isReachable {
            contextDue = false
            try? session.updateApplicationContext(context)
            return
        }
        contextDue = true
        guard !contextTimerSet else { return }
        contextTimerSet = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.contextEvery) { [weak self] in
            guard let self else { return }
            self.contextTimerSet = false
            if self.contextDue { self.sendContext(now: true) }
        }
    }

    // Live updates go out one at a time: each is confirmed by the watch (an empty reply) before the next is sent, and
    // values that change meanwhile wait and go together, the newest of each. So never more than one live update is
    // undelivered: several unconfirmed messages at once can make WatchConnectivity stop accepting messages from the
    // process, holding every answer to the watch behind them until Finamp restarts. The application context above
    // carries the same values whatever happens to a live update, so one that fails is not sent again.
    // How long an unconfirmed live update can hold newer ones before the gate opens. Longer than the watch's
    // `ConnectionPolicy.PlayIntent.giveUpAfter` (12 s, above the slowest 9 s reply seen on real devices) and
    // `ConnectionPolicy.Reply.quick` / `ConnectionPolicy.Playback.refreshEvery` (10 s), so a slow link still keeps one
    // update in flight, and under `ConnectionPolicy.Reply.normal` (30 s) so a dropped callback cannot stall live pushes
    // indefinitely (`ios/FinampWatch Watch App/ConnectionPolicy.swift`).
    private static let liveConfirmTimeout: TimeInterval = 15
    private var waitingLive: [String: Any] = [:]
    private var liveInFlightSince: Date?
    private var liveSendID = 0
    private var liveInFlightID: Int?

    private func sendWaitingLive() {
        let session = WCSession.default
        guard !waitingLive.isEmpty, session.isReachable else { return }
        if let since = liveInFlightSince {
            // For the log: the one before is still unconfirmed. Delivery takes 0.2-0.5 s on real devices.
            let waited = Date().timeIntervalSince(since)
            if waited >= Self.liveConfirmTimeout, let id = liveInFlightID {
                liveTimedOut(id)
                return
            }
            if waited >= 10, !warnedLiveUnconfirmed {
                warnedLiveUnconfirmed = true
                log("warning", "live update unconfirmed for \(Int(waited)) s; newer values wait for it (\(describeState()))")
            }
            return
        }
        let values = waitingLive
        waitingLive = [:]
        let handedOver = Date()
        liveSendID += 1
        let id = liveSendID
        liveInFlightID = id
        liveInFlightSince = handedOver
        warnedLiveUnconfirmed = false
        let kinds = values.keys.sorted().joined(separator: ", ")
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.liveConfirmTimeout) { [weak self] in
            self?.liveTimedOut(id)
        }
        session.sendMessage(values, replyHandler: { [weak self] _ in
            DispatchQueue.main.async { self?.liveEnded(id) }
        }, errorHandler: { [weak self] error in
            let error = error as NSError
            let age = Date().timeIntervalSince(handedOver)
            DispatchQueue.main.async {
                self?.liveFailed(kinds, "\(error.domain) \(error.code)", age)
                self?.liveEnded(id)
            }
        })
    }

    private var warnedLiveUnconfirmed = false

    private func liveTimedOut(_ id: Int) {
        guard liveInFlightID == id else { return }
        log("warning", "live update #\(id) unconfirmed after \(Int(Self.liveConfirmTimeout)) s; reopening live pushes (\(describeState()))")
        sendContext(now: true)
        liveEnded(id)
    }

    private func liveEnded(_ id: Int) {
        guard liveInFlightID == id else { return }
        liveInFlightID = nil
        liveInFlightSince = nil
        sendWaitingLive()
    }

    // A live update that fails sends the context at once and is logged. One that fails long after it was handed over
    // sat undelivered: the iPhone can hold Finamp's messages for minutes while the watch counts as reachable.
    // One line for failures that come together. A warning when the oldest had waited 2 s or more (delivery takes
    // 0.2-0.5 s on real devices); otherwise the routine loss of an update sent as the wrist went down.
    private var failedLive: [(what: String, error: String, age: TimeInterval)] = []

    private func liveFailed(_ what: String, _ error: String, _ age: TimeInterval) {
        sendContext(now: true)
        failedLive.append((what, error, age))
        guard failedLive.count == 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            let group = failedLive
            failedLive = []
            let oldest = group.map(\.age).max() ?? 0
            let errors = Set(group.map(\.error)).sorted().joined(separator: ", ")
            let kinds = Set(group.map(\.what)).sorted().joined(separator: ", ")
            log(oldest >= 2 ? "warning" : "fine",
                "\(group.count) live update(s) not delivered (\(kinds): \(errors)); the oldest was handed over \(Int(oldest * 1000)) ms before (\(describeState()))")
        }
    }

    // On the main thread.
    private func describeState() -> String {
        let app = switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
        return "watch reachable \(WCSession.default.isReachable), Finamp \(app)"
    }

    // The watch numbers its requests ("n", in the order it hands them to WatchConnectivity): a gap is requests that
    // never arrived. The last number is kept across Finamp's launches, since quitting Finamp is what people try when
    // the watch stops answering; a smaller number is the watch app started again.
    private static let lastRequestKey = "watchLastRequestNumber"

    private func noteRequest(_ method: String, _ number: Int?) {
        guard let number else { return }
        let last = UserDefaults.standard.object(forKey: Self.lastRequestKey) as? Int
        if let last, number > last + 1 {
            log("warning", "\(number - last - 1) request(s) from the watch never arrived (#\(last + 1) to #\(number - 1), before #\(number) \(method); \(describeState()))")
        }
        UserDefaults.standard.set(number, forKey: Self.lastRequestKey)
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if let error = error as NSError? {
            log("warning", "session activation failed: \(error.domain) \(error.code)")
        } else {
            // In every iOS user's log: a line of its own only with a watch paired.
            log(session.isPaired ? "info" : "fine", "session activated (paired \(session.isPaired), app installed \(session.isWatchAppInstalled))")
            DispatchQueue.main.async { watchFiles.activated() }
        }
        watchStateDidChange()
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        let time = Date()
        // Whenever the watch app comes back in reach (opened, raised, back in range), hand it the latest of every update:
        // a freshly installed watch app starts with an empty context, and updates sent while it was out of reach are
        // lost, while the phone repeats a value only when it changes.
        DispatchQueue.main.async { [self] in
            log("fine", "\(describeState()) (the watch reported reachable \(reachable))", at: time)
            if !reachable, contextDue { sendContext(now: true) }
            guard reachable, !context.isEmpty else { return }
            // Everything, as one update; it replaces whatever was still waiting.
            waitingLive = context
            sendWaitingLive()
        }
    }

    // Finamp keeps these lines in its own logs (Settings → Logs), next to the watch's.
    fileprivate func logCall(_ text: String) { log("info", "\(text) (\(describeState()))") }

    fileprivate func log(_ level: String, _ message: String, at time: Date = Date()) {
        forwardLog([["t": time.timeIntervalSince1970, "l": level, "m": message, "s": "iPhone"]])
    }

    // Log lines from before Finamp listens (`finampListens`): Flutter keeps only the newest message for a channel nobody
    // listens to yet, and the watch's lines can be what wakes Finamp. Batches as they came, the oldest dropped first.
    // Used on the main queue.
    private var earlyLogs: [[[String: Any]]] = []
    private var finampIsListening = false
    private static let earlyLogsLimit = 200

    private func forwardLog(_ lines: [[String: Any]]) {
        DispatchQueue.main.async { [self] in
            guard finampIsListening else {
                earlyLogs.append(lines)
                if earlyLogs.count > Self.earlyLogsLimit { earlyLogs.removeFirst() }
                return
            }
            watchChannel?.invokeMethod("watchLog", arguments: ["lines": lines])
        }
    }

    // On the main queue.
    func finampListens() {
        finampIsListening = true
        for lines in earlyLogs { watchChannel?.invokeMethod("watchLog", arguments: ["lines": lines]) }
        earlyLogs = []
    }

    // The watch's own log lines, queued by WatchConnectivity until the phone can take them. The watch never names a
    // source ("s"); one that does would pass its lines off as the iPhone's, so it is dropped.
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if let lines = userInfo["watchLog"] as? [[String: Any]] {
            forwardLog(lines.filter { flutterCanCarry($0) }.map { $0.filter { $0.key != "s" } })
        }
    }

    // The watch's whole log, sent from its Settings → Logs: saved in Finamp's folder in the Files app (On My iPhone →
    // Finamp), as Finamp's own Export Logs saves its log. Moved now: WatchConnectivity deletes the file after this.
    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let name = file.metadata?["watchLogFile"] as? String,
              name.hasPrefix("finamp-watch-logs-"), name.hasSuffix(".txt"), !name.contains("/") else { return }
        let manager = FileManager.default
        let target = manager.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
        try? manager.removeItem(at: target)
        do {
            try manager.moveItem(at: file.fileURL, to: target)
            log("info", "the watch's log saved in Finamp's folder in Files: \(name)")
        } catch {
            log("warning", "the watch's log couldn't be saved (\((error as NSError).domain) \((error as NSError).code))")
        }
    }

    // A file sent for a watch download reached the watch, or couldn't (`WatchFileRelay`).
    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        DispatchQueue.main.async { watchFiles.finished(fileTransfer, error: error) }
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        watchStateDidChange()
    }

    var isWatchAppAvailable: Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        return session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    private var wasInstalled = false

    private func watchStateDidChange() {
        DispatchQueue.main.async { [self] in
            let session = WCSession.default
            let paired = session.activationState == .activated && session.isPaired
            let installed = isWatchAppAvailable
            // iOS can report false for an installed app; only unpairing or a false transition means removed.
            let removed = !paired || (wasInstalled && !installed)
            log("fine", "watch state: paired \(paired), app installed \(installed)")
            wasInstalled = installed
            // Finamp stops sending now playing once the watch app is gone (`watch_helper.dart`): the last one kept here
            // would otherwise stay "playing" for good, and the pause for a call (`CallPause`) acts on it; a pause it
            // asked for is forgotten too, so the call's end plays nothing.
            if removed {
                context["nowPlaying"] = nil
                waitingLive["nowPlaying"] = nil
                callPause.reset()
            }
            if paired, !context.isEmpty { try? session.updateApplicationContext(context) }
            if installed || removed {
                watchChannel?.invokeMethod("watchState", arguments: ["available": installed])
            }
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        // Reactivate for a newly paired watch.
        session.activate()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler answer: @escaping ([String: Any]) -> Void) {
        guard let method = message["method"] as? String else {
            answer(["error": "Missing method"])
            return
        }
        // For the log: which request this is, and how long Finamp took to hand its answer to WatchConnectivity (iOS
        // doesn't tell whether an answer arrives). Kept only with Verbose Logging, unless it took 2 s or more.
        let number = message["n"] as? Int
        let received = Date()
        DispatchQueue.main.async { self.noteRequest(method, number) }
        let replyHandler: ([String: Any]) -> Void = { [weak self] reply in
            answer(reply)
            let ms = Int(Date().timeIntervalSince(received) * 1000)
            self?.log(ms >= 2000 ? "info" : "fine",
                      "request \(number.map { "#\($0) " } ?? "")\(method): \(reply["error"] == nil ? "answer" : "error answer") handed over after \(ms) ms")
        }
        // This bridge's own calls into Finamp, never requests (`ownCalls`): a message naming one is refused.
        if Self.ownCalls.contains(method) {
            replyError("watchUpdateFinamp", "Update Finamp on your iPhone", code: "unsupported", reply: replyHandler)
            return
        }
        guard flutterCanCarry(message["args"]) else {
            replyError("watchActionFailed", "Finamp couldn't do that on your iPhone", code: "error", reply: replyHandler)
            return
        }

        // The crown on the iPhone's system volume: set here, as Finamp has no such call.
        if method == "setSystemVolume" {
            // A volume that isn't a number (NaN, infinite) is refused like a missing one: `Int(…)` below traps on it.
            guard let volume = (message["args"] as? [String: Any])?["volume"] as? Double, volume.isFinite else {
                replyError("watchActionFailed", "Finamp couldn't do that on your iPhone", code: "error", reply: replyHandler)
                return
            }
            DispatchQueue.main.async {
                systemVolumeSetter.set(volume) { set in
                    let reported = AVAudioSession.sharedInstance().outputVolume
                    self.log("fine", "system volume asked \(Int((volume * 100).rounded()))%, slider \(Int((set * 100).rounded()))%, iOS reports \(Int((reported * 100).rounded()))%")
                    replyHandler(["result": set])
                }
            }
            return
        }

        // A file for a download on the watch: fetched here, over the iPhone's own network, and sent to the watch
        // (`WatchFileRelay`). Answered once started; the file, progress notes or a failure follow.
        if method == "watchFile" {
            guard let args = message["args"] as? [String: Any], let description = args["key"] as? String,
                  WatchFileRelay.isDescription(description), let text = args["url"] as? String,
                  let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                replyError("watchActionFailed", "Finamp couldn't do that on your iPhone", code: "error", reply: replyHandler)
                return
            }
            let wifiOnly = args["wifiOnly"] as? Bool ?? true
            let account = args["account"] as? String ?? ""
            DispatchQueue.main.async {
                // Only for the account Finamp is signed in to now: a request sent before a logout or an account change
                // and delivered after it starts nothing (`WatchFileRelay.cancelAll` stops those already started).
                // Finamp not yet told the bridge its account (just started, or woken in the background): refused as
                // "still starting", which the watch asks again.
                guard let current = self.context["account"] as? String else {
                    replyHandler(["error": "Finamp is still starting", "code": "starting"])
                    return
                }
                // Signed out on the iPhone: said as such, not as another account.
                guard !current.isEmpty else {
                    replyHandler(["error": self.text("watchLogIn", "Log in to your server in Finamp on your iPhone."), "code": "loggedOut"])
                    return
                }
                guard !account.isEmpty, current == account else {
                    replyHandler(["error": self.text("watchDifferentAccount", "Finamp on your iPhone is signed in to another account"), "code": "account"])
                    return
                }
                // The server's addresses and request headers come from Finamp for this fetch only: the watch never
                // has the headers, and nothing outside the user's own server is fetched (`WatchFileAccess`). Every
                // way this can fail refuses the file; none falls back to anything the watch sent.
                guard let channel = watchChannel else {
                    replyHandler(["error": "Finamp is still starting", "code": "starting"])
                    return
                }
                channel.invokeMethod("watchFileAccess", arguments: ["account": account]) { result in
                    if (result as AnyObject?) === FlutterMethodNotImplemented {
                        replyHandler(["error": "Finamp is still starting", "code": "starting"])
                        return
                    }
                    guard let access = result as? [String: Any], let bases = access["bases"] as? [String],
                          let headers = access["headers"] as? [String: String],
                          let authorization = headers["Authorization"], !authorization.isEmpty else {
                        replyHandler(["error": self.text("watchDifferentAccount", "Finamp on your iPhone is signed in to another account"), "code": "account"])
                        return
                    }
                    guard WatchFileAccess.allows(url, description: description, bases: bases) else {
                        self.log("warning", "watch download: refused a \(description.hasPrefix("track") ? "track" : "cover") address outside the server")
                        replyHandler(["error": self.text("watchFileOutsideServer", "This file isn't on the server Finamp is signed in to. Download it again."), "code": "refused"])
                        return
                    }
                    watchFiles.start(description, url: url, account: account, headers: headers, wifiOnly: wifiOnly)
                    replyHandler(["result": "started"])
                }
            }
            return
        }

        if method == "showOutputPicker" {
            DispatchQueue.main.async {
                replyHandler(["result": outputPicker.show().rawValue])
            }
            return
        }

        DispatchQueue.main.async {
            guard let channel = watchChannel else {
                self.log("warning", "\(method): Finamp is still starting")
                replyHandler(["error": "Finamp is still starting", "code": "starting"])
                return
            }
            channel.invokeMethod(method, arguments: message["args"]) { result in
                if let error = result as? FlutterError {
                    replyHandler(["error": error.message ?? error.code, "code": error.code])
                } else if (result as AnyObject?) === FlutterMethodNotImplemented {
                    replyHandler(["error": "Finamp is still starting", "code": "starting"])
                } else if method == "artworks" {
                    // Encode off main thread to avoid stalling Finamp UI.
                    let args = message["args"]
                    DispatchQueue.global(qos: .userInitiated).async {
                        replyHandler(artworksReply(result, request: args))
                    }
                } else if method == "watchDownload", var page = result as? [String: Any] {
                    // Flutter sends null at the end. WatchConnectivity represents it by an absent key.
                    if page["next"] is NSNull { page.removeValue(forKey: "next") }
                    replyHandler(["result": page])
                } else if let result = result, !(result is NSNull) {
                    replyHandler(["result": result])
                } else {
                    replyHandler([:])
                }
            }
        }
    }
}

extension WatchBridge: CXCallObserverDelegate {
    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        callChanged(call)
        guard isWatchAppAvailable else { return }
        let state = call.hasEnded ? "ended" : call.hasConnected ? "connected" : call.isOutgoing ? "dialling" : "ringing"
        logCall("phone call \(state)")
    }
}

private let outputPicker = OutputPicker()
private let watchFiles = WatchFileRelay()

// Files for the watch's downloads, fetched here and sent with WatchConnectivity: the watch needs no connection of its
// own, and can't reach a server the iPhone reaches only through its own network (a VPN such as Tailscale, a home
// network). Each file is fetched with Finamp's request headers, honours Finamp's "Wi-Fi only" on the
// iPhone, and is sent as soon as it's here. One that shows no progress for `silentLimit` (from the server, then on its
// way to the watch) is given up, and the watch told; the watch gives up on its side after the same time without a word.
private final class WatchFileRelay: NSObject, URLSessionDownloadDelegate {
    // `ConnectionPolicy.Download.noDataFailAfter` on the watch; progress notes go at most this often.
    private static let silentLimit: TimeInterval = 60
    private static let progressEvery: TimeInterval = 10

    private struct Job {
        // The address asked for, when known: the same name asked with another one is another file.
        var url: URL?
        // The account it was asked for: sent with the file and with a failure, so the watch drops one of an account
        // that's no longer its downloads' owner (`DownloadStore.ended`). A `let` with no default, so every job must be
        // given one (none only for a transfer adopted from an older version).
        let account: String?
        var fetch: URLSessionDownloadTask?
        var transfer: WCSessionFileTransfer?
        var file: URL?
        var heard = Date()
        var told = Date.distantPast
        var sent: Int64 = 0
    }

    private var jobs: [String: Job] = [:]
    private var timer: Timer?
    // The last check (`check`), to tell a long gap: the app suspended, not time spent waiting.
    private var lastCheck: Date?
    private static let checkEvery: TimeInterval = 5
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
    // Asked of iOS while files are on their way, so a fetch goes on for the time iOS gives after Finamp goes to the
    // background (or is woken there by the watch's request) instead of stopping when Finamp is suspended. Given back
    // when that time runs out, as iOS requires; the relay then waits for Finamp to run again, as without it.
    private var backgroundTime = UIBackgroundTaskIdentifier.invalid
    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("watch-files", isDirectory: true)

    // "track:<id>:<extension>" or "cover:<id>", as the watch names its transfers.
    static func isDescription(_ description: String) -> Bool {
        description.range(of: #"^(track:[0-9a-fA-F]{32}:[a-zA-Z0-9]{1,8}|cover:[0-9a-fA-F]{32})$"#, options: .regularExpression) != nil
    }

    private static func kind(_ description: String) -> String { description.hasPrefix("track") ? "track" : "cover" }

    // A server's refusal as the watch shows it.
    private static func serverRefusal(_ status: Int) -> String {
        switch status {
        case 401, 403: return watchBridge.text("watchServerRefused", "Your server refused it (error {status}). Sign in again in Finamp on your iPhone.", values: ["status": String(status)])
        case 404: return watchBridge.text("watchFileNotFound", "Your server doesn't have this file anymore (error 404).")
        case 500...: return watchBridge.text("watchServerProblem", "Your server had a problem (error {status}).", values: ["status": String(status)])
        default: return watchBridge.text("watchServerError", "Your server answered with error {status}.", values: ["status": String(status)])
        }
    }

    // Main queue. A file already on its way isn't fetched twice (the watch asks again after a dropped answer).
    func start(_ description: String, url: URL, account: String, headers: [String: String], wifiOnly: Bool) {
        if let existing = jobs[description] {
            // The same file, or an adopted transfer with no source address: it is already on its way.
            guard let source = existing.url, source != url else { return }
            // Another file under the same name (deleted on the watch, then downloaded at another quality): started over.
            existing.fetch?.cancel()
            existing.transfer?.cancel()
            if let file = existing.file { try? FileManager.default.removeItem(at: file) }
            jobs[description] = nil
        }
        var request = URLRequest(url: url)
        request.allHTTPHeaderFields = headers
        // Finamp: `lib/services/downloads_service.dart`, `DownloadsService`
        request.allowsCellularAccess = !wifiOnly
        let task = session.downloadTask(with: request)
        task.taskDescription = description
        jobs[description] = Job(url: url, account: account, fetch: task)
        task.resume()
        startTimer()
        holdBackgroundTime()
        watchBridge.log(Self.kind(description) == "track" ? "info" : "fine",
                        "watch download: fetching a \(Self.kind(description)) for the watch\(wifiOnly ? " (Wi-Fi only)" : "")")
    }

    // A file larger than any track (`maxBytes`, 200 MB) is stopped rather than filling the iPhone.
    private static let maxBytes: Int64 = 200 << 20

    // The request headers go only to the server they are meant for: a redirect to another scheme, host or port (an https
    // to http downgrade included) is refused, and the fetch fails as a refusal.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let from = task.originalRequest?.url, let to = request.url else { return completionHandler(nil) }
        completionHandler(WatchFileAccess.sameOrigin(from, to) ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        // This job's own fetch only: a cancelled earlier one under the same name may still report.
        guard let description = downloadTask.taskDescription, jobs[description]?.fetch === downloadTask else { return }
        if totalBytesWritten > Self.maxBytes {
            downloadTask.cancel()
            fail(description, watchBridge.text("watchFileTooLarge", "The file is larger than any track the watch takes ({mb} MB).", values: ["mb": String(Self.maxBytes >> 20)]))
            return
        }
        jobs[description]?.heard = Date()
        tellProgress(description)
    }

    // The fetched file leaves the temporary location before this returns, then goes to the watch.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let description = downloadTask.taskDescription, jobs[description]?.fetch === downloadTask else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            fail(description, Self.serverRefusal(status), retryable: status >= 500 || status == 408 || status == 429)
            return
        }
        let manager = FileManager.default
        let file = Self.folder.appendingPathComponent(UUID().uuidString)
        do {
            try manager.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try manager.moveItem(at: location, to: file)
        } catch {
            fail(description, watchBridge.text("watchFileNotKept", "Your iPhone couldn't keep the file; it may be out of space."), retryable: true)
            return
        }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        jobs[description]?.fetch = nil
        jobs[description]?.file = file
        jobs[description]?.heard = Date()
        var metadata: [String: Any] = ["watchFile": description]
        if let url = jobs[description]?.url { metadata["url"] = url.absoluteString }
        if let account = jobs[description]?.account { metadata["account"] = account }
        jobs[description]?.transfer = WCSession.default.transferFile(file, metadata: metadata)
        tellProgress(description)
        watchBridge.log(Self.kind(description) == "track" ? "info" : "fine",
                        "watch download: sending a \(Self.kind(description)) to the watch (\(size / 1024) KB)")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error as NSError?, let description = task.taskDescription,
              jobs[description]?.fetch === task else { return }
        // Finamp's "Wi-Fi only" and the iPhone not on Wi-Fi: said as such, and not tried again until it is.
        if (error as Error as? URLError)?.networkUnavailableReason == .cellular {
            fail(description, watchBridge.text("watchDownloadWifiOnly", "Finamp downloads on Wi-Fi only (\"Require WiFi when downloading\"), and your iPhone isn't on Wi-Fi. Join Wi-Fi, or turn that setting off in Finamp's download settings."))
            return
        }
        // iOS's own words ("The request timed out."), shown on the watch; the code for the log.
        fail(description, "\(watchBridge.text("watchServerUnreachable", "Your iPhone couldn't reach your server")): \(error.localizedDescription) (\(error.domain) \(error.code))", retryable: true)
    }

    // Main queue. Take back outstanding watch transfers, then remove files no transfer or job needs.
    func activated() {
        let transfers = WCSession.default.outstandingFileTransfers
        for transfer in transfers {
            guard let description = transfer.file.metadata?["watchFile"] as? String, jobs[description] == nil else { continue }
            let url = (transfer.file.metadata?["url"] as? String).flatMap { URL(string: $0) }
            jobs[description] = Job(url: url, account: transfer.file.metadata?["account"] as? String,
                                    transfer: transfer, file: transfer.file.fileURL,
                                    sent: transfer.progress.completedUnitCount)
            tellProgress(description)
        }
        if !jobs.isEmpty { startTimer() }
        let sending = Set(transfers.map { $0.file.fileURL.standardizedFileURL })
        let kept = Set(jobs.values.compactMap { $0.file?.standardizedFileURL })
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil) else { return }
        let left = files.filter { !sending.contains($0.standardizedFileURL) && !kept.contains($0.standardizedFileURL) }
        for file in left { try? manager.removeItem(at: file) }
        if !left.isEmpty { watchBridge.log("info", "watch download: \(left.count) files left from an earlier run removed") }
    }

    // From the bridge's WatchConnectivity delegate, on the main queue.
    func finished(_ transfer: WCSessionFileTransfer, error: Error?) {
        guard let description = transfer.file.metadata?["watchFile"] as? String else { return }
        // A transfer with no matching job only needs its leftover file removed.
        guard jobs[description]?.transfer === transfer else {
            if jobs[description] == nil, transfer.file.fileURL.deletingLastPathComponent().standardizedFileURL == Self.folder.standardizedFileURL {
                try? FileManager.default.removeItem(at: transfer.file.fileURL)
            }
            return
        }
        if let error = error as NSError? {
            fail(description, "\(watchBridge.text("watchFileNotSent", "The file couldn't be sent to the watch")): \(error.localizedDescription) (\(error.domain) \(error.code))", retryable: true)
            return
        }
        if let file = jobs[description]?.file { try? FileManager.default.removeItem(at: file) }
        jobs[description] = nil
        watchBridge.log(Self.kind(description) == "track" ? "info" : "fine",
                        "watch download: a \(Self.kind(description)) reached the watch")
        stopTimerIfIdle()
    }

    private func startTimer() {
        guard timer == nil else { return }
        // The first check measures from here, so a suspension before it isn't counted as silence (`check`).
        lastCheck = Date()
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkEvery, repeats: true) { [weak self] _ in self?.check() }
    }

    // Finamp signed out or changed account: nothing more is fetched or sent with the account that asked for it. The
    // watch drops what was already on its way (`DownloadStore.cancelPending`).
    func cancelAll() {
        // Outstanding transfers also cover files not yet adopted at session activation.
        for transfer in WCSession.default.outstandingFileTransfers where transfer.file.metadata?["watchFile"] != nil {
            transfer.cancel()
            if transfer.file.fileURL.deletingLastPathComponent().standardizedFileURL == Self.folder.standardizedFileURL {
                try? FileManager.default.removeItem(at: transfer.file.fileURL)
            }
        }
        guard !jobs.isEmpty else { return }
        for job in jobs.values {
            job.fetch?.cancel()
            job.transfer?.cancel()
            if let file = job.file { try? FileManager.default.removeItem(at: file) }
        }
        watchBridge.log("info", "watch download: \(jobs.count) stopped (the account changed)")
        jobs.removeAll()
        stopTimerIfIdle()
    }

    private func stopTimerIfIdle() {
        guard jobs.isEmpty else { return }
        timer?.invalidate()
        timer = nil
        lastCheck = nil
        releaseBackgroundTime()
    }

    private func holdBackgroundTime() {
        guard backgroundTime == .invalid else { return }
        backgroundTime = UIApplication.shared.beginBackgroundTask(withName: "watch download") { [weak self] in
            guard let self else { return }
            watchBridge.log("info", "watch download: iOS's time in the background ran out with \(self.jobs.count) on their way")
            self.releaseBackgroundTime()
        }
    }

    private func releaseBackgroundTime() {
        guard backgroundTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTime)
        backgroundTime = .invalid
    }

    // A transfer to the watch moves as its progress grows; one that shows nothing for `silentLimit` is given up.
    // Time not counted as silence: the app suspended (a gap much longer than the timer's), and for a file on its way,
    // the watch out of reach, when it can't take any (the watch counts its own silence the same way).
    private func check() {
        let now = Date()
        let elapsed = lastCheck.map { now.timeIntervalSince($0) } ?? 0
        lastCheck = now
        let suspended = elapsed > Self.checkEvery * 3
        let reachable = WCSession.default.isReachable
        for (description, job) in jobs where suspended || (job.transfer != nil && !reachable) {
            jobs[description]?.heard = job.heard.addingTimeInterval(elapsed)
        }
        for (description, job) in jobs {
            if let transfer = job.transfer, transfer.progress.completedUnitCount != job.sent {
                jobs[description]?.sent = transfer.progress.completedUnitCount
                jobs[description]?.heard = now
                tellProgress(description)
            }
            guard let heard = jobs[description]?.heard, now.timeIntervalSince(heard) >= Self.silentLimit else { continue }
            job.fetch?.cancel()
            job.transfer?.cancel()
            fail(description, job.transfer == nil ? watchBridge.text("watchServerSilent", "Your server sent nothing for a minute.")
                 : watchBridge.text("watchTransferSilent", "Nothing reached the watch for a minute. Keep the watch near your iPhone."), stalled: true)
        }
    }

    // Tells the watch the file is still moving, so its own minute without a word doesn't run out.
    private func tellProgress(_ description: String) {
        guard let job = jobs[description], Date().timeIntervalSince(job.told) >= Self.progressEvery else { return }
        jobs[description]?.told = Date()
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }
        session.sendMessage(["watchFileProgress": description], replyHandler: { _ in }, errorHandler: { _ in })
    }

    // The watch is told with user info, which WatchConnectivity keeps until the watch can take it.
    private func fail(_ description: String, _ detail: String, retryable: Bool = false, stalled: Bool = false) {
        guard let job = jobs.removeValue(forKey: description) else { return }
        if let file = job.file { try? FileManager.default.removeItem(at: file) }
        watchBridge.log("warning", "watch download: a \(Self.kind(description)) failed (\(detail))")
        // The address it was asked with names the request (`DownloadStore.ended` on the watch).
        var info: [String: Any] = ["watchFile": description, "failed": detail, "retry": retryable && !stalled]
        if let url = job.url { info["url"] = url.absoluteString }
        if let account = job.account { info["account"] = account }
        WCSession.default.transferUserInfo(info)
        stopTimerIfIdle()
    }
}
private let systemVolumeSetter = SystemVolume()

// iOS has no public API to set the system volume; set the slider of a hidden MPVolumeView, the way apps with their own
// volume control do (used by the Output sheet's device volume). Answers the volume iOS reports after it. It relies on
// MPVolumeView's slider being a subview: if an iOS release changes that, the slider isn't found and the watch is told
// the volume as it is, unchanged; nothing else breaks.
private final class SystemVolume {
    // Off screen in Finamp's window, so iOS moves the volume without drawing a second slider.
    private let view = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))

    func set(_ volume: Double, done: @escaping (Double) -> Void) {
        if view.superview == nil {
            // The app's own window, not another scene's (a CarPlay one); the phone may be locked, so any state.
            let window = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first { $0.session.role == .windowApplication }?
                .windows.first
            window?.addSubview(view)
        }
        guard let slider = view.subviews.compactMap({ $0 as? UISlider }).first else {
            done(Double(AVAudioSession.sharedInstance().outputVolume))
            return
        }
        // The slider takes a value only once it is laid out: after a moment the first time.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) {
            slider.value = Float(min(max(volume, 0), 1))
            done(Double(slider.value))
        }
    }
}

// iOS has no public API to show the route picker from code: tap a hidden AVRoutePickerView's button. It relies on the
// button being a subview: if an iOS release changes that, `show` answers `unavailable` and the watch says to choose the
// output in the iPhone's Control Center; nothing else breaks.
private final class OutputPicker: NSObject, AVRoutePickerViewDelegate {
    private let picker = AVRoutePickerView()
    private var pendingSince: Date?

    override init() {
        super.init()
        picker.prioritizesVideoDevices = false
        picker.delegate = self
        NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, let since = self.pendingSince else { return }
            self.pendingSince = nil
            if Date().timeIntervalSince(since) < 120 { _ = self.show() }
        }
    }

    enum PickerResult: String { case shown, pending, unavailable }

    // `pending`: Finamp isn't in front (a locked phone, another app), so the picker opens when it is, within two minutes.
    func show() -> PickerResult {
        guard let button = findButton(in: picker) else {
            pendingSince = nil
            return .unavailable
        }
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }
        guard let window = scene?.windows.first(where: \.isKeyWindow) else {
            pendingSince = Date()
            return .pending
        }
        pendingSince = nil
        // Must stay in window as invisible anchor.
        picker.frame = CGRect(x: window.bounds.midX - 1, y: window.safeAreaInsets.top + 40, width: 2, height: 2)
        picker.alpha = 0.011
        if picker.window !== window { window.addSubview(picker) }
        button.sendActions(for: .touchUpInside)
        return .shown
    }

    // Remove after dismissal so it cannot intercept taps.
    func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        picker.removeFromSuperview()
    }

    private func findButton(in view: UIView) -> UIButton? {
        for subview in view.subviews {
            if let button = subview as? UIButton ?? findButton(in: subview) { return button }
        }
        return nil
    }
}

// Whether Flutter's standard codec can carry a value the watch sent. WatchConnectivity also delivers dates, and the
// codec stops the app on a type it doesn't know (an assertion in `FlutterStandardWriter`): one message holding a date
// ended Finamp. The watch app sends only the types below.
private func flutterCanCarry(_ value: Any?) -> Bool {
    guard let value else { return true }
    if value is NSNull || value is NSNumber || value is String || value is Data { return true }
    if let list = value as? [Any] { return list.allSatisfy { flutterCanCarry($0) } }
    if let map = value as? [String: Any] { return map.values.allSatisfy { flutterCanCarry($0) } }
    return false
}

// Budget below WatchConnectivity's ~64 KB reply limit.
private let artworksReplyBudget = 48 * 1024

// MARK: CallPause (begin)
// When a call is taken on another device, music that begins within `resumeWindow` of the call connecting is paused,
// and played again when the last call ends, unless the user changed it meanwhile. Later than that, music started
// during a call is the user's own choice. Pure (no CallKit or WatchConnectivity), so `test/test_watch_call_pause.sh`
// runs it under macOS Swift.
struct CallPause {
    enum Command: Equatable { case pause, playAfterCall, playAfterEarlyEnd }

    // The pause for a call: asked of Finamp, seen in Finamp's state, or overridden by the user (played again during the
    // call), after which the call's end leaves the music as the user left it. `endedWhileAsked`: the last call ended
    // before Finamp's state showed the pause, so the music plays again if it does within `pauseLandsWithin`; a pause
    // seen later is the user's (or the asked one never came), and is left alone.
    private enum State { case none, asked, paused, overridden, endedWhileAsked }
    private var state = State.none
    private var connectedCalls: Set<UUID> = []
    private var connectedAt: Date?
    private var endedAt: Date?
    // Finamp's state follows a command within 150 ms; its fade-out adds a little.
    static let pauseLandsWithin: TimeInterval = 3
    // iOS handed the audio back 0.2-0.3 s after the call was taken; Finamp's update follows within 150 ms.
    static let resumeWindow: TimeInterval = 5

    // Forgets every call and pause: with the watch app gone, a pause asked for earlier isn't followed by a play, and
    // Finamp behaves as it does without the watch app.
    mutating func reset() { self = CallPause() }

    // `canAsk`: the watch is paired and its session active (a pause is only asked then).
    mutating func callChanged(
        _ id: UUID, ended: Bool, connected: Bool, isPlaying: Bool, canAsk: Bool, now: Date
    ) -> Command? {
        if ended {
            guard connectedCalls.remove(id) != nil, connectedCalls.isEmpty else { return nil }
            connectedAt = nil
            let was = state
            state = was == .asked ? .endedWhileAsked : .none
            endedAt = now
            return was == .paused && !isPlaying ? .playAfterCall : nil
        }
        guard connected, connectedCalls.insert(id).inserted else { return nil }
        if connectedAt == nil { connectedAt = now }
        // A new call: a pause the last one asked for and never saw is forgotten.
        if state == .endedWhileAsked { state = .none }
        return nowPlayingChanged(isPlaying: isPlaying, canAsk: canAsk, now: now)
    }

    mutating func nowPlayingChanged(isPlaying: Bool, canAsk: Bool, now: Date) -> Command? {
        switch state {
        case .asked where !isPlaying: state = .paused
        case .endedWhileAsked:
            let late = endedAt.map { now.timeIntervalSince($0) >= Self.pauseLandsWithin } ?? true
            if late {
                state = .none
            } else if !isPlaying {
                state = .none
                return .playAfterEarlyEnd
            }
        case .paused where isPlaying: state = .overridden
        default: break
        }
        guard state == .none, isPlaying, let since = connectedAt,
              now.timeIntervalSince(since) < Self.resumeWindow, canAsk else { return nil }
        state = .asked
        return .pause
    }
}
// MARK: CallPause (end)

// MARK: WatchFileAccess (begin)
// Which addresses the iPhone fetches for the watch: only the user's own server (one of `bases`, Finamp's public address
// and, when Finamp uses it, its local one), compared parsed, not as text, and only the endpoint and item the
// transfer names (`WatchFileRelay.isDescription`): a track's file (`Items/<id>/File`) or transcoded stream
// (`Audio/<id>/Universal`), or a cover (`Items/<id>/Images/Primary`), with only the query keys Finamp itself sets for
// them. No user info, fragment, dot segments, encoded slashes or dots, or token in the query.
// Finamp: `lib/services/jellyfin_api_helper.dart`, `getTrackDownloadUrl`, `getImageUrl`
enum WatchFileAccess {
    private static let refusedKeys: Set<String> = ["api_key", "apikey"]
    private static let transcodeKeys: Set<String> = ["transcodingContainer", "audioCodec", "audioBitRate", "maxAudioChannels"]
    private static let coverKeys: Set<String> = ["format", "quality", "MaxWidth", "MaxHeight"]

    private struct Origin: Equatable {
        let scheme: String
        let host: String
        let port: Int
    }

    private static func origin(_ parts: URLComponents) -> Origin? {
        guard let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        return Origin(scheme: scheme, host: host, port: parts.port ?? (scheme == "https" ? 443 : 80))
    }

    // The path's segments, or nil for one that could step outside its prefix.
    private static func segments(_ parts: URLComponents) -> [String]? {
        let path = parts.percentEncodedPath
        for encoded in ["%2f", "%2e", "%5c"] where path.range(of: encoded, options: .caseInsensitive) != nil { return nil }
        let segments = path.split(separator: "/").map(String.init)
        return segments.contains { $0 == "." || $0 == ".." } ? nil : segments
    }

    static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
        guard let a = URLComponents(url: first, resolvingAgainstBaseURL: false).flatMap(origin),
              let b = URLComponents(url: second, resolvingAgainstBaseURL: false).flatMap(origin) else { return false }
        return a == b
    }

    static func allows(_ url: URL, description: String, bases: [String]) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let urlOrigin = origin(parts),
              parts.user == nil, parts.password == nil, parts.fragment == nil, let path = segments(parts) else { return false }
        let query = parts.queryItems ?? []
        guard !query.contains(where: { refusedKeys.contains($0.name.lowercased()) }) else { return false }
        let named = description.split(separator: ":").map(String.init)
        guard named.count == (named.first == "track" ? 3 : 2), named[0] == "track" || named[0] == "cover",
              named[1].range(of: "^[0-9a-fA-F]{32}$", options: .regularExpression) != nil else { return false }
        let id = named[1].lowercased()
        for text in bases {
            guard let base = URLComponents(string: text), origin(base) == urlOrigin, base.user == nil,
                  base.password == nil, let prefix = segments(base), path.count > prefix.count,
                  Array(path.prefix(prefix.count)) == prefix else { continue }
            let rest = Array(path.dropFirst(prefix.count))
            guard rest.count >= 3, rest[1].lowercased() == id else { continue }
            // A track's address keeps the base address's own query (`getTrackDownloadUrl`); a cover's doesn't.
            let baseKeys = Set((base.queryItems ?? []).map(\.name))
            let keys: Set<String>
            switch (named[0], rest) {
            case ("track", let r) where r.count == 3 && r[0] == "Items" && r[2] == "File": keys = baseKeys
            case ("track", let r) where r.count == 3 && r[0] == "Audio" && r[2] == "Universal": keys = baseKeys.union(transcodeKeys)
            case ("cover", let r) where r.count == 4 && r[0] == "Items" && r[2] == "Images" && r[3] == "Primary": keys = coverKeys
            default: continue
            }
            if query.allSatisfy({ keys.contains($0.name) }) { return true }
        }
        return false
    }
}
// MARK: WatchFileAccess (end)

// Return JPEGs and missing keys as <id>-<size>; omit budget-deferred keys for retry.
private func artworksReply(_ result: Any?, request: Any?) -> [String: Any] {
    let requested = ((request as? [String: Any])?["items"] as? [[String: Any]]) ?? []
    let results = (result as? [[String: Any]]) ?? []

    var artworks: [String: Data] = [:]
    // Ready colours travel with the JPEG. The watch asks for the rest once, without another picture.
    var colors: [String: Any] = [:]
    var missing: [String] = []
    var bytes = 0
    for (index, item) in requested.enumerated() {
        guard let id = item["id"] as? String, let size = item["size"] as? Int else { continue }
        let key = "\(id)-\(size)"
        guard index < results.count else {
            watchBridge.log("warning", "artworks: a \(size) px cover had no result from Finamp")
            missing.append(key)
            continue
        }
        let entry = results[index]
        // Reject out-of-range sizes; Dart clamps the size it asks the server for.
        guard (16...1200).contains(size) else {
            watchBridge.log("warning", "artworks: a cover asked at an invalid size (\(size) px)")
            missing.append(key)
            continue
        }
        // A colours-only answer has no path. It never needs ImageIO or the JPEG byte budget.
        if item["colorsOnly"] as? Bool == true {
            if let entryColors = entry["colors"] as? [String: Any] {
                colors[key] = entryColors
            } else {
                missing.append(key)
            }
            continue
        }
        // Not ready yet: left out of both, so the watch asks again.
        if entry["later"] as? Bool == true { continue }
        // Covers arrive as their files' paths (JPEG/PNG, any size) and are scaled here, outside Flutter, straight from
        // the file: its bytes are never held in memory.
        let path = entry["path"] as? String
        let source = path.flatMap {
            CGImageSourceCreateWithURL(URL(fileURLWithPath: $0) as CFURL, nil)
        }
        guard let source, let jpeg = resizedJPEG(source, maxSide: CGFloat(size)) else {
            if let path, !path.isEmpty {
                watchBridge.log("warning", "artworks: couldn't scale a \(size) px cover from its file")
            }
            missing.append(key)
            continue
        }
        if bytes + jpeg.count > artworksReplyBudget && !artworks.isEmpty { continue }
        artworks[key] = jpeg
        // Only a picture that fits this reply needs a follow-up.
        if let entryColors = entry["colors"] as? [String: Any] { colors[key] = entryColors }
        bytes += jpeg.count
    }
    return ["artworks": artworks, "colors": colors, "missing": missing]
}

// Fit within the pixel size and reply budget, or the reply fails with PayloadTooLarge.
// ImageIO's thumbnail decodes only the pixels of the size asked for, whatever the file's dimensions: decoding the
// whole image first (UIImage) took width × height × 4 bytes, about 1.6 GB for a 20000-pixel square cover from a hostile
// or broken server. The thumbnail keeps the file's orientation, as UIImage did, never enlarges, and keeps at least one
// pixel per side, so a very thin image can't ask for a zero-sized one.
private func resizedJPEG(_ source: CGImageSource, maxSide: CGFloat) -> Data? {
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let pixelWidth = properties?[kCGImagePropertyPixelWidth] as? CGFloat ?? maxSide
    let pixelHeight = properties?[kCGImagePropertyPixelHeight] as? CGFloat ?? maxSide
    var side = min(maxSide, max(pixelWidth, pixelHeight))
    // Try the requested size below 64 px too; only later reductions have that floor.
    repeat {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, side.rounded()),
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let resized = UIImage(cgImage: thumbnail)
        for quality in [0.9, 0.8, 0.7, 0.6, 0.5, 0.4] {
            if let jpeg = resized.jpegData(compressionQuality: quality), jpeg.count <= artworksReplyBudget {
                return jpeg
            }
        }
        side *= 0.8
    } while side >= 64
    return nil
}
