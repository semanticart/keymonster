import AppKit
import XCTest
@testable import keymonster

@MainActor
final class FaviconStoreTests: XCTestCase {
    /// A minimal valid 1x1 transparent PNG, decodable by `NSImage`.
    private static let onePixelPNG = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )!

    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keymonster-favicon-test-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testHostOfExtractsAndLowercasesTheHost() {
        XCTAssertEqual(FaviconStore.host(of: "https://News.YCombinator.com/item?id=1"), "news.ycombinator.com")
        XCTAssertNil(FaviconStore.host(of: "not a url"))
    }

    func testRequestFetchesAndPublishesTheFavicon() async {
        var requestedURLs: [URL] = []
        let store = FaviconStore(cacheDirectory: directory) { url in
            requestedURLs.append(url)
            return Self.onePixelPNG
        }

        await store.request(for: "https://example.com/page")

        XCTAssertEqual(requestedURLs, [URL(string: "https://example.com/favicon.ico")!])
        XCTAssertNotNil(store.images["example.com"])
    }

    func testRequestWritesToDiskAndASecondInstanceLoadsFromCache() async {
        let store = FaviconStore(cacheDirectory: directory) { _ in Self.onePixelPNG }
        await store.request(for: "https://example.com")
        XCTAssertNotNil(store.images["example.com"])

        var fetchCount = 0
        let reloaded = FaviconStore(cacheDirectory: directory) { _ in
            fetchCount += 1
            return Self.onePixelPNG
        }
        await reloaded.request(for: "https://example.com")

        XCTAssertNotNil(reloaded.images["example.com"])
        XCTAssertEqual(fetchCount, 0, "a disk-cached favicon should not trigger a network fetch")
    }

    func testRequestForAnAlreadyCachedHostDoesNotRefetch() async {
        var fetchCount = 0
        let store = FaviconStore(cacheDirectory: directory) { _ in
            fetchCount += 1
            return Self.onePixelPNG
        }
        await store.request(for: "https://example.com")
        await store.request(for: "https://example.com")

        XCTAssertEqual(fetchCount, 1)
    }

    func testFailedFetchLeavesNoFaviconAndDoesNotCrash() async {
        let store = FaviconStore(cacheDirectory: directory) { _ in nil }
        await store.request(for: "https://example.com")

        XCTAssertNil(store.images["example.com"])
    }

    func testUnparseableURLIsANoOp() async {
        let store = FaviconStore(cacheDirectory: directory) { _ in
            XCTFail("should never fetch for an unparseable url")
            return nil
        }
        await store.request(for: "not a url")

        XCTAssertTrue(store.images.isEmpty)
    }

    // MARK: - HTML <link rel="icon"> fallback

    func testFallsBackToTheHomepagesDeclaredIconWhenFaviconICOIsMissing() async {
        var requestedURLs: [URL] = []
        let html = #"<link rel="icon" href="/assets/icon.png">"#
        let store = FaviconStore(cacheDirectory: directory) { url in
            requestedURLs.append(url)
            switch url {
            case URL(string: "https://example.com/favicon.ico")!: return nil
            case URL(string: "https://example.com/")!: return html.data(using: .utf8)
            case URL(string: "https://example.com/assets/icon.png")!: return Self.onePixelPNG
            default: return nil
            }
        }

        await store.request(for: "https://example.com/page")

        XCTAssertEqual(requestedURLs, [
            URL(string: "https://example.com/favicon.ico")!,
            URL(string: "https://example.com/")!,
            URL(string: "https://example.com/assets/icon.png")!
        ])
        XCTAssertNotNil(store.images["example.com"])
    }

    func testFallsBackToAnAbsoluteCDNIconDeclaredOnTheHomepage() async {
        // Mirrors formhealth.co: a Webflow-built site whose icon lives on a
        // different host entirely, only discoverable via the <link> tag.
        let cdnIcon = "https://cdn.example-cdn.com/abc/favicon.png"
        let html = #"<link href="\#(cdnIcon)" rel="shortcut icon" type="image/x-icon"/>"#
        let store = FaviconStore(cacheDirectory: directory) { url in
            switch url.absoluteString {
            case "https://example.com/favicon.ico": return nil
            case "https://example.com/": return html.data(using: .utf8)
            case cdnIcon: return Self.onePixelPNG
            default: return nil
            }
        }

        await store.request(for: "https://example.com")

        XCTAssertNotNil(store.images["example.com"])
    }

    func testGivesUpWhenNeitherFaviconICONorAnyDeclaredIconWorks() async {
        let store = FaviconStore(cacheDirectory: directory) { url in
            url == URL(string: "https://example.com/")! ? Data("<html></html>".utf8) : nil
        }

        await store.request(for: "https://example.com")

        XCTAssertNil(store.images["example.com"])
    }

    func testGivesUpWhenTheHomepageFetchAlsoFails() async {
        let store = FaviconStore(cacheDirectory: directory) { _ in nil }

        await store.request(for: "https://example.com")

        XCTAssertNil(store.images["example.com"])
    }

    func testNegativeCacheSkipsRetriesWithinTTLAndRetriesAfterExpiry() async {
        var now = Date(timeIntervalSince1970: 1_000)
        var fetches = 0
        var shouldSucceed = false
        let store = FaviconStore(
            cacheDirectory: directory,
            negativeCacheTTL: 600,
            fetchData: { url in
                fetches += 1
                if shouldSucceed, url.lastPathComponent == "favicon.ico" {
                    return Self.onePixelPNG
                }
                return nil
            },
            now: { now }
        )

        await store.request(for: "https://missing.example")
        let initialFetches = fetches
        XCTAssertGreaterThan(initialFetches, 0)
        XCTAssertNil(store.images["missing.example"])

        // Within TTL: repeated request must not hit network again.
        now = now.addingTimeInterval(300)
        await store.request(for: "https://missing.example")
        XCTAssertEqual(fetches, initialFetches)

        // Past TTL: retry proceeds and caches the icon on success.
        shouldSucceed = true
        now = now.addingTimeInterval(301)
        await store.request(for: "https://missing.example")
        XCTAssertNotNil(store.images["missing.example"])
    }

    func testCancelledRequestDoesNotPoisonNegativeCache() async {
        var fetches = 0
        let store = FaviconStore(cacheDirectory: directory) { _ in
            fetches += 1
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return nil
            }
            return Self.onePixelPNG
        }

        let task = Task {
            await store.request(for: "https://slow.example")
        }
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()
        await task.value
        XCTAssertNil(store.images["slow.example"])

        await store.request(for: "https://slow.example")
        XCTAssertNotNil(store.images["slow.example"])
        XCTAssertGreaterThanOrEqual(fetches, 2)
    }

    func testEvictsOldestImageWhenExceedingMaxCachedImages() async {
        let store = FaviconStore(cacheDirectory: directory, maxCachedImages: 2) { _ in
            Self.onePixelPNG
        }
        await store.request(for: "https://one.example")
        await store.request(for: "https://two.example")
        await store.request(for: "https://three.example")

        XCTAssertNil(store.images["one.example"])
        XCTAssertNotNil(store.images["two.example"])
        XCTAssertNotNil(store.images["three.example"])
    }

    func testHostRejectsDisallowedSchemesAndPrivateHosts() {
        XCTAssertNil(FaviconStore.host(of: "file:///Users/test/a.html"))
        XCTAssertNil(FaviconStore.host(of: "ftp://example.com/a"))
        XCTAssertNil(FaviconStore.host(of: "http://localhost:8080"))
        XCTAssertNil(FaviconStore.host(of: "http://127.0.0.1/foo"))
        XCTAssertNil(FaviconStore.host(of: "http://169.254.169.254/latest"))
        XCTAssertNil(FaviconStore.host(of: "http://10.0.0.1/admin"))
        XCTAssertNil(FaviconStore.host(of: "http://[::1]/"))
        XCTAssertNil(FaviconStore.host(of: "https://printer.local/"))
        XCTAssertNil(FaviconStore.host(of: "https://metadata.internal/"))
        XCTAssertEqual(FaviconStore.host(of: "https://Example.COM/page"), "example.com")
        XCTAssertEqual(FaviconStore.host(of: "https://93.184.216.34/page"), "93.184.216.34")
    }

    func testPrivateHostDoesNotTriggerFetch() async {
        var fetches = 0
        let store = FaviconStore(cacheDirectory: directory) { _ in
            fetches += 1
            return Self.onePixelPNG
        }
        await store.request(for: "http://127.0.0.1/secret")
        await store.request(for: "https://router.local/")
        XCTAssertEqual(fetches, 0)
    }

    func testPrunesOldestDiskCacheFilesWhenExceedingMaxDiskFiles() async throws {
        let store = FaviconStore(
            cacheDirectory: directory,
            limits: FaviconCacheLimits(maxMemoryImages: 16, maxDiskFiles: 2, maxDiskBytes: 16 * 1024 * 1024),
            fetchData: { url in
                url.lastPathComponent == "favicon.ico" ? Self.onePixelPNG : nil
            }
        )

        await store.request(for: "https://oldest.example")
        let oldestFile = directory.appendingPathComponent("oldest.example.ico")
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 100)],
            ofItemAtPath: oldestFile.path
        )

        await store.request(for: "https://middle.example")
        let middleFile = directory.appendingPathComponent("middle.example.ico")
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 200)],
            ofItemAtPath: middleFile.path
        )

        await store.request(for: "https://newest.example")

        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldestFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: middleFile.path))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: directory.appendingPathComponent("newest.example.ico").path)
        )
    }
}
