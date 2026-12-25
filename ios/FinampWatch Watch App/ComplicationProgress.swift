import Foundation
import WidgetKit

// What the watch face's progress ring shows (`ProgressComplication`, FinampComplication.swift): the playing track's
// place, written only by this app (the phone never feeds a complication), and only when it
// changes in a way the ring can't follow by itself: another track, play, pause, a seek. While a track plays the ring
// runs from its start and end times on its own; with the app closed it can't learn of a change made on the iPhone.
enum ComplicationProgress {
    // "group.<Finamp's bundle id>.watch", from this app's own bundle id, so a build signed under other ids (a personal
    // team's) finds its own group; the entitlements name the same group.
    static let group = "group."
        + (Bundle.main.bundleIdentifier ?? "").components(separatedBy: ".watchkitapp")[0] + ".watch"
    static let key = "progress"
    // The complications that show it, each reloaded only when what it shows changed: the ring and the corner's arc
    // (the track's time), the queue ring and the corner's title (the track and its place), the now-playing card (the
    // time and the cover's colour, which can come after the track) and the queue card (the time and the place).
    // WidgetKit doesn't count reloads against a complication's budget while its app is in the front or has an active
    // audio session (Apple, "Keeping a widget up to date"), which is when this app writes: the iPhone never feeds them.
    static let kinds = ["FinampProgress", "FinampQueueRing", "FinampTitle", "FinampNowPlaying", "FinampQueue"]

    // What each kind showed when it was last reloaded, so a poll or a position update that changes nothing reloads
    // nothing, and a new colour reloads only the card that shows it.
    private static var shown: [String: String] = [:]

    static func update(_ nowPlaying: NowPlaying) {
        var state: [String: Any] = [:]
        var time = "none", place = "none", colour = "none", title = "", artist = "", source = "", left = ""
        if nowPlaying.hasTrack, nowPlaying.duration > 0 {
            let now = Date()
            let speed = max(nowPlaying.speed, 0.01)
            let position = nowPlaying.position(at: now)
            let start = now.timeIntervalSince1970 - position / speed
            state = [
                "start": start, "length": nowPlaying.duration / speed,
                // The song's own clock: at another speed its times don't run with the wall clock.
                "speed": speed, "duration": nowPlaying.duration,
                "fraction": position / nowPlaying.duration, "playing": nowPlaying.advancing ? 1 : 0,
                "title": nowPlaying.title,
                "queueIndex": nowPlaying.queueIndex, "queueCount": nowPlaying.queueCount,
                "artist": nowPlaying.artist, "source": nowPlaying.queueSource,
                // The tracks after this one, in seconds at the playing speed.
                "after": nowPlaying.queueRemaining / speed,
                // The cover's main colour (ARGB), for the bar, as Playback tints with it (`NowPlaying.coverPrimary`); 0
                // (the card's default blue) until the cover's own colours exist, not Finamp's grey stand-in.
                "tint": tint(nowPlaying),
            ]
            // Playing, the start moves only with a seek (a second's drift is the ring's own); paused, the place.
            time = nowPlaying.advancing
                ? "\(nowPlaying.id) playing \(Int((start / ComplicationProgress.drift).rounded()))"
                : "\(nowPlaying.id) paused \(Int((position).rounded()))"
            place = "\(nowPlaying.id) \(nowPlaying.queueIndex)/\(nowPlaying.queueCount)"
            colour = "\(tint(nowPlaying))"
            title = nowPlaying.title
            artist = nowPlaying.artist
            source = nowPlaying.queueSource
            // What the queue card's time left adds to this track's: the tracks after it, in seconds at the playing
            // speed, exactly as the card reads them (`after`). They can change length with the same count.
            left = "\(Int((nowPlaying.queueRemaining / speed).rounded()))"
        }
        // The texts too: a title, artist or source can arrive in a later update for the same track.
        let marks = ["FinampProgress": time, "FinampQueueRing": place, "FinampTitle": [place, title].joined(separator: "\n"),
                     "FinampNowPlaying": [time, colour, title, artist].joined(separator: "\n"),
                     "FinampQueue": [time, place, title, source, left].joined(separator: "\n")]
        let changed = kinds.filter { shown[$0] != marks[$0] }
        guard !changed.isEmpty else { return }
        UserDefaults(suiteName: group)?.set(state, forKey: key)
        for kind in changed {
            shown[kind] = marks[kind]
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
    }

    private static func tint(_ nowPlaying: NowPlaying) -> Int {
        guard ArtworkStore.shared.entry(for: nowPlaying.trackItem).theme.current != nil else { return 0 }
        return nowPlaying.coverPrimary ?? 0
    }

    // A start that moved less than this (s) is the same playback, not a seek.
    private static let drift: Double = 2
}
