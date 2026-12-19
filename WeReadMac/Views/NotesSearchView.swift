import CoreData
import SwiftUI

struct NotesSearchView: View {
    @StateObject private var model = NotesWindowModel()

    var body: some View {
        VStack(spacing: 0) {
            NotesSearchField(prompt: "搜索笔记、章节或书名", text: $model.searchText)
                .padding(12)
            Divider()
            if model.results.isEmpty {
                NotesEmptyState(isSearching: !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(model.results) { result in
                            NoteSection(title: result.title, highlights: result.highlights,
                                        thoughts: result.thoughts, presentation: .search) {
                                model.pendingDeletion = $0
                            }
                        }
                    }
                }
                .id(model.searchText)
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .frame(minWidth: 500, minHeight: 400)
        .onAppear(perform: model.refresh)
        .modifier(NoteDeletionAlerts(model: model))
    }
}

struct NotesSearchField: View {
    let prompt: String
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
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
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct NoteSection: View {
    let title: String
    let highlights: [BookNotes.HighlightItem]
    let thoughts: [BookNotes.ThoughtItem]
    let presentation: NotePresentation
    let onDelete: (NSManagedObjectID) -> Void

    var body: some View {
        let count = highlights.count + thoughts.count
        Section {
            ForEach(highlights) { highlight in
                HighlightRow(highlight: highlight, presentation: presentation) { onDelete(highlight.id) }
                    .overlay(alignment: .bottom) { Divider() }
                    .padding(.horizontal, 20)
            }
            ForEach(thoughts) { thought in
                ThoughtRow(thought: thought, presentation: presentation) { onDelete(thought.id) }
                    .overlay(alignment: .bottom) { Divider() }
                    .padding(.horizontal, 20)
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.headline)
                Spacer()
                Text("\(count) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 9)
            .background(Color.primary.opacity(0.045))
            .background(Color(nsColor: .textBackgroundColor))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title)，\(count) 条笔记")
            .accessibilityAddTraits(.isHeader)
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
