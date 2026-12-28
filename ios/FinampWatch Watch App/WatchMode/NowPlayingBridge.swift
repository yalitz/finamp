import Foundation
import MediaPlayer
import UIKit

// The system's Now Playing and remote commands: what headphone buttons, the Now Playing app and the watch face's
// Now Playing control act on. Owned by the player and fed from its changes; the elapsed time is set only then, since
// the system counts it on from the rate.
final class NowPlayingBridge {
    private weak var player: WatchPlayer?
    // The playing track's cover, read from its file once per cover rather than on every change of the player.
    private var artwork: (coverID: String, value: MPMediaItemArtwork)?

    init(player: WatchPlayer) {
        self.player = player
        let commands = MPRemoteCommandCenter.shared()
        Self.on(commands.playCommand, player) { try? await $0.setPlaying(true) }
        Self.on(commands.pauseCommand, player) { try? await $0.setPlaying(false) }
        Self.on(commands.togglePlayPauseCommand, player) { try? await $0.setPlaying(!$0.playing) }
        Self.on(commands.nextTrackCommand, player) { $0.next() }
        Self.on(commands.previousTrackCommand, player) { $0.previous() }
        commands.changePlaybackPositionCommand.addTarget { @Sendable [weak player] event in
            guard let player, let seconds = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime,
                  seconds.isFinite else { return .commandFailed }
            Task { @MainActor in
                guard let entry = player.current else { return }
                _ = player.seek(to: seconds, entry: entry.id)
            }
            return .success
        }
    }

    // The system may call a command off the main thread and wants its answer at once: the player acts just after.
    private static func on(_ command: MPRemoteCommand, _ player: WatchPlayer,
                           _ action: @escaping @MainActor @Sendable (WatchPlayer) async -> Void) {
        command.addTarget { @Sendable [weak player] _ in
            guard let player else { return .noActionableNowPlayingItem }
            Task { @MainActor in await action(player) }
            return .success
        }
    }

    // Finamp: `lib/services/queue_service.dart`, `QueueService.generateMediaItem`
    func update() {
        let center = MPNowPlayingInfoCenter.default()
        guard let player, let track = player.current?.track else {
            center.nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.name ?? "",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.position,
            MPNowPlayingInfoPropertyPlaybackRate: player.advancing ? 1.0 : 0.0,
        ]
        // The artists in their own order, as Finamp gives the system's Now Playing.
        // Finamp: `lib/services/queue_service.dart`, `QueueService.generateMediaItem`
        if let artist = track.artists?.joined(separator: ", ") ?? track.albumArtist { info[MPMediaItemPropertyArtist] = artist }
        if let album = track.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if track.seconds > 0 { info[MPMediaItemPropertyPlaybackDuration] = track.seconds }
        // The cover, as Finamp gives the system the playing track's (its downloaded image); without one the system
        // shows its own placeholder.
        // Finamp: `lib/services/queue_service.dart`, `QueueService._buildQueueFromNativePlayerQueue`
        if let artwork = cover(of: track) { info[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = info
    }

    // A cover not downloaded yet is looked for again at the next change: until then only the index is read.
    private func cover(of track: JFItem) -> MPMediaItemArtwork? {
        guard let coverID = track.cover?.itemID else { return nil }
        if let artwork, artwork.coverID == coverID { return artwork.value }
        guard let data = DownloadStore.shared.cover(itemID: coverID), let image = UIImage(data: data) else { return nil }
        let value = Self.artwork(image)
        artwork = (coverID, value)
        return value
    }

    // The system asks for the picture from its own thread, at the size it shows.
    nonisolated private static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
