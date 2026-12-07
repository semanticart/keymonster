import SwiftUI
import AppKit

/// The bookmarks-finder panel's contents: a header, a search field, and a
/// single-column list of bookmarks ranked by title against the query. Styled
/// to match the history and menu-search panels.
struct BookmarksFinderContent: View {
    @ObservedObject var model: BookmarksFinderViewModel
    @ObservedObject private var favicons = FaviconStore.shared

    var onActivate: (Bookmark) -> Void = { _ in }

    var body: some View {
        FinderPanelContainer(
            size: FinderPanelSize.compact,
            focusBump: model.focusBump,
            searchText: $model.searchText,
            searchPlaceholder: "Search or paste a query"
        ) {
            header
        } content: {
            content
        } footer: {
            footer
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10 * uiScale) {
            Image(systemName: "command")
                .font(.system(size: 18 * uiScale))
                .foregroundStyle(.tint)
                .frame(width: 26 * uiScale, height: 26 * uiScale)

            Text("Palette")
                .font(.system(size: 17 * uiScale, weight: .semibold))

            Spacer()
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if model.bookmarks.isEmpty && model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            FinderCenteredMessage(
                icon: "bookmark",
                title: "No bookmarks",
                subtitle: "Add some from the Palette tab in Settings"
            )
        } else if model.filteredBookmarks.isEmpty {
            FinderCenteredMessage(
                icon: "magnifyingglass",
                title: "No matches",
                subtitle: "Try a different search"
            )
        } else {
            list
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 3 * uiScale) {
                    ForEach(model.filteredBookmarks) { bookmark in
                        BookmarkRow(
                            bookmark: bookmark,
                            isSelected: bookmark.id == model.selectedID,
                            favicon: favicon(for: bookmark)
                        ) {
                            model.selectedID = bookmark.id
                            onActivate(bookmark)
                        }
                        .id(bookmark.id)
                    }
                }
                .padding(6 * uiScale)
            }
            .onChange(of: model.selectedID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    private func favicon(for bookmark: Bookmark) -> NSImage? {
        guard bookmark.icon == nil, !bookmark.isLocalPath else { return nil }
        return FaviconStore.host(of: bookmark.url).flatMap { favicons.images[$0] }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Spacer()
            Text("⌃N/P navigate · ↩ open")
                .font(.system(size: 10 * uiScale))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16 * uiScale)
        .padding(.vertical, 11 * uiScale)
    }
}

// MARK: - Row

@MainActor
private enum RowIconCache {
    private static var images: [String: NSImage] = [:]
    private static let limit = 256

    static func localIcon(for path: String) -> NSImage {
        let key = "local:" + path
        if let cached = images[key] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        store(icon, for: key)
        return icon
    }

    static func customIcon(for spec: String?) -> NSImage? {
        guard let spec else { return nil }
        let key = "custom:" + spec
        if let cached = images[key] { return cached }
        let resolved: NSImage?
        switch RowIcon(spec) {
        case .imageData(let data): resolved = NSImage(data: data)
        case .path(let path): resolved = NSImage(contentsOfFile: path) ?? NSWorkspace.shared.icon(forFile: path)
        case .symbol(let name): resolved = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        case nil: resolved = nil
        }
        if let resolved { store(resolved, for: key) }
        return resolved
    }

    private static func store(_ image: NSImage, for key: String) {
        if images.count >= limit { images.removeAll(keepingCapacity: true) }
        images[key] = image
    }
}

private struct BookmarkRow: View {
    let bookmark: Bookmark
    let isSelected: Bool
    let favicon: NSImage?
    let onTap: () -> Void

    private var localIcon: NSImage? {
        guard bookmark.isLocalPath, let path = bookmark.resolvedURL?.path else { return nil }
        return RowIconCache.localIcon(for: path)
    }

    private var customIcon: NSImage? {
        RowIconCache.customIcon(for: bookmark.icon)
    }

    var body: some View {
        FinderSelectableRow(isSelected: isSelected, verticalPadding: 6, onTap: onTap) {
            HStack(spacing: 8 * uiScale) {
                faviconView
                VStack(alignment: .leading, spacing: 1 * uiScale) {
                    Text(bookmark.title)
                        .font(.system(size: 13 * uiScale))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(bookmark.url)
                        .font(.system(size: 11 * uiScale))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .task(id: bookmark.url) {
            guard bookmark.icon == nil, !bookmark.isLocalPath else { return }
            await FaviconStore.shared.request(for: bookmark.url)
        }
    }

    @ViewBuilder
    private var faviconView: some View {
        Group {
            if let customIcon {
                Image(nsImage: customIcon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else if bookmark.isLocalPath {
                if let localIcon {
                    Image(nsImage: localIcon)
                        .resizable()
                        .interpolation(.high)
                } else {
                    Image(systemName: "folder")
                        .font(.system(size: 11 * uiScale))
                        .foregroundStyle(.secondary)
                }
            } else if let favicon {
                Image(nsImage: favicon)
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: "bookmark")
                    .font(.system(size: 11 * uiScale))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 16 * uiScale, height: 16 * uiScale)
    }
}
