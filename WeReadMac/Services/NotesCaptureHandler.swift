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

        if message.frameInfo.isMainFrame, let readerState,
           ["readingBook", "bookmarkList", "reviewList", "bookInfo", "highlight", "thought"].contains(type) {
            let firstBookmark = (payload["updated"] as? [[String: Any]])?.first
            let firstReview = (payload["reviews"] as? [Any])?.first.flatMap(captureService.reviewFields)
            if let id = captureService.extractBookId(from: payload)
                ?? firstBookmark.flatMap(captureService.extractBookId)
                ?? firstReview.flatMap(captureService.extractBookId) {
                readerState.update(from: message.webView?.url)
                readerState.recordBook(id, from: body["readerPath"] as? String)
            }
        }

        switch type {
        case "readingBook":
            break
        case "highlight":
            captureService.processHighlight(payload: payload, rawMessage: body)
        case "updateHighlight":
            captureService.processUpdateHighlight(payload: payload)
        case "deleteHighlight":
            captureService.processDeleteHighlight(payload: payload)
        case "thought":
            captureService.processThought(payload: payload, rawMessage: body)
        case "updateThought":
            captureService.processThoughtUpdate(payload: payload, rawMessage: body)
        case "deleteThought":
            captureService.processDeleteThought(payload: payload)
        case "thoughtReviewId":
            captureService.processThoughtReviewId(payload: payload)
        case "bookInfo":
            captureService.processBookInfo(payload: payload)
        case "chapterInfos":
            captureService.processChapterInfos(payload: payload)
        case "bookmarkList":
            captureService.processBookmarkList(payload: payload)
        case "reviewList":
            captureService.processReviewList(payload: payload)
        default:
            logger.info("Unknown message type: \(type)")
        }
    }
}
