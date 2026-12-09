import SwiftUI

/// SwiftUI body of the Notification Finder Palette: searchable list of live
/// banners and Notification Center items on the left, full message + keyboard-
/// shortcut actions on the right.
struct NotificationFinderContent: View {
    @ObservedObject var model: NotificationFinderViewModel

    var onActivate: (NotificationEntry) -> Void = { _ in }
    var onCustomAction: (NotificationAction, NotificationEntry) -> Void = { _, _ in }
    var onDismissEntry: (NotificationEntry) -> Void = { _ in }
    var onDismissAll: () -> Void = {}

    var body: some View {
        FinderPanelContainer(
            size: FinderPanelSize.history,
            focusBump: model.focusBump,
            searchText: $model.searchText,
            searchPlaceholder: "Search notifications"
        ) {
            header
        } content: {
            content
        } footer: {
            footer
        }
    }

    private var header: some View {
        HStack(spacing: 10 * uiScale) {
            Image(systemName: "bell.badge")
                .font(.system(size: 18 * uiScale))
                .foregroundStyle(.tint)
                .frame(width: 26 * uiScale, height: 26 * uiScale)

            VStack(alignment: .leading, spacing: 1 * uiScale) {
                Text("Notifications")
                    .font(.system(size: 17 * uiScale, weight: .semibold))
                let count = model.items.count
                Text(count == 0 ? "Empty" : "\(count) notification\(count == 1 ? "" : "s")")
                    .font(.system(size: 12 * uiScale))
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.items.isEmpty {
            FinderCenteredMessage(
                icon: "bell.slash",
                title: "No notifications",
                subtitle: "Nothing on screen or in Notification Center"
            )
        } else if model.filteredItems.isEmpty {
            FinderCenteredMessage(
                icon: "magnifyingglass",
                title: "No matches",
                subtitle: "Try a different search"
            )
        } else {
            HStack(spacing: 0) {
                leftList
                Divider().opacity(0.4)
                rightDetail
            }
        }
    }

    private var leftList: some View {
        FinderScrollableList(items: model.filteredItems, selectedID: model.selectedID) { entry in
            NotificationListRow(entry: entry, isSelected: entry.id == model.selectedID) {
                if model.selectedID == entry.id {
                    onActivate(entry)
                } else {
                    model.selectedID = entry.id
                }
            }
        }
        .frame(width: 230 * uiScale)
    }

    @ViewBuilder
    private var rightDetail: some View {
        if let entry = model.selectedItem {
            NotificationDetailPane(
                entry: entry,
                onActivate: { onActivate(entry) },
                onCustomAction: { onCustomAction($0, entry) },
                onDismiss: { onDismissEntry(entry) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text("Select a notification")
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var footer: some View {
        HStack {
            Button(role: .destructive, action: onDismissAll) {
                Label("Dismiss All", systemImage: "bell.slash")
            }
            .disabled(model.items.isEmpty)

            Spacer()

            Text("↑↓ / ⌃N/P navigate · ↩ open · ⌃D dismiss · ⎋ close")
                .font(.system(size: 10 * uiScale))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16 * uiScale)
        .padding(.vertical, 11 * uiScale)
    }
}

private struct NotificationListRow: View {
    let entry: NotificationEntry
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        FinderSelectableRow(isSelected: isSelected, verticalPadding: 7, onTap: onTap) {
            VStack(alignment: .leading, spacing: 3 * uiScale) {
                HStack(spacing: 5 * uiScale) {
                    if entry.isLiveBanner {
                        Circle()
                            .fill(.green)
                            .frame(width: 6 * uiScale, height: 6 * uiScale)
                    }
                    Text(entry.appName)
                        .font(.system(size: 11 * uiScale, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if entry.isStack {
                        Text("Stack")
                            .font(.system(size: 9.5 * uiScale, weight: .semibold))
                            .padding(.horizontal, 5 * uiScale)
                            .padding(.vertical, 1 * uiScale)
                            .background(.primary.opacity(0.1))
                            .clipShape(Capsule())
                    }
                    Spacer()
                }
                Text(entry.title)
                    .font(.system(size: 12.5 * uiScale, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !entry.body.isEmpty {
                    Text(entry.body)
                        .font(.system(size: 11 * uiScale))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

private struct NotificationDetailPane: View {
    let entry: NotificationEntry
    let onActivate: () -> Void
    let onCustomAction: (NotificationAction) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12 * uiScale) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8 * uiScale) {
                    badgesRow
                    Text(entry.title)
                        .font(.system(size: 15 * uiScale, weight: .semibold))
                        .textSelection(.enabled)
                    if !entry.body.isEmpty {
                        Text(entry.body)
                            .font(.system(size: 13 * uiScale))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider().opacity(0.4)
            actionButtons
        }
        .padding(16 * uiScale)
    }

    private var badgesRow: some View {
        HStack(spacing: 6 * uiScale) {
            Text(entry.appName)
                .font(.system(size: 12 * uiScale, weight: .semibold))
                .foregroundStyle(.secondary)
            pill(
                entry.isLiveBanner ? "On screen" : "Notification Center",
                tint: entry.isLiveBanner ? .green : .secondary
            )
            if entry.isStack {
                pill("Stack", tint: .blue)
            }
            Spacer()
        }
    }

    private func pill(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.system(size: 10 * uiScale, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6 * uiScale)
            .padding(.vertical, 2 * uiScale)
            .background(tint.opacity(0.14))
            .clipShape(Capsule())
    }

    private var actionButtons: some View {
        VStack(spacing: 6 * uiScale) {
            ActionButtonRow(
                title: entry.isStack ? "Expand / Open" : "Open",
                shortcut: "↩",
                isPrimary: true,
                action: onActivate
            )
            ForEach(Array(entry.customActions.enumerated()), id: \.element.id) { index, action in
                ActionButtonRow(
                    title: action.title,
                    shortcut: index < 9 ? "⌘\(index + 1)" : nil,
                    isPrimary: false
                ) {
                    onCustomAction(action)
                }
            }
            if entry.dismissAction != nil {
                ActionButtonRow(
                    title: entry.isStack ? "Clear All in Stack" : "Dismiss",
                    shortcut: "⌃D",
                    isPrimary: false,
                    isDestructive: true,
                    action: onDismiss
                )
            }
        }
    }
}

private struct ActionButtonRow: View {
    let title: String
    let shortcut: String?
    let isPrimary: Bool
    var isDestructive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5 * uiScale, weight: isPrimary ? .semibold : .regular))
                    .foregroundStyle(isDestructive ? .red : .primary)
                Spacer()
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11 * uiScale, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6 * uiScale)
                        .padding(.vertical, 2 * uiScale)
                        .background(.primary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 4 * uiScale, style: .continuous))
                }
            }
            .padding(.horizontal, 10 * uiScale)
            .padding(.vertical, 6 * uiScale)
            .background(
                RoundedRectangle(cornerRadius: 7 * uiScale, style: .continuous)
                    .fill(isPrimary ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
