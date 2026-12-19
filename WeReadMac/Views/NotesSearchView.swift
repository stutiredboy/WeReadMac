import CoreData
import SwiftUI

struct NotesSearchView: View {
    @StateObject private var model = NotesWindowModel()

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider()
            if model.results.isEmpty {
                emptyState
            } else {
                resultsList
            }
        }
        .frame(minWidth: 500, minHeight: 400)
        .onAppear(perform: model.refresh)
        .modifier(NoteDeletionAlerts(model: model))
    }

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            TextField(
                "搜索笔记...",
                text: $model.searchText
            )
            .textFieldStyle(.plain)
            .accessibilityLabel("搜索笔记")

            if !model.searchText.isEmpty {
                Button {
                    model.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(12)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: model.searchText.isEmpty ? "note.text" : "magnifyingglass")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text(model.searchText.isEmpty ? "暂无笔记" : "未找到结果")
                .foregroundColor(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel(model.searchText.isEmpty ? "暂无笔记" : "未找到结果")
    }

    private var resultsList: some View {
        List {
            ForEach(model.results) { result in
                Section {
                    ForEach(result.highlights) { highlight in
                        HighlightRow(highlight: highlight) { model.pendingDeletion = highlight.id }
                    }
                    ForEach(result.thoughts) { thought in
                        ThoughtRow(thought: thought) { model.pendingDeletion = thought.id }
                    }
                } header: {
                    HStack {
                        Text(result.title)
                            .font(.headline)
                        Spacer()
                        Text("\(result.totalCount)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .accessibilityLabel("\(result.title)，\(result.totalCount) 条笔记")
                }
            }
        }
        // macOS List can reuse rows under the wrong section when a book moves to the top.
        // Rebuild only if the section order changes, keeping the field and its focus intact.
        .id(model.results.map(\.id))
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

struct HighlightRow: View {
    let highlight: BookNotes.HighlightItem
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            highlightText
            HStack {
                highlightTypeBadge
                if let chapter = highlight.chapterTitle {
                    Text(chapter)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                DeleteNoteButton(action: onDelete)
                if let date = highlight.createdAt {
                    Text(date, style: .date)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var highlightText: some View {
        let raw = highlight.text
        let color = HighlightColorPalette.color(forColorStyle: highlight.colorStyle)
        let type = highlight.highlightType
        // marker → background; straight/wavy → foreground; nil color → default appearance.
        if type == "marker", let color {
            Text(raw)
                .lineLimit(3)
                .textSelection(.enabled)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(color.opacity(0.5))
                .cornerRadius(3)
        } else if (type == "straight" || type == "wavy"), let color {
            Text(raw)
                .lineLimit(3)
                .textSelection(.enabled)
                .foregroundColor(color)
        } else {
            // Historical notes without colorStyle: keep default appearance (US2).
            Text(raw)
                .lineLimit(3)
                .textSelection(.enabled)
        }
    }

    private var highlightTypeBadge: some View {
        let typeName: String = {
            switch highlight.highlightType {
            case "marker": return "马克笔"
            case "wavy": return "波浪线"
            default: return "直线"
            }
        }()
        return Text(typeName)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.15))
            .cornerRadius(4)
    }
}

struct ThoughtRow: View {
    let thought: BookNotes.ThoughtItem
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let passage = thought.passageText, !passage.isEmpty {
                Text(passage)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            Text(thought.thoughtText)
                .lineLimit(3)
                .textSelection(.enabled)
            HStack {
                Text("想法")
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.15))
                    .cornerRadius(4)
                if let chapter = thought.chapterTitle {
                    Text(chapter)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                DeleteNoteButton(action: onDelete)
                if let date = thought.createdAt {
                    Text(date, style: .date)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }
}

private struct DeleteNoteButton: View {
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            Image(systemName: "trash")
                .font(.caption)
                .frame(width: 22, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("删除")
        .help("删除")
    }
}
