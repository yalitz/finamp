#!/bin/bash
# Run the iPhone's check of the addresses it fetches for the watch (`WatchFileAccess`, WatchBridge.swift) under macOS
# Swift: only the user's own server, the endpoint and item the transfer names, and Finamp's own query keys.
set -euo pipefail
cd "$(dirname "$0")/.."
{
echo 'import Foundation'
sed -n '/^\/\/ MARK: WatchFileAccess (begin)/,/^\/\/ MARK: WatchFileAccess (end)/p' ios/Runner/WatchBridge.swift
cat <<'SWIFT'
let id = "0123456789abcdef0123456789abcdef"
let other = "fedcba9876543210fedcba9876543210"
let bases = ["https://music.example.org/jellyfin", "http://192.168.1.5:8096"]
func allows(_ text: String, _ key: String) -> Bool { WatchFileAccess.allows(URL(string: text)!, description: key, bases: bases) }
func check(_ ok: Bool, _ text: String, _ key: String, _ why: String) {
    precondition(allows(text, key) == ok, "\(why): \(text) for \(key)")
}
let track = "track:\(id):flac", cover = "cover:\(id)"

// What Finamp builds is fetched, from either address, the default port written or not.
check(true, "https://music.example.org/jellyfin/Items/\(id)/File", track, "a track's file")
check(true, "https://MUSIC.example.org:443/jellyfin/Items/\(id)/File", track, "host case and the default port")
check(true, "https://music.example.org/jellyfin/Audio/\(id)/Universal?transcodingContainer=ts&audioCodec=aac&audioBitRate=320000&maxAudioChannels=2", "track:\(id):aac", "a transcoded track")
check(true, "https://music.example.org/jellyfin/Items/\(id)/Images/Primary?format=jpg&quality=90&MaxWidth=400&MaxHeight=400", cover, "a cover")
check(true, "http://192.168.1.5:8096/Items/\(id)/File", track, "the local address")
check(true, "https://music.example.org/jellyfin/Items/\(id.uppercased())/File", track, "the item id in capitals")

// Another server, port or scheme.
check(false, "https://evil.example.com/jellyfin/Items/\(id)/File", track, "another host")
check(false, "https://music.example.org:8443/jellyfin/Items/\(id)/File", track, "another port")
check(false, "http://music.example.org/jellyfin/Items/\(id)/File", track, "http for an https server")
check(false, "http://192.168.1.5/Items/\(id)/File", track, "the local host without its port")
check(false, "ftp://music.example.org/jellyfin/Items/\(id)/File", track, "another scheme")
// Outside the base address's path.
check(false, "https://music.example.org/Items/\(id)/File", track, "without the base path")
check(false, "https://music.example.org/jellyfin2/Items/\(id)/File", track, "a look-alike base path")
check(false, "https://music.example.org/jellyfin/../Items/\(id)/File", track, "a dot-dot segment")
check(false, "https://music.example.org/jellyfin/./Items/\(id)/File", track, "a dot segment")
check(false, "https://music.example.org/jellyfin/Items%2F\(id)/File", track, "an encoded slash")
check(false, "https://music.example.org/jellyfin/%2E%2E/Items/\(id)/File", track, "encoded dots")
// Not an endpoint the watch may ask for, or not the item it names.
check(false, "https://music.example.org/jellyfin/Users/\(id)/Items", track, "another endpoint")
check(false, "https://music.example.org/jellyfin/Items/\(id)/Download", track, "a different file endpoint")
check(false, "https://music.example.org/jellyfin/Items/\(id)/Images/Primary", track, "a cover for a track")
check(false, "https://music.example.org/jellyfin/Items/\(id)/File", cover, "a file for a cover")
check(false, "https://music.example.org/jellyfin/Items/\(other)/File", track, "another item than the key names")
check(false, "https://music.example.org/jellyfin/Items/\(id)/File", "track:abc:flac", "a key without a real id")
// Query keys Finamp doesn't set, or a token.
check(false, "https://music.example.org/jellyfin/Items/\(id)/File?static=true", track, "an extra key on a file")
check(false, "https://music.example.org/jellyfin/Audio/\(id)/Universal?audioCodec=aac&UserId=x", "track:\(id):aac", "an extra key on a stream")
check(false, "https://music.example.org/jellyfin/Items/\(id)/Images/Primary?format=jpg&tag=x", cover, "an extra key on a cover")
check(false, "https://music.example.org/jellyfin/Items/\(id)/File?api_key=secret", track, "a token in the query")
check(false, "https://music.example.org/jellyfin/Items/\(id)/Images/Primary?ApiKey=secret", cover, "a token by its other name")
// User info or a fragment.
check(false, "https://user:pass@music.example.org/jellyfin/Items/\(id)/File", track, "user info")
check(false, "https://music.example.org/jellyfin/Items/\(id)/File#x", track, "a fragment")

// Redirects keep the origin, or are refused.
func same(_ a: String, _ b: String) -> Bool { WatchFileAccess.sameOrigin(URL(string: a)!, URL(string: b)!) }
precondition(same("https://music.example.org/jellyfin/Items/\(id)/File", "https://music.example.org:443/other"), "same origin")
precondition(!same("https://music.example.org/a", "https://cdn.example.net/a"), "a redirect to another host")
precondition(!same("https://music.example.org/a", "http://music.example.org/a"), "a downgrade to http")
precondition(!same("https://music.example.org/a", "https://music.example.org:8443/a"), "a redirect to another port")

print("WatchFileAccess passed")
SWIFT
} | swift -
