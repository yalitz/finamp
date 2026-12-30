import Foundation

// MARK: Request scheduling
extension PhoneConnection {
    enum Priority: Int, CaseIterable {
        case action, page, cover, colors, background, probe

        // Reserve independent capacity. In particular a hung page cannot prevent the health probe
        // that decides whether the link is dead, and a cover never waits on a palette.
        var limit: Int {
            switch self {
            case .action: 4
            case .page: 3
            case .background: 2
            default: 1
            }
        }
    }

    @MainActor
    final class Scheduler {
        typealias Reply = [String: Any]
        typealias Send = @MainActor () async throws -> Reply

        struct Context: Equatable {
            let source: Int
            let local: Bool
            let probe: Bool
            let timeout: Duration
            let queue: [String]
        }

        // A page can join a preload, then disappear again. Priority and activity belong to each
        // caller separately. Only the last cancellation should tear down the shared transport.
        struct Waiter {
            let priority: Priority
            var token: Int?
            let continuation: CheckedContinuation<Reply, Error>
        }

        final class Job {
            let method: String
            let args: NSDictionary
            let context: Context
            let send: Send
            let retry: Bool
            var waiters: [UUID: Waiter] = [:]
            var priority: Priority { waiters.values.map(\.priority).min { $0.rawValue < $1.rawValue }! }
            var lane: Priority?
            var task: Task<Void, Never>?
            var expiry: Task<Void, Never>?
            var attempt = 1
            var firstWait = true

            init(_ method: String, _ args: Reply, _ context: Context, retry: Bool, send: @escaping Send) {
                self.method = method
                self.args = args as NSDictionary
                self.context = context
                self.retry = retry
                self.send = send
            }
        }

        private var jobs: [Job] = []
        private var scheduled = false
        private let reachable: @MainActor () -> Bool

        init(reachable: @escaping @MainActor () -> Bool) { self.reachable = reachable }

        func cancelReads() {
            for job in jobs where job.priority != .action {
                for id in job.waiters.keys { cancel(id) }
            }
        }

        // Watch Mode came on: a command still on its way to the phone ends now, and its lane is free for the watch's
        // own commands.
        func cancelRemote() {
            for job in jobs where !job.context.local {
                for id in job.waiters.keys { cancel(id) }
            }
        }

        func run(_ method: String, _ args: Reply, context: Context, priority: Priority,
                 quiet: Bool = false, deadline: ContinuousClock.Instant? = nil,
                 send: @escaping Send) async throws -> Reply {
            let visible = !quiet && (priority == .action || priority == .page)
            let retry = !context.local && priority != .action && deadline == nil
            let id = UUID()
            let reply = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Reply, Error>) in
                    let shared = priority == .action ? nil : jobs.first {
                        $0.method == method && $0.context == context && $0.priority != .action && $0.args.isEqual(to: args)
                    }
                    let previousPriority = shared?.priority
                    let job = shared ?? Job(method, args, context, retry: retry, send: send)
                    if shared == nil {
                        jobs.append(job)
                        if let deadline {
                            job.expiry = Task {
                                try? await Task.sleep(until: deadline, clock: .continuous)
                                guard !Task.isCancelled, job.task == nil else { return }
                                finish(job, .failure(PhoneError.expired))
                            }
                        }
                    }
                    let token = visible && job.firstWait ? PhoneActivity.shared.begin() : nil
                    job.waiters[id] = Waiter(priority: priority, token: token, continuation: continuation)
                    // A visible caller promoting a backed-off job ends its sleep so it is scheduled now.
                    if visible, let previousPriority, priority.rawValue < previousPriority.rawValue,
                       job.lane == nil, let backoff = job.task {
                        backoff.cancel()
                        job.task = nil
                    }
                    schedule()
                }
            } onCancel: {
                Task { @MainActor in self.cancel(id) }
            }
            try Task.checkCancellation()
            return reply
        }

        private func cancel(_ id: UUID) {
            guard let job = jobs.first(where: { $0.waiters[id] != nil }),
                  let waiter = job.waiters.removeValue(forKey: id) else { return }
            if let token = waiter.token { PhoneActivity.shared.end(token, .neutral) }
            waiter.continuation.resume(throwing: CancellationError())
            if job.waiters.isEmpty {
                jobs.removeAll { $0 === job }
                job.task?.cancel()
                job.expiry?.cancel()
            }
            schedule()
        }

        // Collect requests from the same UI update before dispatch. FIFO within a priority.
        private func schedule() {
            guard !scheduled else { return }
            scheduled = true
            Task {
                scheduled = false
                for lane in Priority.allCases {
                    var free = lane.limit - jobs.filter { $0.lane == lane }.count
                    for job in jobs where free > 0 && job.task == nil && job.priority == lane {
                        free -= 1
                        job.expiry?.cancel()
                        job.lane = lane
                        job.task = Task { await perform(job) }
                    }
                }
            }
        }

        private func perform(_ job: Job) async {
            guard !Task.isCancelled else { return }
            let result: Result<Reply, Error>
            do { result = .success(try await job.send()) }
            catch { result = .failure(error) }
            guard !Task.isCancelled else { return }
            finish(job, result)
        }

        private func finish(_ job: Job, _ result: Result<Reply, Error>) {
            job.lane = nil
            defer { schedule() }
            let outcome: PhoneActivity.Outcome
            switch result {
            case .success: outcome = .answered
            case .failure(let error): outcome = PhoneConnection.outcome(of: error)
            }
            job.firstWait = false
            for (id, waiter) in job.waiters {
                if let token = waiter.token {
                    PhoneActivity.shared.end(token, outcome)
                    job.waiters[id]?.token = nil
                }
            }
            if case .failure(let error) = result, !(error is CancellationError) {
                WatchLog.warning("\(job.method) priority=\(job.priority) attempt=\(job.attempt) reason=\(PhoneConnection.describe(error))")
                let delays = ConnectionPolicy.readBackoff
                // An activation wait that ended without a send costs no attempt. Park outside
                // the lane, so a newly visible page can still acquire its own slot.
                let unsent: Bool
                if case PhoneError.notReachable = error { unsent = true } else { unsent = false }
                // Only a failure of the link is tried again, and "Finamp is still starting" (a cold wake, answered in
                // seconds, as `Components.swift` treats it). A refusal from the phone (logged out, its server out of
                // reach, an unexpected reply) shows at once with Retry instead of placeholders for 82 s.
                let transient: Bool
                if outcome == .connectionFailed {
                    transient = true
                } else if case PhoneError.starting = error {
                    transient = true
                } else {
                    transient = false
                }
                // Cover asks are never parked or replayed here: ArtworkStore re-asks while shown (`keep`). Nor a page on
                // screen with the phone out of reach: it shows why, offers Watch Mode, and asks again when the phone is
                // back (`PhoneUpdates`).
                if job.retry && transient && job.method != "artworks"
                    && (unsent ? job.priority != .page : job.attempt <= delays.count) {
                    let delay = unsent ? Duration.zero : delays[job.attempt - 1]
                    if !unsent { job.attempt += 1 }
                    // Backoff holds no slot. A fresh tap or another page can run straight away.
                    job.task = Task {
                        try? await Task.sleep(for: delay)
                        while !Task.isCancelled && !reachable() {
                            try? await Task.sleep(for: ConnectionPolicy.reachabilityPoll)
                        }
                        guard !Task.isCancelled else { return }
                        job.task = nil
                        schedule()
                    }
                    return
                }
            }
            jobs.removeAll { $0 === job }
            for waiter in job.waiters.values { waiter.continuation.resume(with: result) }
        }
    }
}
