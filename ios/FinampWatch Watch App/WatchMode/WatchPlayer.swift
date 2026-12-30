import AVFoundation
import CoreMedia
import Foundation

// The play queue and the player, as Finamp's queue behaves: next, previous (the track before only in its first 5 s),
// skip to an entry, loop none → all → one, and shuffle with the playing track first. The AVQueuePlayer holds the
// playing item and the next one, so the next starts in AVFoundation's hands, without the app; what follows the
// playing item is rebuilt whenever the order changes.
final class WatchPlayer {
    static let shared = WatchPlayer()

    // Any change the pages show, at most once per run-loop turn.
    var onChange: (() -> Void)?

    // In play order (shuffled while shuffled); `index` is the playing entry's place, nil with no queue.
    private(set) var entries: [QueueEntry] = []
    private(set) var index: Int?
    var current: QueueEntry? { index.flatMap { entries.indices.contains($0) ? entries[$0] : nil } }
    private(set) var loop = "none"
    private(set) var shuffled = false
    // Whether play is on: what the user chose, until the system pauses (an interruption, headphones removed).
    private(set) var playing = false

    // Where a seek is going (an item just loaded starting from a place, or a seek within the playing one), until it
    // lands: till then the player's own clock reads zero or the old place, and the bar would go back to it while the
    // new place loads.
    private var startingAt: Double?
    // Counts the seeks: a seek's completion clears `startingAt` only if no later one was asked (two seeks can share a
    // target).
    private var seekCount = 0

    var position: Double {
        if atEnd { return current?.track.seconds ?? 0 }
        if let startingAt { return startingAt }
        guard let item = player.currentItem else { return 0 }
        let seconds = item.currentTime().seconds - Self.origin(of: item)
        return seconds.isFinite ? max(seconds, 0) : 0
    }

    // Not while a seek is on its way: the clock starts from the new place once it has landed.
    var advancing: Bool { player.timeControlStatus == .playing && startingAt == nil }
    var route: (name: String, type: String) { session.route }

    // A seek this close to a track's end counts as its end.
    private static let endMargin: Double = 0.5

    // Replaced only when the system's media services restart (`mediaServicesReset`).
    private var player = AVQueuePlayer()
    // When the player was last replaced: a new one failing the same way at once is a failing file, not another restart.
    private var lastReset: ContinuousClock.Instant?
    private let session = AudioSession()
    private var sessionActive = false
    private var bridge: NowPlayingBridge?
    // The queue's own order, for turning shuffle off.
    private var linear: [QueueEntry] = []
    // The last track ended with loop off: the queue stays, nothing plays until play or a skip.
    private var atEnd = false
    private var resumeAfterInterruption = false
    // Entries that failed in a row: once round the queue, playback stops instead of trying for ever.
    private var failures = 0
    // The entry given a fresh start after its item failed (`itemFailed`), until an item of it is ready to play.
    private var retriedEntry: String?
    // The item playing as last seen: the same entry can follow itself (loop all with one track).
    private var playingItem: AVPlayerItem?
    private var itemEntries: [ObjectIdentifier: String] = [:]
    private var itemObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var observations: [NSKeyValueObservation] = []
    private var endObserver: NSObjectProtocol?
    private var changePending = false

    private init() {
        bridge = NowPlayingBridge(player: self)
        observePlayer()
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: nil
        ) { @Sendable [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            let id = ObjectIdentifier(item)
            guard let self else { return }
            Task { @MainActor in self.itemEnded(id) }
        }
        session.onInterruption = { [weak self] began, resume in self?.interrupted(began: began, resume: resume) }
        session.onRouteChange = { [weak self] in self?.changed() }
        session.onMediaServicesReset = { [weak self] in self?.mediaServicesReset() }
    }

    private func observePlayer() {
        observations = [
            player.observe(\.timeControlStatus) { @Sendable [weak self] player, _ in
                // Read here: why it waits, as it is now, for the log.
                let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate ? player.reasonForWaitingToPlay?.rawValue ?? "no reason" : nil
                guard let self else { return }
                Task { @MainActor in
                    if let waiting { WatchLog.fine("player: waiting to play (\(waiting)) at \(Int(self.position)) s") }
                    self.changed()
                }
            },
            player.observe(\.rate) { @Sendable [weak self] _, _ in
                guard let self else { return }
                Task { @MainActor in self.rateChanged() }
            },
            player.observe(\.currentItem) { @Sendable [weak self] _, _ in
                guard let self else { return }
                Task { @MainActor in self.currentItemChanged() }
            },
        ]
    }

