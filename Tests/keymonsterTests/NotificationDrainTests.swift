import XCTest
@testable import keymonster

private final class DrainFakeTree: NotificationTree {
    final class Node {
        let subrole: String?
        let actions: [String]
        let children: [Node]
        init(_ subrole: String? = nil, actions: [String] = [], _ children: [Node] = []) {
            self.subrole = subrole
            self.actions = actions
            self.children = children
        }
    }

    var performed: [(action: String, node: Node)] = []
    var failing: Set<String> = []
    var onPerform: ((String, Node) -> Bool)?

    func children(of element: Node) -> [Node] { element.children }
    func subrole(of element: Node) -> String? { element.subrole }
    func actionNames(of element: Node) -> [String] { element.actions }
    func perform(_ action: String, on element: Node) -> Bool {
        performed.append((action, element))
        if let onPerform { return onPerform(action, element) }
        return !failing.contains(action)
    }
}

private enum DrainSample {
    static let banner = "AXNotificationCenterBanner"
    static let show = "Name:Show\nTarget:0x0\nSelector:(null)"
    static let close = "Name:Close\nTarget:0x0\nSelector:(null)"
}

final class NotificationDrainTests: XCTestCase {
    private typealias Node = DrainFakeTree.Node

    private func banner() -> Node {
        Node(DrainSample.banner, actions: ["AXPress", DrainSample.show, DrainSample.close], [Node("AXStaticText")])
    }

    func testDrainAllExitsAfterFirstSettlePollAndDismissesBottomToTop() async {
        let first = banner(), second = banner(), third = banner()
        var active = [first, second, third]
        let tree = DrainFakeTree()
        tree.onPerform = { _, node in
            active.removeAll { $0 === node }
            return true
        }
        var sleeps = 0

        let dismissed = await NotificationDismissal.drainAll(
            in: tree,
            roots: { active.isEmpty ? [] : [Node(nil, active)] },
            names: .english,
            sleep: { _ in sleeps += 1 }
        )

        XCTAssertEqual(dismissed, 3)
        XCTAssertEqual(sleeps, 1)
        XCTAssertTrue(tree.performed[0].node === third)
        XCTAssertTrue(tree.performed[1].node === second)
        XCTAssertTrue(tree.performed[2].node === first)
    }

    func testDrainAllDrainsFlakyTreeWhereOneTargetClearsPerPass() async {
        var active = [banner(), banner(), banner()]
        let tree = DrainFakeTree()
        var removedInPass = false
        tree.onPerform = { _, _ in
            if !removedInPass, !active.isEmpty {
                active.removeFirst()
                removedInPass = true
            }
            return true
        }

        let dismissed = await NotificationDismissal.drainAll(
            in: tree,
            roots: { active.isEmpty ? [] : [Node(nil, active)] },
            names: .english,
            sleep: { _ in removedInPass = false }
        )

        XCTAssertTrue(active.isEmpty)
        XCTAssertEqual(dismissed, 6)
    }

    func testDrainAllDrainsVirtualizedListRevealingNewRows() async {
        var all = (0..<8).map { _ in banner() }
        let tree = DrainFakeTree()
        tree.onPerform = { _, node in
            all.removeAll { $0 === node }
            return true
        }

        let dismissed = await NotificationDismissal.drainAll(
            in: tree,
            roots: {
                let visible = Array(all.prefix(2))
                return visible.isEmpty ? [] : [Node(nil, visible)]
            },
            names: .english,
            options: NotificationDismissal.DrainOptions(maxPasses: 20, maxStalledPasses: 4, settlePolls: 1),
            sleep: { _ in }
        )

        XCTAssertTrue(all.isEmpty)
        XCTAssertEqual(dismissed, 8)
    }

