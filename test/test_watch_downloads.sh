#!/bin/bash
# Run the real downloads store (DownloadStore) under macOS Swift, with local stand-ins for the watch and the phone, on
# indexes written by another version of the app: none may cost a downloaded file. Compiled with MainActor default
# isolation, as the watch target is (FinampWatch.xcconfig).
set -euo pipefail
cd "$(dirname "$0")/.."
watch="ios/FinampWatch Watch App"
{
cat <<'SWIFT'
import Foundation
import Observation

enum WatchLog {
    static var warnings: [String] = []
    static func info(_ message: String) {}
    static var fines: [String] = []
    static func fine(_ message: String) { fines.append(message) }
    static func warning(_ message: String) { warnings.append(message) }
}
final class AccountStore {
    static let shared = AccountStore()
    var account: String? = "account"
}
final class WatchMode {
    static let shared = WatchMode()
    var isOn = false
    var owner: String?
    func rememberOwner(_ account: String) { if owner == nil { owner = account } }
}
enum PhoneError: Error, Equatable {
    case phone(String)
    case unexpectedReply
}
final class PhoneMessage {
    static let shared = PhoneMessage()
    var text: String?
}
final class PhoneConnection {
    static let shared = PhoneConnection()
    func request(_ method: String, _ args: [String: Any], quiet: Bool = false) async throws -> [String: Any] { [:] }
}
struct WCSession {
    static let `default` = WCSession()
    let isReachable = false
}
enum ConnectionPolicy {
    enum Download {
        static let retryAfter: [Duration] = []
        static let noDataFailAfter = Duration.seconds(60)
        static let silenceCheck = Duration.seconds(1)
        static let checkGap = Duration.seconds(1)
    }
}
// The Keychain stays untouched here.
private enum LegacyDownloadAuthorization {
    static func remove() {}
}
let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
SWIFT
sed -n '/^nonisolated enum ShortChip:/,/^}/p' "$watch/NowPlayingStore.swift"
sed -n '/^nonisolated struct JFItem:/,/^}/p' "$watch/WatchMode/WatchModeTypes.swift"
sed -n '/^enum LibraryKind:/,/^}/p' "$watch/LibraryPages.swift"
sed -n '/^final class DownloadStore {/,/^}/p; /^nonisolated extension KeyedDecodingContainer {/,/^}/p' "$watch/WatchMode/DownloadStore.swift" |
    sed -e 's/= URL.applicationSupportDirectory.appending(path: "Downloads"/= scratch.appending(path: "Downloads"/' \
        -e 's/^    private init() {/    init() {/'
cat <<'SWIFT'
defer { try? FileManager.default.removeItem(at: scratch) }
let folder = scratch.appending(path: "Downloads")
let indexFile = folder.appending(path: "index.json")
let unreadable = folder.appending(path: "index-unreadable.json")
let album = String(repeating: "a", count: 32)
let track = String(repeating: "b", count: 32)
let other = String(repeating: "c", count: 32)
let trackFile = folder.appending(path: "tracks/\(track).aac")
let coverFile = folder.appending(path: "covers/\(album)")

// A store opened on this index, with one downloaded track and its album's cover on disk.
func open(_ json: String) -> DownloadStore {
    try? FileManager.default.removeItem(at: folder)
    for sub in ["tracks", "covers"] {
        try! FileManager.default.createDirectory(at: folder.appending(path: sub), withIntermediateDirectories: true)
    }
    try! Data([1, 2, 3]).write(to: trackFile)
    try! Data([4, 5]).write(to: coverFile)
    try! Data(json.utf8).write(to: indexFile)
    return DownloadStore()
}
func filesKept() -> Bool {
    FileManager.default.fileExists(atPath: trackFile.path) && FileManager.default.fileExists(atPath: coverFile.path)
}

// 1. A later version's index: fields this version doesn't know (in the index, a collection, a track, a cover's
//    colours) are skipped, and a state it doesn't know reads as queued, not as an unreadable index.
let later = open("""
{"order": ["\(album)"], "version": 7, "sources": {"x": 1},
 "collections": {"\(album)": {"item": {"Id": "\(album)", "Name": "Album", "Type": "MusicAlbum", "Future": true},
                              "trackIDs": ["\(track)", "\(other)"], "kbps": 256, "requestedExt": "m4a", "origin": "standalone"}},
 "tracks": {"\(track)": {"item": {"Id": "\(track)", "AlbumId": "\(album)"}, "state": "done", "ext": "aac", "checksum": "x"},
            "\(other)": {"item": {"Id": "\(other)", "AlbumId": "\(album)"}, "state": "verifying", "url": "https://server/x"}},
 "covers": {"\(album)": "done"}, "colors": {"\(album)": {"color": 1, "primary": 2, "secondary": 3, "accent": 4}},
 "stopped": []}
""")
precondition(later.isDownloaded(album) && later.tracks(of: album).map(\.id) == [track])
precondition(later.fileURL(forTrack: track) == trackFile && later.hasCover(itemID: album))
precondition(later.chosenKbps(album) == 256 && later.colors(forCover: album)?.secondary == 3)
precondition(!later.hasFailed(album) && !later.isFullyDownloaded(album))
precondition(filesKept() && !FileManager.default.fileExists(atPath: unreadable.path))

// 2. An earlier version's index: only what the first downloads wrote (no covers, extensions, qualities or chips);
//    what is missing reads as empty.
let earlier = open("""
{"order": ["\(album)"],
 "collections": {"\(album)": {"item": {"Id": "\(album)", "Type": "MusicAlbum"}, "trackIDs": ["\(track)"]}},
 "tracks": {"\(track)": {"item": {"Id": "\(track)", "AlbumId": "\(album)"}, "state": "done"}}}
""")
precondition(earlier.isDownloaded(album) && earlier.isFullyDownloaded(album))
precondition(earlier.fileURL(forTrack: track) == trackFile && earlier.chosenKbps(album) == nil)
precondition(earlier.trackInfo(track).shortFeatures == nil && earlier.colors(forCover: album) == nil)
precondition(filesKept() && !FileManager.default.fileExists(atPath: unreadable.path))

// 3. An index that can't be read at all: set aside as it was, the store starts empty, and every file stays.
let damaged = "{\"order\": [\"\(album)\"], \"collections\": {"
let empty = open(damaged)
precondition(!empty.hasDownloads && filesKept())
precondition((try? String(contentsOf: unreadable, encoding: .utf8)) == damaged)
precondition(!FileManager.default.fileExists(atPath: indexFile.path))
precondition(WatchLog.warnings.contains { $0.hasPrefix("downloads: the index couldn't be read") })

// 4. A download that can't fit at its quality is refused before anything is kept or asked for.
let full = open("{}")
let huge = JFItem(id: other, runTimeTicks: Int64.max / 2)
do {
    try full.download(JFItem(id: album, type: "MusicAlbum"), tracks: [(huge, URL(string: "https://server/x")!, "m4a", nil, nil)],
                      covers: [:], colors: [:], transcoded: true, kbps: 320,
                      requireWifiForDownloads: true)
    preconditionFailure("a download larger than the free space was accepted")
} catch let error as PhoneError {
    precondition(error == .phone("This watch is full. Remove some downloads or choose a lower quality."))
}
precondition(!full.isDownloaded(album) && filesKept())

// 5. A transfer's end writes the index once, before the next transfer starts: a relaunch reads the finished track as
//    done and every unfinished one as queued (the one just started too, as `init` turns running back to queued), so nothing
//    that finished is fetched again and nothing that started is lost.
func status(_ store: DownloadStore) -> String? {
    WatchLog.fines = []
    store.logStatus("test")
    return WatchLog.fines.last
}
let six = (1...6).map { String(repeating: String($0), count: 32) }
let busy = open("{}")
try busy.download(JFItem(id: album, type: "MusicAlbum"),
                  tracks: six.map { (JFItem(id: $0), URL(string: "https://server/\($0)")!, "aac", nil, nil) },
                  covers: [:], colors: [:], transcoded: false, requireWifiForDownloads: true)
precondition(status(busy) == "downloads (test): tracks 1 queued, 5 running; covers ")
// A delivery goes through `keep`, as from WatchConnectivity: set aside, then put in place once accepted.
func deliver(_ store: DownloadStore, _ description: String, _ bytes: [UInt8], requested: String? = nil,
             account: String? = nil) {
    let sent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try! Data(bytes).write(to: sent)
    store.phoneSent(description, file: DownloadStore.keep(sent, as: description), requested: requested, account: account)
}
let firstFile = folder.appending(path: "tracks/\(six[0]).aac")
deliver(busy, "track:\(six[0]):aac", [6])
precondition(status(busy) == "downloads (test): tracks 1 done, 5 running; covers ")
precondition((try? Data(contentsOf: firstFile)) == Data([6]))
// An empty delivery is a failure, never done (failed here, as this stand-in policy allows no retries).
deliver(busy, "track:\(six[1]):aac", [])
precondition(status(busy) == "downloads (test): tracks 1 done, 1 failed, 4 running; covers ")
precondition(!FileManager.default.fileExists(atPath: folder.appending(path: "tracks/\(six[1]).aac").path))
// A late empty delivery for a finished track leaves its file as it is; nothing set aside is left behind.
deliver(busy, "track:\(six[0]):aac", [])
precondition((try? Data(contentsOf: firstFile)) == Data([6]))
// A file from an earlier request (another address: the track asked again at another quality) neither finishes nor
// fails the one asked now; the iPhone's address for it does.
deliver(busy, "track:\(six[2]):aac", [7], requested: "https://server/earlier")
busy.phoneFailed("track:\(six[2]):aac", detail: "gone", retry: false, url: "https://server/earlier")
precondition(status(busy) == "downloads (test): tracks 1 done, 1 failed, 4 running; covers ")
precondition(!FileManager.default.fileExists(atPath: folder.appending(path: "tracks/\(six[2]).aac").path))
precondition(try! FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "tracks").path)
    .allSatisfy { !$0.contains("incoming-") })
