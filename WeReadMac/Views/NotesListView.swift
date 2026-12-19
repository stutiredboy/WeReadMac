import CoreData
import SwiftUI
import UniformTypeIdentifiers

struct NotesListView: View {
    private struct Status {
        let id = UUID()
        let message: String
        var file: URL?
    }

    @Binding var browseRequest: BrowseNotesRequest?
    @StateObject private var model = NotesWindowModel()
    @State private var bookFilterText = ""
    @State private var detailResetToken = UUID()
    @State private var status: Status?
    @State private var failure: (title: String, message: String)?
    @State private var isImporting = false

    private var filteredBooks: [BookNotes] {
        model.results.filter { $0.matchesBookQuery(bookFilterText) }
    }

    var body: some View {
        ZStack {
            if model.results.isEmpty {
                NotesEmptyState(onImport: importBackup)
                    .disabled(isImporting)
            } else {
                NavigationSplitView {
                    bookSidebar
                        .navigationSplitViewColumnWidth(min: 190, ideal: 225, max: 280)
                } detail: {
                    if let book = model.selectedBook {
                        BookDetailView(
                            book: book, resetToken: detailResetToken,
                            onCopy: copyMarkdown, onDelete: { model.pendingDeletion = $0 }
                        )
                        .id(book.id)
                    }
                }
            }
        }
        .navigationTitle("浏览笔记")
        .onAppear {
            if browseRequest == nil { model.refresh() }
            else { openRequestedBook() }
        }
        .onChange(of: browseRequest) { _ in openRequestedBook() }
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
                Button(action: importBackup) {
                    Label("导入 JSON 备份…", systemImage: "square.and.arrow.down")
                }
                .disabled(isImporting)
                .help("导入 JSON 备份…")
            }
            ToolbarItem {
                Menu {
                    Group {
                        Button("导出当前书籍为 Markdown…") {
                            if let book = model.selectedBook { exportNotes(.markdown, book: book) }
                        }
                        Button("导出当前书籍为 JSON…") {
                            if let book = model.selectedBook { exportNotes(.json, book: book) }
                        }
                    }
                    .disabled(model.selectedBook == nil)
                    Divider()
                    Button("导出全部书籍为 Markdown…") { exportNotes(.markdown) }
                    Button("导出全部书籍为 JSON…") { exportNotes(.json) }
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .disabled(model.results.isEmpty)
                .accessibilityLabel("导出笔记")
                .help("导出笔记")
            }
        }
        .alert(failure?.title ?? "", isPresented: Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        ), presenting: failure) { _ in
            Button("好", role: .cancel) {}
        } message: { failure in
            Text(failure.message)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isImporting {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在导入 JSON 备份…")
                    Spacer()
                }
                .padding(12)
                .background(.bar)
            } else if let status {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(status.message)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if let file = status.file {
                        Button("在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([file])
                        }
                        .fixedSize()
                    }
                }
                .padding(12)
                .background(.bar)
                .task(id: status.id) {
                    try? await Task.sleep(for: .seconds(6))
                    if !Task.isCancelled { self.status = nil }
                }
            }
        }
    }

    private func openRequestedBook() {
        // A reopened window can receive both onAppear and onChange for one request.
        // Only the first callback should consume it and change the selection.
        guard let request = browseRequest else { return }
        browseRequest = nil
        bookFilterText = ""
        // Reopening the same book keeps its detail view alive after the request is consumed.
        detailResetToken = UUID()
        model.open(bookId: request.bookId)
    }

    private var bookSidebar: some View {
        VStack(spacing: 0) {
            NotesSearchField(prompt: "筛选书名或作者", text: $bookFilterText)
                .controlSize(.small)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            Divider()
            if filteredBooks.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("无匹配书籍")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(filteredBooks, selection: Binding(get: { model.selectedBookId }, set: model.selectBook)) { book in
                        HStack(spacing: 10) {
                            BookCoverThumbnail(url: book.coverURL, width: 30, height: 42, cornerRadius: 4)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(book.title)
                                    .font(.body.weight(.medium))
                                    .lineLimit(2)
                                Text(book.author)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Text("\(book.totalCount)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        .padding(.vertical, 4)
                        .tag(book.id)
                        .help(book.title)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(book.title)，\(book.author)，\(book.totalCount) 条笔记")
                        .accessibilityAddTraits(.isStaticText)
                    }
                    .listStyle(.sidebar)
                    .onAppear {
                        if let id = model.selectedBookId, filteredBooks.contains(where: { $0.id == id }) {
                            proxy.scrollTo(id)
                        }
                    }
                    .onChange(of: model.selectedBookId) { id in
                        if let id, filteredBooks.contains(where: { $0.id == id }) {
                            proxy.scrollTo(id)
                        }
                    }
                }
            }
        }
    }

    private func copyMarkdown(_ markdown: String, count: Int) {
        guard count > 0 else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(markdown, forType: .string) else {
            failure = ("笔记复制失败", "无法写入剪贴板，请重试。")
            return
        }
        status = Status(message: "已复制 \(count) 条笔记为 Markdown")
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.title = "导入 JSON 备份"
        panel.prompt = "导入"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        status = nil
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let summary = try await NotesImportService().importJSON(from: url)
                status = Status(message:
                    "导入完成：新增 \(summary.importedBooks) 本书、\(summary.importedHighlights) 条划线、"
                    + "\(summary.importedThoughts) 条想法（跳过 \(summary.skippedDuplicates) 条重复）"
                )
            } catch {
                failure = ("笔记导入失败", error.localizedDescription)
            }
        }
    }

    private func exportNotes(_ format: NotesExportFormat, book: BookNotes? = nil) {
        status = nil
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.title = "导出笔记"
        panel.allowedContentTypes = [format.contentType]
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = format.filename(bookTitle: book?.title)

        guard panel.runModal() == .OK, let url = panel.url else { return }

        // Refetch after the modal run loop, in case a deletion merged while choosing the file.
        let books = model.booksForExport(bookId: book?.id)
        guard !books.isEmpty else {
            failure = ("笔记导出失败", "所选书籍已没有可导出的笔记。请刷新后重试。")
            return
        }
        let service = NotesExportService()
        let content = format == .markdown ? service.exportToMarkdown(books: books) : service.exportToJSON(books: books)
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            status = Status(message: "已导出 \(url.lastPathComponent)", file: url)
        } catch {
            failure = ("笔记导出失败", error.localizedDescription)
        }
    }
}

