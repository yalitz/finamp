import CryptoKit
import SwiftUI
import WatchKit

// Covers and their colours, kept as one entry per cover: its pictures by size and its colours, in memory and on disk.
// Each part says whether it still needs an update: the picture until the cover's own arrives (its BlurHash preview
// stands in), the colours until they are Finamp's own full-quality theme of the cover, the one Playback gets
// (`ItemColors.fromHash`: anything else is a stand-in). Pages never wait: they draw what the entry has and change in
// place as it improves.
// Asking works as Playback's cover does: a view that shows a cover asks once, and asks again while
// it stays on screen and its entry still needs an update (`keep`, every `ConnectionPolicy.Cover.askAgainEvery`). Nothing
// is asked for covers no view shows. Pictures and colours go in two lanes side by side, the most urgent first. Watch
// Mode asks its own downloads, which bring both parts with the picture.
final class ArtworkStore {
    static let shared = ArtworkStore()

    private static let batchLimit = 10
    private static let memoryCountLimit = 80
    private nonisolated static let diskLimitBytes = 40 * 1024 * 1024
    private nonisolated static let diskTrimTargetBytes = 30 * 1024 * 1024

    // Different image IDs may have the same theme (`lib/services/theme_provider.dart`,
    // `FinampThemeFromImage._getImageTheme`).
    // Share only this half. A BlurHash collision must never substitute another JPEG.
    @Observable
    final class Theme {
        var colors: ItemColors?

        var current: ItemColors? { colors }

        // Finamp's own colours are never replaced by a stand-in.
        func accept(_ incoming: ItemColors?, replaceEqual: Bool = false) {
            guard let incoming else { return }
            let best = replaceEqual ? ItemColors.best(incoming, current) : ItemColors.best(current, incoming)
            guard best != current else { return }
            colors = best
        }
    }

    @Observable
    final class Entry {
        let key: String
        var theme = Theme()
        var preview: UIImage?
        var pictures: [Int: UIImage] = [:]
        // Sizes the phone had no picture for while shown (an artist without a photo); asked again when shown again.
        var missing = Set<Int>()
        @ObservationIgnored var hash = ""
        @ObservationIgnored var files: [String: Data] = [:]
        @ObservationIgnored var restored = false
        @ObservationIgnored var askingPicture = Set<Int>()
        @ObservationIgnored var askingColors = false
        @ObservationIgnored var triedPreview = false

        init(_ key: String) { self.key = key }

        func image(_ size: Int) -> UIImage? {
            pictures[size] ?? pictures.max(by: { $0.key < $1.key })?.value ?? preview
        }

        // The colours are Finamp's own: nothing left to ask for them.
        var colorsFinal: Bool { theme.current?.fromHash == false }
    }

    // How soon an ask is needed; the most urgent goes first, equal ones in the order asked.
    enum Priority: Int {
        case ahead = 0  // ahead of need: the next tracks' covers
        case page = 1     // a cover on screen
    }

    private struct Request {
        let entry: Entry
        let local: Bool
        let artworkKey: String
        let id: String
        let size: Int
        let generation: Int
        let blurHash: String
        var priority = Priority.page
        // Colours: the watch holds a stand-in, so the phone waits for Finamp's own theme before answering.
        var upgrade = false
        var replyKey: String { "\(id)-\(size)" }
        var ask: PhoneConnection.ArtworkAsk {
            PhoneConnection.ArtworkAsk(id: id, size: size, artworkKey: artworkKey, blurHash: blurHash, upgrade: upgrade)
        }
    }

