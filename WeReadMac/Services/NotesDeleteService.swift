import CoreData
import WebKit
import os

enum NotesDeleteResult: Equatable {
    case deletedBoth
    case deletedLocallyOnly(reason: String)
    case failedLocally
}

@MainActor
protocol NotesDeleteWebView: AnyObject {
    var url: URL? { get }
    func callAsyncJavaScript(_ functionBody: String, arguments: [String: Any],
                             in frame: WKFrameInfo?, contentWorld: WKContentWorld) async throws -> Any?
}

extension WKWebView: NotesDeleteWebView {}

final class NotesDeleteService {
    static let shared = NotesDeleteService()

    private let store: NotesStore
    private let webViewProvider: @MainActor () -> NotesDeleteWebView?
    private let logger = Logger(subsystem: "com.wereadmac.app", category: "NotesDelete")

    init(store: NotesStore = .shared,
         webViewProvider: @escaping @MainActor () -> NotesDeleteWebView? = { WebViewHolder.shared.webView }) {
        self.store = store
        self.webViewProvider = webViewProvider
    }

    static func canDeleteHighlightOnServer(highlightId: String) -> Bool {
        guard !highlightId.isEmpty, UUID(uuidString: highlightId) == nil else { return false }
        if highlightId.hasPrefix("CB_") { return highlightId.count > 3 }

        // Official books use bookId_chapterUid_range. Treat each component as opaque.
        let parts = highlightId.split(separator: "_", maxSplits: 2, omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty }
    }

    func deleteHighlight(_ highlight: Highlight, completion: ((NotesDeleteResult) -> Void)? = nil) {
        let highlightId = highlight.highlightId ?? ""
        delete(highlight.objectID, completion: completion) {
            guard Self.canDeleteHighlightOnServer(highlightId: highlightId) else {
                return .deletedLocallyOnly(reason: "缺少有效的微信读书划线 ID。")
            }
            return await self.sendServerDelete(path: "/web/book/removeBookmark", payload: ["bookmarkId": highlightId])
        }
    }

    func deleteThought(_ thought: Thought, completion: ((NotesDeleteResult) -> Void)? = nil) {
        let reviewId = thought.reviewId
        delete(thought.objectID, completion: completion) {
            guard let reviewId, !reviewId.isEmpty else {
                return .deletedLocallyOnly(reason: "缺少微信读书想法 ID。")
            }
            return await self.sendServerDelete(path: "/web/review/delete", payload: ["reviewId": reviewId])
        }
    }

    private func delete(_ objectID: NSManagedObjectID, completion: ((NotesDeleteResult) -> Void)?,
                        remoteDelete: @escaping @MainActor () async -> NotesDeleteResult) {
        let context = store.newBackgroundContext()
        Task { @MainActor in
            do {
                try await context.perform {
                    let note = try context.existingObject(with: objectID)
                    context.delete(note)
                    try context.save()
                }
            } catch {
                logger.error("Local delete failed: \(error.localizedDescription)")
                completion?(.failedLocally)
                return
            }

            // The page interceptor also observes the POST, so commit locally first.
            let result = await remoteDelete()
            if case let .deletedLocallyOnly(reason) = result {
                logger.warning("Server delete not confirmed: \(reason)")
            }
            completion?(result)
        }
    }

    // Use the page's window.fetch so WeRead signs the relative request.
    private static let deleteScript = """
    // Navigation may have changed the page since Swift checked the URL.
    if (window.location.origin !== 'https://weread.qq.com') throw new Error('WeRead page unavailable');
    const r = await window.fetch(path, {
        method: 'POST',
        credentials: 'include',
        headers: { 'Content-Type': 'application/json;charset=UTF-8' },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(15000)
    });
    const body = await r.clone().text();
    return { status: r.status, body };
    """

    @MainActor
    private func sendServerDelete(path: String, payload: [String: String]) async -> NotesDeleteResult {
        guard let webView = webViewProvider() else {
            return .deletedLocallyOnly(reason: "微信读书主窗口未打开。")
        }
        guard let url = webView.url, url.scheme == "https", url.host == "weread.qq.com" else {
            return .deletedLocallyOnly(reason: "请在主窗口打开微信读书并确认已登录。")
        }
        do {
            let response = try await webView.callAsyncJavaScript(
                Self.deleteScript, arguments: ["path": path, "payload": payload], in: nil, contentWorld: .page
            )
            return Self.serverResult(response)
        } catch {
            logger.warning("WebKit delete failed: \(error.localizedDescription)")
            return .deletedLocallyOnly(reason: "请求失败或超时，请检查网络连接和微信读书登录状态。")
        }
    }

    static func serverResult(_ response: Any?) -> NotesDeleteResult {
        let invalidResponse = NotesDeleteResult.deletedLocallyOnly(reason: "微信读书返回了无效响应，请检查登录状态。")
        guard let response = response as? [String: Any], let status = response["status"] as? Int else {
            return invalidResponse
        }
        guard (200..<300).contains(status) else {
            if status == 401 || status == 403 {
                return .deletedLocallyOnly(reason: "微信读书拒绝了请求（HTTP \(status)），请检查登录状态。")
            }
            return .deletedLocallyOnly(reason: "微信读书请求失败（HTTP \(status)）。")
        }
        guard let body = response["body"] as? String else { return invalidResponse }
        if body.isEmpty && (status == 204 || status == 205) { return .deletedBoth }

        // A login page can also arrive with HTTP 200.
        guard let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else {
            return invalidResponse
        }
        for key in ["errcode", "errCode"] {
            guard let value = json[key] else { continue }
            guard let code = value as? Int ?? (value as? String).flatMap(Int.init) else { return invalidResponse }
            if code != 0 {
                return .deletedLocallyOnly(reason: "微信读书返回错误码 \(code)。")
            }
        }
        return .deletedBoth
    }
}
