import Foundation

/// Drives the Notification Finder panel's search, selection, and per-item
/// dismissal state. Kept AppKit-free so it can be unit-tested directly.
@MainActor
final class NotificationFinderViewModel: ObservableObject {
    @Published var searchText: String = "" {
        didSet {
            refresh()
            selectFirst()
        }
    }

    @Published var selectedID: Int?
    @Published private(set) var items: [NotificationEntry] = []
    @Published private(set) var filteredItems: [NotificationEntry] = []
    @Published private(set) var focusBump = 0

    var selectedItem: NotificationEntry? {
        guard let selectedID else { return nil }
        return filteredItems.first { $0.id == selectedID }
    }

    func present(items: [NotificationEntry]) {
        self.items = items
        searchText = ""
        focusBump &+= 1
    }

    func moveSelection(by delta: Int) {
        selectedID = FinderSelection.moved(selectedID: selectedID, in: filteredItems, by: delta)
    }

    /// Removes `id` after an item is dismissed and advances selection to a
    /// neighbor. Returns `true` when at least one item remains overall.
    @discardableResult
    func remove(id: Int) -> Bool {
        let oldIndex = filteredItems.firstIndex(where: { $0.id == id })
        items.removeAll { $0.id == id }
        refresh()

        if let oldIndex, !filteredItems.isEmpty {
            selectedID = filteredItems[min(oldIndex, filteredItems.count - 1)].id
        } else {
            selectedID = filteredItems.first?.id
        }
        return !items.isEmpty
    }

    private func refresh() {
        filteredItems = NotificationFilter.filter(items, query: searchText)
    }

    private func selectFirst() {
        selectedID = filteredItems.first?.id
    }
}
