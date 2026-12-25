import SwiftUI

// A cover at full size: a square as wide as the screen, the whole picture, under the sheet's close button, the time and
// the title "Cover", with the same room as every page leaves under its top buttons. The Digital Crown or a swipe shows
// what doesn't fit below, the cover fading as it goes up; a tap closes it,
// as the close button does.
private struct FullCoverView: View {
    let item: LibraryItem
    @Environment(\.dismiss) private var dismiss
    @State private var topRoom: CGFloat = 0

    var body: some View {
        ScrollView {
            CoverView(item: item, square: true, fits: true)
                .frame(width: Margins.screenSize.width, height: Margins.screenSize.width)
                // Fades as it scrolls up out of view using SwiftUI's native scroll transition. Whole while nearly all
                // of it shows.
                .scrollTransition(.interactive.threshold(.visible(0.9))) { content, phase in
                    content.opacity(1 - abs(phase.value))
                }
                // As much room below as the top bar leaves above, so the cover's bottom scrolls up clear of the
                // screen's rounded corners and the two ends match.
                .padding(.bottom, topRoom)
                .onTapGesture { dismiss() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: item.name))
                .accessibilityAddTraits(.isImage)
                .accessibilityAction(named: Text("Close")) { dismiss() }
        }
        // The room the sheet leaves above its content (the close button and the time). Read from the scroll view,
        // which the padding inside it cannot change.
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topRoom = $0 }
        // Out to the screen's sides: the page's own margin would leave a gap there.
        .ignoresSafeArea(edges: [.horizontal, .bottom])
        .navigationTitle("Cover")
        .presentationBackground(Color.black)
    }
}

extension View {
    // On an item's page and in its menu, a tap on the cover opens it at full size.
    func opensFullCover(_ item: LibraryItem) -> some View {
        modifier(FullCoverPresenter(item: item))
    }
}

private struct FullCoverPresenter: ViewModifier {
    let item: LibraryItem
    @State private var shown = false

    func body(content: Content) -> some View {
        // An item without a cover has nothing to open.
        if item.artworkKey.isEmpty {
            content
        } else {
            content
                .contentShape(Rectangle())
                .onTapGesture { shown = true }
                .sheet(isPresented: $shown) { NavigationStack { FullCoverView(item: item) } }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: item.name))
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Opens the cover at full size")
                .accessibilityAction { shown = true }
        }
    }
}
