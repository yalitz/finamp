import Foundation

// The Output sheet: where the sound goes, and the iPhone's AirPlay picker.
extension PhoneConnection {
    func output() async throws -> (route: String, routeType: String) {
        guard let reply = try await request("output", [:])["result"] as? [String: Any] else {
            throw PhoneError.unexpectedReply
        }
        // A fresh read of the phone's volume: what the crown goes back to if a change of it fails. None in Watch Mode,
        // whose volume is the watch's own (`DeviceVolume`).
        if let volume = reply["volume"] as? Double { PhoneVolume.shared.observed(volume) }
        return (reply["route"] as? String ?? "", reply["routeType"] as? String ?? "")
    }

    enum OutputPickerResult: String { case shown, pending, unavailable }

    // `pending`: the iPhone shows it once Finamp is in front, within two minutes. `unavailable`: the iPhone can't show it
    // from code (`OutputPicker` in `WatchBridge`).
    func showOutputPicker() async throws -> OutputPickerResult {
        let answer = try await request("showOutputPicker", [:])["result"] as? String
        return answer.flatMap(OutputPickerResult.init(rawValue:)) ?? .unavailable
    }
}
