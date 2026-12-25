import SwiftUI

// One of the short chips the phone sends (watch_protocol.md, shortFeatures).
// Finamp: `lib/components/PlayerScreen/feature_chips.dart`, `FeatureState.features`
// A plain value, made off the main actor too (`DownloadStore.info`).
nonisolated enum ShortChip: Equatable {
    case explicit
    case plays(String)
    case mode(String)
    // "OPUS@128", or the codec or bitrate alone
    case format(String)

    init?(_ chip: [String: Any]) {
        switch chip["type"] as? String {
        case "explicit": self = .explicit
        case "plays": self = .plays(chip["text"] as? String ?? "")
        case "mode": self = .mode(chip["mode"] as? String ?? "")
        case "format":
            let codec = chip["codec"] as? String
            let kbps = (chip["kbps"] as? NSNumber)?.intValue
            switch (codec, kbps) {
            case let (codec?, kbps?): self = .format("\(codec)@\(kbps)")
            case let (codec?, nil): self = .format(codec)
            case let (nil, kbps?): self = .format("\(kbps)")
            default: return nil
            }
        default: return nil
        }
    }
}

// Phone playback state with local extrapolation.
struct NowPlaying: Equatable {
    var hasTrack = false
    var id = ""
    // The queue entry playing (`id` is the track, the same when it's queued twice).
    var queueEntryID = ""
    var title = ""
    var artist = ""
    var artworkKey = ""
    var blurHash = ""
    var artists: [LibraryItem] = []
    // Finamp's player feature chips, as the user configured them ("E" is the explicit chip).
    var features: [String] = []
    var duration: Double = 0
    var position: Double = 0
    var updatedAt = Date()
    var playing = false
    // Playing and ready; stays false while loading or buffering.
    var advancing = false
    // Finamp's playback speed: the position advances this many seconds per second.
    var speed: Double = 1
    // The queue page's buttons: Finamp's loop (`none`, `one`, `all`) and order, and whether radio is on and can run.
    var loop = "none"
    var shuffled = false
    var radio = false
    // Finamp's radio mode (`reshuffle`, `random`, `similar`, `continuous`, `albumMix`): the button's icon while on.
    var radioMode = ""
    var radioAvailable = false
    // How many tracks Finamp's Next Up holds, and the queue after it: the queue page's two sections.
    var queueNextUp = 0
    var queueRest = 0
    // The push as it came: a feature reads its own fields from it in its own folder (`Features/QueueInfo`), so adding
    // one changes nothing here.
    var raw: NSDictionary = [:]
    var favorite = false
    var upNext: [LibraryItem] = []
    // The queue entries the queue sheet lists, in order: it reloads when they change, or when the queue changed past them
    // (`queueRevision`, Finamp's queue changes counted).
    var queueEntryIDs: [String] = []
    var queueRevision = 0
    // The cover's colours (`PlayingTrack.palette`).
    var coverColor: Color? { playingTrack.palette.map { Color(argb: $0.primary) } }
    var coverPrimary: Int? { playingTrack.coverPrimary }
    var coverSecondary: Int? { playingTrack.coverSecondary }
    // What a track row shows of it.
    var playingTrack: PlayingTrack {
        PlayingTrack(hasTrack: hasTrack, id: id, playing: playing, artworkKey: artworkKey, blurHash: blurHash)
    }
    // The short chips, in the order the user set Finamp's chips.
    var shortChips: [ShortChip] = []
    // Finamp's fade-in and fade-out times (s, 0 when off), and the fade the phone is running, if any.
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    var fade: Fade?

    // A fade as the phone sends it: its direction, the volume it started or turned at (0–1), and when (phone clock).
    // `catchUp`: how far the ring was drawn from this fade when the watch took it (`catchUpFrom`); the gap closes
    // evenly over `ConnectionPolicy.fadeCatchUp`, so a corrected fade never makes the ring jump.
    struct Fade: Equatable {
        var fadingIn: Bool
        var from: Double
        var at: Date
        var catchUp: Double = 0
        var catchUpFrom = Date.distantPast

