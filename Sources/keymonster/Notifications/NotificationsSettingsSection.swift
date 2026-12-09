import SwiftUI

/// The Notifications tab: interactive navigation and one-shot dismiss shortcuts.
struct NotificationsSettingsTab: View {
    @Binding var navigateShortcut: Shortcut?
    let isNavigateConflicting: Bool
    @Binding var dismissShortcut: Shortcut?
    let isDismissConflicting: Bool
    let showAccessibilityNotice: Bool

    var body: some View {
        SettingsTabView(description: "Browse, open, act on, or clear macOS notifications "
            + "from the keyboard. Requires Accessibility permission.") {
            navigateSection
            dismissSection
        }
    }

    private var navigateSection: some View {
        ShortcutSettingSection(
            title: "Navigate Notifications",
            shortcut: $navigateShortcut,
            isConflicting: isNavigateConflicting,
            showAccessibilityNotice: showAccessibilityNotice,
            header: "Navigate",
            footer: "List live banners and Notification Center items in a searchable "
                + "floating panel. Type to filter, use ↑/↓ or Ctrl-N/Ctrl-P to move, "
                + "Return to open, Ctrl-D or ⌘⌫ to dismiss, and ⌘1–⌘9 for custom "
                + "notification actions. Esc closes."
        )
    }

    private var dismissSection: some View {
        ShortcutSettingSection(
            title: "Dismiss Notifications",
            shortcut: $dismissShortcut,
            isConflicting: isDismissConflicting,
            showAccessibilityNotice: showAccessibilityNotice,
            header: "Dismiss",
            footer: "Dismiss every notification on screen at once — banners, and "
                + "stacks in the open Notification Center. Does nothing when there "
                + "are none. Works in any system language."
        )
    }
}