    private let memory: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = memoryCountLimit
        return cache
    }()
    // Visible views and requests retain their entry even if NSCache evicts it.
    private let live = NSMapTable<NSString, Entry>.strongToWeakObjects()
    // Weak aliases have no lifetime outside the entries that own the theme.
    private let aliases = NSMapTable<NSString, Theme>.strongToWeakObjects()
    private var generation = 0
    private var writesSinceTrim = 0
    // The two lanes: each sends one batch at a time, independently of the other.
    private var colorQueue: [Request] = []
    private var queue: [Request] = []
    private var colorsSending = false
    private var picturesSending = false
    private let directory: URL = {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "artwork")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    // Serial utility queue so cache writes and directory trims never stall MainActor scrolling.
    private let disk = DispatchQueue(label: "finamp.watch.artwork.disk", qos: .utility)

    private init() {
        let dir = directory
        disk.async {
            Self.removeLegacyFiles(in: dir)
            Self.trimDiskCache(in: dir)
        }
    }

    func removeAll() {
        // Invalidate replies from the previous account.
        generation += 1
        memory.removeAllObjects()
        live.removeAllObjects()
        aliases.removeAllObjects()
        colorQueue.removeAll()
        queue.removeAll()
        let dir = directory
        disk.async {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    // The folder holds only pairs; anything else is from an older build.
    private nonisolated static func removeLegacyFiles(in directory: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return }
        for url in files where url.pathExtension != "pair" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private nonisolated static func trimDiskCache(in directory: URL) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        else { return }
        let entries = files.compactMap { url -> (url: URL, size: Int, date: Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > Self.diskLimitBytes else { return }
        for entry in entries.sorted(by: { $0.date < $1.date }) where total > Self.diskTrimTargetBytes {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    // The size of a cover that fills the screen (Playback, sheet backgrounds), rounded up to 20 pixels so they share it.
    static let screenPixels: Int = {
        let device = WKInterfaceDevice.current()
        let pixels = max(device.screenBounds.width, device.screenBounds.height) * device.screenScale
        return coverPixels(pixels)
    }()

    // Cover sizes are asked for in steps of 20 pixels, so slots of nearly the same size share one cached copy.
    static func coverPixels(_ pixels: CGFloat) -> Int { Int((pixels / 20).rounded(.up)) * 20 }

    private func file(for key: String) -> URL {
        directory.appending(path: SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".pair")
    }

    func entry(for item: LibraryItem) -> Entry {
        let key = item.artworkKey.isEmpty ? "hash-\(item.blurHash)" : item.artworkKey
        let name = key as NSString
        let entry = memory.object(forKey: name) ?? live.object(forKey: name) ?? Entry(key)
        if live.object(forKey: name) == nil {
            live.setObject(entry, forKey: name)
            memory.setObject(entry, forKey: name)
        }
        if !item.blurHash.isEmpty, entry.hash != item.blurHash {
            entry.hash = item.blurHash
            let alias = item.blurHash as NSString
            if let shared = aliases.object(forKey: alias) {
                shared.accept(entry.theme.current)
                entry.theme = shared
            }
            aliases.setObject(entry.theme, forKey: alias)
        }
        return entry
    }

    // Colours that came with a row or the playing push.
    func remember(row: [String: Any], for item: LibraryItem) {
        let colors = ItemColors.fromRow(row)
        if row["coverMenu"] != nil, colors == nil {
            WatchLog.warning("artworks: invalid row palette")
        }
        remember(colors, for: item)
    }

    func remember(_ colors: ItemColors?, for item: LibraryItem) {
        guard !item.artworkKey.isEmpty || !item.blurHash.isEmpty else { return }
        let entry = entry(for: item)
        let previous = entry.theme.current
        entry.theme.accept(colors, replaceEqual: true)
        if entry.restored, previous != entry.theme.current { save(entry) }
    }

    // The entry a view draws: read from disk once, with the BlurHash preview while it has no picture.
    func displayed(_ item: LibraryItem) -> Entry {
        let entry = entry(for: item)
        if !entry.restored {
            entry.restored = true
            let url = file(for: entry.key)
            if FileManager.default.fileExists(atPath: url.path) {
                do {
                    let raw = try Data(contentsOf: url)
                    let value = try PropertyListSerialization.propertyList(from: raw, format: nil)
                    guard let plist = value as? [String: Any], let files = plist["pictures"] as? [String: Data]
                    else { throw CocoaError(.fileReadCorruptFile) }
                    entry.files = files
                    if let rawColors = plist["colors"] as? [String: Any] {
                        guard let colors = ItemColors(rawColors) else { throw CocoaError(.fileReadCorruptFile) }
                        entry.theme.accept(colors)
                    }
                } catch {
                    let error = error as NSError
                    WatchLog.warning("artworks: cache read: \(error.domain) \(error.code)")
                }
            }
        }
        if !entry.triedPreview, entry.pictures.isEmpty, !entry.hash.isEmpty {
            entry.triedPreview = true
            entry.preview = BlurHash.image(entry.hash)
            if entry.preview == nil {
                WatchLog.warning("artworks: invalid BlurHash")
            }
        }
        return entry
    }

    private func save(_ entry: Entry) {
        guard !entry.files.isEmpty || entry.theme.current != nil else { return }
        let files = entry.files
        let colors = entry.theme.current?.dictionary
        let target = file(for: entry.key)
        let dir = directory
        writesSinceTrim += 1
        let shouldTrim = writesSinceTrim >= 50
        if shouldTrim { writesSinceTrim = 0 }
        disk.async {
            var plist: [String: Any] = ["pictures": files]
            if let colors { plist["colors"] = colors }
            do {
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
                try data.write(to: target, options: .atomic)
                if shouldTrim { Self.trimDiskCache(in: dir) }
            } catch {
                let error = error as NSError
                let detail = "\(error.domain) \(error.code)"
                Task { @MainActor in WatchLog.warning("artworks: cache write: \(detail)") }
            }
        }
    }

    // A view showing a cover: ask once, then again each `askAgainEvery` while the view stays and the entry still needs
    // an update, as Playback asks for its cover. Ends with the view (its task is cancelled) or once nothing is left.
    func keep(_ item: LibraryItem, size: Int, priority: Priority = .page, colorsOnly: Bool = false) async {
        guard size > 0 else { return }
        // Shown again: a picture the phone had none of last time is asked for once more.
        displayed(item).missing.remove(size)
        while !Task.isCancelled {
            if show(item, size: size, priority: priority, colorsOnly: colorsOnly) { return }
            try? await Task.sleep(for: ConnectionPolicy.Cover.askAgainEvery)
        }
    }

    // Asks for what the entry still needs for this view; true when nothing is left to ask.
    @discardableResult
    func show(_ item: LibraryItem, size: Int, priority: Priority = .page, colorsOnly: Bool = false) -> Bool {
        guard size > 0, !item.artworkKey.isEmpty || !item.blurHash.isEmpty else { return true }
        let entry = displayed(item)
        let local = WatchMode.shared.isOn
        let request = Request(entry: entry, local: local, artworkKey: item.artworkKey, id: item.id, size: size,
                              generation: generation, blurHash: entry.hash,
                              priority: priority)
        if !colorsOnly, entry.pictures[size] == nil, let data = entry.files[String(size)] {
            if let image = UIImage(data: data) {
                entry.pictures[size] = image
                entry.preview = nil
            } else {
                WatchLog.warning("artworks: corrupt cached picture")
                entry.files[String(size)] = nil
            }
        }
        let needsPicture = !colorsOnly && !item.artworkKey.isEmpty && entry.pictures[size] == nil
            && !entry.missing.contains(size)
        // A cover the phone has no picture of has no colours either.
        let pictureless = entry.pictures.isEmpty && entry.files.isEmpty && entry.hash.isEmpty && !entry.missing.isEmpty
        // Watch Mode's colours come with its pictures.
        let needsColors = !local && !entry.colorsFinal && !pictureless
        if needsColors { askColors(request) }
        if needsPicture { askPicture(request) }
        return !needsPicture && !needsColors
    }

    // One ask per cover and lane at a time; a more urgent one raises the waiting ask.
    private func askColors(_ request: Request) {
        var colors = request
        colors.upgrade = request.entry.theme.current != nil
        if let index = colorQueue.firstIndex(where: { $0.entry === request.entry }) {
            if colors.priority.rawValue > colorQueue[index].priority.rawValue { colorQueue[index].priority = colors.priority }
            return
        }
        guard !request.entry.askingColors else { return }
        request.entry.askingColors = true
        colorQueue.append(colors)
        pumpColors()
    }

    private func askPicture(_ request: Request) {
        if let index = queue.firstIndex(where: { $0.entry === request.entry && $0.size == request.size }) {
            if request.priority.rawValue > queue[index].priority.rawValue { queue[index].priority = request.priority }
            return
        }
        guard request.entry.askingPicture.insert(request.size).inserted else { return }
        queue.append(request)
        pumpPictures()
    }

    // The most urgent asks first, equal ones in the order they came.
    private static func takeBatch(_ queue: inout [Request]) -> [Request] {
        let ordered = queue.enumerated()
            .sorted { $0.element.priority.rawValue != $1.element.priority.rawValue
                ? $0.element.priority.rawValue > $1.element.priority.rawValue : $0.offset < $1.offset }
            .map(\.element)
        let batch = Array(ordered.prefix(batchLimit))
        queue = Array(ordered.dropFirst(batch.count))
        return batch
    }

    // Asks made only ahead of need go behind every page ask in the phone scheduler.
    private static func schedulerPriority(_ asks: [Request]) -> PhoneConnection.Priority? {
        asks.allSatisfy { $0.priority == .ahead } ? .background : nil
    }

    // Pictures: a short pause first, so a page's covers go together.
    private func pumpPictures() {
        guard !picturesSending, !queue.isEmpty else { return }
        picturesSending = true
        Task { @MainActor in
            try? await Task.sleep(for: ConnectionPolicy.Cover.batchDelay)
            while !queue.isEmpty { await sendPicturesBatch(Self.takeBatch(&queue)) }
            picturesSending = false
        }
    }

    // Colours go at once: a menu or a cover on screen is waiting for them.
    private func pumpColors() {
        guard !colorsSending, !colorQueue.isEmpty else { return }
        colorsSending = true
        Task { @MainActor in
            while !colorQueue.isEmpty { await sendColorsBatch(Self.takeBatch(&colorQueue)) }
            colorsSending = false
        }
    }

    // An answer without Finamp's own colours leaves the entry needing them: the view showing it asks again (`keep`).
    private func sendColorsBatch(_ batch: [Request]) async {
        defer { for request in batch { request.entry.askingColors = false } }
        let asks = batch.filter { $0.generation == generation && !$0.local }
        guard !asks.isEmpty else { return }
        do {
            let reply = try await PhoneConnection.shared.artworks(asks.map(\.ask), colorsOnly: true,
                                                                  priority: Self.schedulerPriority(asks))
            for request in asks where request.generation == generation {
                guard let palette = reply.colors[request.replyKey].flatMap({ ItemColors($0) }) else {
                    WatchLog.fine("colours: none yet")
                    continue
                }
                request.entry.theme.accept(palette)
                save(request.entry)
                if palette.fromHash {
                    WatchLog.fine("colours: stand-in; Finamp's own still coming")
                }
            }
        } catch {
            WatchLog.warning("colours: \(asks.count) asks failed (\(PhoneConnection.describe(error))); asked again while shown")
        }
    }

    private func sendPicturesBatch(_ batch: [Request]) async {
        // In Watch Mode PhoneConnection routes this to the local download reader.
        let asks = batch.filter { $0.generation == generation && $0.local == WatchMode.shared.isOn }
        for request in batch where !asks.contains(where: { $0.entry === request.entry && $0.size == request.size }) {
            request.entry.askingPicture.remove(request.size)
        }
        guard !asks.isEmpty else { return }
        do {
            let reply = try await PhoneConnection.shared.artworks(asks.map(\.ask), priority: Self.schedulerPriority(asks))
            for request in asks {
                let key = request.replyKey
                let entry = request.entry
                guard request.generation == generation else {
                    entry.askingPicture.remove(request.size)
                    continue
                }
                if reply.missing.contains(key) {
                    entry.askingPicture.remove(request.size)
                    entry.missing.insert(request.size)
                    WatchLog.warning("artworks: no picture at \(request.size)")
                } else if let data = reply.covers[key] {
                    entry.askingPicture.remove(request.size)
                    guard let image = UIImage(data: data) else {
                        WatchLog.warning("artworks: invalid JPEG")
                        continue
                    }
                    entry.files[String(request.size)] = data
                    entry.pictures[request.size] = image
                    entry.preview = nil
                    entry.missing.remove(request.size)
                    if let raw = reply.colors[key] {
                        if let palette = ItemColors(raw) { entry.theme.accept(palette) }
                        else { WatchLog.warning("artworks: invalid palette") }
                    }
                    save(entry)
                    // The picture came with stand-in colours: Finamp's own are asked for at once.
                    if !request.local, !entry.colorsFinal { askColors(request) }
                } else if !reply.covers.isEmpty {
                    // Left out of a reply that brought others (its byte budget was full): the next batch takes it.
                    queue.append(request)
                } else {
                    // Nothing came yet (a slow file on the phone): the view asks again (`keep`), never in a tight loop.
                    entry.askingPicture.remove(request.size)
                }
            }
        } catch {
            for request in asks { request.entry.askingPicture.remove(request.size) }
            WatchLog.warning("artworks: \(asks.count) asks failed (\(PhoneConnection.describe(error))); asked again while shown")
        }
    }
}

// Finamp's AlbumImage: the background colour while loading, Material's album icon when there is no cover.
// Finamp: `lib/components/album_image.dart`, `AlbumImage`
struct CoverView: View {
    let item: LibraryItem
    var circular = false
    // Square corners, for a cover whose container rounds it (the queue's playing track, as in Finamp).
    var square = false
    // The whole picture inside the square (the full-size cover), instead of filling it: a picture that isn't square
    // isn't cut.
    var fits = false
    // Round sizes to share cached covers across similar slots.
    @State private var pixelSize = 0
    // When this view began showing a stand-in (nothing yet, or the BlurHash preview) for its cover's picture.
    @State private var waitingSince: Date?
    @Environment(\.displayScale) private var displayScale
    // A placeholder row (redacted): the cover is a plain grey tile.
    @Environment(\.redactionReasons) private var redaction

    var body: some View {
        let entry = redaction.isEmpty ? ArtworkStore.shared.displayed(item) : nil
        let image = entry?.image(pixelSize)
        // Finamp's `ImageFader`: a picture there from the start shows without a fade, one that comes later fades in
        // for as long as it took to come, at most `Covers.fadeIn`, and the full-size cover (`fits`, Finamp's zoomed
        // cover) never fades.
        // Finamp: `lib/components/album_image.dart`, `BareAlbumImage.build`, `_ImageFaderState.build`
        let waited = waitingSince.map { Date.now.timeIntervalSince($0) } ?? Covers.fadeIn
        let fadeTime = fits ? 0 : min(waited, Covers.fadeIn)
        Rectangle()
            .fill(redaction.isEmpty ? Color.appBackground : Color.skeletonFill)
            .overlay {
                if !redaction.isEmpty {
                    EmptyView()
                } else if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fits ? .fit : .fill)
                } else if entry?.missing.contains(pixelSize) == true || item.artworkKey.isEmpty {
                    CentredIcon(asset: "material-album", share: Covers.missingIconShare)
                        .foregroundStyle(Color.fgPrimary)
                }
            }
            .animation(.easeIn(duration: fadeTime), value: image)
            .onChange(of: item.artworkTaskID, initial: true) {
                waitingSince = entry?.pictures.isEmpty == false ? nil : .now
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(square ? AnyShape(Rectangle()) : AnyShape(Rectangle().coverShape(circular: circular)))
            .onGeometryChange(for: Int.self) { proxy in
                ArtworkStore.coverPixels(proxy.size.width * displayScale)
            } action: { pixelSize = $0 }
            .task(id: redaction.isEmpty ? "\(item.artworkTaskID)-\(pixelSize)" : nil) {
                guard redaction.isEmpty else { return }
                await ArtworkStore.shared.keep(item, size: pixelSize)
            }
    }
}

// The cover filling the screen behind a sheet, blurred and darkened (`Covers`); the app's background while there is
// no cover.
// Finamp: `lib/screens/blurred_player_screen_background.dart`, `BlurredPlayerScreenBackground.build`
struct BlurredCover: View {
    let track: LibraryItem

    var body: some View {
        let entry = ArtworkStore.shared.displayed(track)
        // As Playback's cover: an overlay fills the whole screen and clips the square cover, top to bottom.
        Color.appBackground
            .overlay {
                if let image = entry.image(ArtworkStore.screenPixels) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: Margins.screenSize.width * Covers.blurShare, opaque: true)
                        .overlay(Color.black.opacity(Covers.blurShade))
                        // Rasterize the blurred cover once so scrolling the queue doesn't re-blur every frame.
                        .drawingGroup()
                }
            }
            .clipped()
            .ignoresSafeArea()
            // A backdrop: VoiceOver skips it, so it never covers the sheet's controls.
            .accessibilityHidden(true)
            .task(id: track.artworkTaskID) {
                await ArtworkStore.shared.keep(track, size: ArtworkStore.screenPixels)
            }
    }
}

extension LibraryItem {
    var artworkTaskID: String {
        "\(artworkKey)#\(blurHash)#\(WatchMode.shared.isOn)"
    }
}
