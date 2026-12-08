import SwiftUI

/// The menu-finder panel's contents: a header with the active app's name, a
/// search field, and a single-column list of that app's menu items ranked by the
/// query. Styled to match the history panel.
struct MenuFinderContent: View {
    @ObservedObject var model: MenuFinderViewModel

    var onActivate: (MenuBarItem) -> Void = { _ in }

    var body: some View {
        FinderPanelContainer(
            size: FinderPanelSize.compact,
            focusBump: model.focusBump,
            searchText: $model.searchText,
            searchPlaceholder: "Search menus"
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
            Image(systemName: "filemenu.and.selection")
                .font(.system(size: 18 * uiScale))
                .foregroundStyle(.tint)
                .frame(width: 26 * uiScale, height: 26 * uiScale)

            VStack(alignment: .leading, spacing: 1 * uiScale) {
                Text("Menu Search")
                    .font(.system(size: 17 * uiScale, weight: .semibold))
                Text(model.appName.isEmpty ? "Active app" : model.appName)
                    .font(.system(size: 12 * uiScale))
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if model.items.isEmpty {
            FinderCenteredMessage(
                icon: "menubar.rectangle",
                title: "No menu items",
                subtitle: "This app didn't expose any menus"
            )
        } else if model.filteredItems.isEmpty {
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
        FinderScrollableList(items: model.filteredItems, selectedID: model.selectedID) { item in
            MenuItemRow(item: item, isSelected: item.id == model.selectedID) {
                model.selectedID = item.id
                onActivate(item)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Spacer()
            Text("⌃N/P navigate · ↩ run")
                .font(.system(size: 10 * uiScale))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16 * uiScale)
        .padding(.vertical, 11 * uiScale)
    }
}

// MARK: - Row

private struct MenuItemRow: View {
    let item: MenuBarItem
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        FinderSelectableRow(isSelected: isSelected, verticalPadding: 7, onTap: onTap) {
            HStack(spacing: 6 * uiScale) {
                // The breadcrumb, with the leaf item emphasized over its path.
                Text(pathPrefix)
                    .foregroundStyle(.secondary)
                + Text(item.title)
                    .foregroundStyle(.primary)
            }
            .font(.system(size: 13 * uiScale))
            .lineLimit(1)
            .truncationMode(.middle)
        }
    }

    /// The ancestor path with a trailing separator, e.g. `"File › "`; empty for a
    /// top-level item.
    private var pathPrefix: String {
        item.path.isEmpty ? "" : item.path.joined(separator: " › ") + " › "
    }
}