// A failure without a file, from an earlier request, changes nothing either.
busy.phoneSent("track:\(six[3]):aac", file: nil, requested: "https://server/earlier")
precondition(status(busy) == "downloads (test): tracks 1 done, 1 failed, 4 running; covers ")
let relaunched = DownloadStore()
precondition(status(relaunched) == "downloads (test): tracks 1 done, 1 failed, 4 queued; covers ")
precondition(relaunched.fileURL(forTrack: six[0]) != nil && relaunched.tracks(of: album).map(\.id) == [six[0]])

// 6. The collections, worked out once per change of the index: the same list while nothing changed, a new one after.
precondition(relaunched.collections().map(\.id) == [album] && relaunched.collections().map(\.id) == [album])
relaunched.delete(album)
precondition(relaunched.collections().isEmpty && relaunched.stats()["total"] as? Int == 0)

// 7. A finished cover keeps its file: a late or repeated delivery of it is dropped.
let pictured = open("{}")
try FileManager.default.removeItem(at: coverFile)
try pictured.download(JFItem(id: album, type: "MusicAlbum", imageTags: ["Primary": "tag"]),
                      tracks: [(JFItem(id: other), URL(string: "https://server/\(other)")!, "aac", nil, nil)],
                      covers: [album: URL(string: "https://server/cover")!], colors: [:], transcoded: false,
                      requireWifiForDownloads: true)
