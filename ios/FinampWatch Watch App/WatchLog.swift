import Foundation
import WatchConnectivity

// The watch's log, kept as Finamp keeps its own (`finamp_logs_helper.dart`). Every line goes to a file on the watch:
// appended to, and at 10 MB it becomes the old copy and a new one starts; every level, `fine` included (Finamp keeps
// FINE only with Verbose Logging on, to spare a write per line on its main thread: here the writes are batched off it,
// and a bug's evidence is mostly `fine`). The lines Finamp keeps (INFO, WARNING) also go to Finamp on the iPhone, in
// batches, into its own logs (Settings → Logs, with Finamp's share and export).
// Lines hold states, request names, timings and error kinds: never names, IDs or addresses.
// Finamp: `lib/services/finamp_logs_helper.dart`, `FinampLogsHelper`
nonisolated final class WatchLog: @unchecked Sendable {
    // Finamp: `lib/setup_logging.dart`, `applyLogLevel`
    enum Level: String {
        // Routine events; Finamp keeps them only with Verbose Logging on, like its own FINE lines.
        case fine = "FINE"
        case info = "INFO"
        case warning = "WARNING"
    }

    static let shared = WatchLog()

    static func fine(_ message: String) { shared.add(.fine, message) }
    static func info(_ message: String) { shared.add(.info, message) }
    static func warning(_ message: String) { shared.add(.warning, message) }

    private let queue = DispatchQueue(label: "WatchLog")
    // Lines not yet appended to the file.
    private var lines: [String] = []
    private var unsent: [[String: Any]] = []
    private var timer: DispatchSourceTimer?
    // New lines since the last write: the minute timer touches the file and the phone only when there are some.
    private var pending = false
    private static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private let file = folder.appendingPathComponent("watch-log.txt")
    private let oldFile = folder.appendingPathComponent("watch-log-old.txt")

    // Finamp: `lib/services/finamp_logs_helper.dart`, `FinampLogsHelper.openLog`
    private static let fileLimit = 10 * 1024 * 1024
    // How much of a log file the export copies at once.
    private static let exportPiece = 256 * 1024
    // Local date and time, as Finamp stamps its own lines.
    // Finamp: `lib/services/censored_log.dart`, `CensoredMessage.logString`
    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()
    private static let batchSize = 50
    // Lines waiting for the phone while it's out of reach; the oldest go first.
    private static let unsentLimit = 1000
    // New lines are written and sent about once a minute. The leeway lets watchOS fold the tick into a wake-up it makes
    // anyway (the audio's, in Watch Mode's background playback): the lines only arrive up to that much later.
    private static let writeEvery = 60
    private static let writeLeeway = DispatchTimeInterval.seconds(10)

    private init() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(Self.writeEvery), repeating: .seconds(Self.writeEvery),
                       leeway: Self.writeLeeway)
        timer.setEventHandler { [weak self] in self?.send() }
        timer.resume()
        self.timer = timer
    }

    private func add(_ level: Level, _ message: String) {
        let time = Date()
        // INFO and WARNING only, and only in Remote: Watch Mode stays silent to the phone, with its mode-switch lines
        // logged on the Remote side of the change (`WatchMode.setOn`).
        let toPhone = level != .fine && !WatchMode.isOnNow
        queue.async { [self] in
            // Finamp's own line: `[logger/LEVEL] time: message`.
            lines.append("[FinampWatch/\(level.rawValue)] \(Self.stamp.string(from: time)): \(message)")
            if toPhone {
                unsent.append(["t": time.timeIntervalSince1970, "l": level.rawValue.lowercased(), "m": message])
                if unsent.count > Self.unsentLimit { unsent.removeFirst(unsent.count - Self.unsentLimit) }
            }
            pending = true
            if unsent.count >= Self.batchSize { send() }
        }
    }

    // Also when the app leaves the screen, so a session's last lines aren't held back. `wait`: written before this
    // returns, for an app about to close itself (`exit` would otherwise end it before the write).
    func flush(wait: Bool = false) {
        if wait { queue.sync { send() } } else { queue.async { [self] in send() } }
    }

    // The newest `count` lines, newest first (Settings → Logs).
    // Read from the file's end, a piece at a time, until it holds `count` whole lines: the file can be `fileLimit`.
    func recentLines(_ count: Int) -> [String] {
        flush(wait: true)
        return queue.sync {
            guard let input = try? FileHandle(forReadingFrom: file) else { return [] }
            defer { try? input.close() }
            let size = (try? input.seekToEnd()) ?? 0
            var start = size
            var tail = Data()
            while start > 0, tail.filter({ $0 == UInt8(ascii: "\n") }).count <= count {
                let step = min(UInt64(Self.exportPiece), start)
                start -= step
                try? input.seek(toOffset: start)
                tail = (try? input.read(upToCount: Int(step)) ?? Data()).map { $0 + tail } ?? tail
            }
            var lines = String(decoding: tail, as: UTF8.self).split(separator: "\n")
            // Not from the file's start: the first line is likely cut.
            if start > 0, !lines.isEmpty { lines.removeFirst() }
            return lines.suffix(count).reversed().map(String.init)
        }
    }

    // The whole log, the old copy first, in one file named as Finamp names its own export (`_logExportName`), for
    // Settings → Logs to share or to save on the iPhone.
    // Finamp: `lib/services/finamp_logs_helper.dart`, `FinampLogsHelper._logExportName`
    func exportFile() -> URL? {
        flush(wait: true)
        return queue.sync {
            let manager = FileManager.default
            let name = "finamp-watch-logs-\(Self.stamp.string(from: Date()).replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: " ", with: "T").replacingOccurrences(of: ".", with: "-")).txt"
            let folder = manager.temporaryDirectory
            // The exports before go (each visit to the page makes one), except one still being sent to the iPhone.
            let sending = Set(WCSession.default.outstandingFileTransfers.map { $0.file.fileURL.standardizedFileURL })
            for old in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where old.lastPathComponent.hasPrefix("finamp-watch-logs-") && !sending.contains(old.standardizedFileURL) {
                try? manager.removeItem(at: old)
            }
            let export = folder.appendingPathComponent(name)
            // Copied in pieces: the two files hold up to `fileLimit` each, too much to hold in memory on a watch.
            guard manager.createFile(atPath: export.path, contents: nil),
                  let output = try? FileHandle(forWritingTo: export) else { return nil }
            defer { try? output.close() }
            for source in [oldFile, file] {
                guard let input = try? FileHandle(forReadingFrom: source) else { continue }
                defer { try? input.close() }
                do {
                    while let piece = try input.read(upToCount: Self.exportPiece), !piece.isEmpty {
                        try output.write(contentsOf: piece)
                    }
                } catch {
                    return nil
                }
            }
            return export
        }
    }

    // Sends the whole log to Finamp on the iPhone, which saves it in its folder in the Files app
    // (`WatchBridge`, "watchLogFile"). WatchConnectivity delivers it when the phone can take it.
    // `export`: the page's own export, which its Share button holds; one is made without it.
    func saveOnPhone(_ export: URL? = nil) -> Bool {
        guard let export = export ?? exportFile(), WCSession.default.activationState == .activated else { return false }
        WCSession.default.transferFile(export, metadata: ["watchLogFile": export.lastPathComponent])
        return true
    }

    // On `queue`. WatchConnectivity queues user info and delivers it whenever the phone can take it, even after a drop.
    private func send() {
        guard pending else { return }
        pending = false
        writeFile()
        let session = WCSession.default
        guard !unsent.isEmpty, session.activationState == .activated else { return }
        for start in stride(from: 0, to: unsent.count, by: Self.batchSize) {
            session.transferUserInfo(["watchLog": Array(unsent[start..<min(start + Self.batchSize, unsent.count)])])
        }
        unsent.removeAll()
    }

    // On `queue`.
    // Finamp: `lib/services/finamp_logs_helper.dart`, `FinampLogsHelper.openLog`
    private func writeFile() {
        let manager = FileManager.default
        if let size = (try? manager.attributesOfItem(atPath: file.path))?[.size] as? Int, size >= Self.fileLimit {
            try? manager.removeItem(at: oldFile)
            try? manager.moveItem(at: file, to: oldFile)
        }
        let data = Data(lines.map { $0 + "\n" }.joined().utf8)
        lines.removeAll()
        guard let handle = try? FileHandle(forWritingTo: file) else { try? data.write(to: file); return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