        // The same fade (start or turn) as `other`, whatever the catch-up.
        func sameAs(_ other: Fade) -> Bool { fadingIn == other.fadingIn && from == other.from && at == other.at }

        init(fadingIn: Bool, from: Double, at: Date) {
            self.fadingIn = fadingIn
            self.from = from
            self.at = at
        }

        init?(_ value: Any?) {
            guard let fade = value as? [String: Any], let direction = fade["direction"] as? String,
                  let from = fade["from"] as? Double, let at = fade["at"] as? Double else { return nil }
            fadingIn = direction == "in"
            self.from = from
            self.at = Date(timeIntervalSince1970: at)
        }
    }

    // Pause shows while playing, except during a fade-out: the player still plays then, but has been paused, as
    // Finamp's own button shows.
    // Finamp: `lib/components/PlayerScreen/player_buttons.dart`, `PlayerButtons.build`
    var showsPause: Bool { playing && fade?.fadingIn != false }

    // The phone's fade volume at `date`, as Finamp steps it: straight from `from` over the fade time, not limited to
    // 0–1 (past its end it keeps going); nil when no fade is running.
    // Finamp: `lib/components/audio_fade_progress_visualizer_container.dart`,
    // `_AudioFadeProgressVisualizerContainerState.startFadeIn`
    private func fadeProgress(at date: Date) -> Double? {
        guard let fade else { return nil }
        let time = fade.fadingIn ? fadeIn : fadeOut
        guard time > 0 else { return nil }
        let moved = date.timeIntervalSince(fade.at) / time
        return fade.fadingIn ? fade.from + moved : fade.from - moved
    }

    // Where the phone's fade is at `date`, held at 0 or 1 past its end; nil when no fade is running.
    func fadeProgressClamped(at date: Date) -> Double? { fadeProgress(at: date).map { min(max($0, 0), 1) } }

    // Where the ring is drawn at `date`: the phone's fade plus what's left of the catch-up (`Fade.catchUp`), so it
    // stays while it catches up even when the phone's fade has just ended; nil once both are done.
    func drawnFadeLevel(at date: Date) -> Double? {
        guard let fade, let progress = fadeProgress(at: date) else { return nil }
        let left = max(0, 1 - date.timeIntervalSince(fade.catchUpFrom) / ConnectionPolicy.fadeCatchUp)
        if !(progress > 0 && progress < 1) && left == 0 { return nil }
        let level = min(max(progress, 0), 1) + fade.catchUp * left
        return level > 0 && level < 1 ? level : nil
    }

    // When the ring is over: from then on `drawnFadeLevel` is nil (the phone's fade has passed its end, 1 fading in
    // or 0 fading out, and the catch-up has run out), whether or not the phone has said the fade ended yet. Nil when
    // no ring is drawn at all (no fade running, or its fade time off).
    var fadeRingEnd: Date? {
        guard let fade else { return nil }
        let time = fade.fadingIn ? fadeIn : fadeOut
        guard time > 0 else { return nil }
        let fadeEnd = fade.at + time * max(fade.fadingIn ? 1 - fade.from : fade.from, 0)
        return max(fadeEnd, fade.catchUpFrom + ConnectionPolicy.fadeCatchUp)
    }

    // The playing track as a library item, for its cover and its heart.
    var trackItem: LibraryItem { LibraryItem(id: id, name: title, subtitle: "", artworkKey: artworkKey, blurHash: blurHash) }

    func position(at date: Date) -> Double {
        let elapsed = advancing ? date.timeIntervalSince(updatedAt) * speed : 0
        return min(max(position + elapsed, 0), duration)
    }
}

// What a track row shows of now playing (`TrackRow`): whether its track plays, and the cover its colours come from.
// The store keeps it apart from `nowPlaying` (`NowPlayingStore.playingTrack`), so the rows of every open page redraw
// when one of these changes, not on each new position, poll or fade.
struct PlayingTrack: Equatable {
    var hasTrack = false
    var id = ""
    var playing = false
    var artworkKey = ""
    var blurHash = ""

