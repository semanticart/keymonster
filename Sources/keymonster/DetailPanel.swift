import SwiftUI
import AppKit

// MARK: - Detail Scroll Host (right panel)

/// The right panel: the full content of the selected item, top-anchored and
/// scrollable. This is a plain SwiftUI `ScrollView` because it top-anchors and
/// sizes content reliably regardless of height — the hand-rolled NSScrollView it
/// replaced left short content sitting too low and tall content clipped above the
/// fold. `ScrollViewProbe` hands the backing NSScrollView to the view model so
/// Ctrl-J/K can still drive it programmatically.
struct DetailScrollHost: View {
    let item: ClipItem
    let viewModel: HistoryViewModel

    var body: some View {
        ScrollView {
            DetailContent(item: item, history: viewModel.history)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(ScrollViewProbe(viewModel: viewModel))
        }
        // A new item resets to the top; SwiftUI otherwise keeps the prior offset.
        .onChange(of: item.id) { viewModel.scrollDetailToTop() }
    }
}

/// A zero-size NSView whose only job is to surface the NSScrollView that SwiftUI's
/// `ScrollView` is built on, so Ctrl-J/K can scroll it. `enclosingScrollView` is
/// nil until the view is in the hierarchy, so we capture it asynchronously.
private struct ScrollViewProbe: NSViewRepresentable {
    let viewModel: HistoryViewModel

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        capture(from: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        capture(from: nsView)
    }

    private func capture(from view: NSView) {
        DispatchQueue.main.async {
            if let scrollView = view.enclosingScrollView {
                viewModel.detailScrollView = scrollView
            }
        }
    }
}

// MARK: - Detail Content

@MainActor
private enum DecodedClipImageCache {
    private static var cache = LRUCache<UUID, NSImage>(capacity: 8)
    private static var clearObserver: NSObjectProtocol? = NotificationCenter.default.addObserver(
        forName: ClipboardHistory.didClearNotification,
        object: nil,
        queue: .main
    ) { _ in
        MainActor.assumeIsolated { cache.removeAll() }
    }

    static func cachedImage(for id: UUID) -> NSImage? {
        _ = clearObserver
        return cache.value(forKey: id)
    }

    static func store(_ image: NSImage, for id: UUID) {
        _ = clearObserver
        cache.set(image, forKey: id)
    }

    /// Synchronous decode for already-in-memory `.image(data)` clips so headless
    /// snapshot/screencast rendering draws them on the first pass.
    static func immediateImage(for item: ClipItem) -> NSImage? {
        if let cached = cachedImage(for: item.id) { return cached }
        guard case .image(let data) = item.content,
              let decoded = NSImage(data: data) else { return nil }
        store(decoded, for: item.id)
        return decoded
    }
}

private struct DetailContent: View {
    let item: ClipItem
    let history: ClipboardHistory
    private static let maxPreviewCharacters = 100_000
    @State private var asyncImage: NSImage?
    @State private var imageLoadFailed = false

    var body: some View {
        Group {
            switch item.content {
            case .text(let text):
                Text(previewText(text))
                    .font(.system(size: 13 * uiScale, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .image, .storedImage:
                imagePreview
                    .task(id: item.id) {
                        await loadStoredImageIfNeeded()
                    }
            case .fileURLs(let urls):
                VStack(alignment: .leading, spacing: 4 * uiScale) {
                    ForEach(urls, id: \.self) { url in
                        Text(url.path)
                            .font(.system(size: 12 * uiScale, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // Top-align so short content hugs the top instead of centering.
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(14 * uiScale)
    }

    @ViewBuilder
    private var imagePreview: some View {
        if let img = DecodedClipImageCache.immediateImage(for: item) ?? asyncImage {
            Image(nsImage: img)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if imageLoadFailed {
            Text("Unable to load image")
                .foregroundStyle(.secondary)
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func loadStoredImageIfNeeded() async {
        asyncImage = nil
        imageLoadFailed = false
        if DecodedClipImageCache.immediateImage(for: item) != nil { return }
        guard let data = history.imageData(for: item) else {
            imageLoadFailed = true
            return
        }
        let decoded = await Task.detached(priority: .userInitiated) {
            NSImage(data: data)
        }.value
        guard !Task.isCancelled else { return }
        if let decoded {
            DecodedClipImageCache.store(decoded, for: item.id)
            asyncImage = decoded
        } else {
            imageLoadFailed = true
        }
    }

    private func previewText(_ text: String) -> String {
        let leadingTrimmed = text.drop(while: \.isWhitespace)
        var cursor = leadingTrimmed.startIndex
        var count = 0
        while cursor < leadingTrimmed.endIndex && count < Self.maxPreviewCharacters {
            cursor = leadingTrimmed.index(after: cursor)
            count += 1
        }
        if cursor == leadingTrimmed.endIndex {
            return leadingTrimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(leadingTrimmed[..<cursor]) + "\n\n… truncated for preview"
    }
}
