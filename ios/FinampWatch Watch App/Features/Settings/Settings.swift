import SwiftUI

// The watch's own settings (independent of Finamp's iPhone settings): Playback's track info, High Contrast, and the
// watch's logs.
struct SettingsView: View {
    @AppStorage(TrackInfo.showKey) private var showTrackInfo = TrackInfo.showDefault
    @AppStorage(TrackInfo.shortKey) private var shortTrackInfo = TrackInfo.shortDefault
    @Bindable private var watch = WatchSettings.shared
    private var watchMode = WatchMode.shared

    var body: some View {
        NavigationStack {
            page("Settings") {
                Section {
                    // First: it decides where the music plays.
                    menuRow("Watch Mode") {
                        page("Watch Mode") {
                            modeSection
                            WatchDownloadsSection()
                        }
                    }
                    menuRow("Layout") {
                        page("Layout") {
                            AccentColorsSection()
                            trackInfoSection
                            albumInfoSection
                        }
                    }
                    menuRow("Accessibility") {
                        page("Accessibility") { highContrastSection }
                    }
                }
                Section {
                    menuRow("Logs") { LogsPage() }
                }
            }
        }
    }

    // A Settings page, the first or a pushed one: Finamp's colours for its switches, text, title and background.
    private func page<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        Form(content: content)
            .activityTitle(title)
            // Finamp's text colour instead of watchOS's white.
            .foregroundStyle(Color.fgPrimary)
            .themedBackground()
    }

    // Finamp: `lib/screens/player_settings_screen.dart`, `ShowFeatureChipsToggle.build`
    private var trackInfoSection: some View {
        Section {
            Toggle("Advanced Track Info", isOn: $showTrackInfo.animation())
                .card(.listRow(), keepsTouches: true)
            if showTrackInfo {
                Toggle("Short Track Info", isOn: $shortTrackInfo)
                    .subOption()
                    .card(.listRow(), keepsTouches: true)
            }
        } footer: {
            Group {
                if showTrackInfo {
                    Text("Your Finamp chips, under the artist on Playback. Short shows only streamed, downloaded or transcoded, with format and bitrate.")
                } else {
                    Text("Your Finamp chips, under the artist on Playback.")
                }
            }
            .foregroundStyle(Color.fgSecondary)
        }
    }

    // Which values album pages' info line takes turns showing, with an individual toggle for each instead of a single
    // Cycle Album Info switch.
    private var albumInfoSection: some View {
        Section {
            albumInfoToggle("Release Date", isOn: $watch.albumInfoDate)
            albumInfoToggle("Track Count", isOn: $watch.albumInfoTracks)
            albumInfoToggle("Total Time", isOn: $watch.albumInfoTime)
        } header: {
            Text("Album Info")
        } footer: {
            Text("What album pages show under the artist. With more than one on, they take turns every 5 seconds; tap for the next.")
                .foregroundStyle(Color.fgSecondary)
        }
    }

    // The last one on stays on: the line always shows something.
    private func albumInfoToggle(_ title: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .disabled(isOn.wrappedValue && watch.albumInfoShownCount == 1)
            .card(.listRow(), keepsTouches: true)
    }

    private var modeSection: some View {
        Section {
            Toggle("Watch Mode", isOn: Binding(
                get: { watchMode.isOn },
                set: { on in if on { watchMode.turnOn() } else { watchMode.turnOff() } }
            ))
            .card(.listRow(), keepsTouches: true)
        } footer: {
            Text("On, the watch plays its own downloads, without your iPhone; some features aren't available. Off, it's a remote for Finamp on your iPhone.")
                .foregroundStyle(Color.fgSecondary)
        }
    }

    // Finamp: `lib/l10n/app_en.arb`, `useHighContrastColorsTitle`
    private var highContrastSection: some View {
        Section {
            Toggle("Use High Contrast Colors", isOn: $watch.highContrast)
                .card(.listRow(), keepsTouches: true)
        } footer: {
            Text("Playback darkens the cover more.")
                .foregroundStyle(Color.fgSecondary)
        }
    }

    // A row of a Settings menu, opening its page: the title alone, as Finamp's settings screen lists its groups.
    private func menuRow<Page: View>(
        _ title: LocalizedStringKey, @ViewBuilder page: @escaping () -> Page
    ) -> some View {
        NavigationLink(destination: page) { Text(title) }
            .card(.listRow(), keepsTouches: true)
    }
}

// The watch's own settings that aren't Playback's track info (`TrackInfo`), kept on the watch.
@Observable
final class WatchSettings {
    static let shared = WatchSettings()

