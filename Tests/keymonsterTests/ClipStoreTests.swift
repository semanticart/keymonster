import XCTest
@testable import keymonster

@MainActor
final class ClipStoreTests: XCTestCase {
    func testInsertAndLoadOrdersByDateDescending() throws {
        let store = try SQLiteClipStore.inMemory()
        let older = ClipRecord(
            id: UUID(), date: Date(timeIntervalSince1970: 100), contentType: "text", textContent: "old")
        let newer = ClipRecord(
            id: UUID(), date: Date(timeIntervalSince1970: 200), contentType: "text", textContent: "new")

        try store.insert(older)
        try store.insert(newer)

        let loaded = try store.load()
        XCTAssertEqual(loaded.map(\.textContent), ["new", "old"])
    }

    func testDeleteRemovesOnlyThatRow() throws {
        let store = try SQLiteClipStore.inMemory()
        let keep = ClipRecord(
            id: UUID(), date: Date(timeIntervalSince1970: 1), contentType: "text", textContent: "keep")
        let drop = ClipRecord(
            id: UUID(), date: Date(timeIntervalSince1970: 2), contentType: "text", textContent: "drop")
        try store.insert(keep)
        try store.insert(drop)

        try store.delete(id: drop.id)

        XCTAssertEqual(try store.load().map(\.textContent), ["keep"])
    }

    func testDeleteAllEmptiesStore() throws {
        let store = try SQLiteClipStore.inMemory()
        try store.insert(ClipRecord(id: UUID(), date: Date(), contentType: "text", textContent: "a"))
        try store.deleteAll()
        XCTAssertTrue(try store.load().isEmpty)
    }

    func testHistoryPersistsAcrossReload() throws {
        let store = try SQLiteClipStore.inMemory()

        let history = ClipboardHistory()
        history.configure(store: store)
        history.add(.text("remembered"))

        // A fresh history backed by the same store reloads what was saved.
        let reloaded = ClipboardHistory()
        reloaded.configure(store: store)

        XCTAssertEqual(reloaded.items.count, 1)
        XCTAssertEqual(reloaded.items.first?.content, .text("remembered"))
    }

    func testHistoryDedupMovesExistingToFrontAndPersists() throws {
        let store = try SQLiteClipStore.inMemory()
        let history = ClipboardHistory()
        history.configure(store: store)

        history.add(.text("a"))
        history.add(.text("b"))
        history.add(.text("a")) // duplicate of the oldest

        XCTAssertEqual(history.items.map(\.content), [.text("a"), .text("b")])

        let reloaded = ClipboardHistory()
        reloaded.configure(store: store)
        XCTAssertEqual(reloaded.items.map(\.content), [.text("a"), .text("b")])
    }

    func testHistoryDedupImagesByDataEquality() throws {
        let store = try SQLiteClipStore.inMemory()
        let history = ClipboardHistory()
        history.configure(store: store)

        let imageA = Data([0xDE, 0xAD, 0xBE, 0xEF])
        let imageB = Data([0xFA, 0xCE, 0xFE, 0xED])

        history.add(.image(imageA))
        history.add(.image(imageB))
        // Same bytes as imageA but a distinct instance — dedup must compare by
        // value, not identity, and without decoding either as an NSImage.
        history.add(.image(Data([0xDE, 0xAD, 0xBE, 0xEF])))

        XCTAssertEqual(history.items.map(\.content), [.image(imageA), .image(imageB)])
    }

    func testLoadMetadataSkipsBlobsWhileLazyFetchReturnsThem() throws {
        let store = try SQLiteClipStore.inMemory()
        let imageBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])
        let rtfBytes = Data("{\\rtf1 hello}".utf8)

        let imageRecord = ClipRecord(
            id: UUID(), date: Date(timeIntervalSince1970: 20),
            contentType: "image", imageData: imageBytes, contentHash: "img-hash"
        )
        let textRecord = ClipRecord(
            id: UUID(), date: Date(timeIntervalSince1970: 10),
            contentType: "text", textContent: "hello",
            richTextData: rtfBytes, richTextType: "public.rtf", contentHash: "txt-hash"
        )
        try store.insert(imageRecord)
        try store.insert(textRecord)

        let metadata = try store.loadMetadata()
        XCTAssertEqual(metadata.count, 2)
        XCTAssertNil(metadata[0].imageData)
        XCTAssertNil(metadata[1].richTextData)
        XCTAssertEqual(try store.loadImageData(id: imageRecord.id), imageBytes)
        XCTAssertEqual(try store.loadRichTextData(id: textRecord.id), rtfBytes)
    }

    func testReloadedLazyImageDeduplicatesAndResolvesBytesOnDemand() throws {
        let store = try SQLiteClipStore.inMemory()
        let imageBytes = Data([0xDE, 0xAD, 0xBE, 0xEF])

        let history = ClipboardHistory()
        history.configure(store: store)
        history.add(.image(imageBytes), sourceAppName: "Preview", sourceAppBundleID: "com.apple.Preview")
        history.add(.text("note"), sourceAppName: "Notes", sourceAppBundleID: "com.apple.Notes")

        let reloaded = ClipboardHistory()
        reloaded.configure(store: store)
        XCTAssertEqual(reloaded.items[1].content, .storedImage)
        XCTAssertEqual(reloaded.imageData(for: reloaded.items[1]), imageBytes)

        // Re-adding identical bytes deduplicates against the lazy .storedImage row
        // and preserves the original source app.
        reloaded.add(.image(imageBytes), sourceAppName: "Key Monster", sourceAppBundleID: "com.example.km")
        XCTAssertEqual(reloaded.items.count, 2)
        XCTAssertEqual(reloaded.items.first?.sourceAppName, "Preview")
    }

    func testClipTextPreviewFirstLineSkipsBlankLinesAndTruncates() {
        let text = "\n   \n\t  first real line  \nsecond line"
        XCTAssertEqual(ClipTextPreview.firstLine(of: text), "first real line")

        let long = String(repeating: "a", count: 500) + "\nsecond"
        XCTAssertEqual(ClipTextPreview.firstLine(of: long, maxCharacters: 200).count, 200)
    }

    func testHistoryClearInvokesOnClearAndFlush() throws {
        let store = try SQLiteClipStore.inMemory()
        let history = ClipboardHistory()
        history.configure(store: store)
        var cleared = false
        history.onClear = { cleared = true }

        history.add(.text("hello"))
        history.flush()
        history.clear()
        history.flush()

        XCTAssertTrue(cleared)
        XCTAssertTrue(history.items.isEmpty)
        XCTAssertTrue(try store.load().isEmpty)
    }
}