    // Playback, queue, rows and menus observe the same upgrades, even between playing pushes. Finamp's grey until the
    // cover's colours come (and for a cover Finamp can't analyse), as Finamp shows it.
    var palette: ItemColors? {
        guard hasTrack else { return nil }
        let cover = LibraryItem(id: id, name: "", subtitle: "", artworkKey: artworkKey, blurHash: blurHash)
        return ArtworkStore.shared.entry(for: cover).theme.current ?? ItemColors.finampGrey
    }
    var coverPrimary: Int? { palette.map { $0.coverPrimary ?? $0.primary } }
    var coverSecondary: Int? { palette?.coverSecondary }
}

@Observable
final class NowPlayingStore {
    static let shared = NowPlayingStore()

    var nowPlaying = NowPlaying() {
        didSet {
            let shown = nowPlaying.playingTrack
            if shown != playingTrack { playingTrack = shown }
            ComplicationProgress.update(nowPlaying)
        }
    }
    // What track rows show of `nowPlaying`, set only when it differs (`PlayingTrack`).
    private(set) var playingTrack = PlayingTrack()
    // When now playing last arrived, pushed or requested.
    @ObservationIgnored private(set) var receivedAt = Date.distantPast
    // The phone's time on the newest state taken. Answers, pushes and the stored context can arrive out of order, and
    // an older state would move playback back; the watch's own instant updates don't count here.
    @ObservationIgnored private var phoneTime: Double = 0
    // The Finamp launch and count of the newest now playing taken (`update(from:)`).
    @ObservationIgnored private var phoneSession: String?
    @ObservationIgnored private var phoneRev = 0
    // The pages' source changed (the iPhone, or the watch itself): nothing of the other's now playing stays, its
    // ordering included (their clocks and counts don't compare).
    func sourceChanged() {
        nowPlaying = NowPlaying()
        phoneTime = 0
        phoneSession = nil
        phoneRev = 0
        pendingPress = nil
        pendingSeek = nil
        lastFromPhone = nil
    }

    // The newest tap on the heart: only its answer counts (two taps' answers can come in either order).
    @ObservationIgnored private var favoriteTap = 0

    // Optimistic; the phone's answer is authoritative.
    // Finamp: `lib/services/favorite_provider.dart`, `IsFavorite.updateFavorite`
    func toggleFavorite() {
        let id = nowPlaying.id
        let new = !nowPlaying.favorite
        nowPlaying.favorite = new
        favoriteTap &+= 1
        let tap = favoriteTap
        let source = AccountStore.shared.source
        // The same track, after no newer tap, in the same source (Watch Mode, Remote, the account).
        func current() -> Bool { favoriteTap == tap && AccountStore.shared.source == source && nowPlaying.id == id }
        Task {
            do {
                let result = try await PhoneConnection.shared.setFavorite(id, new)
                if current() { nowPlaying.favorite = result }
            } catch is CancellationError {
            } catch {
                if current() { nowPlaying.favorite = !new }
                PhoneMessage.show(error)
            }
        }
    }

    // The newest press of the play button here, until the phone shows it applied (its now playing echoes the press,
    // `watchPress`): until then the play state and fade shown are the press's, whatever older updates say.
    @ObservationIgnored private var pendingPress: Int?
    // Now playing as the phone last sent it, before the watch's own press was kept over it: what shows again when a
    // press is refused or given up.
    @ObservationIgnored private var lastFromPhone: NowPlaying?
    // A seek here not yet shown applied by the phone: its queue entry, when it was made (which seek it is), and
    // whether it was to the track's end (`ConnectionPolicy.Seek.endWithin`).
    @ObservationIgnored private var pendingSeek: (entry: String, since: ContinuousClock.Instant, toEnd: Bool)?

