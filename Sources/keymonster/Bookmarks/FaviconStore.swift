import AppKit
import ImageIO

struct FaviconCacheLimits: Sendable {
    var maxMemoryImages: Int = 256
    var maxDiskFiles: Int = 512
    var maxDiskBytes: Int = 16 * 1024 * 1024
    var negativeCacheTTL: TimeInterval = 600
}

private final class FaviconRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, FaviconURLPolicy.isPublicFetchableURL(url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

/// Fetches and disk-caches favicons for bookmarked sites, keyed by host.
/// Tries each host's own `/favicon.ico` first; if that's missing or invalid,
/// falls back to fetching the homepage and following the `<link rel="icon">`
/// it declares (see `FaviconLinkParser`) — needed for sites built on
/// Webflow, Squarespace, and similar, which only declare an icon that way,
/// often on a different host/CDN. No third-party favicon-resolution service
/// either way, so coverage is still best-effort: a site with neither has no
/// cached favicon, and its row falls back to a generic glyph. Disk cache is
/// bounded by file count and total byte size (oldest-modified evicted first);
/// negative results are cached for `negativeCacheTTL`.
@MainActor
final class FaviconStore: ObservableObject {
    static let shared = FaviconStore()

    private static let maxResponseBytes = 2 * 1024 * 1024
    nonisolated private static let redirectGuard = FaviconRedirectGuard()
    nonisolated private static let fetchSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        return URLSession(configuration: config, delegate: redirectGuard, delegateQueue: nil)
    }()

    /// Decoded favicons, keyed by lowercased host.
    @Published private(set) var images: [String: NSImage] = [:]

    private var inFlight: Set<String> = []
    private var cache: LRUCache<String, NSImage>
    private var failedAt: [String: Date] = [:]
    private let cacheDirectory: URL
    private let limits: FaviconCacheLimits
    private let now: @MainActor () -> Date
    /// The network edge, injectable for tests. Returns nil on any failure
    /// (offline, 404, non-2xx) rather than throwing — a missing favicon isn't
    /// an error worth reporting anywhere.
    private let fetchData: @MainActor (URL) async -> Data?

    init(
        cacheDirectory: URL = FaviconStore.defaultCacheDirectory(),
        limits: FaviconCacheLimits = FaviconCacheLimits(),
        fetchData: @escaping @MainActor (URL) async -> Data? = FaviconStore.defaultFetch,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.cacheDirectory = cacheDirectory
        self.limits = limits
        self.cache = LRUCache(capacity: max(1, limits.maxMemoryImages))
        self.fetchData = fetchData
        self.now = now
    }

    convenience init(
        cacheDirectory: URL = FaviconStore.defaultCacheDirectory(),
        maxCachedImages: Int = 256,
        negativeCacheTTL: TimeInterval = 600,
        fetchData: @escaping @MainActor (URL) async -> Data? = FaviconStore.defaultFetch,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.init(
            cacheDirectory: cacheDirectory,
            limits: FaviconCacheLimits(
                maxMemoryImages: maxCachedImages,
                negativeCacheTTL: negativeCacheTTL
            ),
            fetchData: fetchData,
            now: now
        )
    }

    static func defaultCacheDirectory() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("keymonster")
            .appendingPathComponent("favicons")
    }

    private static func defaultFetch(_ url: URL) async -> Data? {
        guard FaviconURLPolicy.isPublicFetchableURL(url) else { return nil }
        guard let (bytes, response) = try? await fetchSession.bytes(from: url),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              http.expectedContentLength <= Int64(maxResponseBytes) else {
            return nil
        }
        var data = Data()
        if http.expectedContentLength > 0 {
            data.reserveCapacity(Int(http.expectedContentLength))
        }
        do {
            for try await byte in bytes {
                guard data.count < maxResponseBytes else { return nil }
                data.append(byte)
            }
            return data
        } catch {
            return nil
        }
    }

    /// The host a bookmark's favicon is keyed by, or nil for non-public / unparseable urls.
    static func host(of urlString: String) -> String? {
        guard let url = URL(string: urlString),
              FaviconURLPolicy.isAllowedScheme(url),
              let host = url.host?.lowercased(),
              FaviconURLPolicy.isPublicHost(host) else {
            return nil
        }
        return host
    }

    /// Loads the favicon for `urlString`'s host — from memory, then disk,
    /// then a network fetch — publishing it via `images` once available. Safe
    /// to call repeatedly (e.g. once per row appearance): a host that's
    /// already cached, recently failed, or already being fetched is a no-op.
    func request(for urlString: String) async {
        guard let host = Self.host(of: urlString) else { return }
        if let hit = cache.value(forKey: host) {
            images[host] = hit
            return
        }
        guard !inFlight.contains(host) else { return }
        let current = now()
        pruneExpiredFailures(before: current)
        if let failed = failedAt[host], current.timeIntervalSince(failed) < limits.negativeCacheTTL {
            return
        }
        inFlight.insert(host)
        defer { inFlight.remove(host) }

        let file = cacheFile(for: host)
        if let cached = await Self.loadImageFromDisk(at: file) {
            guard !Task.isCancelled else { return }
            store(cached, for: host)
            return
        }
        guard !Task.isCancelled else { return }
        guard let fetched = await fetchIcon(host: host) else {
            if !Task.isCancelled {
                failedAt[host] = now()
            }
            return
        }
        guard !Task.isCancelled else { return }
        store(fetched.image, for: host)
        let cacheLimits = limits
        await Task.detached(priority: .utility) {
            Self.saveToDisk(data: fetched.data, at: file, limits: cacheLimits)
        }.value
    }

    private func pruneExpiredFailures(before date: Date) {
        failedAt = failedAt.filter { date.timeIntervalSince($0.value) < limits.negativeCacheTTL }
    }

    private func store(_ image: NSImage, for host: String) {
        failedAt.removeValue(forKey: host)
        cache.set(image, forKey: host)
        images = cache.snapshot
    }

    /// `/favicon.ico` first; if that's missing or isn't a decodable image,
    /// fetches the homepage and follows its declared `<link rel="icon">`.
    private func fetchIcon(host: String) async -> (image: NSImage, data: Data)? {
        guard let root = URL(string: "https://\(host)/") else { return nil }
        // .absoluteURL: a bare URL(string:relativeTo:) keeps its base and
        // relative parts separate rather than resolving eagerly, so it won't
        // == an absolute URL literal even when .absoluteString matches.
        if let direct = URL(string: "favicon.ico", relativeTo: root)?.absoluteURL,
           let data = await fetchData(direct),
           let image = await Self.decodeDownsampled(data) {
            return (image, data)
        }
        guard let html = await fetchData(root) else { return nil }
        let iconURL: URL? = await Task.detached(priority: .utility) {
            guard let text = String(data: html, encoding: .utf8) else { return nil }
            return FaviconLinkParser.iconURL(in: text, pageURL: root)
        }.value
        guard let iconURL,
              let data = await fetchData(iconURL),
              let image = await Self.decodeDownsampled(data) else {
            return nil
        }
        return (image, data)
    }

    private func cacheFile(for host: String) -> URL {
        cacheDirectory
            .appendingPathComponent(FaviconURLPolicy.cacheFilename(for: host))
            .appendingPathExtension("ico")
    }

    private static func loadImageFromDisk(at file: URL) async -> NSImage? {
        let data: Data? = await Task.detached(priority: .utility) {
            try? Data(contentsOf: file)
        }.value
        guard let data else { return nil }
        return await decodeDownsampled(data)
    }

    private static func decodeDownsampled(_ data: Data) async -> NSImage? {
        let cgImage: CGImage? = await Task.detached(priority: .utility) {
            downsampleCGImage(data: data, maxPixelSize: 32)
        }.value
        guard let cgImage else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    nonisolated private static func downsampleCGImage(data: Data, maxPixelSize: Int) -> CGImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }

    nonisolated private static func saveToDisk(data: Data, at file: URL, limits: FaviconCacheLimits) {
        let directory = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic])
        pruneDiskCache(in: directory, maxFiles: limits.maxDiskFiles, maxBytes: limits.maxDiskBytes)
    }

    nonisolated private static func pruneDiskCache(in directory: URL, maxFiles: Int, maxBytes: Int) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return }
        struct Entry { let url: URL; let size: Int; let modified: Date }
        var entries: [Entry] = []
        var totalBytes = 0
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            let size = values.fileSize ?? 0
            let modified = values.contentModificationDate ?? .distantPast
            entries.append(Entry(url: url, size: size, modified: modified))
            totalBytes += size
        }
        guard entries.count > maxFiles || totalBytes > maxBytes else { return }
        entries.sort { $0.modified < $1.modified }
        var remaining = entries.count
        for entry in entries {
            guard remaining > maxFiles || totalBytes > maxBytes else { break }
            try? FileManager.default.removeItem(at: entry.url)
            remaining -= 1
            totalBytes -= entry.size
        }
    }
}