    // The system's media services restarted (an app update can do it): the old player never plays again, so a new one
    // takes the queue at the same place, playing if it was, with the session set up again. Without it every play after
    // the restart waits with "no item to play" until the app is quit.
    private func mediaServicesReset() {
        lastReset = .now
        WatchLog.warning("player: the media services were reset; a new player takes over")
        let wasPlaying = playing
        let at = position
        clearItems()
        observations.forEach { $0.invalidate() }
        player = AVQueuePlayer()
        observePlayer()
        sessionActive = false
        retriedEntry = nil
        playing = false
        guard let index else { return changed() }
        go(to: index, at: at)
        if wasPlaying { Task { try? await setPlaying(true) } }
    }

    // MARK: Commands

    // Replaces the queue and plays from `startAt` (a random place when nil and shuffled).
    // Finamp: `lib/services/queue_service.dart`, `QueueService._replaceWholeQueue`
    func play(_ tracks: [JFItem], startAt: Int?, shuffle: Bool) async throws {
        guard !tracks.isEmpty else { throw PhoneError.phone(String(localized: "Nothing to play")) }
        // Before anything changes (the session, the queue playing now): one of them has to have its file here.
        guard tracks.contains(where: { DownloadStore.shared.fileURL(forTrack: $0.id) != nil }) else {
            throw PhoneError.phone(String(localized: "None of these tracks can play now"))
        }
        try await activateSession(for: nextCommand())
        clearItems()
        index = nil
        var start = startAt.map { min(max($0, 0), tracks.count - 1) } ?? (shuffle ? Int.random(in: 0..<tracks.count) : 0)
        linear = tracks.map { QueueEntry($0) }
        shuffled = shuffle
        if shuffle {
            var rest = linear
            let first = rest.remove(at: start)
            entries = [first] + rest.shuffled()
            start = 0
        } else {
            entries = linear
        }
        playing = true
        failures = 0
        go(to: start)
        guard player.currentItem != nil else { throw PhoneError.phone(String(localized: "None of these tracks can play now")) }
    }

    func setPlaying(_ on: Bool) async throws {
        guard on else {
            _ = nextCommand()
            playing = false
            resumeAfterInterruption = false
            player.pause()
            changed()
            return
        }
        guard let index else { throw PhoneError.phone(String(localized: "Nothing to play")) }
        let asked = nextCommand()
        if !sessionActive { try await activateSession(for: asked) }
        playing = true
        if needsLoad {
            failures = 0
            go(to: index)
        } else {
            player.play()
            changed()
        }
    }

    // Finamp: `lib/services/music_player_background_task.dart`, `MusicPlayerBackgroundTask.skipToNext`
    func next() {
        guard let index, !entries.isEmpty else { return }
        if index + 1 < entries.count {
            go(to: index + 1)
        } else if loop != "none" {
            go(to: 0)
        } else {
            reachEnd()
        }
    }

    // Finamp: `lib/services/music_player_background_task.dart`, `MusicPlayerBackgroundTask.skipToPrevious`
    func previous() {
        guard let index, !entries.isEmpty else { return }
        if position < 5, index > 0 {
            go(to: index - 1)
        } else if position < 5, loop != "none", entries.count > 1 {
            go(to: entries.count - 1)
        } else {
            _ = seek(to: 0, entry: entries[index].id)
        }
    }

    // To an entry still to play, or back to one already played; false when it is no longer in the queue. One that just
    // started by itself is already there.
    // Finamp: `lib/services/music_player_background_task.dart`, `MusicPlayerBackgroundTask.skipToIndex`
    func skip(toEntry id: String) -> Bool {
        guard let target = entries.firstIndex(where: { $0.id == id }) else { return false }
        if target != index { go(to: target) }
        return true
    }

    // Moves an entry still to play to place `to` among the entries still to play (0 plays next), as the queue page's
    // drag handle; false when it is no longer one of them (the playing and played entries can't move, as in Finamp).
    // Shuffled, only the play order changes and turning shuffle off goes back to the queue's own order, as Finamp
    // overrides its shuffle order; in order, the queue's own order is the play order and moves with it.
    // Finamp: `lib/services/queue_service.dart`, `QueueService.reorderByOffset`
    func moveInQueue(entry id: String, to place: Int) -> Bool {
        guard let index, let from = entries.firstIndex(where: { $0.id == id }), from > index else { return false }
        // As the phone answers the same request: a place past the end is the last one.
        let target = index + 1 + min(max(place, 0), entries.count - index - 2)
        guard target != from else { return true }
        entries.insert(entries.remove(at: from), at: target)
        if !shuffled { linear = entries }
        rebuildFollowing()
        changed()
        return true
    }