    func testDrainAllStopsAtMaxZeroActionPassesWhenPerformAlwaysFails() async {
        let stuck = banner()
        let tree = DrainFakeTree()
        tree.failing = [DrainSample.close]
        var sleeps = 0

        let dismissed = await NotificationDismissal.drainAll(
            in: tree,
            roots: { [Node(nil, [stuck])] },
            names: .english,
            options: NotificationDismissal.DrainOptions(maxZeroActionPasses: 2, settlePolls: 3),
            sleep: { _ in sleeps += 1 }
        )

        XCTAssertEqual(dismissed, 0)
        XCTAssertEqual(tree.performed.count, 2)
        XCTAssertEqual(sleeps, 3, "breaks before a second settle cycle once zero-action limit is hit")
    }

    func testDrainAllStopsAtMaxStalledPassesWhenPerformNoOpsSilently() async {
        let stuck = banner()
        let tree = DrainFakeTree()

        let dismissed = await NotificationDismissal.drainAll(
            in: tree,
            roots: { [Node(nil, [stuck])] },
            names: .english,
            options: NotificationDismissal.DrainOptions(maxStalledPasses: 3, settlePolls: 1),
            sleep: { _ in }
        )

        XCTAssertEqual(dismissed, 3)
        XCTAssertEqual(tree.performed.count, 3)
    }

    func testDrainIncludingNotificationCenterSkipsClockWhenBannersCleared() async {
        var active = [banner()]
        let tree = DrainFakeTree()
        tree.onPerform = { _, node in
            active.removeAll { $0 === node }
            return true
        }
        var clockPresses = 0

        let result = await NotificationDismissal.drainIncludingNotificationCenter(
            in: tree,
            roots: { active.isEmpty ? [] : [Node(nil, active)] },
            names: .english,
            forceOpenNotificationCenter: false,
            pressClock: { clockPresses += 1; return true },
            sleep: { _ in }
        )

        XCTAssertEqual(result, .init(dismissed: 1, remaining: 0, openedNotificationCenter: false))
        XCTAssertEqual(clockPresses, 0)
    }

    func testDrainIncludingNotificationCenterOpensDrainsAndClosesDrawer() async {
        var ncItems = [banner(), banner()]
        var ncOpen = false
        var openPolls = 0
        var clockPresses = 0
        var removedOneInPass = false
        let tree = DrainFakeTree()
        tree.onPerform = { _, _ in
            if !removedOneInPass, !ncItems.isEmpty {
                ncItems.removeFirst()
                removedOneInPass = true
            }
            return true
        }

        let result = await NotificationDismissal.drainIncludingNotificationCenter(
            in: tree,
            roots: {
                guard ncOpen, openPolls >= 2 else { return [] }
                return [Node("AXSystemDialog", ncItems)]
            },
            names: .english,
            pressClock: { clockPresses += 1; ncOpen.toggle(); return true },
            options: NotificationDismissal.CenterDrainOptions(drain: .init(settlePolls: 1), openPollAttempts: 5),
            sleep: { _ in
                if ncOpen { openPolls += 1 }
                removedOneInPass = false
            }
        )

        XCTAssertTrue(ncItems.isEmpty)
        XCTAssertFalse(ncOpen)
        XCTAssertEqual(clockPresses, 2)
        XCTAssertEqual(result, .init(dismissed: 3, remaining: 0, openedNotificationCenter: true))
    }

