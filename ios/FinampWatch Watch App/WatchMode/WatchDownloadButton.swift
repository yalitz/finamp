import SwiftUI

// An album's, playlist's, artist's or genre's download to the watch: the third of its page buttons, after Play and
// Shuffle (an artist's in place of its Shuffle Albums; a genre's after Shuffle and Shuffle Albums).
// A tap asks for the quality and downloads it to the watch, to play in Watch Mode; while it downloads the button says
// so; once on the watch a tap takes it off. Part of a larger download on the watch (its artist's, say), it shows
// Finamp's lock and a tap says so, offering to download it by itself too, as Finamp's download button does. In Watch
// Mode too, where it can only be taken off. A track's is in its long-press menu
// (Features/TrackMenu); a long press on other cards opens their page.
struct WatchDownloadButton: View {
    let item: LibraryItem
    // `album`, `playlist`, `artist` or `genre`: what the phone sends (`_watchDownloadTypes`).
    let itemType: String
    // One line beside Play and Shuffle; the track menu's may wrap onto two.
    var titleLines = 1
    @State private var prompt = WatchDownloadPrompt()
    @State private var showsFailure = false
    private var store: DownloadStore { .shared }

    // Where its download stands, worked out once per drawing: the lock walks every download on the watch, and
    // `finished` looks for each track's file.
    private struct Status {
        var onWatch = false
        var finished = false
        // Nothing left to try and a track missing (`DownloadStore.hasFailed`): never left on "Downloading".
        var failed = false
        // Already part of a larger download on the watch (its artist's, say); only while not on the watch itself.
        var lock: String?
    }

    private var status: Status {
        guard store.isDownloaded(item.id) else {
            return Status(lock: store.downloadLock(for: item.id, itemType: itemType, trackCount: item.trackCount))
        }
        let finished = store.isFullyDownloaded(item.id)
        return Status(onWatch: true, finished: finished, failed: !finished && store.hasFailed(item.id))
    }

    // One line, as Play and Shuffle beside it: "Download" until it is on the watch.
    private func title(_ status: Status) -> LocalizedStringResource {
        if prompt.busy { return "Preparing" }
        if !status.onWatch { return status.lock == nil ? "Download" : "On Watch" }
        if status.failed { return "Failed" }
        return status.finished ? "On Watch" : "Downloading"
    }

    // As Finamp's download button: the lock when it is part of another download.
    // Finamp: `lib/components/AlbumScreen/download_button.dart`, `DownloadButton.build`
    private func icon(_ status: Status) -> String {
        if status.failed { return "tabler-restore" }
        if status.onWatch { return "tabler-device-watch" }
        return status.lock != nil ? "tabler-lock" : "tabler-download"
    }

