#!/bin/bash
# Run the watch scheduler against a controllable link, with the real policy and activity state.
set -euo pipefail
cd "$(dirname "$0")/.."
watch="ios/FinampWatch Watch App"
{
cat <<'SWIFT'
import Foundation
import Observation
enum PhoneError: Error { case noAnswer, notReachable, expired, serverUnreachable, starting, phone(String) }
enum WatchLog {
    static var lines: [String] = []
    static func warning(_ message: String) { lines.append(message) }
}
final class PhoneConnection {
    // As the real one: the phone answered with an error of its own, or the link failed.
    static func outcome(of error: Error) -> PhoneActivity.Outcome {
        switch error {
        case PhoneError.phone, PhoneError.serverUnreachable, PhoneError.starting: .answered
        default: .connectionFailed
        }
    }
    static func describe(_ error: Error) -> String { "timeout" }
}
var pauses: [Duration] = []
SWIFT
cat "$watch/ConnectionPolicy.swift"
sed -n '/^final class PhoneActivity {/,/^}/p' "$watch/PhoneActions.swift" | sed 's/@ObservationIgnored //g'
sed 's/^import Foundation$//; s/try? await Task.sleep(for: delay)/pauses.append(delay)/' "$watch/RequestScheduler.swift"
cat <<'SWIFT'
typealias Priority = PhoneConnection.Priority
let context = PhoneConnection.Scheduler.Context(source: 0, local: false, probe: false, timeout: .seconds(30), queue: [])
var online = true
let scheduler = PhoneConnection.Scheduler { online }
var sent: [String] = []
var blocked = true
func submit(_ name: String, _ priority: Priority, hold: Bool = false) -> Task<Void, Error> {
    Task { @MainActor in
        let reply = try await scheduler.run(name, ["id": 1], context: context, priority: priority) {
            sent.append(name)
            while hold && blocked { try await Task.sleep(for: .milliseconds(1)) }
            return ["name": name]
        }
        precondition(reply["name"] as? String == name)
    }
}
func waitUntil(_ done: () -> Bool) async throws {
    for _ in 0..<2000 {
        if done() { return }
        try await Task.sleep(for: .milliseconds(1))
    }
    fatalError("timeout: \(sent)")
}
let order: [Priority] = [.action, .page, .cover, .colors, .background]
let tasks = order.reversed().map { submit(String(describing: $0), $0) }
for task in tasks { try await task.value }
precondition(sent == order.map { String(describing: $0) })

sent = []
let first = submit("one", .cover, hold: true)
let second = submit("two", .cover, hold: true)
let preload = submit("queue", .background, hold: true)
try await waitUntil { sent.count >= 2 }
let page = submit("queue", .page)
try await submit("control", .action).value
try await waitUntil { PhoneActivity.shared.state == .waiting }
precondition(sent == ["one", "queue", "control"])
page.cancel()
do { try await page.value; fatalError() } catch is CancellationError {}
precondition(PhoneActivity.shared.state == .idle)
blocked = false
for task in [first, second, preload] { try await task.value }
precondition(sent == ["one", "queue", "control", "two"])
precondition(PhoneActivity.shared.state == .idle)

// Saturated actions cannot swallow a later command's clock deadline or join identical taps.
blocked = true
let taps = (0..<Priority.action.limit).map { _ in submit("skip", .action, hold: true) }
try await waitUntil { sent.filter { $0 == "skip" }.count == taps.count }
do {
    _ = try await scheduler.run("skip", [:], context: context, priority: .action,
                                deadline: .now + .milliseconds(15)) { fatalError("expired send") }
    fatalError()
} catch PhoneError.expired {}
blocked = false
for tap in taps { try await tap.value }
WatchLog.lines = []

// Watch Mode coming on ends the commands still on their way to the phone at once, with the CancellationError a
// cancelled page gets and no failure shown, and the watch's own command takes their lane.
blocked = true
sent = []
let remote = (0..<Priority.action.limit).map { _ in submit("skip", .action, hold: true) }
try await waitUntil { sent.count == remote.count }
let onWatch = PhoneConnection.Scheduler.Context(source: 1, local: true, probe: false, timeout: .seconds(30), queue: [])
let own = Task { @MainActor in
    try await scheduler.run("next", [:], context: onWatch, priority: .action) {
        sent.append("next")
        return [:]
    }
}
try await Task.sleep(for: .milliseconds(20))
precondition(!sent.contains("next"))
scheduler.cancelRemote()
for tap in remote {
    do { try await tap.value; fatalError("a command to the phone outlived the switch") } catch is CancellationError {}
}
_ = try await own.value
precondition(sent.last == "next" && PhoneActivity.shared.state == .idle && WatchLog.lines.isEmpty)
blocked = false

// An unsent read parks until reachable. Leaving the page cancels it without a second send.
online = false
var parked = 0
let offline = Task { @MainActor in
    try await scheduler.run("home", [:], context: context, priority: .background) {
        parked += 1
        throw PhoneError.notReachable
    }
}
try await waitUntil { pauses.count == 1 }
precondition(pauses == [.zero] && PhoneActivity.shared.state == .idle)
offline.cancel()
do { _ = try await offline.value; fatalError() } catch is CancellationError {}
online = true
pauses = []
WatchLog.lines = []

var count = 0
let failing = Task { @MainActor in
    try await scheduler.run("list", [:], context: context, priority: .page) {
        count += 1
        if count == 1 { online = false }
        throw PhoneError.noAnswer
    }
}
try await waitUntil { !pauses.isEmpty }
try await Task.sleep(for: .milliseconds(150))
precondition(count == 1 && PhoneActivity.shared.state == .failed)
online = true
do { _ = try await failing.value; fatalError() } catch PhoneError.noAnswer {}
precondition(count == 5 && pauses == [.seconds(2), .seconds(5), .seconds(15), .seconds(60)])
precondition(WatchLog.lines.count == 5 && WatchLog.lines.last == "list priority=page attempt=5 reason=timeout")

precondition(ConnectionPolicy.priority("nowPlaying") == .background)
for name in ["control", "play", "setVolume", "setPlaying", "unknown"] {
    let priority = ConnectionPolicy.priority(name)
    precondition(priority == .action)
    do {
        _ = try await scheduler.run(name, [:], context: context, priority: priority) {
            count += 1
            throw PhoneError.noAnswer
        }
        fatalError()
    } catch PhoneError.noAnswer {}
}
precondition(count == 10 && pauses.count == 4 && parked == 1)

// The phone's own refusal and an unreachable server fail at once; "still starting" passes, so it is tried again.
for refusal in [PhoneError.phone("loggedOut"), PhoneError.serverUnreachable] {
    var tries = 0
    pauses = []
    do {
        _ = try await scheduler.run("list", ["refusal": 1], context: context, priority: .page) {
            tries += 1
            throw refusal
        }
        fatalError()
    } catch {}
    precondition(tries == 1 && pauses.isEmpty)
}
var starting = 0
pauses = []
_ = try await scheduler.run("list", ["starting": 1], context: context, priority: .page) {
    starting += 1
    if starting == 1 { throw PhoneError.starting }
    return [:]
}
precondition(starting == 2 && pauses.count == 1)

// A download's file is asked in the background, by the clock (its own retries, none of the scheduler's).
precondition(ConnectionPolicy.priority("watchFile") == .background)
if case .clock = ConnectionPolicy.patience("watchFile", priority: .background) {} else { fatalError("watchFile patience") }
// A page on screen isn't parked: out of reach ends it, so it can say so and offer Watch Mode.
var pageAsks = 0
do {
    _ = try await scheduler.run("list", ["type": "unreachable"], context: context, priority: .page) {
        pageAsks += 1
        throw PhoneError.notReachable
    }
    preconditionFailure("a page read waited for the phone")
} catch PhoneError.notReachable { precondition(pageAsks == 1) }
print("PhoneConnection scheduler passed")
SWIFT
} | swift -default-isolation MainActor -
