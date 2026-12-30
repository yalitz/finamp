import SwiftUI

// Finamp volume multiplies with iPhone volume and has no effect during AirPlay.
@Observable
// Finamp: `lib/services/music_player_background_task.dart`, `PlayerVolumeController._updateVolume`
final class PhoneVolume {
    static let shared = PhoneVolume()
    // The phone's Finamp volume as last observed: its pushes, a fresh read, or its acceptance of a change.
    private(set) var value: Double?
    // The crown's newest value the phone hasn't confirmed yet (`PhoneConnection.sendVolumes`). One value for every
    // screen with the crown (Playback, the Output sheet), so a turn on one carries on from the other.
    var wanted: Double?
    var airPlay = false
    // The phone's audio route, pushed on every change.
    var route: (name: String, type: String)?
    @ObservationIgnored private var acceptedAt = Date.distantPast
    @ObservationIgnored private var recheck: Task<Void, Never>?

    // What the crown and the volume labels show: the change on its way, else the phone's volume.
    var shown: Double { known ?? 1 }
    // The same, nil while the phone hasn't told it: the crown stays off until then.
    var known: Double? { wanted ?? value }

    // A push or context from the phone. Just after the phone accepted a change, a different pushed value may be an
    // older one still on its way, or a real change made on the phone: rather than take or drop it, ask the phone.
    func pushed(_ volume: Double) {
        let maybeOlder = Date.now.timeIntervalSince(acceptedAt) < ConnectionPolicy.Volume.olderPushWindow && abs(volume - (value ?? -1)) > 0.005
        guard maybeOlder else {
            value = volume
            return
        }
        recheck?.cancel()
        recheck = Task { await PhoneConnection.shared.recheckVolume() }
    }

    // A fresh read of the phone's volume, or (`accepted`) the phone's acceptance of a change to it.
    func observed(_ volume: Double, accepted: Bool = false) {
        value = volume
        if accepted { acceptedAt = .now }
    }

}
