import AppKit
import ApplicationServices
import os.log

private let log = Logger(subsystem: "keymonster", category: "hints.finder")

/// Walks the accessibility tree of the frontmost app's focused window and
/// returns every on-screen clickable element, so hint mode can label them.
enum AXHintTargetFinder {
    struct Scan: Sendable {
        let targets: [HintTarget]
        /// Focused window frame in AX (global, top-left origin) coordinates.
        let windowFrame: CGRect
    }

    /// Traversal bounds so a huge web page can't hang the app: breadth-first,
    /// capped by element count and wall-clock time. Elements beyond the cap
    /// simply don't get hints.
    private static let maxElements = 3000
    private static let timeBudget: TimeInterval = 0.5
    /// How long to keep retrying a web-backed app whose content tree hasn't
    /// materialized yet (see `scan`). A fallback for activating hint mode before
    /// `AXPrewarmer` has finished; bounded so a native-only window in a web app,
    /// or a blank page, can't stall activation.
    private static let tenacityBudget: TimeInterval = 1.0

    /// One breadth-first pass over the window; `foundWebContent` reports whether
    /// a populated `AXWebArea` was seen, which tells `scan` the web tree has been
    /// built (as opposed to only the native chrome).
    struct Walk: Sendable {
        var targets: [HintTarget]
        var foundWebContent: Bool
    }

    private struct ScanSetup: Sendable {
        let window: AXElementBox
        let windowFrame: CGRect
        let webBacked: Bool
    }

    @MainActor
    private static func prepareScan() -> ScanSetup? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let axApp = AXClient.application(app) else { return nil }

        // Browsers and Electron apps only build an accessibility tree for their
        // web content once an assistive client asks for it. These app-level
        // attributes are that ask: WebKit/AppKit honor the first, Chromium and
        // Electron the second.
        AXClient.enableWebAccessibility(for: axApp)
        let webBacked = WebApp.isWebBacked(app)

        guard let window = AXClient.focusedWindow(of: axApp),
              let windowFrame = AXClient.frame(of: window) else {
            log.info("no focused window for \(app.bundleIdentifier ?? "?")")
            return nil
        }
        return ScanSetup(
            window: AXElementBox(element: window),
            windowFrame: windowFrame,
            webBacked: webBacked
        )
    }

    private static func finalizeScan(
        _ result: Walk, windowFrame: CGRect, attempts: Int, webBacked: Bool
    ) -> Scan {
        // The walk only dedupes pixel-identical frames; this folds nested
        // wrappers and near-coincident frames that are really one click.
        let coalesced = HintTargetFilter.coalesced(result.targets)
        log.debug("""
            scan: \(result.targets.count) targets (\(coalesced.count) coalesced) in \
            \(attempts) walk(s), webBacked=\(webBacked), webContent=\(result.foundWebContent)
            """)
        return Scan(targets: coalesced, windowFrame: windowFrame)
    }

    @MainActor
    static func scan() -> Scan? {
        guard let setup = prepareScan() else { return nil }
        let deadline = Date().addingTimeInterval(tenacityBudget)
        var result = walk(window: setup.window.element, windowFrame: setup.windowFrame)
        var attempts = 1
        while setup.webBacked, !result.foundWebContent, Date() < deadline {
            usleep(50_000)
            result = walk(window: setup.window.element, windowFrame: setup.windowFrame)
            attempts += 1
        }
        return finalizeScan(result, windowFrame: setup.windowFrame, attempts: attempts, webBacked: setup.webBacked)
    }

    @MainActor
    static func scanAsync() async -> Scan? {
        guard let setup = prepareScan() else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let deadline = Date().addingTimeInterval(tenacityBudget)
            var result = walk(
                window: setup.window.element,
                windowFrame: setup.windowFrame,
                shouldStop: { Task.isCancelled }
            )
            var attempts = 1
            while setup.webBacked, !result.foundWebContent, Date() < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return nil }
                result = walk(
                    window: setup.window.element,
                    windowFrame: setup.windowFrame,
                    shouldStop: { Task.isCancelled }
                )
                attempts += 1
            }
            guard !Task.isCancelled else { return nil }
            return finalizeScan(
                result, windowFrame: setup.windowFrame, attempts: attempts, webBacked: setup.webBacked
            )
        }.value
    }

    /// A single breadth-first sweep of `window` for clickable, on-screen targets.
    /// Internal so the `hintscan` debug runner can measure a lone pass.
    static func walk(
        window: AXUIElement, windowFrame: CGRect, shouldStop: () -> Bool = { false }
    ) -> Walk {
        let start = Date()
        var targets: [HintTarget] = []
        var seenFrames: Set<String> = []
        var visited: Set<AXElementRef> = []
        var queue: [AXUIElement] = [window]
        var head = 0
        var foundWebContent = false

        while head < queue.count, head < maxElements,
              Date().timeIntervalSince(start) < timeBudget, !shouldStop() {
            let element = queue[head]
            head += 1
            guard visited.insert(AXElementRef(element: element)).inserted else { continue }

            let values = AXClient.attributes(of: element, [
                kAXRoleAttribute as String,
                kAXPositionAttribute as String,
                kAXSizeAttribute as String,
                kAXChildrenAttribute as String
            ])
            let role = values[0] as? String
            let elementFrame = AXClient.frame(position: values[1], size: values[2])
            let childElements = AXClient.elements(from: values[3])

            // A web area with children means Chromium/WebKit has built the
            // content subtree — the signal `scan` waits for.
            if role == "AXWebArea", !childElements.isEmpty {
                foundWebContent = true
            }

            if let elementFrame,
               HintTargetFilter.isVisible(frame: elementFrame, within: windowFrame),
               isClickable(element, role: role) {
                let visible = elementFrame.intersection(windowFrame)
                let key = "\(Int(visible.minX)),\(Int(visible.minY)),\(Int(visible.width)),\(Int(visible.height))"
                if seenFrames.insert(key).inserted {
                    targets.append(HintTarget(frame: visible, role: role))
                }
            }

            // Skip subtrees that are provably outside the window (scrolled-away
            // content); recurse into everything else, including elements that
            // don't report a frame at all.
            if let elementFrame, !elementFrame.isEmpty, !elementFrame.intersects(windowFrame) {
                continue
            }
            queue.append(contentsOf: childElements)
        }
        return Walk(targets: targets, foundWebContent: foundWebContent)
    }

    /// The frontmost app's focused window frame in AX coordinates, for overlays
    /// that don't need an element scan (grid mode).
    @MainActor
    static func focusedWindowFrame() -> CGRect? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let axApp = AXClient.application(app) else { return nil }
        guard let window = AXClient.focusedWindow(of: axApp) else {
            log.info("no focused window for \(app.bundleIdentifier ?? "?")")
            return nil
        }
        return AXClient.frame(of: window)
    }

    private static func isClickable(_ element: AXUIElement, role: String?) -> Bool {
        if let role, HintTargetFilter.clickableRoles.contains(role) { return true }
        return HintTargetFilter.isClickable(role: role, actions: AXClient.actionNames(of: element))
    }
}
