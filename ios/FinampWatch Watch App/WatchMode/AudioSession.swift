import AVFoundation
import Foundation

// The watch's audio session for music. The long-form policy is what lets a watch app play in the background; it plays
// to Bluetooth headphones, or to the speaker on watches that allow it, and the system shows its route picker when no
// route is eligible. Activated only when about to play: activating can bring up that picker.
final class AudioSession {
    // began / ended (with whether to resume), and any route change. On the main actor.
    var onInterruption: ((_ began: Bool, _ shouldResume: Bool) -> Void)?
    var onRouteChange: (() -> Void)?
    // The system's media services restarted: every player made before is gone for good (Apple's rule), and the
    // session's settings with them.
    var onMediaServicesReset: (() -> Void)?

    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) {
            @Sendable [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            guard let self else { return }
            Task { @MainActor in self.interrupted(type: type, options: options) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: nil) {
            @Sendable [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.onRouteChange?() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session,
                                            queue: nil) { @Sendable [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.onMediaServicesReset?() }
        })
    }

    // False when the user dismissed the picker or activation failed.
    func activate() async -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            let active = try await session.activate(options: [])
            WatchLog.info("audio session: \(active ? "active" : "no route chosen") (\(route.type.isEmpty ? "unknown" : route.type))")
            return active
        } catch {
            let error = error as NSError
            WatchLog.warning("audio session: activation failed (\(error.domain) \(error.code))")
            return false
        }
    }

    func deactivate() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            let error = error as NSError
            WatchLog.fine("audio session: deactivation failed (\(error.domain) \(error.code))")
        }
    }

    // As the phone's `output` reply names a route: the outputs' names joined, and the first one's type.
    var route: (name: String, type: String) {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return (outputs.map(\.portName).joined(separator: " + "), outputs.first.map { Self.typeName($0.portType) } ?? "")
    }

    private static func typeName(_ port: AVAudioSession.Port) -> String {
        switch port {
        case .bluetoothA2DP: "bluetoothA2dp"
        case .bluetoothLE: "bluetoothLe"
        case .bluetoothHFP: "bluetoothHfp"
        case .headphones: "headphones"
        case .airPlay: "airPlay"
        case .carAudio: "carAudio"
        case .builtInSpeaker: "speaker"
        default: ""
        }
    }

    // Finamp: `lib/services/music_player_background_task.dart`, `MusicPlayerBackgroundTask`
    private func interrupted(type: UInt?, options: UInt) {
        guard let type, let kind = AVAudioSession.InterruptionType(rawValue: type) else { return }
        let resume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
        WatchLog.info("audio session: interruption \(kind == .began ? "began" : "ended")\(resume ? ", may resume" : "")")
        onInterruption?(kind == .began, resume)
    }
}
