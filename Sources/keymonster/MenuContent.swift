import SwiftUI
import AppKit

/// The centered panel's contents: a full-width header with search, a split
/// content area (left list + right detail), and a full-width footer.
struct MenuContent: View {
    @ObservedObject var history: ClipboardHistory
    @ObservedObject var model: HistoryViewModel

    var onActivate: ((ClipItem) -> Void)?

    private func activate(_ item: ClipItem) {
        if let onActivate {
            onActivate(item)
        } else {
            copyToPasteboard(item, history: history)
        }
    }

    var body: some View {
        FinderPanelContainer(
            size: FinderPanelSize.history,
            focusBump: model.focusBump,
            searchText: $model.searchText,
            searchPlaceholder: "Search"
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
            AppIconView()
                .frame(width: 26 * uiScale, height: 26 * uiScale)

            VStack(alignment: .leading, spacing: 1 * uiScale) {
                Text("Clipboard History")
                    .font(.system(size: 17 * uiScale, weight: .semibold))
                let count = history.items.count
                Text(history.items.isEmpty ? "Empty" : "\(count) item\(count == 1 ? "" : "s")")
                    .font(.system(size: 12 * uiScale))
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if history.items.isEmpty {
            FinderCenteredMessage(
                icon: "tray",
                title: "No clipboard history yet",
                subtitle: "Copy something to get started"
            )
        } else if model.filteredItems.isEmpty {
            FinderCenteredMessage(
                icon: "magnifyingglass",
                title: "No matches",
                subtitle: "Try a different search"
            )
        } else {
            HStack(spacing: 0) {
                leftPanel
                Divider().opacity(0.4)
                rightPanel
            }
        }
    }

    // MARK: - Left Panel

    private var leftPanel: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 3 * uiScale) {
                    ForEach(model.filteredItems) { item in
                        CompactHistoryRow(
                            item: item,
                            isSelected: item.id == model.selectedID
                        ) {
                            activate(item)
                        }
                        .id(item.id)
                    }
                }
                .padding(6 * uiScale)
            }
            .frame(width: 200 * uiScale)
            .onChange(of: model.selectedID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    // MARK: - Right Panel

    @ViewBuilder
    private var rightPanel: some View {
        if let item = model.selectedItem {
            DetailScrollHost(item: item, viewModel: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text("Select an item")
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Button(role: .destructive) {
                history.clear()
            } label: {
                Label("Clear", systemImage: "trash")
            }
            .disabled(history.items.isEmpty)

            Spacer()

            Text("⌃N/P navigate · ⌃J/K scroll · ↩ copy")
                .font(.system(size: 10 * uiScale))
                .foregroundStyle(.tertiary)
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 16 * uiScale)
        .padding(.vertical, 11 * uiScale)
    }
}

// MARK: - Compact Row (left panel)

private struct CompactHistoryRow: View {
    let item: ClipItem
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        FinderSelectableRow(isSelected: isSelected, verticalPadding: 7, onTap: onTap) {
            HStack(spacing: 8 * uiScale) {
                sourceIcon
                Text(descriptor)
                    .font(.system(size: 12 * uiScale))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.primary)
            }
        }
    }

    @ViewBuilder
    private var sourceIcon: some View {
        if let appIcon = iconForBundleID(item.sourceAppBundleID) {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: 16 * uiScale, height: 16 * uiScale)
                .clipShape(RoundedRectangle(cornerRadius: 3 * uiScale, style: .continuous))
        } else {
            Image(systemName: fallbackIcon)
                .font(.system(size: 12 * uiScale))
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 16 * uiScale)
        }
    }

    private var descriptor: String {
        switch item.content {
        case .text(let text):
            return ClipTextPreview.firstLine(of: text)
        case .image, .storedImage:
            return "Image"
        case .fileURLs(let urls):
            return urls.count == 1
                ? urls[0].lastPathComponent
                : urls.map { $0.lastPathComponent }.joined(separator: ", ")
        }
    }

    private var fallbackIcon: String {
        switch item.content {
        case .text(let text):
            let leading = text.drop(while: \.isWhitespace).prefix(8).lowercased()
            if leading.hasPrefix("http://") || leading.hasPrefix("https://") { return "link" }
            return "text.alignleft"
        case .image, .storedImage:
            return "photo"
        case .fileURLs(let urls):
            return urls.count == 1 ? "doc" : "doc.on.doc"
        }
    }
}
