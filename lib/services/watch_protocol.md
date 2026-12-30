# Apple Watch ↔ phone protocol

In Remote Mode the watch app (`ios/FinampWatch Watch App/`, SwiftUI) uses the requests and pushes below. On the phone,
`WatchBridge.swift` answers native requests and relays the rest over the `com.unicornsonlsd.finamp-ios/watch` method
channel to `WatchHandler` (`watch_helper.dart`). Dart answers with Finamp's own providers and services.

**Changing a request or push:** update the watch (`PhoneConnection.swift`), the phone (`watch_helper.dart`) and this
file together. `test/watch_protocol_test.dart` fails when the three disagree on which requests and pushes exist.

**Versions:** the watch app ships inside the iPhone app and updates with it, so there is no version handshake. A watch
newer than Finamp on the iPhone gets "Update Finamp on your iPhone" for a request Finamp doesn't know; a newer Finamp
pushes keys an older watch ignores.

## Requests (watch → phone)

Sent as `sendMessage(["method": method, "args": args, "n": lastNumber])`. The reply is `{result}`, `{artworks, colors,
missing}` or `{error, code?}`.

Every request's `args` also carry `library`, the watch's own library choices (the settings are the watch's own):
`{tabs: {albums|artists|playlists|genres|tracks: {sortBy, sortOrder}}, favorites, downloaded, albumArtists}`. The phone
lists by them for that request (each tab's sort, the Favorites and Downloaded filters, Album or Performing Artists) and
never reads or writes Finamp's own library settings for the watch; a request without `library` lists by name,
ascending, unfiltered, by album artists. One exception is Finamp's: offline, its own downloads list reads its global
Downloaded setting to decide whether partly downloaded albums show. Remote `args` also carry `account` when the watch
knows the signed-in account (`user@server`, as in the `account` context value). Dart refuses a nonempty account that
differs from Finamp's with code `account`. The account never goes into Finamp's log. The envelope's `n` counts requests
handed to WatchConnectivity since launch. It is only for logs: `WatchBridge` logs a gap as requests that never arrived.
No answer depends on it.

Dart refuses requests with `loggedOut` when no one is signed in. The watch shows its login screen from the `account`
push. Requests that need Dart receive `starting` until its channel and handler are ready. The watch asks again.

`WatchBridge` answers `setSystemVolume` and `showOutputPicker` without Dart or login/account checks. It also answers
`watchFile` natively, with its own checks: `starting` until the account context exists, `loggedOut` for an empty
account, and `account` unless the request names the current signed-in account.

### Who answers (`watch/watch_features.dart`)

The core (`_coreRequests` in `watch_helper.dart`) answers playing, the queue, the library, pages and covers. Each
remaining Dart request belongs to a feature. Its part file holds a `_WatchFeature` in `_watchFeatures`. A feature can
add pushes (`follow`), now-playing fields, a `play` handler, account cleanup and state observation. Taking a registered
feature out means removing its file, its `_watchFeatures` entry, its `part` line, its imports in `watch_helper.dart`
and its rows here.

| File | Requests | Also adds |
|---|---|---|
| `watch_chips.dart` | none | follow, nowPlaying |
| `watch_fade.dart` | none | follow, nowPlaying |
| `watch_favorite.dart` | `favorite` | follow, nowPlaying, stateChanged, forgetAccount |
| `watch_genres.dart` | `genreInfo` | none |
| `watch_home.dart` | `home`, `quickAction` | none |
| `watch_output.dart` | `output` | follow |
| `watch_radio.dart` | none | follow, nowPlaying |
| `watch_watch_downloads.dart` | `watchDownload` | forgetAccount |
| `watch_queue_info.dart` | `previousTracks`, `clearNextUp` | nowPlaying |
| `watch_search.dart` | `search` | play |
| `watch_accent.dart` | none | follow |
| `watch_queue_edit.dart` | `moveInQueue`, `removeFromQueue` | none |
| `watch_add_to_queue.dart` | `addToQueue` | none |

Core support files have no `_watchFeatures` entry. Remove their direct callers before removing a file.

| File | Called by | Adds |
|---|---|---|
| `watch_downloads_info.dart` | `watch_library.dart` | Downloads counts, sizes, formats and status in `list` |
| `watch_texts.dart` | `watch_helper.dart` | Finamp's translations of the bridge's own texts (`watchTexts`) |

### Scheduling on the watch

Every request enters `PhoneConnection.Scheduler`. The watch dispatches ready requests in the order below, oldest first
within a class. Each class has its own limit on outstanding replies. WatchConnectivity delivers messages serially to
the delegate, but the bridge hands off work asynchronously so replies can overlap. The existing 40 KiB page and 48 KiB
JPEG budgets still apply to each reply.

| Priority | Slots | Work |
|---|---:|---|
| Action | 4 | Taps, playback commands, crown turns, settings changes and `watchDownload` manifests |
| Page | 3 | Visible first pages, search, queue, settings, header details and in-place refreshes |
| Cover | 1 | Visible JPEG batches |
| Colors | 1 | Visible palette batches |
| Background | 2 | Preloads, scrolling ahead, now playing, `watchFile`, next-track covers |
| Probe | 1 | A separate short health check so hung requests cannot block connection recovery |

Identical reads share one answer within the same source, queue revision where relevant, and timeout. A visible caller
can promote queued work. Leaving a page removes its wait and cancels the last caller's transport wait.
WatchConnectivity may still deliver a sent message. Changing source cancels old reads.

Only actions and visible first loads own the activity sign, through the first attempt. A cached page keeps its rows
during refresh. Missing data uses placeholders. Album and queue links open from known metadata while `item` fills the
header independently. A failed first load offers Retry after automatic retries end. Connection recovery has its own
sign. A quiet answer cannot clear a visible failure.

Remote reads retry after 2, 5, 15 and 60 seconds without reserving a slot. An expired reachability wait costs no send
and the read waits for the link. Cover asks are never replayed by the scheduler: ArtworkStore re-asks for covers while
they are on screen (`keep`). Health probes and the short volume readback have their own clock deadlines. Commands never
join or replay. Their deadline includes queue time. Play and volume coalesce newer input while one command is
outstanding. An uncertain volume can be read back and a failed press restores the phone state. A play press the phone
didn't answer is sent again, the same `seq`, until it is answered or `PlayIntent.giveUpAfter` passes; the phone applies
it once.

### Page answers

One request fills a screen.

#### Library tabs and genre lists

The first page of `list` supplies the Albums, Artists, Playlists, Tracks, Genres and Downloads tabs, and the Albums,
Tracks and Artists lists opened from a genre.

| Request | Args | Result |
|---|---|---|
| `list` | See below | `{items, hasMore, nextOffset?}` |

**`list` args:** `type`, `genreId?`, `offset`, `limit`, `letter?`, `search?`, `unplayed?`.

**`list` result:** `{items, hasMore, nextOffset?}` at offset 0. `type`: `artists`, `albums`, `playlists`, `genres`,
`tracks`, `downloads`; `letter` (`A` to `Z`, `#` for names that sort before `A`, or `*` for names that sort after `Z`:
another alphabet, listed last name first) narrows `artists`, `albums`, `playlists`, `genres`, `tracks` or `downloads`
(filtered on the phone) to the names starting with it: Finamp's letter filter, by name; for `tracks` online the
server's search for the letter, which lists those names first, in the server's order, and for `#` and `*` the list by
name from its start or its end (the server's track SortName starts with its disc and track number, so its letter
filter can't). A track's letter is that of Finamp's `nameForSorting`, without accents and punctuation:
"(What's the Story)" is under W, in Remote and in Watch Mode.

`search` narrows a library tab (or `downloads`) to matching names; `unplayed` applies Finamp's session-only Unplayed
filter to a library tab. The optional `genreId` filters the Albums, Tracks or Artists tab in the current library with
the same tab options.

- `items` holds the first page of **Row** objects described below, in display order. Count the rows received for
  the next offset, even if the watch hides a duplicate, unless the answer gives `nextOffset`.
- `hasMore` tells the watch whether to ask for another page near the end. When the 40 KB JSON budget cuts a page
  short, the unsent rows still count. Otherwise the phone uses the length of the filtered downloads or collection,
  or Jellyfin's total for online favourites. Finamp's tab provider returns only rows. Without a total, a full query
  page means there may be more, so an exact multiple of the limit can still need an empty reply.
- `nextOffset` is the next server position for online Tracks with a letter.
  Filtering after the server pages its results can leave few matches or none. A full server page still sets
  `hasMore`. The watch follows `nextOffset` even across empty matches.
  If the byte budget cuts the reply, the offset points to the first unsent match. With a letter alone
  the first server page without a match ends the list.

The watch sends its own choices in `library`, so `list` needs no settings request first. Collection, artist and
favourite lists use the same `items` and `hasMore` at every offset.

Covers stay in `artworks` because the pictures and colours have their own 48 KB bridge budget. Later pages stay
separate so the screen can open without waiting for rows the user may never scroll to.

#### Album and playlist pages

| Request | Args | Result |
|---|---|---|
| `list` | See below | `{items, hasMore, total, performerIndex?}` |

**`list` args:** `type` (`albums` or `playlists`), `parentId`, `offset: 0`, `limit`, `performerId?` (the artist whose
Appears On the album was opened from).

**`list` result:** `{items, hasMore, total}`; a playlist's rows carry `playlistEntryId` (Jellyfin's `PlaylistItemId`),
as the same track can be in it more than once.

`items` and `hasMore` describe the first track rows as above. `total` counts the entire track list before paging. A
page's own download button shows this watch's downloads (`DownloadStore` on the watch), not this answer.
`performerIndex` is the place in the entire track list of the first track `performerId` is an artist of, absent when
there is none; the watch scrolls to it once.

#### Favorite Tracks, Favorite Albums and Favorite Artists

| Request | Args | Result |
|---|---|---|
| `list` | See below | `{items, hasMore, total?}` |

**`list` args:** `type` (`favorites`, `favoriteAlbums` or `favoriteArtists`), `parentId?`, `offset: 0`, `limit`.

`items` holds tracks, albums or artists respectively. `hasMore` belongs to that list. `total` counts all matching
items. The favourite type selects the list even when Favorite Tracks supplies its own name as the parent. There is no
parent download or server deletion. Jellyfin returns the count with the rows. Offline, a missing favourites index
leaves the count unknown.

All three favourite lists can show a known count with the first rows, even across many pages.

#### Artist page

| Request | Args | Result |
|---|---|---|
| `artistPage` | `id` | `{albumPage, appearsOnPage, tracks, albums, sections, genreItems, favorite?}` |

- `albumPage` and `appearsOnPage` each hold `{items, hasMore}`. The first lists albums credited to this album
  artist. The second lists albums they perform on, excluding the first set. Each gets half of the 40 KB JSON
  budget left after the header. Each advances by its own number of rows.
- `tracks` and `albums` are whole counts. Only album-artist albums count toward `albums`. `sections` orders
  `albums` and `appearsOn` as Finamp does. Empty sections have no heading.
- `genreItems` lists the artist's ordered
  `{id, name}` pairs.

One artist-album lookup supplies the count, the first section and the exclusions for the second. Tracks and both album
lookups run together.

**What stays separate on these pages.** Pictures and colours use the separate 48 KB `artworks` budget. Scrolling asks
for more rows only when needed. For either artist section use `parentId` equal to the artist ID and `type` equal to
`artists` or `appearsOn` respectively. The first page's header stays in place.

### Single requests

Each asks for one thing or performs one action. Scrolling asks only for the next rows.

| Request | Args | Result |
|---|---|---|
| `list` | See below | `{items, hasMore, nextOffset?}` |
| `home` | — | `{recent, newAlbums, actions: [{index, title, action}]}` |
| `search` | `query` | Six lists, up to 5 each; see below |
| `play` | See below | `true`; see below |
| `genreInfo` | `id` | `{tracks, albums, artists}` |
| `item` | `id` | One Row; see below |
| `favorite` | `id`, `favorite` | bool; see below |
| `control` | `action`, `id?` | `true` |
| `setPlaying` | See below | `{seq, state}`; see below |
| `nowPlaying` | — | the now-playing dict (below) |
| `queue` | `offset?` | Up to 30 queue rows; see below |
| `watchDownload` | See below | Download page; see below |
| `watchFile` | See below | `"started"`; see below |
| `previousTracks` | — | Up to 30 queue rows; see below |
| `clearNextUp` | — | `true`, once Finamp's Next Up is empty (its queue page's "Clear Next Up") |
| `moveInQueue` | `id`, `to` | `true`, or `gone`; see below |
| `removeFromQueue` | `id` | `true`, or `gone`; see below |
| `addToQueue` | `id` | `true` |
| `quickAction` | `index`, `action` | `true` (refused if Finamp's list changed) |
| `output` | — | `{route, routeType, volume}` |
| `setVolume` | `volume` 0…1 | `true` |
| `setSystemVolume` | `volume` 0…1 | the hidden `MPVolumeView` slider's accepted value; see below |
| `seek` | `position`, `queueEntryId` | `true` or `false`; see below |
| `showOutputPicker` | — | `"shown"`, `"pending"` (shown once Finamp is in front, within two minutes) or `"unavailable"` (iOS gave no picker button) (answered by `WatchBridge`, not Flutter) |
| `artworks` | `items` (see below) | `{artworks, colors, missing}`; see below |

**`list` args:** `type`, `parentId?`, `genreId?`, `offset > 0`, `limit`, `letter?`, `search?`, `unplayed?`.

**`list` result:** `{items, hasMore, nextOffset?}` for the next page, under the same budget.

**`search` result:** `{artists, performingArtists, albums, playlists, tracks, genres}`, 5 each; `artists` are album
artists, `performingArtists` the artists credited only on tracks; `genres` as the Genres tab; `tracks` those whose name
matches, then the found artists' tracks as Finamp plays an artist (`getArtistTracksProvider`); `play` with `search`
plays the same list.

**`play` args:** `type`, `parentId?`, `startId?`, `playlistEntryId?` (the tapped playlist entry, found before
`startId`), `shuffle`; `item` + `id` and `albumShuffle?` for New Queue from the item menu; `tracks` and `favorites` +
`index`, `startId` (`tracks` + `genreId?`, `letter?`, `search?`, `unplayed?`, as `list`); `search` + `query`;
`downloads` + `startId` (the tracks downloaded on their own).

**`play` result:** `true`, once the new queue plays, or as soon as Finamp starts fading the old track out (the watch
then shows that fade). With a tapped entry in a list longer than Finamp's player queue limit, the phone
selects a window containing that entry and corrects its starting index. With shuffle it keeps the tapped entry and
chooses the rest at random from the whole list. Without a tapped entry Finamp handles the limit itself.

**`genreInfo` result:** `{tracks, albums, artists}`: the genre page's three counts in the current library and its
playback choices.

**`item` result:** One row as in `list`. A track also has `artists`, `album` and `albumId` (its header chips, its album
chip).

**`favorite` result:** Finamp's state right away (bool; the server's answer follows in now playing), or an error while
offline. Only the playing track's heart (Playback).

**`control` args:** `action`: `next`, `previous`, or `skipTo` + `id` (a row's `entryId` from `queue` or
`previousTracks`); `toggleLoop` (not while radio is on), `togglePlaybackOrder` and `toggleRadio`, the queue page's
buttons; also `pause` and `play`, which `WatchBridge` itself uses around a phone call taken on another device (only
with a watch paired).

**`setPlaying` args:** `playing`, `launch` (when the watch app started, s), `seq` (press number in that launch),
`queueEntryId` (the entry the press targets).

**`setPlaying` result:** `{seq, state}` once the press has settled (0.1–0.6 s): the watch's play button, as the state
chosen; dropped if another queue entry plays; applied with Finamp's toggle only when Finamp isn't already heading
there, and given again while a fade runs the wrong way (Finamp's fade loop can undo a press made during a fade); a
press older than one received (lower `seq`, or an earlier `launch`) is ignored, and the same press again is answered
once the first has settled; `state` is the now-playing dict (the no-track one too); now playing echoes the newest
settled press as `watchPress`.

**`queue` result:** up to 30 upcoming rows after `offset` (0 when absent). Each row has `id`, `entryId`, `name`,
`subtitle`, `duration`, `artworkKey` and `blurHash`. It can also carry `coverMenu`, `onDevice` and `favorite`. A skip
uses the queue entry's `entryId`.

**`watchDownload` args:** `id`, `transcode`, `kbps?`, `offer?`, `offset`.

**`watchDownload` result** (item fields are in Download item schema below): `{offer, requireWifiForDownloads,
collection, tracks: [{item, url, extension, features, shortFeatures}], covers, colors, total, next}`. The page carries no login: the watch never holds the server's request headers.
Start at zero and follow `next` until null (absent over WatchConnectivity). Each page uses the list reply budget and
contains at least one remaining track. Sync starts without an offer and echoes the first page’s offer to keep its
profile (this watch asks no transcoding question). `kbps` (the watch's choice: 320, 256, 128 or 64) transcodes in
Finamp's download codec when the watch can play it at a bitrate (AAC, MP3), else in AAC; `transcode` without `kbps`
uses Finamp's download profile, in AAC instead of Opus. The final page’s Wi-Fi requirement applies to audio and
artwork
tasks.

**`watchFile` args:** `key` (`track:<id>:<extension>` or `cover:<id>`), `url`, `wifiOnly`, `account`.

**`watchFile` result:** `"started"` (refused with `account` unless Finamp is signed in to that account now, and with
`refused` for an address outside the user's server), answered on the iPhone (`WatchBridge`). The bridge asks Flutter
for the server's addresses and request headers (`watchFileAccess`, the bridge's own call), fetches only that server's
file or cover for the item the key names (`WatchFileAccess`; a redirect to another origin is refused), adds the headers
itself (Authorization plus custom headers; an absent or empty Authorization refuses the file), fetches over its own
network (Finamp's "Wi-Fi only" applied there) and sends it with WatchConnectivity's `transferFile` (metadata
`watchFile`: the key), so the watch needs no network connection of its own. The iPhone can use its VPN or home network.
While it moves, the iPhone sends `{watchFileProgress: key}` at most every 10 s; a file it can't fetch or send arrives
as user info `{watchFile: key, failed: reason, retry}` (`retry`: tried again silently). After 60 s of counted silence,
either side marks the download failed. The watch counts silence only while reachable, capping each check's elapsed time
to discount suspension. The bridge discounts suspension and time out of reach for files already in WatchConnectivity
transfer; server fetches still count silence while the watch is unreachable.

**`previousTracks` result:** up to 30 rows like `queue`'s: the latest tracks already played, in Finamp's order (the
first one played first, the last one played last, next to the playing track; Finamp's "Previous Tracks"); `skipTo` with
one's `entryId` goes back to it.

**`moveInQueue` args:** `id` (a row's `entryId`), `to`.

**`moveInQueue` result:** `true` once Finamp moves the entry to place `to` among its own section's tracks (Next Up, or
the queue after it; 0 is the section's first), as its queue page's drag handle does; refused (`gone`) when the entry is
no longer queued.

**`removeFromQueue` args:** `id` (a row's `entryId`).

**`removeFromQueue` result:** `true` once Finamp removes the entry from Next Up or the queue, as a swipe on its queue
page's row does; refused (`gone`) when the entry is no longer queued.

**`addToQueue` args:** `id` (a track's).

**`addToQueue` result:** `true` once Finamp adds the track to the end of its queue, as its Add to Queue does (the
watch's track menu).

**`seek` args:** `position` (seconds), `queueEntryId`.

**`seek` result:** `true`; `false`, not seeking, when that queue entry is no longer playing.

**`artworks` args:** `items: [{id, size, artworkKey?, blurHash?, colorsOnly?, upgrade?}]`.

**`artworks` result:** `{artworks, colors, missing}` keyed by `<id>-<size>`. The first two are maps of JPEGs and cover
colours respectively; `missing` is a list of keys.

`setSystemVolume` is answered by `WatchBridge`, without Flutter. It clamps the requested volume to 0…1 and
returns the
hidden slider's accepted value. If no slider exists, it returns `AVAudioSession.outputVolume`. The slider reply
acknowledges the command; observed system volume arrives separately through `systemVolume`.

#### Download item schema

`watchDownload.collection` and each `tracks[].item` use `_watchDownloadItem`, not the lower-case **Row** schema. They
keep Jellyfin's field names. Null fields are omitted:

- Identity: `Id`, `Name`, `Type`.
- Album and artists: `Album`, `AlbumId`, `AlbumArtist`, `AlbumArtists`, `Artists`, `ArtistItems`.
- Timing and counts: `RunTimeTicks`, `ProductionYear`, `PremiereDate`, `DateCreated`, `ChildCount`.
- Images: `ImageTags`, `ImageBlurHashes`, `AlbumPrimaryImageTag`, `ParentPrimaryImageItemId`,
  `ParentPrimaryImageTag`.
- Ordering and genres: `IndexNumber`, `ParentIndexNumber`, `PlaylistItemId`, `GenreItems`.
- `SortName` is present only when Finamp's sorting name is non-null and differs from `Name`. For tracks this is
  the accent-free, lower-case name with punctuation replaced by spaces, from `BaseItemDto.nameForSorting`.
- `UserData`, when present, contains only non-null `IsFavorite`, `Played` and `PlayCount`.

`AlbumArtists`, `ArtistItems` and `GenreItems` contain `{Id, Name?}` entries; null entry fields are omitted. `Artists`
holds names. `ImageTags` maps image types to tags; `ImageBlurHashes` maps image types to tag/hash maps. `covers` maps
image IDs to URLs. `colors` maps image IDs to ARGB palettes, including the reserved fields below.

`artworks` requests carry the picture's own identity (`artworkKey` — `<imageId>-<tag>`, `artist-<id>`, or
`first-<playlistId>` for a coverless playlist — and `blurHash`) from the row so the phone never resolves covers or
palettes through a cached item copy (`_sentItems`) that another push can overwrite. A playlist without a picture
borrows its first track's cover and BlurHash by playlist ID. Flutter returns the file path as soon as it is ready.
`WatchBridge` scales that file to a JPEG. A picture key in neither `artworks` nor `missing` is deferred for another
picture batch, for example when it exceeds the remaining JPEG budget.

**Colours: one source, got as Playback gets it.** The only final colours are Finamp's own full-quality theme of the
cover, got exactly as the playing track's (`_followPlayingCover`): the real item (Finamp's own lookup by id, never a
copy kept for another answer), Finamp's theme request `WatchDarkTheme(ThemeInfo(item, useLargeImage: true))` kept open
until Finamp delivers it, with no deadline, and the colours pushed to the watch the moment they come (`coverColors`,
the last 40). Finamp also stores the theme by BlurHash (`CachedThemes`), so later asks read it at once. Final colours
carry `final: true`. Until they exist, the BlurHash's palette stands in (no mark), like the blurred picture; it is
never the end state, and never replaces final colours on either device.

The phone keeps one pair per image key: file lookups by size (kept 30 seconds after success, released at once after a
failure) and the colours, shared by BlurHash. A picture goes as soon as its file is ready, with the best colours known
(without `final` while they aren't Finamp's own). `colorsOnly: true` answers at once with the best known and starts
following the cover (`upgrade: true`: the watch holds a stand-in). List rows carry the best known colours, including
final ones. The watch asks colours for the covers it shows. A watch download always carries its covers' colours, with
no time limit: Finamp's own theme, else (none, or stalled for 15 seconds) the same theme made on the CPU, else, for a
picture that can't be read, Finamp's default theme. A page whose answer is late is asked again and joins the work still
running.

**Watch: one entry per cover**, kept in memory and in one `.pair` file: the JPEG sizes and the colours. Each part says
whether it still needs an update: the picture until the cover's own arrives (the BlurHash preview stands in; other
sizes show meanwhile), the colours until they are `final`. Different image keys with the same BlurHash share the
colours, never JPEGs. Asking works as Playback's cover does: a view showing a cover asks once, and asks again every 10
seconds while it stays on screen and its entry still needs an update (`ArtworkStore.keep`); nothing is asked for covers
no view shows. A picture the phone has none of stops the asking until the cover is shown again. Pictures and colours go
in two lanes side by side, most urgent first (Playback's cover, then covers on screen, then the next tracks ahead of
need, at the scheduler's background priority). Cover traffic is quiet: it never turns the activity sign or marks the
link failed.

Menu playback uses Finamp's item slices for tracks, albums, artists and playlists. Only collections can shuffle tracks.
`albumShuffle: true` selects Finamp's grouped album shuffle for artists. Offline, a track needs its downloaded file and
a collection needs playable downloaded tracks.

**Row:** `{id, name, subtitle, artistId, artworkKey, blurHash, coverMenu?, duration, year, releaseDate, trackCount,
downloaded, downloadLocked?, onDevice?, favorite?, playlistEntryId?, kind, artists?, genreItems?}`. `coverMenu` carries
the cover's colours: `color` (its theme primary, readable on black) and `onPrimary`, plus `coverPrimary` and
`coverSecondary` for the queue bar and the playing track's row, and `final: true` when they are Finamp's own
full-quality theme. The palette also sends `background`, `surface` and `onSurface`. These fields are reserved; the
watch does not render them. Album and artist rows, artist details and track details carry `genreItems` (an ordered list
of `{id, name}` pairs). `onDevice` marks a track whose file Finamp keeps on the iPhone (Finamp's SD-card mark).

**Downloads tab:** `list` with `downloads` carries `stats: {total, tracks, images}` on its first page (Finamp's
Downloads screen counts), and each row its `downloadSize` (bytes), `downloadFormat` (`AAC@256`, or the original file's
container) `downloading: true` while it is still downloading or queued, and `downloadFailed: true` when it failed (the
row says so in place of its size). With `onWatch` the watch answers it from its own downloads, with the same fields.

**Now playing:** `{hasTrack, id, queueEntryId, title, artist, artworkKey, blurHash, artists, features, duration,
position, updatedAt, speed, playing, advancing, loop, shuffled, radio, radioMode, radioAvailable, queueNextUp,
queueRest, queueSource, queueSourceId?, queueSourceType?, queueIndex, queueCount, queueRemaining, favorite, upNext,
queueEntryIds, queueRevision, previousEntryIds,
coverMenu?, shortFeatures, fadeIn, fadeOut, fade?, watchPress?, phoneSession, rev}`; `features` holds
the player's feature chips as Finamp's player shows them (the user's chip settings, in their order; `E` for explicit,
empty with chips turned off); `upNext` holds the next two tracks' `{id, artworkKey, blurHash?, coverMenu?}` so the
watch can load their covers ahead; `queueEntryIds` the queue entries the `queue` request lists, so the queue sheet
reloads when they change, and `queueRevision` counts Finamp's queue changes, so it also reloads after a change past
those entries; `previousEntryIds` the previous tracks' entries the `previousTracks` request lists, so an
open Previous Tracks reloads when they change (Watch Mode sends none).
The watch counts `position` on from `updatedAt` only while `advancing` (playing and not
loading or buffering), so its time stops with the phone's when a track can't load; `playing` still sets the play/pause
button. `loop` (`none` \| `one` \| `all`), `shuffled`, `radio` and `radioAvailable` (radio is on and can run for this
queue) drive the queue's buttons; the `toggle…` actions cycle them as Finamp's queue does, and `toggleLoop` does
nothing while radio is on. `radioMode` (Finamp's mode name) gives the radio button its icon while radio is on.
`queueNextUp` and `queueRest` count Finamp's Next Up and the queue after it: the queue page lists the first ten of each
(`queue`, with `offset` = `queueNextUp` for the second) and says how many more. `queueSource` (Finamp's name for where
the queue plays from, without the "(from …)" song), `queueIndex`, `queueCount` and `queueRemaining` (seconds of the
tracks after the playing one) are the queue page's header, as Finamp's queue shows them. `queueSourceId` and
`queueSourceType` (`albums`, `playlists`, `artists` or `genres`) come with it when the source is one of these, so the watch can
open its page as Finamp's queue does. All Tracks (including Shuffle All) sends `queueSourceType` = `allTracks` without
`queueSourceId` and opens the Tracks tab. `coverMenu` is that cover's colours (as rows send them), once the cover is
analysed: the watch keeps them per cover and uses Finamp's grey until they come, as Finamp does; all the cover colours
are the ones Finamp's *dark* theme makes for that cover, whatever theme the phone itself is in, because the watch is
always dark; `shortFeatures` is the watch's short chips as a list in the order the user set Finamp's chips, each only
while its chip is on: `{type: explicit}`, `{type: plays, text}` (Finamp's play count text), `{type: mode, mode: local
\| transcoding \| direct}`, `{type: format, codec?, kbps?}`. `fadeIn` and `fadeOut` are Finamp's fade times (seconds, 0
when off). `fade` is there only while Finamp fades the music for a play or pause: `{direction: in | out, from, at}`,
the volume (0–1) it started or turned at and when (phone clock, seconds): sent when it starts, turns (a press
during a
fade turns it) or ends; the watch draws the rest (the fade is a straight line). From these the watch draws Finamp's
fade ring round its play button, and shows play during a fade-out (the player still plays until it ends). `watchPress`
`{launch, seq}` is the newest `setPlaying` settled (applied, refused or dropped): the watch keeps showing its own press
until an update echoes it or the press's answer arrives. A fade's end is the `fade` key gone. While the watch starts a
new queue, now playing keeps describing the outgoing track (its fade-out included) until the new queue is in. The
no-track dict is short: `{hasTrack: false, playing, advancing, position, updatedAt, phoneSession, rev}`. `phoneSession`
(one Finamp launch) and `rev` (counting up with every now playing built, the no-track one too) order them however they
arrive: the watch drops one whose `rev` isn't above the newest taken from the same `phoneSession`; across sessions it
goes by `updatedAt`.

## Pushes (phone → watch)

Sent live while the watch app is reachable. The bridge keeps the latest values in memory and batches application
context updates on a 3 s timer while reachable. It flushes context at once when unreachable, on live failure or
timeout, and before suspension or closure. Delivered context can lag current state.

Each live message holds the values changed since the last send, or all values when reachability returns. The watch
confirms with an empty reply. The gate also reopens on an error or after 15 s without confirmation, so newer updates
can proceed. A failed message is not replayed; application context backs up its values.

The bridge includes the phone time in seconds alongside `account`, `offline`, `listOptions` and `favorites` as
`accountAt`, `offlineAt`, `listOptionsAt` and `favoritesAt`. A later context keeps the original times. The watch
accepts the newest value for each.

| Push | Value |
|---|---|
| `nowPlaying` | the now-playing dict |
| `account` | `user-id@server-id`, or empty when logged out |
| `offline` | Finamp's Offline Mode |
| `listOptions` | Downloads visibility; see below |
| `volume` | Finamp's own volume, 0…1 |
| `accent` | Accent settings, Enable Vibration and dark palette; see below |
| `favorites` | Up to 200 changed favourites; see below |
| `systemVolume` | the iPhone's system volume, 0…1 (pushed by `WatchBridge` from `AVAudioSession.outputVolume`) |
| `airPlay` | whether playback goes to AirPlay |
| `outputRoute` | `{route, routeType}`, as in `output`, on every audio route change (the Output sheet follows it) |
| `coverColors` | Up to 40 final cover palettes; see below |

**`listOptions`:** `{showDownloadsWithUnknownLibrary}`: of Finamp's library settings, the one the watch follows (it
decides which downloads Finamp has), sent when it changes and when the watch connects. The watch keeps its own sort and
filters (`library`); Watch Mode sends its own options under the same name.

**`accent`:** Finamp's accent: `{useMonochromeIcon, enableVibration, usesCustomAccent, accentColor?, dark: {primary,
onPrimary, primaryContainer, onPrimaryContainer, surface, onSurface, onSurfaceVariant}}` (ARGB; `accentColor` is the
chosen accent, absent for Finamp's default); the watch draws with it when its Accent Colors switch is on, its logo
follows `useMonochromeIcon`, and its haptics follow Finamp's Enable Vibration (`enableVibration`, kept for Watch Mode).

**`favorites`:** `{id: true\|false}` for the last 200 items whose favourite Finamp changed (on the phone, from the
watch's `favorite`, or the server's answer), newest last: every card, Home tile and page header on the watch shows it
over its row's `favorite` (`FavoriteState`); empty after an account change.

**`coverColors`:** `{artworkKey: colours}` for the last 40 covers whose Finamp's own full-quality theme arrived
(`color`, `onPrimary`, `coverPrimary`, `coverSecondary`, reserved `background`, `surface`, `onSurface`, `final: true`,
and the cover's `blurHash`): followed as the playing cover's is and pushed the moment Finamp has it; empty after an
account change.

## Flutter ↔ iOS (same channel)

Flutter → iOS: the pushes above except native `systemVolume`, plus `watchState` (is a watch app installed) and
`watchTexts {key: text}` (Finamp's translations of the texts the bridge writes itself, sent at setup, on a locale
change and on resume; the bridge falls back to English until they arrive). iOS →
Flutter: every watch request except `showOutputPicker`, `setSystemVolume` and `watchFile` (the bridge answers them),
`watchState {available}` when the watch app appears or goes away, and `watchLog {lines}` with the watch's log lines.