    // Removes an entry still to play, as a swipe on the queue page's row; false when it is no longer one of them. It
    // goes from the play order and the queue's own order alike, as Finamp removes the item itself.
    // Finamp: `lib/services/queue_service.dart`, `QueueService.removeQueueItem`, `QueueService.removeAtOffset`
    func removeFromQueue(entry id: String) -> Bool {
        guard let index, let at = entries.firstIndex(where: { $0.id == id }), at > index else { return false }
        entries.remove(at: at)
        linear.removeAll { $0.id == id }
        rebuildFollowing()
        changed()
        return true
    }

    // False when that entry is no longer the one playing.
    // Finamp: `lib/services/music_player_background_task.dart`, `MusicPlayerBackgroundTask.seek`
    func seek(to seconds: Double, entry id: String) -> Bool {
        guard let index, entries[index].id == id, seconds.isFinite else { return false }
        let duration = entries[index].track.seconds
        let target = duration > 0 ? min(max(seconds, 0), duration) : max(seconds, 0)
        // Seeking to the end has the same effect as finishing the track.
        if duration > 0, target >= duration - Self.endMargin, !needsLoad {
            // Loop one: back to its start, as when it ends by itself (`itemEnded`).
            if loop == "one" {
                startSeek(to: 0, changedAnyway: true)
                changed()
            } else {
                next()
            }
            return true
        }
        if needsLoad {
            go(to: index, at: target)
        } else {
            startSeek(to: target, changedAnyway: true)
        }
        changed()
        return true
    }

    // Finamp: `lib/services/queue_service.dart`, `QueueService.toggleLoopMode`
    func toggleLoop() {
        loop = ["none": "all", "all": "one", "one": "none"][loop] ?? "none"
        player.actionAtItemEnd = loop == "one" ? .none : .advance
        rebuildFollowing()
        changed()
    }

    // Shuffled: the playing track first, the rest at random. In order: back to the queue's own order.
    // Finamp: `lib/services/queue_service.dart`, `QueueService.togglePlaybackOrder`
    func toggleOrder() {
        guard let playingEntry = current else {
            shuffled.toggle()
            changed()
            return
        }
        if shuffled {
            entries = linear
        } else {
            entries = [playingEntry] + linear.filter { $0.id != playingEntry.id }.shuffled()
        }
        shuffled.toggle()
        index = entries.firstIndex { $0.id == playingEntry.id }
        rebuildFollowing()
        changed()
    }

    // Stops and empties the queue, and gives the audio session back.
    // Finamp: `lib/services/queue_service.dart`, `QueueService.stopAndClearQueue`
    func stop() {
        stopCommand = nextCommand()
        playing = false
        player.pause()
        clearItems()
        entries = []
        linear = []
        index = nil
        atEnd = false
        if sessionActive {
            session.deactivate()
            sessionActive = false
        }
        changed()
    }

    // MARK: The queue in the player

    // At the end of the queue or after a failed file, playing needs a fresh item.
    private var needsLoad: Bool { atEnd || player.currentItem.map { $0.status == .failed } ?? true }

    // The newest play, pause or stop: activating the session waits on the system (its route picker too), and a
    // command given meanwhile (a stop on leaving Watch Mode, another play) makes the one waiting stale.
    private var command = 0
    // The stop among them, so a session activated for a play it made stale is given back.
    private var stopCommand = -1
    private func nextCommand() -> Int {
        command &+= 1
        return command
    }

    private func activateSession(for asked: Int) async throws {
        let active = await session.activate()
        guard asked == command else {
            // Stopped meanwhile, and nothing asked since: the session goes back.
            if active, command == stopCommand { session.deactivate() }
            throw CancellationError()
        }
        sessionActive = active
        guard sessionActive else {
            throw PhoneError.phone(String(localized: "Choose headphones or a speaker to play on your watch"))
        }
    }

    // Plays `start` (or the first playable entry after it) from `seconds`, and queues the one after.
    private func go(to start: Int, at seconds: Double = 0) {
        clearItems()
        atEnd = false
        startingAt = nil
        guard let (found, file) = playable(from: start, includingStart: true) else {
            WatchLog.warning("player: nothing in the queue can play")
            index = entries.isEmpty ? nil : min(max(start, 0), entries.count - 1)
            playing = false
            atEnd = true
            changed()
            return
        }
        index = found
        let item = makeItem(file, for: entries[found])
        playingItem = item
        player.insert(item, after: nil)
        // The place is the asked entry's: an entry after it (the asked one can't play) starts at its beginning.
        if seconds > 0, found == start { startSeek(to: seconds, changedAnyway: false) }
        rebuildFollowing()
        // Starting at a place: the seek's landing plays it (`startSeek`), not the file's start in the meantime.
        if playing, startingAt == nil { player.play() }
        changed()
    }

