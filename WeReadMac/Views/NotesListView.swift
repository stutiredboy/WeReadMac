import CoreData
import SwiftUI
import UniformTypeIdentifiers

struct NotesListView: View {
    @State private var selectedBookId: String?
    @State private var bookResults: [BookSearchResult] = []
    @State private var showExportSheet = false
    @State private var exportFormat: ExportFormat = .markdown
    @State private var highlightToDelete: Highlight?
    @State private var thoughtToDelete: Thought?
    @State private var showDeleteHighlightAlert = false
    @State private var showDeleteThoughtAlert = false
    @State private var deleteWarning: String?
    private let searchService = NotesSearchService()
    private let exportService = NotesExportService()
    private let deleteService = NotesDeleteService()

    var body: some View {
        NavigationSplitView {
            bookSidebar
        } detail: {
            if let selectedBookId,
               let result = bookResults.first(where: { $0.book.bookId == selectedBookId }) {
                bookDetailView(result)
            } else {
                Text("选择一本书来查看笔记")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { refreshBooks() }
        // Refresh as soon as the local save merges, even while the POST is pending.
        .onReceive(NotificationCenter.default.publisher(
            for: NSManagedObjectContext.didMergeChangesObjectIDsNotification,
            object: NotesStore.shared.viewContext
        )) { change in
            if change.userInfo?[NSDeletedObjectIDsKey] != nil {
                refreshBooks()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let deleteWarning {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(deleteWarning)
                    Spacer()
                    Button {
                        self.deleteWarning = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭删除提示")
                }
                .padding(12)
                .background(.bar)
            }
        }
        .frame(minWidth: 700, minHeight: 500)
        .alert("确定要删除这条划线吗？", isPresented: $showDeleteHighlightAlert) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                if let highlight = highlightToDelete {
                    deleteWarning = nil
                    deleteService.deleteHighlight(highlight, completion: handleDeleteResult)
                }
            }
        } message: {
            Text("删除后无法恢复")
        }
        .alert("确定要删除这条想法吗？", isPresented: $showDeleteThoughtAlert) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                if let thought = thoughtToDelete {
                    deleteWarning = nil
                    deleteService.deleteThought(thought, completion: handleDeleteResult)
                }
            }
        } message: {
            Text("删除后无法恢复")
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Menu {
                    Button("导出为 Markdown...") {
                        exportFormat = .markdown
                        exportNotes()
                    }
                    Button("导出为 JSON...") {
                        exportFormat = .json
                        exportNotes()
                    }
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .accessibilityLabel("导出")
            }
        }
    }

    private var bookSidebar: some View {
        List(bookResults, selection: $selectedBookId) { result in
            HStack {
                VStack(alignment: .leading) {
                    Text(result.book.title ?? "未知书籍")
                        .lineLimit(1)
                    Text(result.book.author ?? "")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text("\(result.totalCount)")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15))
                    .cornerRadius(8)
            }
            .tag(result.book.bookId)
            .accessibilityLabel("\(result.book.title ?? ""), \(result.totalCount) notes")
        }
        .listStyle(.sidebar)
        .navigationTitle("书籍")
    }

    private func bookDetailView(_ result: BookSearchResult) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(result.book.title ?? "未知书籍")
                        .font(.title2)
                        .fontWeight(.bold)
                        .textSelection(.enabled)
                    if let author = result.book.author, !author.isEmpty {
                        Text(author)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                    Text("划线 \(result.highlights.count) 条 · 想法 \(result.thoughts.count) 条")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            }

            if !result.highlights.isEmpty {
                Section("划线") {
                    ForEach(result.highlights, id: \.highlightId) { highlight in
                        HighlightRow(highlight: highlight) {
                            highlightToDelete = highlight
                            showDeleteHighlightAlert = true
                        }
                    }
                }
            }
            if !result.thoughts.isEmpty {
                Section("想法") {
                    ForEach(result.thoughts, id: \.thoughtId) { thought in
                        ThoughtRow(thought: thought) {
                            thoughtToDelete = thought
                            showDeleteThoughtAlert = true
                        }
                    }
                }
            }
        }
        .navigationTitle(result.book.title ?? "")
    }

    private func handleDeleteResult(_ result: NotesDeleteResult) {
        switch result {
        case .deletedBoth:
            break
        case .deletedLocallyOnly(let reason):
            deleteWarning = "已从本地移除，但未能确认微信读书已同步删除。\(reason)"
        case .failedLocally:
            deleteWarning = "本地删除失败，未向微信读书发送删除请求。请重试。"
        }
    }

    private func refreshBooks() {
        bookResults = searchService.allNotes()
    }

    private func exportNotes() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.title = "导出笔记"

        let books: [Book]
        if let selectedBookId,
           let result = bookResults.first(where: { $0.book.bookId == selectedBookId }) {
            books = [result.book]
            let bookTitle = result.book.title ?? "Notes"
            panel.nameFieldStringValue = exportFormat == .markdown ? "\(bookTitle) - Notes.md" : "\(bookTitle) - Notes.json"
        } else {
            books = bookResults.map(\.book)
            let dateStr = ISO8601DateFormatter().string(from: Date())
            panel.nameFieldStringValue = exportFormat == .markdown ? "WeRead Notes - \(dateStr).md" : "WeRead Notes Export - \(dateStr).json"
        }

        panel.allowedContentTypes = exportFormat == .markdown
            ? [.plainText]
            : [.json]

        guard panel.runModal() == .OK, let url = panel.url else { return }

        let content: String
        switch exportFormat {
        case .markdown:
            content = exportService.exportToMarkdown(books: books)
        case .json:
            content = exportService.exportToJSON(books: books)
        }

        try? content.write(to: url, atomically: true, encoding: .utf8)
    }
}

enum ExportFormat {
    case markdown
    case json
}
