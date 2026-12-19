import SwiftUI

struct ContentView: View {
    @Binding var browseRequest: BrowseNotesRequest?
    @StateObject private var readerState = ReaderState()

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            WebView(url: URL(string: "https://weread.qq.com")!, readerState: readerState)
                .frame(minWidth: 800, minHeight: 600)

            if readerState.isReaderView {
                BrowseNotesFloatingButton(readerState: readerState, browseRequest: $browseRequest)
                    .padding(16)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: readerState.isReaderView)
        .focusedSceneObject(readerState)
    }
}
