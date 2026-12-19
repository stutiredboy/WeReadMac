import SwiftUI
import UniformTypeIdentifiers

struct NotesListView: View {
    @Binding var browseRequest: BrowseNotesRequest?
    @StateObject private var model = NotesWindowModel()

    var body: some View {
        NavigationSplitView {
            bookSidebar
        } detail: {
            if let book = model.selectedBook {
                bookDetailView(book)
                    .id(book.id)
            } else {
                Text("暂无笔记")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { openRequestedBook() }
        .onChange(of: browseRequest) { request in
            if request != nil { openRequestedBook() }
        }
        .modifier(NoteDeletionAlerts(model: model))
        .frame(minWidth: 700, minHeight: 500)
        .toolbar {
            ToolbarItem {
                Button(action: model.refresh) {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .help("刷新笔记")
            }
            ToolbarItem {
                Menu {
                    if let book = model.selectedBook {
                        Button("导出为 Markdown…") { exportNotes(.markdown, book: book) }
                        Button("导出为 JSON…") { exportNotes(.json, book: book) }
                        Divider()
                    }
                    Button("导出全部为 Markdown…") { exportNotes(.markdown) }
                    Button("导出全部为 JSON…") { exportNotes(.json) }
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .disabled(model.results.isEmpty)
                .accessibilityLabel("导出")
            }
        }
    }

    private func openRequestedBook() {
        model.open(bookId: browseRequest?.bookId)
        browseRequest = nil
    }

    private var bookSidebar: some View {
        ScrollViewReader { proxy in
            List(model.results, selection: Binding(get: { model.selectedBookId }, set: model.selectBook)) { book in
                HStack {
                    VStack(alignment: .leading) {
                        Text(book.title)
                            .lineLimit(1)
                        Text(book.author)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text("\(book.totalCount)")
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15))
                        .cornerRadius(8)
                }
                .tag(book.id)
                .accessibilityLabel("\(book.title)，\(book.totalCount) 条笔记")
            }
            .listStyle(.sidebar)
            .navigationTitle("书籍")
            .onChange(of: model.selectedBookId) { id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func bookDetailView(_ book: BookNotes) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title)
                        .font(.title2)
                        .fontWeight(.bold)
                        .textSelection(.enabled)
                    Text(book.author)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                    Text("划线 \(book.highlights.count) 条 · 想法 \(book.thoughts.count) 条")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            }

            if !book.highlights.isEmpty {
                Section("划线") {
                    ForEach(book.highlights) { highlight in
                        HighlightRow(highlight: highlight) { model.pendingDeletion = highlight.id }
                    }
                }
            }
            if !book.thoughts.isEmpty {
                Section("想法") {
                    ForEach(book.thoughts) { thought in
                        ThoughtRow(thought: thought) { model.pendingDeletion = thought.id }
                    }
                }
            }
        }
        .navigationTitle(book.title)
    }

    private enum ExportFormat {
        case markdown
        case json
    }

    private func exportNotes(_ format: ExportFormat, book: BookNotes? = nil) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.title = "导出笔记"
        if let book {
            panel.nameFieldStringValue = format == .markdown ? "\(book.title) - Notes.md" : "\(book.title) - Notes.json"
        } else {
            let dateStr = ISO8601DateFormatter().string(from: Date())
            panel.nameFieldStringValue = format == .markdown ? "WeRead Notes - \(dateStr).md" : "WeRead Notes Export - \(dateStr).json"
        }
        panel.allowedContentTypes = format == .markdown ? [.plainText] : [.json]

        guard panel.runModal() == .OK, let url = panel.url else { return }

        // Refetch after the modal run loop, in case a deletion merged while choosing the file.
        let books = model.booksForExport(bookId: book?.id)
        guard !books.isEmpty else { return }
        let service = NotesExportService()
        let content = format == .markdown ? service.exportToMarkdown(books: books) : service.exportToJSON(books: books)
        try? content.write(to: url, atomically: true, encoding: .utf8)
    }
}
