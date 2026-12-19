import CoreData
import SwiftUI

struct NotesSearchView: View {
    @Binding var browseRequest: BrowseNotesRequest?
    let focusTrigger: Int
    @StateObject private var model = NotesWindowModel()

    var body: some View {
        VStack(spacing: 0) {
            NotesSearchField(prompt: "搜索笔记、章节或书名", text: $model.searchText,
                             autoFocus: true, focusTrigger: focusTrigger, isFindTarget: true)
                .padding(12)
            Divider()
            NotesSearchResults(model: model, browseRequest: $browseRequest)
        }
        .frame(minWidth: 500, minHeight: 400)
        .onAppear(perform: model.refresh)
        .modifier(NoteDeletionAlerts(model: model))
    }
}

private struct NotesSearchResults: View {
    // Subscribe only to results so editing the field doesn't reformat the visible rows.
    let model: NotesWindowModel
    @Binding var browseRequest: BrowseNotesRequest?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayed = (keyword: "", books: [BookNotes]())

    private enum ScrollTarget { case top }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Color.clear.frame(height: 1).id(ScrollTarget.top)
                    ForEach(displayed.books) { result in
                        NoteSection(title: result.title, highlights: result.highlights,
                                    thoughts: result.thoughts, presentation: .search,
                                    highlightKeyword: displayed.keyword,
                                    readerURL: result.readerURL,
                                    onOpenBook: {
                                        browseRequest = BrowseNotesRequest(bookId: result.id)
                                        openWindow(id: "notes-list")
                                    },
                                    onDelete: { model.pendingDeletion = $0 })
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            .overlay {
                if displayed.books.isEmpty {
                    NotesEmptyState(isSearching: !displayed.keyword.isEmpty)
                }
            }
            .onReceive(model.$results) { books in
                let keyword = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                if keyword != displayed.keyword {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        proxy.scrollTo(ScrollTarget.top, anchor: .top)
                    }
                }
                // Scroll against the old layout first. Shrinking a scrolled LazyVStack
                // below its viewport in the same update can leave the new rows blank.
                DispatchQueue.main.async {
                    displayed = (keyword, books)
                }
            }
        }
    }
}

struct NotesSearchField: View {
    let prompt: String
    @Binding var text: String
    var autoFocus = false
    var focusTrigger = 0
    var isFindTarget = false
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onAppear {
                    guard autoFocus else { return }
                    // Let the new window finish installing its initial first responder.
                    DispatchQueue.main.async { isFocused = true }
                }
                .onChange(of: focusTrigger) { _ in isFocused = true }
                .onExitCommand {
                    if isFocused && !text.isEmpty { text = "" }
                }
                .accessibilityLabel(prompt)
            if !text.isEmpty {
                Button {
                    text = ""
                    isFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            if isFindTarget {
                Button(prompt) { isFocused = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .hidden()
            }
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(isFocused ? Color.accentColor : .primary.opacity(0.16), lineWidth: isFocused ? 2 : 1)
                .allowsHitTesting(false)
        }
    }
}

struct NotesEmptyState: View {
    var isSearching = false
    var onImport: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: isSearching ? "magnifyingglass" : "note.text")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(isSearching ? "未找到匹配的笔记" : "暂无本地笔记")
                .font(.title2.weight(.semibold))
            Text(isSearching ? "试试其他关键词或调整筛选条件" : "在微信读书中打开书籍或添加划线/想法后，笔记会自动同步到这里")
                .foregroundStyle(Color.primary.opacity(0.7))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
                .fixedSize(horizontal: false, vertical: true)
            if let onImport {
                Button("导入 JSON 备份…", action: onImport)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 6)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct OpenInReaderButton: View {
    @Environment(\.openWindow) private var openWindow
    let url: URL

    var body: some View {
        Button {
            WebViewHolder.shared.openInReader(url) { target in
                openWindow(id: "reader", value: target)
            }
        } label: {
            Label("去阅读", systemImage: "book")
                .frame(minWidth: 22, minHeight: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .fixedSize()
        .help("在微信读书主窗口打开此书")
    }
}

struct NoteSection: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: String
    let highlights: [BookNotes.HighlightItem]
    let thoughts: [BookNotes.ThoughtItem]
    let presentation: NotePresentation
    var highlightKeyword = ""
    var readerURL: URL?
    var onOpenBook: (() -> Void)? = nil
    let onDelete: (NSManagedObjectID) -> Void

    var body: some View {
        let count = highlights.count + thoughts.count
        Section {
            ForEach(highlights) { highlight in
                HighlightRow(highlight: highlight, presentation: presentation,
                             highlightKeyword: highlightKeyword) { onDelete(highlight.id) }
                    .overlay(alignment: .bottom) { Divider() }
                    .padding(.horizontal, 20)
            }
            ForEach(thoughts) { thought in
                ThoughtRow(thought: thought, presentation: presentation,
                           highlightKeyword: highlightKeyword) { onDelete(thought.id) }
                    .overlay(alignment: .bottom) { Divider() }
                    .padding(.horizontal, 20)
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                Text(noteText: title, keyword: highlightKeyword, colorScheme: colorScheme)
                    .font(.headline)
                    .accessibilityLabel("\(title)，\(count) 条笔记")
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(count) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityHidden(true)
                if let onOpenBook {
                    Button("浏览全书", action: onOpenBook)
                        .buttonStyle(.link)
                        .controlSize(.small)
                        .fixedSize()
                        .help("在浏览笔记中查看此书")
                }
                if let readerURL {
                    OpenInReaderButton(url: readerURL)
                        .labelStyle(.iconOnly)
                        .imageScale(.large)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 9)
            .background(Color.primary.opacity(0.045))
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}

struct NoteDeletionAlerts: ViewModifier {
    @ObservedObject var model: NotesWindowModel

    func body(content: Content) -> some View {
        let isHighlight = model.pendingDeletion?.entity == Highlight.entity()
        let showingAlert = Binding(
            get: { model.pendingDeletion != nil },
            set: { if !$0 { model.pendingDeletion = nil } }
        )
        content
            .alert(isHighlight ? "确定要删除这条划线吗？" : "确定要删除这条想法吗？",
                   isPresented: showingAlert, presenting: model.pendingDeletion) { id in
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { model.delete(id) }
            } message: { _ in
                Text("删除后无法恢复")
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let warning = model.deleteWarning {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(warning)
                        Spacer()
                        Button { model.deleteWarning = nil } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭删除提示")
                    }
                    .padding(12)
                    .background(.bar)
                }
            }
    }
}
