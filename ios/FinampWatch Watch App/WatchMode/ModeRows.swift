import SwiftUI

// The two modes as a choice, each with what it does and the check on the one in use: the Output sheet's mode page and
// Settings → Watch Mode show the same rows. A description belongs to its row, so it can't be read as the other mode's.
struct ModeRows: View {
    // Runs on every tap, before the switch (the mode page closes).
    var onChosen: () -> Void = {}
    private var watchMode: WatchMode { .shared }

    var body: some View {
        ChoiceRow(icon: "tabler-device-mobile", label: Text("Remote"), detail: Text("Controls Finamp on iPhone"),
                  chosen: !watchMode.isOn) {
            onChosen()
            watchMode.turnOff()
        }
        ChoiceRow(icon: "tabler-device-watch", label: Text("Watch Mode"), detail: Text("Watch downloads only, fewer features"),
                  chosen: watchMode.isOn) {
            onChosen()
            if !watchMode.isOn { watchMode.turnOn() }
        }
    }
}

// Under the rows in Settings: what the modes are in full, opened by a tap, as the queue's Previous Tracks.
struct ModeDetails: View {
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: ChoiceRows.detailsSpacing) {
            Button {
                withAnimation { open.toggle() }
            } label: {
                HStack(spacing: 0) {
                    Text("About the modes")
                    ExpandChevron(open: open)
                }
                .foregroundStyle(Color.fgPrimary)
                .touchMargin()
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? Text("Expanded") : Text("Collapsed"))
            if open {
                Text("In Remote, Finamp on your iPhone plays the music and the watch controls it.")
                Text("In Watch Mode, the watch plays its own downloads, without your iPhone. Liking a track, radio, Add to Queue and most quick actions need Remote.")
                Text("To add music to the watch, tap Download on a page in Remote.")
            }
        }
        .font(.footnote)
        .foregroundStyle(Color.fgSecondary)
    }
}
