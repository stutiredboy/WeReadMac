import WebKit
import os

final class NotesCaptureHandler: NSObject, WKScriptMessageHandler {
    private let logger = Logger(subsystem: "com.wereadmac.app", category: "NotesCaptureHandler")
    private let captureService: NotesCaptureService
    private weak var readerState: ReaderState?

    init(captureService: NotesCaptureService, readerState: ReaderState? = nil) {
        self.captureService = captureService
        self.readerState = readerState
        super.init()
    }

    @MainActor
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            logger.warning("Received malformed message from JS bridge")
            return
        }

        let payload = body["body"] as? [String: Any] ?? [:]

        let reader = readerLocation(for: message, type: type, payload: payload, path: body["readerPath"] as? String)

        switch type {
        case "readingBook":
            if let reader { captureService.processReadingBook(reader) }
        case "highlight":
            captureService.processHighlight(payload: payload, rawMessage: body, reader: reader)
        case "updateHighlight":
            captureService.processUpdateHighlight(payload: payload)
        case "deleteHighlight":
            captureService.processDeleteHighlight(payload: payload)
        case "thought":
            captureService.processThought(payload: payload, rawMessage: body, reader: reader)
        case "updateThought":
            captureService.processThoughtUpdate(payload: payload, rawMessage: body)
        case "deleteThought":
            captureService.processDeleteThought(payload: payload)
        case "thoughtReviewId":
            captureService.processThoughtReviewId(payload: payload)
        case "bookInfo":
            captureService.processBookInfo(payload: payload, reader: reader)
        case "chapterInfos":
            captureService.processChapterInfos(payload: payload)
        case "bookmarkList":
            captureService.processBookmarkList(payload: payload, reader: reader)
        case "reviewList":
            captureService.processReviewList(payload: payload, reader: reader)
        default:
            logger.info("Unknown message type: \(type)")
        }
    }

    @MainActor
    private func readerLocation(for message: WKScriptMessage, type: String,
                                payload: [String: Any], path: String?) -> ReaderLocation? {
        guard message.frameInfo.isMainFrame,
              ["readingBook", "bookmarkList", "reviewList", "bookInfo", "highlight", "thought"].contains(type)
        else { return nil }

        // The URL observation can lag a history change. Check WebKit's current URL
        // before associating the request's path with a book, even without a title view.
        let url = message.webView?.url
        readerState?.update(from: url)
        guard let path, path == readerPath(for: url) else { return nil }

        var bookId = captureService.extractBookId(from: payload)
        var title = payload[type == "bookInfo" ? "title" : "bookTitle"] as? String
        if type == "bookmarkList", let first = (payload["updated"] as? [Any])?.first as? [String: Any] {
            let firstBookId = captureService.extractBookId(from: first)
            bookId = bookId ?? firstBookId
            if bookId == firstBookId { title = title ?? first["bookTitle"] as? String }
        } else if type == "reviewList", let first = (payload["reviews"] as? [Any])?.first,
                  let fields = captureService.reviewFields(from: first) {
            let firstBookId = captureService.extractBookId(from: fields)
            bookId = bookId ?? firstBookId
            if bookId == firstBookId { title = title ?? fields["bookTitle"] as? String }
        }
        guard let id = bookId, let reader = ReaderLocation(bookId: id, path: path) else { return nil }

        if let readerState {
            if title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
               readerState.currentBookId != id || readerState.currentBookTitle == nil {
                title = captureService.bookTitle(for: id)
            }
            readerState.recordBook(id, from: path, title: title)
        }
        return reader
    }
}