    // Seeks the playing item, `startingAt` holding the target until it lands; a later start or seek has its own.
    // `changedAnyway`: the pages hear of a superseded seek's completion too.
    // As Finamp's player seeks within a track (just_audio, `AudioPlayer.m` seek, `UriAudioSource.m` seek): paused while
    // it seeks, from the start of the file's seekable range, and playing again once the newest seek has landed. The
    // pause isn't the user's (`rateChanged` ignores it while `startingAt` is set).
    private func startSeek(to target: Double, changedAnyway: Bool) {
        WatchLog.fine("player: seek #\(seekCount &+ 1) to \(Int(target)) s from \(Int(position)) s")
        startingAt = target
        seekCount &+= 1
        let seek = seekCount
        let asked = ContinuousClock.now
        player.pause()
        let origin = player.currentItem.map { Self.origin(of: $0) } ?? 0
        player.seek(to: CMTime(seconds: target + origin, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) {
            @Sendable [weak self] finished in
            guard let self else { return }
            Task { @MainActor in
                let after = (ContinuousClock.now - asked).components
                let ms = after.seconds * 1000 + after.attoseconds / 1_000_000_000_000_000
                WatchLog.fine("player: seek #\(seek) \(finished ? "landed" : "cut short") after \(ms) ms, at \(Int(self.position)) s (origin \(Int(origin)) s)\(self.seekCount == seek ? "" : ", a newer seek pending")")
                if self.seekCount == seek {
                    self.startingAt = nil
                    if self.playing { self.player.play() }
                } else if !changedAnyway {
                    return
                }
                self.changed()
            }
        }
    }

    // The entry after `index` when the playing one ends by itself; nil at the end with loop off, or with loop one
    // (the same item plays again: `itemEnded`).
    private func following(_ index: Int) -> Int? {
        switch loop {
        case "one": return nil
        case "all": return entries.isEmpty ? nil : (index + 1) % entries.count
        default: return index + 1 < entries.count ? index + 1 : nil
        }
    }

    // The entry that plays and its file. Missing files are skipped, looking through the queue at most once.
    private func playable(from start: Int, includingStart: Bool) -> (Int, URL)? {
        guard entries.indices.contains(start) else { return nil }
        var candidate: Int? = includingStart ? start : following(start)
        var steps = 0
        while let at = candidate, steps < entries.count {
            if let file = DownloadStore.shared.fileURL(forTrack: entries[at].track.id) {
                return (at, file)
            }
            WatchLog.fine("player: a track has no local file; skipped")
            // A failed file advances even when the player would repeat a playable track.
            candidate = loop == "one" ? (at + 1) % entries.count : following(at)
            steps += 1
        }
        return nil
    }

    private func makeItem(_ url: URL, for entry: QueueEntry) -> AVPlayerItem {
        let item = AVPlayerItem(url: url)
        let id = ObjectIdentifier(item)
        itemEntries[id] = entry.id
        itemObservations[id] = item.observe(\.status) { @Sendable [weak self] _, _ in
            guard let self else { return }
            Task { @MainActor in self.itemStatusChanged(id) }
        }
        return item
    }

    // Everything after the playing item goes, and the entry that follows now is queued. An item already queued for that
    // entry and its file stays (a later entry moved or removed, loop none → all): it may be loading already, and a new
    // one might not be ready when the playing track ends. One that failed is made again.
    private func rebuildFollowing() {
        let queued = player.items().dropFirst()
        guard let index, player.currentItem != nil, let next = following(index),
              let (at, file) = playable(from: next, includingStart: true) else {
            for item in queued { remove(item) }
            return
        }
        if queued.count == 1, let item = queued.first, itemEntries[ObjectIdentifier(item)] == entries[at].id,
           item.status != .failed, (item.asset as? AVURLAsset)?.url == file {
            return
        }
        for item in queued { remove(item) }
        player.insert(makeItem(file, for: entries[at]), after: player.items().last)
    }

    private func clearItems() {
        // A seek still landing on an item taken out is stale: its completion changes nothing.
        seekCount &+= 1
        for item in player.items() { remove(item) }
        playingItem = nil
        itemEntries.removeAll()
        itemObservations.removeAll()
    }

    private func remove(_ item: AVPlayerItem) {
        player.remove(item)
        forget(item)
    }

    private func forget(_ item: AVPlayerItem) {
        let id = ObjectIdentifier(item)
        itemEntries[id] = nil
        itemObservations[id] = nil
    }

    // Finamp: `lib/services/music_player_background_task.dart`, `MusicPlayerBackgroundTask.handleEndOfQueue`
    // With loop off the queue ends paused on its first track, as in Finamp.
    // Finamp: `lib/services/music_player_background_task.dart`, `MusicPlayerBackgroundTask.handleEndOfQueue`
    private func reachEnd() {
        guard !atEnd, current != nil else { return }
        playing = false
        player.pause()
        index = nil
        go(to: 0)
    }

    // MARK: What the player reports (read on the main actor, from its state now: a report can arrive late)

    private func currentItemChanged() {
        guard let item = player.currentItem else {
            if let previous = playingItem {
                forget(previous)
                playingItem = nil
            }
            // The last item ended by itself with loop off (a rebuild puts its item back before this runs).
            if index != nil, !atEnd, !entries.isEmpty { reachEnd() }
            return
        }
        guard item !== playingItem else { return }
        if let previous = playingItem { forget(previous) }
        guard let id = itemEntries[ObjectIdentifier(item)],
              let found = entries.firstIndex(where: { $0.id == id }) else {
            playingItem = nil
            return
        }
        playingItem = item
        index = found
        if item.status == .failed {
            itemFailed()
            return
        }
        rebuildFollowing()
        changed()
    }

    private func itemStatusChanged(_ id: ObjectIdentifier) {
        guard let item = player.currentItem, ObjectIdentifier(item) == id else { return }
        switch item.status {
        case .readyToPlay:
            failures = 0
            retriedEntry = nil
        case .failed: itemFailed()
        default: break
        }
    }

    // Playback stops after one pass if none of the files can play.
    private func itemFailed() {
        let failure = player.currentItem?.error as NSError?
        // The media services restarted (the notification may come later, or not at all): the player itself is gone.
        if failure?.domain == AVFoundationErrorDomain, failure?.code == AVError.mediaServicesWereReset.rawValue,
           lastReset.map({ .now - $0 > .seconds(10) }) ?? true {
            return mediaServicesReset()
        }
        let error = failure.map { "\($0.domain) \($0.code)" } ?? "unknown"
        // A restart of the audio service can interrupt a good file, so it gets one retry before being skipped.
        if let index, entries.indices.contains(index), retriedEntry != entries[index].id {
            retriedEntry = entries[index].id
            WatchLog.warning("player: an entry failed to play (\(error)); trying it again")
            go(to: index, at: position)
            return
        }
        failures += 1
        guard failures < entries.count, index != nil else {
            WatchLog.warning("player: \(failures) entries failed in a row (\(error)); stopped")
            playing = false
            player.pause()
            atEnd = true
            changed()
            return
        }
        WatchLog.warning("player: an entry failed to play (\(error)); skipped")
        next()
    }

    private func itemEnded(_ id: ObjectIdentifier) {
        guard loop == "one", let item = player.currentItem, ObjectIdentifier(item) == id, current != nil else { return }
        // As a seek to the start: from the file's own origin, the place held until it lands, then playing again.
        startSeek(to: 0, changedAnyway: true)
        changed()
    }

    // The player stopped without being asked (the system paused it): play is off. Not at an item's end, where the
    // player stops by itself before the next item or the loop takes over.
    private func rateChanged() {
        if playing, startingAt == nil, player.rate == 0, let item = player.currentItem, !Self.atItemEnd(item) {
            playing = false
        }
        changed()
    }

    // Where the item's timeline starts: the seekable range's start, which a track's places count from (just_audio,
    // `UriAudioSource.m` position).
    private static func origin(of item: AVPlayerItem) -> Double {
        let start = item.seekableTimeRanges.last?.timeRangeValue.start.seconds ?? 0
        return start.isFinite ? start : 0
    }

    private static func atItemEnd(_ item: AVPlayerItem) -> Bool {
        let time = item.currentTime().seconds
        let duration = item.duration.seconds
        return time.isFinite && duration.isFinite && time >= duration - 0.5
    }

    // Finamp: `lib/services/music_player_background_task.dart`, `MusicPlayerBackgroundTask`
    private func interrupted(began: Bool, resume: Bool) {
        if began {
            resumeAfterInterruption = playing
            sessionActive = false
            playing = false
            player.pause()
            changed()
        } else if resume, resumeAfterInterruption {
            resumeAfterInterruption = false
            Task { try? await setPlaying(true) }
        }
    }

    private func changed() {
        guard !changePending else { return }
        changePending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            changePending = false
            bridge?.update()
            onChange?()
        }
    }
}
