import XCTest
@testable import keymonster

final class LRUCacheTests: XCTestCase {
    func testEvictsLeastRecentlyUsedEntry() {
        var cache = LRUCache<String, Int>(capacity: 2)
        cache.set(1, forKey: "a")
        cache.set(2, forKey: "b")
        // Touch "a" so "b" becomes least recently used.
        XCTAssertEqual(cache.value(forKey: "a"), 1)

        cache.set(3, forKey: "c")

        XCTAssertEqual(cache.value(forKey: "a"), 1)
        XCTAssertNil(cache.value(forKey: "b"))
        XCTAssertEqual(cache.value(forKey: "c"), 3)
        XCTAssertEqual(cache.count, 2)
    }

    func testSupportsNegativeCachingWithOptionalValues() {
        var cache = LRUCache<String, Int?>(capacity: 2)
        XCTAssertFalse(cache.contains("missing"))

        cache.set(nil, forKey: "missing")
        XCTAssertTrue(cache.contains("missing"))
        XCTAssertEqual(cache.value(forKey: "missing") ?? nil, nil)
    }

    func testRemoveAndRemoveAll() {
        var cache = LRUCache<String, Int>(capacity: 3)
        cache.set(1, forKey: "a")
        cache.set(2, forKey: "b")
        XCTAssertEqual(cache.removeValue(forKey: "a"), 1)
        XCTAssertFalse(cache.contains("a"))
        XCTAssertEqual(cache.count, 1)

        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertFalse(cache.contains("b"))
    }
}