    // A seek: the dot moves at once and stays at the chosen point until the phone shows it applied (an update whose
    // position matches it, `ConnectionPolicy.Seek.confirmWithin`); updates sent before the seek, still at the old
    // position, don't move it back. Refused, failed, or unconfirmed after `ConnectionPolicy.Seek.giveUpAfter`, the
    // phone's own position shows again. As Finamp's bar keeps the dragged point until its seek is done.
    // Finamp: `lib/components/PlayerScreen/progress_slider.dart`, `__PlaybackProgressSliderState.build`
    func seek(to target: Double) {
        let entry = nowPlaying.queueEntryID
        nowPlaying.position = target
        nowPlaying.updatedAt = Date()
        let since = ContinuousClock.now
        let toEnd = nowPlaying.duration > 0 && target >= nowPlaying.duration - ConnectionPolicy.Seek.endWithin
        pendingSeek = (entry, since, toEnd)
        Task {
            do {
                // Dropped (another track plays now): the phone's position, with nothing to say.
                if try await !PhoneConnection.shared.seek(to: target, in: entry) { seekSettled(since) }
            } catch {
                seekSettled(since)
                PhoneMessage.show(error)
            }
        }
        Task {
            try? await Task.sleep(for: ConnectionPolicy.Seek.giveUpAfter)
            guard pendingSeek?.since == since else { return }
            WatchLog.info("seek: not shown applied by the iPhone in \(ConnectionPolicy.Seek.giveUpAfter); its position shows again")
            seekSettled(since)
            try? await PhoneConnection.shared.refreshNowPlaying()
        }
    }

    // The seek ends unconfirmed: the position the phone last sent shows again (a press still waiting keeps its own).
    private func seekSettled(_ since: ContinuousClock.Instant) {
        guard pendingSeek?.since == since else { return }
        pendingSeek = nil
        guard pendingPress == nil, let phone = lastFromPhone, phone.queueEntryID == nowPlaying.queueEntryID else { return }
        nowPlaying.position = phone.position
        nowPlaying.updatedAt = phone.updatedAt
    }

    // The play button: the watch shows the result at once, including the fade Finamp will run (it knows Finamp's fade
    // times): a press starts the fade, or turns a running one round where it is, as Finamp turns the volume. The press
    // goes to the phone as the state chosen (`PhoneConnection.wantPlaying`); phone updates correct it once they show
    // it (`update(from:)`).
    // Finamp: `lib/services/music_player_background_task.dart`, `MusicPlayerBackgroundTask.togglePlayback`
    func togglePlayback() {
        let now = Date()
        nowPlaying.position = nowPlaying.position(at: now)
        nowPlaying.updatedAt = now
        let pause = nowPlaying.showsPause
        if (pause ? nowPlaying.fadeOut : nowPlaying.fadeIn) > 0 {
            // The music sounds through a fade-out too, and only stops at its end.
            // Turned from where the ring is drawn.
            let level = nowPlaying.drawnFadeLevel(at: now) ?? (pause ? 1 : 0)
            nowPlaying.fade = NowPlaying.Fade(fadingIn: !pause, from: level, at: now)
            nowPlaying.playing = true
            nowPlaying.advancing = true
        } else {
            nowPlaying.fade = nil
            nowPlaying.playing = !pause
            nowPlaying.advancing = !pause
        }
        pendingPress = PhoneConnection.shared.wantPlaying(!pause, for: nowPlaying.queueEntryID)
    }

    // The phone's answer to a press: its now playing is taken like any update (it echoes the press, which settles it,
    // refused or not). If it isn't taken (older than one already taken) or has no echo (no track), the press settles
    // on the newest state taken from the phone.
    func pressAnswered(_ seq: Int, state: [String: Any]?) {
        if let state { update(from: state) }
        if seq == pendingPress { settleOnPhone() }
    }

    // The press couldn't reach the phone: the phone's newest state shows again, then a fresh one is asked for.
    func pressGaveUp() {
        settleOnPhone()
        Task { try? await PhoneConnection.shared.refreshNowPlaying() }
    }

