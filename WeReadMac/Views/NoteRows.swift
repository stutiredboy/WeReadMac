import SwiftUI

enum NotePresentation {
    case browse, search
}

struct HighlightRow: View {
    @Environment(\.colorScheme) private var colorScheme

    let highlight: BookNotes.HighlightItem
    let presentation: NotePresentation
    let onDelete: () -> Void

    private var ink: Color? {
        HighlightColorPalette.foregroundColor(forColorStyle: highlight.colorStyle, colorScheme: colorScheme)
    }

    var body: some View {
        NoteRow(presentation: presentation, badge: highlight.typeName, tint: ink,
                chapter: highlight.chapterTitle, date: highlight.createdAt,
                copyLabel: "复制划线原文", copyText: { highlight.text },
                deleteLabel: "删除划线", onDelete: onDelete) {
            highlightText
        }
    }

    @ViewBuilder
    private var highlightText: some View {
        let text = Text(verbatim: highlight.text)
        if highlight.highlightType == "marker",
           let background = HighlightColorPalette.markerBackgroundColor(
               forColorStyle: highlight.colorStyle, colorScheme: colorScheme
           ) {
            text.foregroundStyle(.primary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(background, in: RoundedRectangle(cornerRadius: 5))
        } else if let ink, highlight.highlightType == "straight" || highlight.highlightType == "wavy" {
            text.underline(true, pattern: highlight.highlightType == "wavy" ? .dot : .solid, color: ink)
                .foregroundStyle(ink)
                .padding(.leading, 11)
                .overlay(alignment: .leading) {
                    Capsule().fill(ink).frame(width: 3)
                }
        } else {
            text
        }
    }
}

struct ThoughtRow: View {
    let thought: BookNotes.ThoughtItem
    let presentation: NotePresentation
    let onDelete: () -> Void

    var body: some View {
        let hasPassage = thought.passageText?.isEmpty == false
        NoteRow(presentation: presentation, badge: "想法", tint: nil,
                chapter: thought.chapterTitle, date: thought.createdAt,
                copyLabel: hasPassage ? "复制原文和想法" : "复制想法", copyText: { thought.copyText },
                deleteLabel: "删除想法", onDelete: onDelete, hasPassage: hasPassage) {
            VStack(alignment: .leading, spacing: 7) {
                if let passage = thought.passageText, hasPassage {
                    Text(verbatim: passage)
                        .font(.body)
                        .foregroundStyle(Color.primary.opacity(0.74))
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) {
                            Capsule().fill(.secondary.opacity(0.4)).frame(width: 2)
                        }
                }
                Text(verbatim: thought.thoughtText)
            }
        }
    }
}

private struct NoteRow<Content: View>: View {
    let presentation: NotePresentation
    let badge: String
    let tint: Color?
    let chapter: String?
    let date: Date?
    let copyLabel: String
    let copyText: () -> String
    let deleteLabel: String
    let onDelete: () -> Void
    var hasPassage = false
    @ViewBuilder let content: Content

    @State private var expanded: Bool?
    @State private var canExpand = false

    private var showsFullText: Bool { expanded ?? (presentation == .browse) }
    private var previewLimit: Int {
        let lines = presentation == .browse ? 6 : 4
        return hasPassage ? lines / 2 : lines
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            noteText(limit: showsFullText ? nil : previewLimit)
                .textSelection(.enabled)
                .background {
                    // Measure at the actual row width. One extra line is enough to
                    // detect clipping, even for short text with many line breaks.
                    GeometryReader { visible in
                        noteText(limit: showsFullText ? previewLimit : previewLimit + 1)
                            .hidden()
                            .background {
                                GeometryReader { probe in
                                    Color.clear.preference(key: NoteOverflow.self,
                                        value: abs(probe.size.height - visible.size.height) > 0.5)
                                }
                            }
                    }
                }
                .onPreferenceChange(NoteOverflow.self) { canExpand = $0 }

            HStack(spacing: 8) {
                Text(badge)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(tint ?? .primary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((tint ?? .accentColor).opacity(0.09), in: Capsule())
                    .fixedSize()
                if presentation == .search, let chapter {
                    Text(chapter)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(chapter)
                }
                if let date {
                    Text(date, style: .date)
                        .fixedSize()
                }
                Spacer(minLength: 0)
                if canExpand {
                    Button {
                        expanded = !showsFullText
                    } label: {
                        HStack(spacing: 4) {
                            Text(showsFullText ? "收起" : "展开全文")
                            Image(systemName: showsFullText ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .font(.callout.weight(.medium))
                        .frame(minHeight: 22)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .fixedSize()
                }
                CopyNoteButton(label: copyLabel, text: copyText)
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.body)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(deleteLabel)
                .help(deleteLabel)
            }
            .font(.caption)
            .foregroundStyle(Color.primary.opacity(0.7))
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
    }

    private func noteText(limit: Int?) -> some View {
        content
            .font(presentation == .browse ? .system(size: 15) : .body)
            .lineSpacing(presentation == .browse ? 4 : 3)
            .lineLimit(limit)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NoteOverflow: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct CopyNoteButton: View {
    let label: String
    let text: () -> String
    @State private var copiedAt: Date?

    var body: some View {
        Button {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            if pasteboard.setString(text(), forType: .string) {
                copiedAt = Date()
            }
        } label: {
            Image(systemName: copiedAt == nil ? "doc.on.doc" : "checkmark")
                .font(.body)
                .foregroundStyle(copiedAt == nil ? Color.primary.opacity(0.7) : Color.green)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(copiedAt == nil ? label : "已复制")
        .accessibilityLabel(copiedAt == nil ? label : "已复制")
        .task(id: copiedAt) {
            guard copiedAt != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copiedAt = nil }
        }
    }
}