private struct BookDetailView: View {
    let book: BookNotes
    let resetToken: UUID
    let onCopy: (_ markdown: String, _ count: Int) -> Void
    let onDelete: (NSManagedObjectID) -> Void
    @State private var filter: BookNotes.Filter = .all
    @State private var selectedColorStyle: Int16?
    @State private var keyword = ""

    var body: some View {
        let availableColorStyles = book.availableColorStyles
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let chapters = book.chapters(filter: filter, colorStyle: selectedColorStyle, keyword: query)
        let isFiltered = filter != .all || selectedColorStyle != nil || !query.isEmpty
        let count = chapters.reduce(0) { $0 + $1.totalCount }
        let copyLabel = isFiltered ? "复制筛选结果（\(count) 条）为 Markdown" : "复制本书 Markdown"
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 14) {
                    BookCoverThumbnail(url: book.coverURL, width: 44, height: 60, cornerRadius: 6)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(book.title)
                                .font(.title2.weight(.semibold))
                                .lineLimit(2)
                                .help(book.title)
                                .textSelection(.enabled)
                            Spacer(minLength: 8)
                            if let url = book.readerURL {
                                OpenInReaderButton(url: url)
                                    .labelStyle(.titleAndIcon)
                            }
                        }
                        HStack {
                            Text(book.author)
                                .lineLimit(1)
                                .textSelection(.enabled)
                            Spacer()
                            Text("划线 \(book.highlights.count) 条 · 想法 \(book.thoughts.count) 条")
                                .fixedSize()
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Picker("笔记类型", selection: $filter) {
                            ForEach(BookNotes.Filter.allCases, id: \.self) { type in
                                Text(type.rawValue).tag(type)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                        NotesSearchField(prompt: "搜索本书笔记或章节", text: $keyword, isFindTarget: true)
                            .frame(minWidth: 220, maxWidth: .infinity)
                    }
                    HStack {
                        if !availableColorStyles.isEmpty {
                            HighlightColorFilterBar(styles: availableColorStyles,
                                                    selectedColorStyle: $selectedColorStyle)
                                .fixedSize()
                        }
                        Spacer()
                        Button {
                            let markdown = NotesExportService().exportToMarkdown(book: book, chapters: chapters)
                            onCopy(markdown, count)
                        } label: {
                            ViewThatFits(in: .horizontal) {
                                Label(copyLabel, systemImage: "doc.on.doc").fixedSize()
                                Text(isFiltered ? "复制 \(count) 条 Markdown" : copyLabel).fixedSize()
                                Image(systemName: "doc.on.doc")
                            }
                        }
                        .controlSize(.small)
                        .accessibilityLabel(copyLabel)
                        .help(copyLabel)
                        .disabled(count == 0)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .onChange(of: resetToken) { _ in
                filter = .all
                selectedColorStyle = nil
                keyword = ""
            }
            .onChange(of: filter) { newFilter in
                if newFilter == .thoughts { selectedColorStyle = nil }
            }
            .onChange(of: selectedColorStyle) { newColor in
                if newColor != nil && filter == .thoughts { filter = .highlights }
            }
            .onChange(of: availableColorStyles) { styles in
                if let selected = selectedColorStyle, !styles.contains(selected) {
                    selectedColorStyle = nil
                }
            }
            Divider()
            if chapters.isEmpty {
                NotesEmptyState(isSearching: true)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(chapters) { chapter in
                            NoteSection(title: chapter.title, highlights: chapter.highlights, thoughts: chapter.thoughts,
                                        presentation: .browse, highlightKeyword: query, onDelete: onDelete)
                        }
                    }
                }
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
    }
}

private struct HighlightColorFilterBar: View {
    let styles: [Int16]
    @Binding var selectedColorStyle: Int16?

