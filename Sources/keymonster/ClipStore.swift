import CryptoKit
import Foundation
import GRDB
import os.log

private let clipStoreLog = Logger(subsystem: "keymonster", category: "clipstore")

/// Deterministic content hash for O(1) duplicate detection without keeping full
/// image or multi-megabyte blobs resident in memory.
enum ClipContentHash {
    static func hash(for content: ClipContent) -> String {
        switch content {
        case .text(let text):
            return sha256(prefix: "t:", data: Data(text.utf8))
        case .image(let data):
            return sha256(prefix: "i:", data: data)
        case .storedImage:
            return sha256(prefix: "s:", data: Data(UUID().uuidString.utf8))
        case .fileURLs(let urls):
            let joined = urls.map(\.absoluteString).sorted().joined(separator: "\0")
            return sha256(prefix: "f:", data: Data(joined.utf8))
        }
    }

    static func hash(for record: ClipRecord) -> String? {
        switch record.contentType {
        case "text":
            return record.textContent.map { sha256(prefix: "t:", data: Data($0.utf8)) }
        case "image":
            return record.imageData.map { sha256(prefix: "i:", data: $0) }
        case "fileURLs":
            guard let jsonStr = record.fileURLsJSON,
                  let data = jsonStr.data(using: .utf8),
                  let strings = try? JSONDecoder().decode([String].self, from: data) else { return nil }
            let joined = strings.sorted().joined(separator: "\0")
            return sha256(prefix: "f:", data: Data(joined.utf8))
        default:
            return nil
        }
    }

    private static func sha256(prefix: String, data: Data) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(prefix.utf8))
        hasher.update(data: data)
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// One persisted clipboard row. Mirrors the columns of the `clipItem` table;
/// `ClipItem` is the in-memory/UI form and converts to and from this.
struct ClipRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    var id: UUID
    var date: Date
    var contentType: String  // "text" | "image" | "fileURLs"
    var textContent: String?
    var imageData: Data?
    var fileURLsJSON: String?
    var sourceAppName: String?
    var sourceAppBundleID: String?
    var richTextData: Data?
    var richTextType: String?
    var contentHash: String?

    static let databaseTableName = "clipItem"

    init(
        id: UUID,
        date: Date,
        contentType: String,
        textContent: String? = nil,
        imageData: Data? = nil,
        fileURLsJSON: String? = nil,
        sourceAppName: String? = nil,
        sourceAppBundleID: String? = nil,
        richTextData: Data? = nil,
        richTextType: String? = nil,
        contentHash: String? = nil
    ) {
        self.id = id
        self.date = date
        self.contentType = contentType
        self.textContent = textContent
        self.imageData = imageData
        self.fileURLsJSON = fileURLsJSON
        self.sourceAppName = sourceAppName
        self.sourceAppBundleID = sourceAppBundleID
        self.richTextData = richTextData
        self.richTextType = richTextType
        self.contentHash = contentHash
    }
}

/// Persistence boundary for clipboard history, kept narrow so `ClipboardHistory`
/// can be tested against an in-memory store (see `SQLiteClipStore.inMemory()`).
protocol ClipStore: Sendable {
    func load() throws -> [ClipRecord]
    func loadMetadata() throws -> [ClipRecord]
    func loadImageData(id: UUID) throws -> Data?
    func loadRichTextData(id: UUID) throws -> Data?
    func insert(_ record: ClipRecord) throws
    func delete(id: UUID) throws
    func deleteAll() throws
    func insertBackground(_ record: ClipRecord)
    func deleteBackground(id: UUID)
    func deleteAllBackground()
    func flushWrites()
}

extension ClipStore {
    func loadMetadata() throws -> [ClipRecord] { try load() }
    func loadImageData(id: UUID) throws -> Data? { nil }
    func loadRichTextData(id: UUID) throws -> Data? { nil }
    func insertBackground(_ record: ClipRecord) { try? insert(record) }
    func deleteBackground(id: UUID) { try? delete(id: id) }
    func deleteAllBackground() { try? deleteAll() }
    func flushWrites() {}
}

/// SQLite-backed `ClipStore` using GRDB. Unlike SwiftData this works the same
/// whether the process is a bare executable or a real `.app` bundle, so it has
/// no bundle-identifier requirement and is usable directly from tests.
final class SQLiteClipStore: ClipStore {
    private let dbQueue: DatabaseQueue
    private let writeQueue = DispatchQueue(label: "keymonster.clipstore.write", qos: .utility)

