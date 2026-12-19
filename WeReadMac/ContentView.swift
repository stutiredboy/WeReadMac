import SwiftUI

struct ContentView: View {
    @Binding var browseRequest: BrowseNotesRequest?
    let initialURL: URL
    @StateObject private var readerState = ReaderState()

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            WebView(url: initialURL, readerState: readerState)
                .frame(minWidth: 800, minHeight: 600)

            if readerState.isReaderView {
                BrowseNotesFloatingButton(readerState: readerState, browseRequest: $browseRequest)
                    .padding(16)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: readerState.isReaderView)
        .navigationTitle(readerState.windowTitle)
        .focusedSceneObject(readerState)
    }
}
