import SwiftUI

struct BrowseNotesFloatingButton: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    let readerState: ReaderState
    @Binding var browseRequest: BrowseNotesRequest?

    var body: some View {
        Button {
            browseRequest = BrowseNotesRequest(bookId: readerState.currentBookId)
            openWindow(id: "notes-list")
        } label: {
            Label("浏览笔记", systemImage: "note.text")
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 15)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
        .opacity(isHovered ? 1 : 0.78)
        .scaleEffect(isHovered && !reduceMotion ? 1.03 : 1)
        .animation(.easeInOut(duration: 0.16), value: isHovered)
        .onHover { isHovered = $0 }
        .help("浏览笔记 (⇧⌘B)")
    }
}