let albumCover = folder.appending(path: "covers/\(album)")
deliver(pictured, "cover:\(album)", [1], requested: "https://server/cover")
precondition((try? Data(contentsOf: albumCover)) == Data([1]))
deliver(pictured, "cover:\(album)", [2], requested: "https://server/older")
precondition((try? Data(contentsOf: albumCover)) == Data([1]))

// 8. A file set aside by an earlier run and never accepted goes at the next start; one just set aside stays, however
//    old the file the iPhone sent (moving a file keeps its dates).
let stale = folder.appending(path: "tracks/\(six[5]).aac.incoming-\(Int(Date().timeIntervalSince1970) - 7200)-x")
try Data([9]).write(to: stale)
let oldSent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
try Data([9]).write(to: oldSent)
try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -7200),
                                       .modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: oldSent.path)
let justKept = DownloadStore.keep(oldSent, as: "track:\(six[5]):aac")!
_ = DownloadStore()
precondition(!FileManager.default.fileExists(atPath: stale.path) && FileManager.default.fileExists(atPath: justKept.url.path))

// 9. A logout, then another account's download of the same track from the same server (the same address): the first
//    account's late failure or file neither fails nor finishes the second's.
let first = open("{}")
try first.download(JFItem(id: album, type: "MusicAlbum"),
                   tracks: [(JFItem(id: other), URL(string: "https://server/\(other)")!, "aac", nil, nil)],
                   covers: [:], colors: [:], transcoded: false, requireWifiForDownloads: true)
WatchMode.shared.owner = "second"
first.phoneFailed("track:\(other):aac", detail: "gone", retry: false, url: "https://server/\(other)", account: "account")
deliver(first, "track:\(other):aac", [3], requested: "https://server/\(other)", account: "account")
precondition(status(first)?.contains("1 done") == false && status(first)?.contains("failed") == false)
WatchMode.shared.owner = nil

print("DownloadStore passed")
SWIFT
} | swift -default-isolation MainActor -
