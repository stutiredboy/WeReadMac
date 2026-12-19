import CoreData

// SwiftUI can keep an old row alive while diffing a list or presenting an alert.
// Copy display values on the view context and resolve IDs again only for actions.
struct BookNotes: Identifiable {
    struct HighlightItem: Identifiable {
        let id: NSManagedObjectID
        let text: String
        let highlightType: String?
        let colorStyle: Int16?
        let chapterUid: String?
        let chapterTitle: String?
        let createdAt: Date?

        var typeName: String {
            switch highlightType {
            case "marker": return "马克笔"
            case "wavy": return "波浪线"
            case "straight", nil: return "直线"
            case let other?: return other
            }
        }
    }

    struct ThoughtItem: Identifiable {
        let id: NSManagedObjectID
        let thoughtText: String
        let passageText: String?
        let chapterUid: String?
        let chapterTitle: String?
        let createdAt: Date?

        var copyText: String {
            guard let passageText, !passageText.isEmpty else { return thoughtText }
            return passageText + "\n\n" + thoughtText
        }
    }

    enum Filter: String, CaseIterable {
        case all = "全部"
        case highlights = "划线"
        case thoughts = "想法"
    }

    struct Chapter: Identifiable {
        static let unknownTitle = "未知章节"
        let uid: String?
        let title: String
        var id: String { uid.map { "uid:\($0)" } ?? "title:\(title)" }
        var highlights: [HighlightItem] = []
        var thoughts: [ThoughtItem] = []
        var totalCount: Int { highlights.count + thoughts.count }
    }

    let id: String
    let title: String
    let author: String
    let coverURL: URL?
    let readerURL: URL?
    let highlights: [HighlightItem]
    let thoughts: [ThoughtItem]
    var totalCount: Int { highlights.count + thoughts.count }

    var availableColorStyles: [Int16] {
        var styles = Set<Int16>()
        for item in highlights {
            if let style = item.colorStyle, HighlightColorPalette.name(forColorStyle: style) != nil {
                styles.insert(style)
            }
        }
        return styles.sorted()
    }

    init(_ result: BookSearchResult) {
        func nonBlank(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }

        func remoteURL(_ value: String?) -> URL? {
            guard let raw = nonBlank(value),
                  let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                return nil
            }
            return url
        }

        id = result.id
        title = result.book.displayTitle
        author = result.book.displayAuthor
        coverURL = remoteURL(result.book.coverURL)
        readerURL = weReadReaderURL(for: result.book.readerPath)
        highlights = result.highlights.map {
            HighlightItem(id: $0.objectID, text: $0.text ?? "", highlightType: $0.highlightType,
                          colorStyle: $0.colorStyle?.int16Value, chapterUid: nonBlank($0.chapterUid),
                          chapterTitle: nonBlank($0.chapterTitle), createdAt: $0.createdAt)
        }
        thoughts = result.thoughts.map {
            ThoughtItem(id: $0.objectID, thoughtText: $0.thoughtText ?? "", passageText: $0.passageText,
                        chapterUid: nonBlank($0.chapterUid), chapterTitle: nonBlank($0.chapterTitle), createdAt: $0.createdAt)
        }
    }

    func matchesBookQuery(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return title.localizedStandardContains(trimmed) || author.localizedStandardContains(trimmed)
    }

    // Metadata can arrive after the note. Resolve titles across both types before
    // filtering so a thought can still use the title from a hidden highlight.
    func chapters(filter: Filter = .all, colorStyle: Int16? = nil, keyword: String = "") -> [Chapter] {
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        var titles: [String: String] = [:]
        for item in highlights {
            if let uid = item.chapterUid, let title = item.chapterTitle { titles[uid] = title }
        }
        for item in thoughts {
            if let uid = item.chapterUid, let title = item.chapterTitle { titles[uid] = title }
        }
        let byTitle = Dictionary(grouping: titles, by: \.value)

        func chapter(_ uid: String?, _ title: String?) -> Chapter {
            if let uid, let resolved = titles[uid] { return Chapter(uid: uid, title: resolved) }
            guard let title else { return Chapter(uid: nil, title: Chapter.unknownTitle) }
            // A title alone is usable when it identifies exactly one chapter.
            let candidates = byTitle[title] ?? []
            return Chapter(uid: candidates.count == 1 ? candidates.first?.key : nil, title: title)
        }

        var groups: [String: Chapter] = [:]
        if filter != .thoughts {
            for item in highlights {
                guard colorStyle == nil || item.colorStyle == colorStyle else { continue }
                let group = chapter(item.chapterUid, item.chapterTitle)
                if query.isEmpty || group.title.localizedStandardContains(query)
                    || item.text.localizedStandardContains(query) {
                    groups[group.id, default: group].highlights.append(item)
                }
            }
        }
        if filter != .highlights && colorStyle == nil {
            for item in thoughts {
                let group = chapter(item.chapterUid, item.chapterTitle)
                if query.isEmpty || group.title.localizedStandardContains(query)
                    || item.thoughtText.localizedStandardContains(query)
                    || item.passageText?.localizedStandardContains(query) == true {
                    groups[group.id, default: group].thoughts.append(item)
                }
            }
        }
        return groups.values.sorted { lhs, rhs in
            switch (lhs.uid, rhs.uid) {
            case let (a?, b?): return a.localizedStandardCompare(b) == .orderedAscending
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil):
                if lhs.title == Chapter.unknownTitle { return false }
                if rhs.title == Chapter.unknownTitle { return true }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
    }
}
