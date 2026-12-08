import Foundation

enum ClipContent {
    case text(String)
    case image(Data)
    /// Image stored in SQLite whose bytes are loaded lazily when previewed or copied.
    case storedImage
    case fileURLs([URL])

    var isImage: Bool {
        switch self {
        case .image, .storedImage: return true
        case .text, .fileURLs: return false
        }
    }
}

extension ClipContent: Equatable {
    static func == (lhs: ClipContent, rhs: ClipContent) -> Bool {
        switch (lhs, rhs) {
        case (.text(let left), .text(let right)):
            return left == right
        // Plain Data equality — cheap, unlike the tiffRepresentation comparison
        // this replaced, which re-encoded both images on every dedup check.
        case (.image(let left), .image(let right)):
            return left == right
        case (.storedImage, .storedImage):
            return true
        case (.fileURLs(let left), .fileURLs(let right)):
            return Set(left) == Set(right)
        default:
            return false
        }
    }
}

struct ClipItem: Identifiable {
    let id: UUID
    let content: ClipContent
    let date: Date
    let sourceAppName: String?
    let sourceAppBundleID: String?
    let richTextData: Data?
    let richTextType: String?
    let contentHash: String

    init(
        id: UUID = UUID(),
        content: ClipContent,
        date: Date,
        sourceAppName: String?,
        sourceAppBundleID: String?,
        richTextData: Data? = nil,
        richTextType: String? = nil,
        contentHash: String? = nil
    ) {
        self.id = id
        self.content = content
        self.date = date
        self.sourceAppName = sourceAppName
        self.sourceAppBundleID = sourceAppBundleID
        self.richTextData = richTextData
        self.richTextType = richTextType
        self.contentHash = contentHash ?? ClipContentHash.hash(for: content)
    }

    func demotedToStoredImage() -> ClipItem {
        ClipItem(
            id: id,
            content: .storedImage,
            date: date,
            sourceAppName: sourceAppName,
            sourceAppBundleID: sourceAppBundleID,
            richTextData: richTextData,
            richTextType: richTextType,
            contentHash: contentHash
        )
    }

    func demotedToLazyRichText() -> ClipItem {
        ClipItem(
            id: id,
            content: content,
            date: date,
            sourceAppName: sourceAppName,
            sourceAppBundleID: sourceAppBundleID,
            richTextData: nil,
            richTextType: richTextType,
            contentHash: contentHash
        )
    }
}

extension ClipItem: Equatable {
    static func == (lhs: ClipItem, rhs: ClipItem) -> Bool {
        lhs.id == rhs.id
    }
}

extension ClipItem {
    /// Whether this item matches a search query. `query` must already be
    /// lowercased and whitespace-trimmed. Matches text content, file names, and
    /// the source app name; images only match via their source app.
    func matches(lowercasedQuery query: String) -> Bool {
        if let name = sourceAppName?.lowercased(), name.contains(query) { return true }
        switch content {
        case .text(let text):
            return text.lowercased().contains(query)
        case .image, .storedImage:
            return false
        case .fileURLs(let urls):
            return urls.contains { $0.lastPathComponent.lowercased().contains(query) }
        }
    }
}

extension ClipItem {
    func asRecord() -> ClipRecord {
        switch content {
        case .text(let text):
            return ClipRecord(
                id: id, date: date, contentType: "text", textContent: text,
                sourceAppName: sourceAppName, sourceAppBundleID: sourceAppBundleID,
                richTextData: richTextData, richTextType: richTextType,
                contentHash: contentHash
            )
        case .image(let data):
            return ClipRecord(
                id: id, date: date, contentType: "image", imageData: data,
                sourceAppName: sourceAppName, sourceAppBundleID: sourceAppBundleID,
                contentHash: contentHash
            )
        case .storedImage:
            return ClipRecord(
                id: id, date: date, contentType: "image", imageData: nil,
                sourceAppName: sourceAppName, sourceAppBundleID: sourceAppBundleID,
                contentHash: contentHash
            )
        case .fileURLs(let urls):
            let data = try? JSONEncoder().encode(urls.map(\.absoluteString))
            let json = data.flatMap { String(data: $0, encoding: .utf8) }
            return ClipRecord(
                id: id, date: date, contentType: "fileURLs", fileURLsJSON: json,
                sourceAppName: sourceAppName, sourceAppBundleID: sourceAppBundleID,
                contentHash: contentHash
            )
        }
    }

    init?(from record: ClipRecord) {
        switch record.contentType {
        case "text":
            guard let text = record.textContent else { return nil }
            self.init(
                id: record.id, content: .text(text), date: record.date,
                sourceAppName: record.sourceAppName,
                sourceAppBundleID: record.sourceAppBundleID,
                richTextData: record.richTextData, richTextType: record.richTextType,
                contentHash: record.contentHash
            )
        case "image":
            let content: ClipContent = record.imageData.map { .image($0) } ?? .storedImage
            self.init(
                id: record.id, content: content, date: record.date,
                sourceAppName: record.sourceAppName,
                sourceAppBundleID: record.sourceAppBundleID,
                contentHash: record.contentHash ?? record.id.uuidString
            )
        case "fileURLs":
            guard let jsonStr = record.fileURLsJSON,
                  let data = jsonStr.data(using: .utf8),
                  let strings = try? JSONDecoder().decode([String].self, from: data)
            else { return nil }
            self.init(
                id: record.id,
                content: .fileURLs(strings.compactMap(URL.init(string:))),
                date: record.date,
                sourceAppName: record.sourceAppName,
                sourceAppBundleID: record.sourceAppBundleID,
                contentHash: record.contentHash
            )
        default:
            return nil
        }
    }
}

