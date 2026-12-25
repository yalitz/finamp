import Foundation

// Every wait, timeout and retry between the watch and the phone, in one place; the code that waits reads its value
// from here, with the reason for its value.
//
// The phone has values that must fit these (`lib/services/watch_helper.dart`): it answers a cover request within 2 s
// with the covers it has (`_watchCoverAnswerAfter`; the rest come back as "ask again"), each cover gets at most 10 s
// (`_watchCoverLimit`), both well before `Reply.normal` (30 s) gives up; and it gathers now-playing changes for 150 ms
// before pushing.
enum ConnectionPolicy {
    // MARK: Waiting for the phone to be in reach, before a request is sent

    // Time the app runs (`awake`): a page or cover asked for just before the wrist went down still loads when it's
    // raised. Real time (`clock`): a command must not reach the phone long after it was given.
    enum Patience {
        case awake(Duration)
        case clock(Duration)
    }

    static let readBackoff: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(60)]

    // While waiting for the phone, a request wakes as soon as WatchConnectivity says the session activated or its
    // reachability changed (`ReachabilitySignal`), and otherwise checks this often. Time the app runs is counted in
    // steps of at most `maxAwakeStep`, so a gap longer than a step (the app suspended, wrist down) doesn't count as
    // waiting.
    static let reachabilityPoll: Duration = .milliseconds(500)
    static let maxAwakeStep: Duration = .milliseconds(750)
    // Woken in the background by WatchConnectivity, the app checks this often whether the session has handed over all
    // it received (`PhoneConnection.takePendingContent`): a background wake lasts only seconds.
    static let pendingContentPoll: Duration = .milliseconds(100)

    // Default to a one-shot command. A new method must explicitly opt into joining and replay.
    static func priority(_ method: String) -> PhoneConnection.Priority {
        switch method {
        case "list", "home", "search", "genreInfo", "queue", "previousTracks", "output", "artistPage", "item": .page
        case "artworks": .cover
        // A download's file asked of the iPhone: never ahead of what you tap, and never in a tapped command's slots.
        case "nowPlaying", "watchFile": .background
        default: .action
        }
    }

    static func patience(_ method: String, priority: PhoneConnection.Priority) -> Patience {
        if priority == .action { return .clock(.seconds(3)) }
        switch method {
        case "artworks", "nowPlaying", "item": return .awake(.seconds(5))
        // By the clock, so the scheduler doesn't send it again on top of the download's own retries
        // (`ConnectionPolicy.Download.retryAfter`).
        case "watchFile": return .clock(.seconds(30))
        default: return .awake(.seconds(30))
        }
    }

    // MARK: Waiting for the answer, once sent

    enum Reply {
        // Transport controls answer at once (0.1-0.9 s on real devices, 2-3 s when the watch wakes Finamp), but a burst
        // of quick skips queues their answers, so they get long enough that the status doesn't turn orange while the
        // phone keeps up.
        static let quickMethods: Set<String> = ["control", "seek"]
        static let quick: Duration = .seconds(10)
        // Starting playback, downloads and settings can take longer on the phone.
        static let normal: Duration = .seconds(30)

        static func timeout(for method: String) -> Duration { quickMethods.contains(method) ? quick : normal }
    }

    // MARK: Volume

    enum Volume {
        // After a send that failed (out of reach, a WatchConnectivity error, a refusal), the next one goes this long
        // after it began, or as soon as the phone is back in reach. A volume is an exact value: sending it again
        // changes nothing, so it is sent until the phone confirms it (`PhoneConnection.sendVolumes`); the scheduler
        // never retries it on its own.
        static let retryAfterError: Duration = .seconds(1)
        // A send waits this long for its answer before the phone is asked for its volume: requests take 0.1-0.6 s, a
        // phone waking Finamp in the background up to 3 s.
        static let noAnswerAfter: Duration = .seconds(3)
        // Nothing confirmed this long after the newest crown turn: give up and show the phone's last known volume
        // (long enough not to give up while the crown is still being turned).
        static let giveUpAfter: Duration = .seconds(30)
        // Just after the phone accepted a change, a different volume it pushes may be an older one on its way: the
        // phone is asked for its volume instead.
        static let olderPushWindow: TimeInterval = 1.5
    }

    // MARK: The status under the clock (`PhoneActivity`)

    enum Status {
        // Requests take 0.1-0.6 s on real devices; the arrows show only for one still waiting after this.
        static let showAfter: Duration = .seconds(1)
        // How long the orange sign stays, unless a request gets through first.
        static let failedFor: Duration = .seconds(4)
        // How long the tick stays once a phone that wasn't answering (`Health`) answers again: as long as the
        // orange sign, so it can be read at a glance.
        static let reconnectedFor: Duration = .seconds(4)
    }

    // MARK: Covers

    enum Cover {
        // Covers come only through the phone; the watch never uses its own internet connection, and Watch Mode's
        // downloads are fetched by the iPhone too (`WatchFileRelay`, `DownloadStore`).
        // Rows that appear together join one request.
        static let batchDelay: Duration = .milliseconds(30)
        // A cover on screen whose picture or colours (Finamp's own) haven't come is asked for again this often while it
        // stays on screen, as Playback asks for its cover (`ArtworkStore.keep`).
        static let askAgainEvery: Duration = .seconds(10)
    }

    // MARK: A connection stuck on "not reachable"

    enum Recovery {
        // A request has waited this long, with the app on screen, for the phone to come in reach: the watch restarts
        // its own connection (`activate()` again), once until the phone is reachable again. Only the watch acts; nothing
        // is sent to the phone, so Finamp on the iPhone is never made to do anything. Normally the phone is reachable
        // 0.1-0.4 s after the app comes on screen.
        static let restartAfter: Duration = .seconds(5)
        // Still not in reach this long after, the restart didn't help: the app closes when the wrist goes down, as it
        // does when the phone is in reach and not answering (`closeWhileOffScreen`), and the next open starts fresh.
        // An app that runs on through the iPhone's restart can stay "not reachable" until it is relaunched, while a
        // relaunch is answered at once.
        static let closeAfter: Duration = .seconds(15)
    }

    // MARK: A connection that is in reach and answers nothing

    enum Health {
        // The app on screen, the phone in reach, a request sent, and no answer since (a live update or a context
        // doesn't count: it shows the phone reaches the watch, not that the watch's requests reach the phone): after
        // this long the watch asks the one thing the phone answers without its server (`nowPlaying`). No answer to
        // that within `probeAnswer`, still in reach: the connection counts as not answering. Answers take 0.1-0.7 s on
        // the devices; a page waiting on a slow server can take longer, which is why this basic request decides and
        // not the page's own.
        // Both short enough that a tap with no answer is known within 10 s, the usual limit for keeping a user's
        // attention on a wait (Nielsen's response-time limits: 0.1 s, 1 s, 10 s), and each over four times the
        // slowest basic answer seen on real devices (0.7 s). A page still loading from a slow server only costs one
        // extra basic request, which answers without the server.
        static let probeAfter: Duration = .seconds(3)
        static let probeAnswer: Duration = .seconds(3)
        // The basic request waits at most this long, in real time, to go out (`Patience.clock`): it checks the
        // connection as it is now, so one sent later isn't sent.
        static let probeSendWithin: Duration = .seconds(1)
        // After a phone call ended (the watch's call observer) the basic request goes out this soon: the connection
        // has stopped answering right after calls, most reliably after calls taken on the watch.
        static let probeAfterCall: Duration = .seconds(1)
        // While not answering and on screen: the basic request again this often, to notice the end.
        static let probeEvery: Duration = .seconds(10)
        // On screen the app never closes itself: the session is activated again when the state begins and after
        // every second unanswered basic request, and the sign under the clock shows it. Only when the wrist goes down
        // does a still-stuck app close (`PhoneConnection.closeWhileOffScreen`), and only after this many more basic
        // requests went unanswered after the first (so at least one after the session was activated again).
        static let closeAfterUnanswered = 1
    }

    // MARK: Playback

    enum Playback {
        // Pushes are the normal path; with none for this long while Playback is on screen, it asks for now playing.
        // The push doesn't replace it: the phone pushes only a change, so nothing comes while the music plays on
        // unchanged, and this request is then the only one going out. A Finamp no longer running (ended by iOS, or
        // crashed) pushes nothing, while a request from the watch still reaches it (WatchConnectivity starts the
        // iPhone app in the background); a push lost before the bridge isn't sent again for the same state
        // (`_pushNowPlaying`); and the connection check counts only the watch's own requests (`Health`).
        static let refreshEvery: TimeInterval = 10
    }

    // MARK: Seeking from the watch (`NowPlayingStore.seek`)

    enum Seek {
        // After a seek the dot stays at the chosen point until the phone shows it applied: an update whose position is
        // within this of it (both worked out for the same moment) confirms it; one further off was sent before the
        // seek and is ignored. Wider than the drift between the two clocks (the log's "position drift", under 1 s).
        static let confirmWithin: Double = 2
        // A seek this close to the track's end finishes it (as the Watch Mode player's `endMargin`); the track may
        // start over instead of moving to the point chosen.
        static let endWithin: Double = 0.5
        // Unconfirmed this long after the release, the phone's own position shows again and is asked for afresh: as
        // long as the watch waits for the seek's own answer.
        static let giveUpAfter: Duration = Reply.quick
    }

    // MARK: Play and pause from the watch (`PhoneConnection.sendPlayIntents`)

    enum PlayIntent {
        // A press is sent until the phone confirms it, for at most this long after the newest press; then the watch
        // shows the phone's state again. A press is a state (play or pause), not a toggle, and the phone applies each
        // `seq` once, so sending it again is safe. Long enough for the slowest link seen (a reply 9 s late).
        static let giveUpAfter: Duration = .seconds(12)
        // One send waits this long for its answer (at most the time left) before it's sent again.
        static let answerWithin: Duration = .seconds(10)
        static let retryAfterError: Duration = .seconds(1)
    }

    // MARK: Watch Mode downloads (`DownloadStore`)

    enum Download {
        // A track or cover whose transfer failed for a reason that can pass (no network, the system stopping it, the
        // server busy: 5xx, 408, 429) is tried again, silently, after each of these in turn: a dropped link first, a
        // longer outage after, without interrupting the user. After the last it waits for the next download
        // from the phone, which queues every failed track again. A refusal (4xx, too
        // large, redirected away) is not tried again: it would fail the same way.
        static let retryAfter: [Duration] = [.seconds(10), .seconds(60), .seconds(300)]
        // A transfer that has received nothing this long ends as failed and the download says "Failed": the system
        // holds a background transfer it can't send without ever ending it, and a download must never stay on
        // "Downloading" with nothing happening.
        static let noDataFailAfter: Duration = .seconds(60)
        // How often that silence is checked, and the most one check adds (a longer gap is the app suspended).
        static let silenceCheck: Duration = .seconds(1)
        static let checkGap: Duration = .seconds(2)
    }

    // MARK: The fade ring

    // The watch runs Finamp's fade ring by itself from its own presses and takes every fade the phone sends (at its
    // start, turn and end): the gap between where the ring is drawn and where the phone's fade is closes evenly over
    // this many seconds instead of at once (prediction with a smoothed correction, as game netcode does). A fade the
    // phone ends (no `fade` in its state) ends the ring at once.
    static let fadeCatchUp: Double = 0.5
}