    func testDrainIncludingNotificationCenterForceOpensAfterDrainingLiveBanner() async {
        var liveBanners = [banner()]
        var bannerFadingPolls = 0
        var ncItems = [banner()]
        var ncOpen = false
        var clockPresses = 0
        let tree = DrainFakeTree()
        tree.onPerform = { _, node in
            liveBanners.removeAll { $0 === node }
            ncItems.removeAll { $0 === node }
            return true
        }

        let result = await NotificationDismissal.drainIncludingNotificationCenter(
            in: tree,
            roots: {
                if !liveBanners.isEmpty { return [Node("AXSystemDialog", liveBanners)] }
                if bannerFadingPolls == 0 { return [Node("AXSystemDialog", [])] }
                return ncOpen ? [Node("AXSystemDialog", ncItems)] : []
            },
            names: .english,
            forceOpenNotificationCenter: true,
            pressClock: { clockPresses += 1; ncOpen.toggle(); return true },
            options: NotificationDismissal.CenterDrainOptions(drain: .init(settlePolls: 1), closeWaitPolls: 3),
            sleep: { _ in if liveBanners.isEmpty { bannerFadingPolls += 1 } }
        )

        XCTAssertTrue(liveBanners.isEmpty)
        XCTAssertTrue(ncItems.isEmpty)
        XCTAssertFalse(ncOpen)
        XCTAssertEqual(clockPresses, 2)
        XCTAssertEqual(result, .init(dismissed: 2, remaining: 0, openedNotificationCenter: true))
    }

    func testDrainIncludingNotificationCenterWaitsForMidCloseWindowBeforeOpening() async {
        var closingPolls = 0
        var ncItems = [banner()]
        var ncOpen = false
        var clockPresses = 0
        let tree = DrainFakeTree()
        tree.onPerform = { _, node in
            ncItems.removeAll { $0 === node }
            return true
        }

        let result = await NotificationDismissal.drainIncludingNotificationCenter(
            in: tree,
            roots: {
                if closingPolls < 2 { return [Node("AXSystemDialog", [])] }
                return ncOpen ? [Node("AXSystemDialog", ncItems)] : []
            },
            names: .english,
            pressClock: { clockPresses += 1; ncOpen.toggle(); return true },
            options: NotificationDismissal.CenterDrainOptions(drain: .init(settlePolls: 1), closeWaitPolls: 4),
            sleep: { _ in closingPolls += 1 }
        )

        XCTAssertTrue(ncItems.isEmpty)
        XCTAssertFalse(ncOpen)
        XCTAssertEqual(clockPresses, 2)
        XCTAssertEqual(result, .init(dismissed: 1, remaining: 0, openedNotificationCenter: true))
    }

    func testDrainIncludingNotificationCenterDoesNotToggleClockWhenAlreadyOpen() async {
        var ncItems = [banner()]
        let tree = DrainFakeTree()
        tree.onPerform = { _, node in
            ncItems.removeAll { $0 === node }
            return true
        }
        var clockPresses = 0

        let result = await NotificationDismissal.drainIncludingNotificationCenter(
            in: tree,
            roots: { [Node("AXSystemDialog", ncItems)] },
            names: .english,
            forceOpenNotificationCenter: true,
            pressClock: { clockPresses += 1; return true },
            options: NotificationDismissal.CenterDrainOptions(drain: .init(settlePolls: 1), closeWaitPolls: 2),
            sleep: { _ in }
        )

        XCTAssertEqual(clockPresses, 0)
        XCTAssertEqual(result, .init(dismissed: 1, remaining: 0, openedNotificationCenter: false))
    }

    func testDrainIncludingNotificationCenterLeavesDrawerOpenWhenTargetsRemain() async {
        let stuck = banner()
        var ncOpen = false
        var clockPresses = 0
        let tree = DrainFakeTree()
        tree.failing = [DrainSample.close]

        let result = await NotificationDismissal.drainIncludingNotificationCenter(
            in: tree,
            roots: { ncOpen ? [Node("AXSystemDialog", [stuck])] : [] },
            names: .english,
            pressClock: { clockPresses += 1; ncOpen.toggle(); return true },
            options: NotificationDismissal.CenterDrainOptions(
                drain: .init(maxZeroActionPasses: 1, settlePolls: 1),
                openPollAttempts: 2
            ),
            sleep: { _ in }
        )

        XCTAssertTrue(ncOpen)
        XCTAssertEqual(clockPresses, 1)
        XCTAssertEqual(result, .init(dismissed: 0, remaining: 1, openedNotificationCenter: true))
    }
}
