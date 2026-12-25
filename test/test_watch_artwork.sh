#!/bin/bash
# Run the real cover store (ArtworkStore) under macOS Swift, with local stand-ins for the watch and the phone. Compiled
# with MainActor default isolation, as the watch target is (FinampWatch.xcconfig).
set -euo pipefail
cd "$(dirname "$0")/.."
watch="ios/FinampWatch Watch App"
{
cat <<'SWIFT'
import Foundation
import Observation
import CryptoKit

final class UIImage {
    init?(data: Data) { if data.isEmpty { return nil } }
    init() {}
}
enum BlurHash {
    static func image(_ hash: String) -> UIImage? { UIImage() }
}
struct WKInterfaceDevice {
    static func current() -> Self { Self() }
    let screenBounds = (width: CGFloat(100), height: CGFloat(100))
    let screenScale: CGFloat = 1
}
final class WatchMode {
    static let shared = WatchMode()
    var isOn = false
}
enum WatchLog {
    static var fineLogs: [String] = []
    static var warningLogs: [String] = []
    static func fine(_ message: String) { fineLogs.append(message) }
    static func warning(_ message: String) { warningLogs.append(message) }
}
enum ConnectionPolicy {
    enum Cover {
        static let batchDelay = Duration.zero
        static let askAgainEvery = Duration.milliseconds(10)
    }
}
let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
final class PhoneConnection {
    static let shared = PhoneConnection()
    struct ArtworkAsk {
        let id: String, size: Int, artworkKey: String, blurHash: String, upgrade: Bool
    }
    enum Priority { case cover, colors, background }
    typealias Reply = (covers: [String: Data], colors: [String: [String: Any]], missing: Set<String>)
    var asks: [(asks: [ArtworkAsk], colorsOnly: Bool, priority: Priority?)] = []
    var handler: (([ArtworkAsk], Bool) async throws -> Reply)?
    static func describe(_ error: Error) -> String { "\(error)" }
    func artworks(_ asks: [ArtworkAsk], colorsOnly: Bool = false, priority: Priority? = nil) async throws -> Reply {
        self.asks.append((asks, colorsOnly, priority))
        return try await handler!(asks, colorsOnly)
    }
}
SWIFT
sed -En '/^(nonisolated )?struct LibraryItem:/,/^}/p; /^struct ItemColors:/,/^}/p' "$watch/WatchModels.swift"
sed -n '/^final class ArtworkStore {/,/^}/p' "$watch/Artwork.swift" |
    sed -e 's/let url = FileManager.default.urls.*/let url = scratch/'
cat <<'SWIFT'
defer { try? FileManager.default.removeItem(at: scratch) }
let store = ArtworkStore.shared
let phone = PhoneConnection.shared
let standIn: [String: Any] = ["color": 1, "onPrimary": 2]
let finamp: [String: Any] = ["color": 3, "onPrimary": 4, "final": true]

func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<3000 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(1))
    }
    preconditionFailure("timed out waiting for condition")
}
func key(_ ask: PhoneConnection.ArtworkAsk) -> String { "\(ask.id)-\(ask.size)" }

// 1. The BlurHash preview shows until the picture comes; one ask per cover at a time; a BlurHash twin shares only
//    the colours, never the picture.
let item = LibraryItem(id: "song", name: "", subtitle: "", artworkKey: "album-tag", blurHash: "preview")
let twin = LibraryItem(id: "other", name: "", subtitle: "", artworkKey: "other-tag", blurHash: "preview")
let entry = store.displayed(item)
precondition(entry.preview != nil && entry.pictures.isEmpty)
let gate = AsyncStream<Void>.makeStream()
phone.handler = { asks, colorsOnly in
    // A plain ask gets the stand-in at once; an upgrade waits for Finamp's own (as the phone does).
    if colorsOnly {
        return ([:], Dictionary(uniqueKeysWithValues: asks.map { (key($0), $0.upgrade ? finamp : standIn) }), [])
    }
    for await _ in gate.stream { break }
    return (Dictionary(uniqueKeysWithValues: asks.map { (key($0), Data([1])) }),
            Dictionary(uniqueKeysWithValues: asks.map { (key($0), standIn) }), [])
}
precondition(!store.show(item, size: 100))
precondition(!store.show(item, size: 100))
try await waitUntil { phone.asks.contains { !$0.colorsOnly } }
gate.continuation.yield()
try await waitUntil { entry.pictures[100] != nil }
precondition(phone.asks.filter { !$0.colorsOnly && $0.asks.contains { $0.id == "song" } }.count == 1)
precondition(entry.preview == nil)
precondition(store.displayed(twin).pictures.isEmpty && store.displayed(twin).theme === entry.theme)

