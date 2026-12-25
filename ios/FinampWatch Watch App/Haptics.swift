import WatchKit

// Every tap on the wrist goes through here, none while Finamp's Enable Vibration is off. The phone sends the setting
// with Finamp's accent (`accent`, `watch_accent.dart`); the watch keeps the last one for Watch Mode.
// Finamp: `lib/services/feedback_helper.dart`, `FeedbackHelper.feedback`
enum Haptics {
    private static let key = "enableVibration"

    // Finamp's default until the phone has sent its setting.
    // Finamp: `lib/models/finamp_models.dart`, `DefaultSettings.enableVibration`
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func click() {
        guard enabled else { return }
        WKInterfaceDevice.current().play(.click)
    }
}
