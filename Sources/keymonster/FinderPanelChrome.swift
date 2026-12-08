import SwiftUI

enum FinderPanelSize {
    static let history = NSSize(width: 620 * uiScale, height: 500 * uiScale)
    static let compact = NSSize(width: 540 * uiScale, height: 460 * uiScale)
}

/// Shared floating-panel shell for Clipboard History, Menu Search, and Palette:
/// rounded material frame, header slot + search field, dividers, content slot,
/// and footer slot.
struct FinderPanelContainer<Header: View, Content: View, Footer: View>: View {
    let size: NSSize
    let focusBump: Int
    @Binding var searchText: String
    let searchPlaceholder: String
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10 * uiScale) {
                header()
                searchField
            }
            .padding(.horizontal, 18 * uiScale)
            .padding(.vertical, 14 * uiScale)

            Divider().opacity(0.4)
            content()
            Divider().opacity(0.4)
            footer()
        }
        .frame(width: size.width, height: size.height)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16 * uiScale, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16 * uiScale, style: .continuous)
                .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
        )
        .onAppear { searchFocused = true }
        .onChange(of: focusBump) { searchFocused = true }
    }

    private var searchField: some View {
        HStack(spacing: 7 * uiScale) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13 * uiScale))
                .foregroundStyle(.secondary)

            TextField(searchPlaceholder, text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 14 * uiScale))
                .focused($searchFocused)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13 * uiScale))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10 * uiScale)
        .padding(.vertical, 7 * uiScale)
        .background(
            RoundedRectangle(cornerRadius: 8 * uiScale, style: .continuous)
                .fill(.primary.opacity(0.06))
        )
    }
}

/// Centered empty/no-matches state shared across all floating finder panels.
struct FinderCenteredMessage: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10 * uiScale) {
            Image(systemName: icon)
                .font(.system(size: 38 * uiScale, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 16 * uiScale))
                .foregroundStyle(.secondary)
            Text(subtitle)
                .font(.system(size: 12 * uiScale))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Selectable/hoverable list row chrome shared across all floating finder panels.
struct FinderSelectableRow<Label: View>: View {
    let isSelected: Bool
    let verticalPadding: CGFloat
    let onTap: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            label()
                .padding(.horizontal, 9 * uiScale)
                .padding(.vertical, verticalPadding * uiScale)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7 * uiScale, style: .continuous)
                        .fill(.tint.opacity(isSelected ? 0.25 : (hovering ? 0.18 : 0)))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered in
            withAnimation(.easeOut(duration: 0.12)) { hovering = isHovered }
        }
    }
}

/// Pure wrapping selection navigation shared across all three finder view models.
enum FinderSelection {
    static func moved<Item: Identifiable>(
        selectedID: Item.ID?, in items: [Item], by delta: Int
    ) -> Item.ID? {
        guard !items.isEmpty else { return nil }
        if let id = selectedID, let index = items.firstIndex(where: { $0.id == id }) {
            let count = items.count
            let next = ((index + delta) % count + count) % count
            return items[next].id
        }
        return delta >= 0 ? items.first?.id : items.last?.id
    }
}

/// Shared scroll-to-selection list container used by all three finder panels.
struct FinderScrollableList<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let selectedID: Item.ID?
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 3 * uiScale) {
                    ForEach(items) { item in
                        row(item)
                            .id(item.id)
                    }
                }
                .padding(6 * uiScale)
            }
            .onChange(of: selectedID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }
}
