import SwiftUI

// Starts playback on the phone, then opens Playback; a failure shows its message instead.
@MainActor
func playThenShowPlayback(_ onPlay: () -> Void, _ request: () async throws -> Void) async {
    await PhoneMessage.attempt {
        try await request()
        onPlay()
    }
}

@Observable
final class PhoneMessage {
    static let shared = PhoneMessage()
    var text: String?

    // A failed action's message. A connection failure shows only the warning under the clock, never a message; errors
    // the phone answered still show.
    static func show(_ error: Error) {
        guard !(error is CancellationError), !PhoneConnection.isConnectionFailure(error) else { return }
        shared.text = error.localizedDescription
    }

    // A tap's request to the phone; a failure shows its message.
    @MainActor static func attempt(_ request: () async throws -> Void) async {
        do { try await request() } catch { show(error) }
    }
}

// The small status under the clock (`phoneActivityIndicator`): waiting while a request you made has gone
// `ConnectionPolicy.Status.showAfter` without an answer; failed when one couldn't reach the phone (not when the phone
// answered with an error of its own). A failure shows for `ConnectionPolicy.Status.failedFor`, or until the next visible
// request gets an answer. Reconnecting: the whole time the phone is in reach and not answering (`ConnectionPolicy.Health`),
// while the watch restarts its connection and keeps asking; this is not ordinary waiting, so it has its own sign.
// Reconnected: for `ConnectionPolicy.Status.reconnectedFor` once such a phone answers again; never after ordinary
// waiting or a wrist raise.
@Observable
final class PhoneActivity {
    static let shared = PhoneActivity()
    enum State { case idle, waiting, failed, reconnecting, reconnected }
    enum Outcome {
        // The phone replied, with a result or an error of its own: the connection works.
        case answered
        // Nothing got through, or no answer came.
        case connectionFailed
        // Cancelled, or stopped for a reason that says nothing about the connection.
        case neutral
    }
    private(set) var state = State.idle
    @ObservationIgnored private var running: Set<Int> = []
    @ObservationIgnored private var slow: Set<Int> = []
    @ObservationIgnored private var failedUntil: ContinuousClock.Instant?
    @ObservationIgnored private var next = 0
    // The phone is in reach and answers nothing (`ConnectionPolicy.Health`): the reconnecting sign shows until it does.
    @ObservationIgnored private var notAnswering = false
    @ObservationIgnored private var reconnectedUntil: ContinuousClock.Instant?

    func setNotAnswering(_ value: Bool) {
        let answersAgain = notAnswering && !value
        notAnswering = value
        if answersAgain {
            // A request that failed during the silence must not turn the sign orange again now.
            failedUntil = nil
            let until = ContinuousClock.now + ConnectionPolicy.Status.reconnectedFor
            reconnectedUntil = until
            Task {
                try? await Task.sleep(until: until, clock: .continuous)
                guard reconnectedUntil == until else { return }
                reconnectedUntil = nil
                update()
            }
        } else if value {
            reconnectedUntil = nil
        }
        update()
    }

    func begin() -> Int {
        next += 1
        let token = next
        running.insert(token)
        Task {
            try? await Task.sleep(for: ConnectionPolicy.Status.showAfter)
            guard running.contains(token) else { return }
            slow.insert(token)
            update()
        }
        return token
    }

    func end(_ token: Int, _ outcome: Outcome) {
        running.remove(token)
        slow.remove(token)
        switch outcome {
        case .answered:
            failedUntil = nil
        case .connectionFailed:
            // Just reconnected: a request left over from the silence ends now, and says nothing new.
            guard reconnectedUntil == nil else { break }
            let until = ContinuousClock.now + ConnectionPolicy.Status.failedFor
            failedUntil = until
            Task {
                try? await Task.sleep(until: until, clock: .continuous)
                guard failedUntil == until else { return }
                failedUntil = nil
                update()
            }
        case .neutral:
            break
        }
        update()
    }

    // Reconnecting wins over everything while it lasts (single requests failing or waiting meanwhile say nothing new);
    // then a shown failure wins over the reconnected sign, and that over waiting.
    private func update() {
        let new: State = notAnswering ? .reconnecting : failedUntil != nil ? .failed
            : reconnectedUntil != nil ? .reconnected : (slow.isEmpty ? .idle : .waiting)
        if new != state { state = new }
    }
}
