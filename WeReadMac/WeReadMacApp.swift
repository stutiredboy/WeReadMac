import SwiftUI

@main
struct WeReadMacApp: App {
    @State private var browseRequest: BrowseNotesRequest?
    @State private var searchFocusTrigger = 0

    var body: some Scene {
        WindowGroup(id: "reader", for: URL.self) { $initialURL in
            ContentView(browseRequest: $browseRequest, initialURL: initialURL ?? weReadHomeURL)
        }
        .defaultSize(width: 1200, height: 800)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 WeReadMac") {
                    let commit = Bundle.main.url(forResource: "GitCommit", withExtension: "txt")
                        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                    NSApp.orderFrontStandardAboutPanel(options: [.version: commit])
                }
            }

            CommandGroup(after: .toolbar) {
                Button("刷新页面") {
                    NotificationCenter.default.post(name: .webViewReload, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("后退") {
                    NotificationCenter.default.post(name: .webViewGoBack, object: nil)
                }
                .keyboardShortcut("[", modifiers: .command)

                Button("前进") {
                    NotificationCenter.default.post(name: .webViewGoForward, object: nil)
                }
                .keyboardShortcut("]", modifiers: .command)

                Divider()

                NotesMenuButtons(browseRequest: $browseRequest, searchFocusTrigger: $searchFocusTrigger)
            }
        }

        Settings {
            SettingsView()
        }

        Window("搜索笔记", id: "notes-search") {
            NotesSearchView(browseRequest: $browseRequest, focusTrigger: searchFocusTrigger)
        }
        .defaultSize(width: 600, height: 500)

        Window("浏览笔记", id: "notes-list") {
            NotesListView(browseRequest: $browseRequest)
        }
        .defaultSize(width: 800, height: 600)
    }
}

// Each invocation is distinct even when the same reader reopens the existing window.
struct BrowseNotesRequest: Equatable {
    let id = UUID()
    let bookId: String?
}

/// Extracted into a View so we can use @Environment(\.openWindow)
struct NotesMenuButtons: View {
    @Environment(\.openWindow) private var openWindow
    @FocusedObject private var readerState: ReaderState?
    @Binding var browseRequest: BrowseNotesRequest?
    @Binding var searchFocusTrigger: Int

    var body: some View {
        Button("搜索笔记") {
            // Bringing an existing window forward doesn't call onAppear again.
            searchFocusTrigger += 1
            openWindow(id: "notes-search")
        }
        .keyboardShortcut("n", modifiers: [.command, .shift])

        Button("浏览笔记") {
            browseRequest = BrowseNotesRequest(bookId: readerState?.currentBookId)
            openWindow(id: "notes-list")
        }
        .keyboardShortcut("b", modifiers: [.command, .shift])
    }
}

extension Notification.Name {
    static let webViewReload = Notification.Name("webViewReload")
    static let webViewGoBack = Notification.Name("webViewGoBack")
    static let webViewGoForward = Notification.Name("webViewGoForward")
}