    // Playback's darker cover shade.
    var highContrast = UserDefaults.standard.bool(forKey: "highContrast") {
        didSet { UserDefaults.standard.set(highContrast, forKey: "highContrast") }
    }
    // What album pages' info line takes turns showing (`StatCycle`): each on unless turned off.
    var albumInfoDate = UserDefaults.standard.object(forKey: "albumInfoDate") as? Bool ?? true {
        didSet { albumInfoChanged("albumInfoDate", albumInfoDate) }
    }
    var albumInfoTracks = UserDefaults.standard.object(forKey: "albumInfoTracks") as? Bool ?? true {
        didSet { albumInfoChanged("albumInfoTracks", albumInfoTracks) }
    }
    var albumInfoTime = UserDefaults.standard.object(forKey: "albumInfoTime") as? Bool ?? true {
        didSet { albumInfoChanged("albumInfoTime", albumInfoTime) }
    }

    var albumInfoShownCount: Int { [albumInfoDate, albumInfoTracks, albumInfoTime].filter { $0 }.count }

    func showsAlbumInfo(_ value: StatCycle.Value) -> Bool {
        switch value {
        case .year: albumInfoDate
        case .tracks: albumInfoTracks
        case .time: albumInfoTime
        }
    }

    private func albumInfoChanged(_ key: String, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: key)
        StatCycle.shared.restart()
    }
}

// The watch's own Playback settings (Settings → Advanced Track Info), read by Settings and Playback.
enum TrackInfo {
    static let showKey = "showChips"
    static let showDefault = true
    static let shortKey = "shortChips"
    static let shortDefault = false
}

@Observable
final class PhoneSettings {
    static let shared = PhoneSettings()
    // nil until fetched or pushed by the phone.
    var offline: Bool?
    // The active mode's watch-owned Artists selection: album artists, or performing artists.
    var albumArtists: Bool?
}

// Settings → Logs, as Finamp's (`logs_screen.dart`): Save logs, Share logs, then the newest lines. Finamp's Save logs
// puts its log in a folder; the watch has none to offer, so it goes to Finamp's folder in the iPhone's Files app.
// Finamp: `lib/screens/logs_screen.dart`, `LogsScreen`
struct LogsPage: View {
    @State private var lines: [String] = []
    @State private var export: URL?
    @State private var saved: Bool?

    // Finamp's Logs screen keeps the last 1,000 lines; a watch screen shows fewer.
    private static let shown = 200

    var body: some View {
        Form {
            Section {
                // Finamp: `lib/components/LogsScreen/export_logs_button.dart`, `ExportLogsButton`
                Button("Save logs") { saved = WatchLog.shared.saveOnPhone(export) }
                    .tint(.finampBlue)
                    .card(.listRow(), keepsTouches: true)
                // Finamp: `lib/components/LogsScreen/share_logs_button.dart`, `ShareLogsButton.build`
                if let export {
                    ShareLink(item: export) { Text("Share logs") }
                        .tint(.finampBlue)
                        .card(.listRow(), keepsTouches: true)
                }
            } footer: {
                Text("Save logs sends the watch's log to Finamp's folder in Files on your iPhone, once it's reachable.")
                    .foregroundStyle(Color.fgSecondary)
            }
            Section {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(line.contains("/WARNING]") ? Color.orange : Color.fgPrimary)
                }
            }
        }
        .activityTitle("Logs")
        .foregroundStyle(Color.fgPrimary)
        .themedBackground()
        .alert(saved == true ? LocalizedStringKey("Sent to your iPhone") : LocalizedStringKey("Couldn't send the log to your iPhone"),
               isPresented: Binding(get: { saved != nil }, set: { if !$0 { saved = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .task {
            let shown = Self.shown
            let (recent, file) = await Task.detached {
                (WatchLog.shared.recentLines(shown), WatchLog.shared.exportFile())
            }.value
            lines = recent
            export = file
        }
    }
}

// The space used by the watch's downloads and the option to delete them all.
private struct WatchDownloadsSection: View {
    // nil until the folder is counted.
    @State private var bytes: Int64?
    @State private var asking = false

    private var size: String {
        guard let bytes else { return "…" }
        return bytes == 0 ? String(localized: "None") : bytes.formatted(.byteCount(style: .file))
    }

    // Something to delete: files, or downloads chosen whose files haven't come yet (or failed).
    private var canDelete: Bool { (bytes ?? 0) > 0 || DownloadStore.shared.hasDownloads }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: TrackRows.titleToSubtitle) {
                Text("Downloads on This Watch")
                Text(verbatim: size)
                    .font(.footnote)
                    .foregroundStyle(Color.fgSecondary)
            }
            .card(.listRow(), keepsTouches: true)
            Button("Delete All Downloads", role: .destructive) { asking = true }
                // The page's text colour would cover the role's red.
                .foregroundStyle(canDelete ? .red : Color.fgSecondary)
                .disabled(!canDelete)
                .card(.listRow(), keepsTouches: true)
        }
        // Counted again when downloads come or go while the page is open.
        .task(id: DownloadStore.shared.hasDownloads) { bytes = await DownloadStore.totalBytes() }
        .alert("Delete every download from this watch?", isPresented: $asking) {
            Button("Delete All", role: .destructive) {
                DownloadStore.shared.deleteAll()
                bytes = 0
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
