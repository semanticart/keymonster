import Foundation

/// Any modal overlay or floating panel that can be active on screen and
/// dismissed when another mode activates.
@MainActor
protocol DismissibleMode: AnyObject {
    var isActive: Bool { get }
    func dismiss()
}

/// Ensures at most one modal overlay or floating panel owns keyboard focus at a
/// time, dismissing any active mode before another starts.
@MainActor
final class ModeCoordinator {
    private var modes: [DismissibleMode]

    init(modes: [DismissibleMode] = []) {
        self.modes = modes
    }

    func register(_ mode: DismissibleMode) {
        guard !modes.contains(where: { $0 === mode }) else { return }
        modes.append(mode)
    }

    func dismissAll(except excluded: DismissibleMode? = nil) {
        for mode in modes where mode !== excluded && mode.isActive {
            mode.dismiss()
        }
    }

    func toggle(_ mode: DismissibleMode, action: () -> Void) {
        dismissAll(except: mode)
        action()
    }
}

extension PanelController: DismissibleMode {}
extension MenuFinderController: DismissibleMode {}
extension BookmarksFinderController: DismissibleMode {}
extension HintModeController: DismissibleMode {}
extension GridModeController: DismissibleMode {}
extension ScrollModeController: DismissibleMode {}
extension TextJumpController: DismissibleMode {}
extension NotificationFinderController: DismissibleMode {}
