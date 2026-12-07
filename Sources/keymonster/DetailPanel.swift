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
    private static var images: [UUID: NSImage] = [:]
    private static var order: [UUID] = []
    private static let limit = 8

    static func image(for item: ClipItem, history: ClipboardHistory) -> NSImage? {
        if let cached = images[item.id] { return cached }
        guard let data = history.imageData(for: item),
              let decoded = NSImage(data: data) else { return nil }
        images[item.id] = decoded
        order.removeAll { $0 == item.id }
        order.append(item.id)
        while order.count > limit {
            let evicted = order.removeFirst()
            images.removeValue(forKey: evicted)
        }
        return decoded
    }
}

private struct DetailContent: View {
    let item: ClipItem
    let history: ClipboardHistory
    private static let maxPreviewCharacters = 100_000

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
                if let img = DecodedClipImageCache.image(for: item, history: history) {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("Unable to load image")
                        .foregroundStyle(.secondary)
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

    private func previewText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > Self.maxPreviewCharacters else { return trimmed }
        return String(trimmed.prefix(Self.maxPreviewCharacters))
            + "\n\n… truncated for preview (\(trimmed.count) characters)"
    }
}
