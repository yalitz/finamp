import SwiftUI

// Finamp's Add to Queue for one track: the track menu's button. The phone adds it to the end of
// Finamp's queue (`watch_add_to_queue.dart`). Not in Watch Mode: the watch's own player has no queue to add to from a
// list. There is no card swipe gesture for it: on a page inside the page row a horizontal swipe also moves the pages,
// and watchOS's page row can't be locked (`.scrollDisabled` is ignored).
// Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `onConfirmPlayableDismiss`,
// `lib/menus/components/playbackActions/playback_actions.dart`, `AddToQueuePlaybackAction.build`

extension PhoneConnection {
    func addToQueue(id: String) async throws {
        _ = try await request("addToQueue", ["id": id])
    }
}

// Adds the track, with a click once the phone has it; a failure shows the phone's message. Whether it was added.
@MainActor func addToQueue(_ track: LibraryItem) async -> Bool {
    do {
        try await PhoneConnection.shared.addToQueue(id: track.id)
        Haptics.click()
        return true
    } catch {
        PhoneMessage.show(error)
        return false
    }
}
