import SwiftUI

enum NotePresentation {
    case browse, search
}

func highlightedAttributedText(_ text: String, keyword: String, colorScheme: ColorScheme) -> AttributedString {
    let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    var result = AttributedString(text)
    guard !query.isEmpty else { return result }

    let background = Color.yellow.opacity(colorScheme == .dark ? 0.32 : 0.45)
    var start = text.startIndex
    while start < text.endIndex,
          let match = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive],
                                 range: start..<text.endIndex, locale: .current), !match.isEmpty {
        if let range = Range(match, in: result) {
            result[range].backgroundColor = background
        }
        start = match.upperBound
    }
    return result
}

extension Text {
    init(noteText text: String, keyword: String, colorScheme: ColorScheme) {
        if keyword.isEmpty {
            self.init(verbatim: text)
        } else {
            self.init(highlightedAttributedText(text, keyword: keyword, colorScheme: colorScheme))
        }
    }
}

struct HighlightRow: View {
    @Environment(\.colorScheme) private var colorScheme

    let highlight: BookNotes.HighlightItem
    let presentation: NotePresentation
    var highlightKeyword = ""
    let onDelete: () -> Void

    private var ink: Color? {
        HighlightColorPalette.foregroundColor(forColorStyle: highlight.colorStyle, colorScheme: colorScheme)
    }

    private var badgeIcon: String? {
        switch highlight.highlightType {
        case "marker": return "highlighter"
        case "wavy": return "water.waves"
        case "straight", nil: return "minus"
        default: return nil
        }
    }

    var body: some View {
        NoteRow(presentation: presentation, badge: highlight.typeName, badgeIcon: badgeIcon, tint: ink,
                chapter: highlight.chapterTitle, highlightKeyword: highlightKeyword, date: highlight.createdAt,
                copyLabel: "复制划线原文", copyText: { highlight.text },
                deleteLabel: "删除划线", onDelete: onDelete) {
            highlightText
        }
    }

    @ViewBuilder
    private var highlightText: some View {
        let text = Text(noteText: highlight.text, keyword: highlightKeyword, colorScheme: colorScheme)
        if highlight.highlightType == "marker",
           let background = HighlightColorPalette.markerBackgroundColor(
               forColorStyle: highlight.colorStyle, colorScheme: colorScheme
           ) {
            text.foregroundStyle(.primary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(background, in: RoundedRectangle(cornerRadius: 5))
        } else if let ink, highlight.highlightType == "straight" {
            text.foregroundStyle(ink)
                .padding(.leading, 11)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(ink)
                        .frame(width: 3)
                        .padding(.vertical, 2)
                }
        } else if let ink, highlight.highlightType == "wavy" {
            text.foregroundStyle(ink)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    VerticalWaveLine()
                        .stroke(ink, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        .frame(width: 5)
                        .padding(.vertical, 2)
                }
        } else {
            text
        }
    }
}

struct ThoughtRow: View {
    @Environment(\.colorScheme) private var colorScheme

    let thought: BookNotes.ThoughtItem
    let presentation: NotePresentation
    var highlightKeyword = ""
    let onDelete: () -> Void

    var body: some View {
        let hasPassage = thought.passageText?.isEmpty == false
        NoteRow(presentation: presentation, badge: "想法", tint: nil,
                chapter: thought.chapterTitle, highlightKeyword: highlightKeyword, date: thought.createdAt,
                copyLabel: hasPassage ? "复制原文和想法" : "复制想法", copyText: { thought.copyText },
                deleteLabel: "删除想法", onDelete: onDelete, hasPassage: hasPassage) {
            VStack(alignment: .leading, spacing: 7) {
                if let passage = thought.passageText, hasPassage {
                    Text(noteText: passage, keyword: highlightKeyword, colorScheme: colorScheme)
                        .font(.body)
                        .foregroundStyle(Color.primary.opacity(0.74))
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) {
                            Capsule().fill(.secondary.opacity(0.4)).frame(width: 2)
                        }
                }
                Text(noteText: thought.thoughtText, keyword: highlightKeyword, colorScheme: colorScheme)
            }
        }
    }
}

private struct NoteRow<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme

    let presentation: NotePresentation
    let badge: String
    var badgeIcon: String? = nil
    let tint: Color?
    let chapter: String?
    let highlightKeyword: String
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
                HStack(spacing: 4) {
                    if let badgeIcon {
                        Image(systemName: badgeIcon)
                            .font(.system(size: 10, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    Text(badge)
                }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(tint ?? .primary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((tint ?? .accentColor).opacity(0.09), in: Capsule())
                    .fixedSize()
                if presentation == .search, let chapter {
                    Text(noteText: chapter, keyword: highlightKeyword, colorScheme: colorScheme)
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

private struct VerticalWaveLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard rect.height > 0 else { return path }

        let midX = rect.midX
        let halfPeriod: CGFloat = 4.5
        let amplitude = min(rect.width / 2, 1.6)

        var y = rect.minY
        var direction: CGFloat = 1
        path.move(to: CGPoint(x: midX, y: y))

        while y < rect.maxY {
            let nextY = min(y + halfPeriod, rect.maxY)
            let progress = (nextY - y) / halfPeriod
            let control = CGPoint(x: midX + direction * amplitude * 1.8 * progress, y: (y + nextY) / 2)
            path.addQuadCurve(to: CGPoint(x: midX, y: nextY), control: control)
            y = nextY
            direction *= -1
        }
        return path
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
