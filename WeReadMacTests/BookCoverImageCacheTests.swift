import AppKit
import XCTest
@testable import WeReadMac

@MainActor
final class BookCoverImageCacheTests: XCTestCase {
    private let url = URL(string: "https://example.invalid/cover.png")!

    private func imageData() throws -> Data {
        let image = NSImage(size: NSSize(width: 4, height: 6), flipped: false) { rect in
            NSColor.blue.setFill()
            rect.fill()
            return true
        }
        return try XCTUnwrap(image.tiffRepresentation)
    }

    func testCacheHitReturnsSameImageSynchronouslyWithoutRefetching() async throws {
        let data = try imageData()
        var requests = 0
        let cache = BookCoverImageCache { _ in
            requests += 1
            return data
        }

        XCTAssertNil(cache.cachedImage(for: url))
        let loaded = await cache.image(for: url)
        let image = try XCTUnwrap(loaded)
        XCTAssertTrue(cache.cachedImage(for: url) === image)
        XCTAssertNil(cache.cachedImage(for: url.appendingPathExtension("other")))
        let repeated = await cache.image(for: url)
        XCTAssertTrue(repeated === image)
        XCTAssertEqual(requests, 1)
    }

    func testConcurrentRequestsShareDownloadAndDecodedImage() async throws {
        let data = try imageData()
        var requests = 0
        let cache = BookCoverImageCache { _ in
            requests += 1
            try await Task.sleep(for: .milliseconds(20))
            return data
        }

        async let sidebar = cache.image(for: url)
        async let detail = cache.image(for: url)
        let (first, second) = await (sidebar, detail)
        XCTAssertNotNil(first)
        XCTAssertTrue(first === second)
        XCTAssertEqual(requests, 1)
    }

    func testInvalidDataAndFetchErrorsLeaveNoEntryAndAllowRetry() async throws {
        let data = try imageData()
        var requests = 0
        let cache = BookCoverImageCache { _ in
            requests += 1
            switch requests {
            case 1: return Data("invalid image".utf8)
            case 2: throw URLError(.timedOut)
            default: return data
            }
        }

        for _ in 0..<2 {
            let image = await cache.image(for: url)
            XCTAssertNil(image)
            XCTAssertNil(cache.cachedImage(for: url))
        }
        let recovered = await cache.image(for: url)
        XCTAssertNotNil(recovered)
        XCTAssertTrue(cache.cachedImage(for: url) === recovered)
        XCTAssertEqual(requests, 3)
    }
}