    var body: some View {
        HStack(spacing: 4) {
            Button {
                selectedColorStyle = nil
            } label: {
                Text("全部颜色")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(selectedColorStyle == nil ? Color.primary : Color.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        selectedColorStyle == nil ? Color.primary.opacity(0.10) : Color.clear,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .help(selectedColorStyle == nil ? "当前显示全部颜色" : "清除颜色筛选")
            .accessibilityLabel("全部颜色")
            .accessibilityAddTraits(selectedColorStyle == nil ? .isSelected : [])

            ForEach(styles, id: \.self) { style in
                if let color = HighlightColorPalette.color(forColorStyle: style),
                   let colorName = HighlightColorPalette.name(forColorStyle: style) {
                    let isSelected = selectedColorStyle == style
                    Button {
                        selectedColorStyle = isSelected ? nil : style
                    } label: {
                        ZStack {
                            if isSelected {
                                Circle()
                                    .strokeBorder(Color.primary, lineWidth: 1.75)
                                    .frame(width: 18, height: 18)
                            }
                            Circle()
                                .fill(color)
                                .frame(width: 12, height: 12)
                                .overlay {
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5)
                                }
                        }
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(isSelected ? "取消按\(colorName)筛选" : "按\(colorName)筛选")
                    .accessibilityLabel("按\(colorName)筛选")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }
}

private struct BookCoverThumbnail: View {
    let url: URL?
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            Color.primary.opacity(0.06)
            Image(systemName: "book.closed")
                .font(.system(size: max(12, width * 0.42), weight: .light))
                .foregroundStyle(.secondary)
            if let url {
                // A book can receive a different cover URL while its row stays alive.
                BookCoverImage(url: url).id(url)
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }
}

private struct BookCoverImage: View {
    let url: URL
    @State private var image: NSImage?

    init(url: URL) {
        self.url = url
        _image = State(initialValue: BookCoverImageCache.shared.cachedImage(for: url))
    }

    var body: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .transition(.opacity)
        } else {
            Color.clear.task {
                guard let loaded = await BookCoverImageCache.shared.image(for: url),
                      !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.15)) {
                    image = loaded
                }
            }
        }
    }
}