    var body: some View {
        let shown = status
        LabeledIconButton(title: title(shown), systemImage: icon(shown),
                          tint: shown.onWatch || shown.lock != nil ? .finampBlue : nil, titleLines: titleLines) {
            // As it stands at the tap.
            if status.failed { showsFailure = true } else { prompt.ask(item, itemType: itemType) }
        }
        .disabled(prompt.busy)
        .watchDownloadDialogs(item: item, prompt: $prompt)
        // Why it failed, and what can be done: tried again with the quality it was chosen with (not in Watch Mode,
        // where the iPhone isn't asked), or taken off.
        .confirmationDialog("Download failed", isPresented: $showsFailure, titleVisibility: .visible) {
            if !WatchMode.shared.isOn {
                Button("Try Again") { Task { await retry() } }
            }
            Button("Remove from Watch", role: .destructive) { DownloadStore.shared.delete(item.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(store.failure(item.id) ?? "")
        }
    }

    // The phone sends the download again, and every failed track is queued again.
    private func retry() async {
        prompt.busy = true
        defer { prompt.busy = false }
        do {
            try await WatchDownloadSync.fetch(item.id, transcode: false, kbps: store.chosenKbps(item.id))
        } catch is CancellationError {
        } catch {
            PhoneMessage.show(error)
        }
    }
}

// The download's questions, the same from the page button and a long press: "Download to this watch?" with the
// quality (the original files, or one of the bitrates), "Remove from this watch?" once it is there, or Finamp's lock
// ("Downloaded as part of …") when a larger download has it.
struct WatchDownloadPrompt {
    var askQuality = false
    var confirmRemove = false
    var busy = false
    // The lock's message while its dialog shows.
    var lock: String?

    // Always an answer: when nothing can be done here, the lock's dialog says why. Nothing to
    // download in Watch Mode (the iPhone isn't asked there).
    mutating func ask(_ item: LibraryItem, itemType: String) {
        let store = DownloadStore.shared
        if store.isDownloaded(item.id) {
            confirmRemove = true
        } else if let lock = store.downloadLock(for: item.id, itemType: itemType, trackCount: item.trackCount) {
            self.lock = lock
        } else if WatchMode.shared.isOn {
            lock = String(localized: "Not downloaded by itself. To download it, switch to Remote: downloading needs your iPhone.")
        } else {
            askQuality = true
        }
    }
}

extension View {
    func watchDownloadDialogs(item: LibraryItem, prompt: Binding<WatchDownloadPrompt>) -> some View {
        modifier(WatchDownloadDialogs(item: item, prompt: prompt))
    }
}

private struct WatchDownloadDialogs: ViewModifier {
    let item: LibraryItem
    @Binding var prompt: WatchDownloadPrompt
    private static let bitrates = [320, 256, 128, 64]

    func body(content: Content) -> some View {
        content
            // Finamp's lock: what has it, and Download Anyway to have it by itself too. In Watch Mode the button shows
            // greyed out with why: downloading needs the iPhone.
            // Finamp: `lib/components/AlbumScreen/download_button.dart`, `DownloadButton.build`
            .confirmationDialog(prompt.lock ?? "", isPresented: Binding(get: { prompt.lock != nil },
                                                                       set: { if !$0 { prompt.lock = nil } }),
                                titleVisibility: .visible) {
                if WatchMode.shared.isOn {
                    Button("Download Anyway (switch to Remote)") {}
                        .disabled(true)
                } else {
                    Button("Download Anyway") {
                        // The quality question once this dialog has gone: two at once don't show.
                        Task {
                            try? await Task.sleep(for: WatchDownloadLayout.nextDialogAfter)
                            prompt.askQuality = true
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Remove from this watch?", isPresented: $prompt.confirmRemove) {
                Button("Remove", role: .destructive) { DownloadStore.shared.delete(item.id) }
            }
            .confirmationDialog("Download to this watch?", isPresented: $prompt.askQuality, titleVisibility: .visible) {
                Button("Original") { Task { await download(kbps: nil) } }
                ForEach(Self.bitrates, id: \.self) { kbps in
                    Button("\(kbps) kbps") { Task { await download(kbps: kbps) } }
                }
                Button("Cancel", role: .cancel) {}
            }
    }

    private func download(kbps: Int?) async {
        prompt.busy = true
        defer { prompt.busy = false }
        do {
            try await WatchDownloadSync.fetch(item.id, transcode: false, kbps: kbps)
            // A tap to feel, no sound: watchOS's "success" plays a chime.
            Haptics.click()
        } catch is CancellationError {
        } catch {
            PhoneMessage.show(error)
        }
    }
}

extension LibraryKind {
    // The item type the phone's download takes (`_watchDownloadTypes`); only a track's and an album's matter to the
    // watch (whether a larger download already has it).
    var downloadType: String {
        switch self {
        case .artists: return "artist"
        case .albums, .downloads: return "album"
        case .playlists: return "playlist"
        case .genres: return "genre"
        case .tracks: return "track"
        }
    }
}

private enum WatchDownloadLayout {
    static let nextDialogAfter: Duration = .milliseconds(400)
}