    // Ends the press: the play state and fade the phone last sent replace the press's, the ring catching up as usual.
    private func settleOnPhone() {
        pendingPress = nil
        guard let phone = lastFromPhone, phone.queueEntryID == nowPlaying.queueEntryID else { return }
        let shown = nowPlaying
        nowPlaying.playing = phone.playing
        nowPlaying.advancing = phone.advancing
        // A seek still waiting for the phone keeps its own place; its own reconciling and deadline settle it.
        if pendingSeek?.entry != nowPlaying.queueEntryID {
            nowPlaying.position = phone.position
            nowPlaying.updatedAt = phone.updatedAt
        }
        nowPlaying.fade = phone.fade
        takePhoneFade(previous: shown)
    }

    func update(from state: [String: Any]) {
        // Within one Finamp launch by its count; across launches (or from a phone without it) by the phone's time.
        let time = state["updatedAt"] as? Double
        if let session = state["phoneSession"] as? String, let rev = state["rev"] as? Int, session == phoneSession {
            if rev <= phoneRev {
                WatchLog.fine("older now playing dropped (rev \(rev), newest \(phoneRev))")
                return
            }
            phoneRev = rev
        } else if let time {
            if time < phoneTime {
                WatchLog.fine("older now playing dropped (\(String(format: "%.1f", phoneTime - time)) s)")
                return
            }
            phoneSession = state["phoneSession"] as? String
            phoneRev = state["rev"] as? Int ?? 0
        }
        if let time { phoneTime = max(phoneTime, time) }
        receivedAt = .now
        let previous = nowPlaying
        let short = state["shortFeatures"] as? [[String: Any]] ?? []
        nowPlaying = NowPlaying(
            hasTrack: state["hasTrack"] as? Bool ?? false,
            id: state["id"] as? String ?? "",
            queueEntryID: state["queueEntryId"] as? String ?? "",
            title: state["title"] as? String ?? "",
            artist: state["artist"] as? String ?? "",
            artworkKey: state["artworkKey"] as? String ?? "",
            blurHash: state["blurHash"] as? String ?? "",
            artists: LibraryItem.artists(from: state["artists"]),
            features: state["features"] as? [String] ?? [],
            duration: state["duration"] as? Double ?? 0,
            position: state["position"] as? Double ?? 0,
            updatedAt: Date(timeIntervalSince1970: state["updatedAt"] as? Double ?? Date().timeIntervalSince1970),
            playing: state["playing"] as? Bool ?? false,
            advancing: state["advancing"] as? Bool ?? false,
            speed: state["speed"] as? Double ?? 1,
            loop: state["loop"] as? String ?? "none",
            shuffled: state["shuffled"] as? Bool ?? false,
            radio: state["radio"] as? Bool ?? false,
            radioMode: state["radioMode"] as? String ?? "",
            radioAvailable: state["radioAvailable"] as? Bool ?? false,
            queueNextUp: state["queueNextUp"] as? Int ?? 0,
            queueRest: state["queueRest"] as? Int ?? 0,
            raw: state as NSDictionary,
            favorite: state["favorite"] as? Bool ?? false,
            upNext: (state["upNext"] as? [[String: Any]] ?? []).map { row in
                let item = LibraryItem(
                    id: row["id"] as? String ?? "",
                    name: "",
                    subtitle: "",
                    artworkKey: row["artworkKey"] as? String ?? "",
                    blurHash: row["blurHash"] as? String ?? ""
                )
                ArtworkStore.shared.remember(row: row, for: item)
                return item
            },
            queueEntryIDs: state["queueEntryIds"] as? [String] ?? [],
            queueRevision: state["queueRevision"] as? Int ?? 0,
            shortChips: short.compactMap { ShortChip($0) },
            fadeIn: state["fadeIn"] as? Double ?? 0,
            fadeOut: state["fadeOut"] as? Double ?? 0,
            fade: NowPlaying.Fade(state["fade"])
        )
        lastFromPhone = nowPlaying
        ArtworkStore.shared.remember(row: state, for: nowPlaying.trackItem)
        // The seek first: it compares the phone's own position, which holding a press's state (below) replaces.
        reconcileSeek(previous)
        let echo = state["watchPress"] as? [String: Any]
        reconcilePlayback(previous, echoed: (echo?["launch"] as? Double).flatMap { launch in
            (echo?["seq"] as? Int).map { (launch, $0) }
        })
        // For the log: how far the watch's own estimate was off when the phone's position arrived (same track).
        if previous.hasTrack, previous.id == nowPlaying.id, previous.advancing {
            let drift = nowPlaying.position - previous.position(at: nowPlaying.updatedAt)
            if abs(drift) > 1 { WatchLog.fine("position drift \(String(format: "%.1f", drift)) s at speed \(nowPlaying.speed)") }
        }
        // The queue page's rows, asked for ahead when the queue changed (`QueueCache`).
        QueueCache.shared.refresh()
    }
}