    init(_ dbQueue: DatabaseQueue) throws {
        self.dbQueue = dbQueue
        try migrate()
    }

    convenience init(url: URL) throws {
        var config = Configuration()
        config.prepareDatabase { database in
            try database.execute(sql: "PRAGMA journal_mode = WAL")
        }
        try self.init(DatabaseQueue(path: url.path, configuration: config))
    }

    /// An ephemeral, in-memory store for tests.
    static func inMemory() throws -> SQLiteClipStore {
        try SQLiteClipStore(DatabaseQueue())
    }

    /// The on-disk location of the user's history database, creating the
    /// containing directory if needed. Shared by the app and the snapshot tool
    /// so both read and write the same file.
    static func defaultURL() throws -> URL {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("keymonster")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.sqlite")
    }

    private func migrate() throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("createClipItem") { database in
            try database.create(table: ClipRecord.databaseTableName) { table in
                table.primaryKey("id", .blob)
                table.column("date", .datetime).notNull().indexed()
                table.column("contentType", .text).notNull()
                table.column("textContent", .text)
                table.column("imageData", .blob)
                table.column("fileURLsJSON", .text)
                table.column("sourceAppName", .text)
                table.column("sourceAppBundleID", .text)
            }
        }
        migrator.registerMigration("addRichText") { database in
            try database.alter(table: ClipRecord.databaseTableName) { table in
                table.add(column: "richTextData", .blob)
                table.add(column: "richTextType", .text)
            }
        }
        migrator.registerMigration("addContentHash") { database in
            try database.alter(table: ClipRecord.databaseTableName) { table in
                table.add(column: "contentHash", .text)
            }
            try database.create(
                index: "clipItem_on_contentHash",
                on: ClipRecord.databaseTableName,
                columns: ["contentHash"]
            )
            let existing = try ClipRecord.fetchAll(database)
            for var record in existing where record.contentHash == nil {
                record.contentHash = ClipContentHash.hash(for: record)
                try record.update(database)
            }
        }
        try migrator.migrate(dbQueue)
    }

    func flushWrites() {
        writeQueue.sync {}
    }

    func load() throws -> [ClipRecord] {
        flushWrites()
        return try dbQueue.read { database in
            try ClipRecord.order(Column("date").desc).fetchAll(database)
        }
    }

    func loadMetadata() throws -> [ClipRecord] {
        flushWrites()
        return try dbQueue.read { database in
            let sql = """
                SELECT id, date, contentType, textContent, NULL AS imageData,
                       fileURLsJSON, sourceAppName, sourceAppBundleID,
                       NULL AS richTextData, richTextType, contentHash
                FROM clipItem
                ORDER BY date DESC
                """
            return try ClipRecord.fetchAll(database, sql: sql)
        }
    }

    func loadImageData(id: UUID) throws -> Data? {
        flushWrites()
        return try dbQueue.read { database in
            try Data.fetchOne(database, sql: "SELECT imageData FROM clipItem WHERE id = ?", arguments: [id])
        }
    }

    func loadRichTextData(id: UUID) throws -> Data? {
        flushWrites()
        return try dbQueue.read { database in
            try Data.fetchOne(database, sql: "SELECT richTextData FROM clipItem WHERE id = ?", arguments: [id])
        }
    }

    func insert(_ record: ClipRecord) throws {
        flushWrites()
        try dbQueue.write { database in try record.insert(database) }
    }

    func delete(id: UUID) throws {
        flushWrites()
        _ = try dbQueue.write { database in try ClipRecord.deleteOne(database, key: ["id": id]) }
    }

    func deleteAll() throws {
        flushWrites()
        _ = try dbQueue.write { database in try ClipRecord.deleteAll(database) }
    }

    func insertBackground(_ record: ClipRecord) {
        writeQueue.async { [dbQueue] in
            do {
                try dbQueue.write { database in try record.insert(database) }
            } catch {
                clipStoreLog.error("clip insert failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func deleteBackground(id: UUID) {
        writeQueue.async { [dbQueue] in
            do {
                _ = try dbQueue.write { database in try ClipRecord.deleteOne(database, key: ["id": id]) }
            } catch {
                clipStoreLog.error("clip delete failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func deleteAllBackground() {
        writeQueue.async { [dbQueue] in
            do {
                _ = try dbQueue.write { database in try ClipRecord.deleteAll(database) }
            } catch {
                clipStoreLog.error("clip deleteAll failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