// 2. The picture came with stand-in colours: Finamp's own are asked for at once (an upgrade) and replace them.
try await waitUntil { entry.colorsFinal }
let upgrade = phone.asks.last { $0.colorsOnly }!
precondition(upgrade.asks.allSatisfy(\.upgrade))
precondition(store.show(item, size: 100))

// 3. A stand-in never replaces Finamp's own colours (a row or push arriving later).
store.remember(ItemColors(standIn), for: item)
precondition(entry.colorsFinal && entry.theme.current?.primary == 3)

// 4. keep: asks again while the view stays and the colours are still a stand-in; stops once they are Finamp's own.
let menu = LibraryItem(id: "shown", name: "", subtitle: "", artworkKey: "shown-tag", blurHash: "shown-hash")
var colourAsks = 0
phone.handler = { asks, colorsOnly in
    precondition(colorsOnly)
    colourAsks += 1
    return ([:], Dictionary(uniqueKeysWithValues: asks.map { (key($0), colourAsks < 3 ? standIn : finamp) }), [])
}
await store.keep(menu, size: 200, priority: .page, colorsOnly: true)
precondition(colourAsks == 3 && store.displayed(menu).colorsFinal)
let before = colourAsks
await store.keep(menu, size: 200, priority: .page, colorsOnly: true)
precondition(colourAsks == before)

// 5. No picture: the view stops asking; shown again, it asks once more.
let artist = LibraryItem(id: "artist", name: "", subtitle: "", artworkKey: "artist-1")
var pictureAsks = 0
phone.handler = { asks, colorsOnly in
    if colorsOnly { return ([:], [:], []) }
    pictureAsks += 1
    return ([:], [:], Set(asks.map(key)))
}
await store.keep(artist, size: 40)
precondition(pictureAsks == 1 && store.displayed(artist).missing.contains(40))
await store.keep(artist, size: 40)
precondition(pictureAsks == 2)

// 6. Asks made only ahead of need (the next tracks) go at the phone's background priority.
let next = LibraryItem(id: "next", name: "", subtitle: "", artworkKey: "next-tag")
phone.handler = { asks, colorsOnly in
    ([:], [:], [])
}
store.show(next, size: 300, priority: .ahead)
try await waitUntil { phone.asks.contains { $0.asks.contains { $0.id == "next" } } }
precondition(phone.asks.filter { $0.asks.contains { $0.id == "next" } }.allSatisfy { $0.priority == .background })

// 7. Watch Mode asks nothing for colours: its downloads bring them with the picture.
WatchMode.shared.isOn = true
let download = LibraryItem(id: "download", name: "", subtitle: "", artworkKey: "download-tag")
phone.handler = { asks, colorsOnly in
    precondition(!colorsOnly)
    return (Dictionary(uniqueKeysWithValues: asks.map { (key($0), Data([1])) }),
            Dictionary(uniqueKeysWithValues: asks.map { (key($0), finamp) }), [])
}
await store.keep(download, size: 100)
precondition(store.displayed(download).pictures[100] != nil && store.displayed(download).colorsFinal)
precondition(!phone.asks.contains { $0.colorsOnly && $0.asks.contains { $0.id == "download" } })
WatchMode.shared.isOn = false

print("ArtworkStore passed")
SWIFT
} | swift -default-isolation MainActor -