extension NowPlayingStore {
    // After a phone update, while a seek here is pending: an update at the seek's point (for the same moment, within
    // `ConnectionPolicy.Seek.confirmWithin`) shows it applied, and the phone's position is followed from then on; one
    // elsewhere was sent before the seek, and the seek's point stays. Another track ends it.
    fileprivate func reconcileSeek(_ previous: NowPlaying) {
        guard let pending = pendingSeek else { return }
        guard nowPlaying.queueEntryID == pending.entry, previous.queueEntryID == pending.entry else {
            pendingSeek = nil
            return
        }
        let now = Date()
        let position = nowPlaying.position(at: now)
        // A seek to the end of a track that repeats (loop one, or the last track of a queue that starts over) restarts
        // the same entry at 0: applied, though far from the point chosen.
        let restarted = pending.toEnd && position <= ConnectionPolicy.Seek.confirmWithin
        if restarted || abs(position - previous.position(at: now)) <= ConnectionPolicy.Seek.confirmWithin {
            pendingSeek = nil
            return
        }
        nowPlaying.position = previous.position
        nowPlaying.updatedAt = previous.updatedAt
    }

    // After a phone update: the play state and fade the watch shows from its own press stay until an update echoes
    // that press as settled (`watchPress`), its answer settles it (`pressAnswered`), or the track changes; then the
    // phone's are taken (`takePhoneFade`).
    fileprivate func reconcilePlayback(_ previous: NowPlaying, echoed: (launch: Double, seq: Int)?) {
        if let pending = pendingPress {
            // Another track: the press was for the one before, and its state doesn't carry over.
            guard previous.queueEntryID == nowPlaying.queueEntryID else {
                pendingPress = nil
                return
            }
            let applied = echoed.map { $0.launch == PhoneConnection.shared.playLaunch && $0.seq >= pending } ?? false
            // Until then the press's state stays whole: its playing, its fade, and its own position anchor. The
            // phone's position with the press's "advancing" would count on from a position the phone has stopped
            // (a pause pressed here ran the watch's time a second ahead).
            guard applied else {
                nowPlaying.playing = previous.playing
                nowPlaying.advancing = previous.advancing
                nowPlaying.fade = previous.fade
                nowPlaying.position = previous.position
                nowPlaying.updatedAt = previous.updatedAt
                return
            }
            pendingPress = nil
        }
        takePhoneFade(previous: previous)
    }

    // The phone's fade replaces the drawn one: the same fade as drawn stays as it is (its catch-up running on); a new
    // or corrected one starts from where the ring is drawn (or from its end, when none is) and catches up with the
    // phone's over `ConnectionPolicy.fadeCatchUp`, both worked out for now from when each started; a turn turns from
    // the drawn point.
    private func takePhoneFade(previous: NowPlaying) {
        guard previous.queueEntryID == nowPlaying.queueEntryID, let phones = nowPlaying.fade else { return }
        if let mine = previous.fade, mine.sameAs(phones) {
            nowPlaying.fade = mine
            return
        }
        let now = Date()
        // No ring drawn is a ring at its end: full while playing, empty while paused; it catches up from there too, so
        // a fade begun elsewhere (the phone, AirPods) grows or empties into place rather than appearing half-way.
        let shown = previous.drawnFadeLevel(at: now) ?? (previous.showsPause ? 1 : 0)
        if let phone = nowPlaying.fadeProgressClamped(at: now) {
            nowPlaying.fade?.catchUp = shown - phone
            nowPlaying.fade?.catchUpFrom = now
        }
    }
}