/// Fast single-line preview helper that avoids splitting multi-MB strings.
enum ClipTextPreview {
    static func firstLine(of text: String, maxCharacters: Int = 200) -> String {
        guard maxCharacters > 0 else { return "" }
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, !text[index].isNewline, text[index].isWhitespace {
                index = text.index(after: index)
            }
            if index == text.endIndex { break }
            if text[index].isNewline {
                index = text.index(after: index)
                continue
            }
            let contentStart = index
            var count = 0
            while index < text.endIndex, !text[index].isNewline, count < maxCharacters {
                index = text.index(after: index)
                count += 1
            }
            let slice = text[contentStart..<index]
            if index == text.endIndex || text[index].isNewline {
                return slice.trimmingCharacters(in: .whitespaces)
            }
            return String(slice)
        }
        return ""
    }
}

/// Observable store of recent clipboard entries, newest first, with O(1) hash dedup,
/// lazy blob loading from SQLite, and a size cap.
@MainActor
final class ClipboardHistory: ObservableObject {
    @Published private(set) var items: [ClipItem] = []

    private var store: ClipStore?
    private let maxItems = 10_000
    private let maxInMemoryImages = 8
    private let maxInMemoryRichText = 8
    private var hashToID: [String: UUID] = [:]
    private var fetchedImages = LRUCache<UUID, Data>(capacity: 8)
    var onClear: (() -> Void)?

    func configure(store: ClipStore) {
        self.store = store
        loadFromStore()
    }

    private func loadFromStore() {
        guard let store, let records = try? store.loadMetadata() else { return }
        items = records.compactMap { ClipItem(from: $0) }
        fetchedImages.removeAll()
        rebuildHashIndex()
    }

    private func rebuildHashIndex() {
        hashToID.removeAll(keepingCapacity: true)
        for item in items where hashToID[item.contentHash] == nil {
            hashToID[item.contentHash] = item.id
        }
    }

    func imageData(for item: ClipItem) -> Data? {
        switch item.content {
        case .image(let data):
            return data
        case .storedImage:
            if let cached = fetchedImages.value(forKey: item.id) {
                return cached
            }
            guard let data = try? store?.loadImageData(id: item.id) else { return nil }
            fetchedImages.set(data, forKey: item.id)
            return data
        case .text, .fileURLs:
            return nil
        }
    }

    func richText(for item: ClipItem) -> (data: Data, type: String)? {
        guard let type = item.richTextType else { return nil }
        if let data = item.richTextData { return (data, type) }
        guard let data = try? store?.loadRichTextData(id: item.id) else { return nil }
        return (data, type)
    }

    func add(
        _ content: ClipContent,
        sourceAppName: String? = nil,
        sourceAppBundleID: String? = nil,
        richTextData: Data? = nil,
        richTextType: String? = nil
    ) {
        if case .storedImage = content { return }
        if case .text(let text) = content,
           text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }

        let hash = ClipContentHash.hash(for: content)
        var preservedName = sourceAppName
        var preservedBundleID = sourceAppBundleID

        if let existingID = hashToID[hash],
           let existingIndex = items.firstIndex(where: { $0.id == existingID }) {
            let old = items.remove(at: existingIndex)
            removeCachedImage(id: old.id)
            deleteFromStore(id: old.id)
            // When deduplicating, preserve the original item's source app so that
            // re-selecting from the history panel doesn't overwrite the origin.
            preservedName = old.sourceAppName
            preservedBundleID = old.sourceAppBundleID
        }

        let newItem = ClipItem(
            content: content, date: Date(),
            sourceAppName: preservedName,
            sourceAppBundleID: preservedBundleID,
            richTextData: richTextData,
            richTextType: richTextType,
            contentHash: hash
        )
        items.insert(newItem, at: 0)
        hashToID[hash] = newItem.id
        insertIntoStore(newItem)
        demoteExcessInMemoryImages()
        demoteExcessInMemoryRichText()

        if items.count > maxItems {
            let overflow = items.count - maxItems
            let toRemove = Array(items.suffix(overflow))
            items.removeLast(overflow)
            for item in toRemove {
                if hashToID[item.contentHash] == item.id {
                    hashToID.removeValue(forKey: item.contentHash)
                }
                removeCachedImage(id: item.id)
                deleteFromStore(id: item.id)
            }
        }
    }

    func clear() {
        items.removeAll()
        hashToID.removeAll()
        fetchedImages.removeAll()
        store?.deleteAllBackground()
        onClear?()
        NotificationCenter.default.post(name: Self.didClearNotification, object: self)
    }

    func flush() {
        store?.flushWrites()
    }

    static let didClearNotification = Notification.Name("keymonster.clipboardHistoryDidClear")

    private func demoteExcessInMemoryImages() {
        guard store != nil else { return }
        var inlineCount = 0
        for index in items.indices {
            if case .image = items[index].content {
                inlineCount += 1
                if inlineCount > maxInMemoryImages {
                    items[index] = items[index].demotedToStoredImage()
                }
            }
        }
    }

    private func demoteExcessInMemoryRichText() {
        guard store != nil else { return }
        var inlineCount = 0
        for index in items.indices where items[index].richTextData != nil {
            inlineCount += 1
            if inlineCount > maxInMemoryRichText {
                items[index] = items[index].demotedToLazyRichText()
            }
        }
    }

    private func removeCachedImage(id: UUID) {
        fetchedImages.removeValue(forKey: id)
    }

    private func insertIntoStore(_ item: ClipItem) {
        store?.insertBackground(item.asRecord())
    }

    private func deleteFromStore(id: UUID) {
        store?.deleteBackground(id: id)
    }
}
