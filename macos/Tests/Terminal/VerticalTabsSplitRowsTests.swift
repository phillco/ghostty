import AppKit
import Testing
@testable import Ghostty

/// Split rows (`vertical-tabs-show-splits`): geometry, focus states,
/// shortcuts, Group by Project filing, drops, activity and acks.
struct VerticalTabsSplitRowsTests {
    typealias Node = SplitTree<MockView>.Node
    typealias RowID = VerticalTabs.RowID

    private final class Token {}
    private let tokens = (0..<12).map { _ in Token() }
    private func id(_ index: Int) -> ObjectIdentifier { ObjectIdentifier(tokens[index]) }
    private let surfaces = (0..<12).map { _ in UUID() }

    private func split(_ direction: SplitTree<MockView>.Direction, _ ratio: Double, _ left: Node, _ right: Node) -> Node {
        .split(.init(direction: direction, ratio: ratio, left: left, right: right))
    }

    private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }

    /// A tab of `count` splits (surfaces `first`…), focused at `focused`.
    private func splitTab(
        _ index: Int, surfaces first: Int, count: Int, focused: Int = 0, selected: Bool = false,
        paths: [String?]? = nil
    ) -> VerticalTabs.Tab {
        var tab = VerticalTabs.Tab(id: id(index), surfaceIDs: [], title: "tab \(index)", isSelected: selected)
        let focus = VerticalTabs.paneFocus(count: count, focused: focused, zoomed: nil, tabSelected: selected)
        tab.panes = (0..<count).map { offset in
            let surface = surfaces[first + offset]
            var pane = VerticalTabs.Pane(id: .surface(surface), tabID: tab.id, surfaceID: surface, title: "pane \(offset)")
            pane.isFocusedInTab = focus[offset].isFocusedInTab
            pane.isFocusedPane = focus[offset].isFocusedPane
            pane.isVisiblePartner = focus[offset].isVisiblePartner
            pane.isPrimaryPane = focus[offset].isPrimaryPane
            pane.path = paths?[offset]
            return pane
        }
        tab.surfaceIDs = tab.panes.compactMap { $0.surfaceID?.uuidString }
        return tab
    }

    private func plainTab(_ index: Int, selected: Bool = false) -> VerticalTabs.Tab {
        VerticalTabs.Tab(id: id(index), surfaceIDs: ["s\(index)"], title: "tab \(index)", isSelected: selected)
    }

    // MARK: Geometry

    @Test func horizontalSplitFillsLeftAndRight() {
        let (a, b) = (MockView(), MockView())
        let tree = SplitTree<MockView>(root: split(.horizontal, 0.5, .leaf(view: a), .leaf(view: b)), zoomed: nil)
        #expect(VerticalTabs.splitRects(tree) == [rect(0, 0, 0.5, 1), rect(0.5, 0, 0.5, 1)])
    }

    @Test func verticalSplitIsTopDownWithoutFlip() {
        let (a, b) = (MockView(), MockView())
        let tree = SplitTree<MockView>(root: split(.vertical, 0.25, .leaf(view: a), .leaf(view: b)), zoomed: nil)
        let rects = VerticalTabs.splitRects(tree)
        #expect(rects[0].minY == 0)
        #expect(rects[0].height == 0.25)
        #expect(rects[1].minY == 0.25)
        #expect(rects[1].maxY == 1)
    }

    @Test func nestedThreeSplitMapsLeavesInTreeOrder() {
        let (a, b, c) = (MockView(), MockView(), MockView())
        let root = split(.horizontal, 0.5, .leaf(view: a), split(.vertical, 0.5, .leaf(view: b), .leaf(view: c)))
        let tree = SplitTree<MockView>(root: root, zoomed: nil)
        #expect(VerticalTabs.splitRects(tree) == [rect(0, 0, 0.5, 1), rect(0.5, 0, 0.5, 0.5), rect(0.5, 0.5, 0.5, 0.5)])
    }

    @Test func dividerDragsWithinAStepDontChangeRects() {
        let (a, b) = (MockView(), MockView())
        let rects = [0.5, 0.505, 0.51].map { ratio in
            VerticalTabs.splitRects(SplitTree<MockView>(
                root: split(.horizontal, ratio, .leaf(view: a), .leaf(view: b)), zoomed: nil))
        }
        #expect(rects[0] == rects[1])
        #expect(rects[1] == rects[2])
    }

    @Test func tinySplitsKeepAVisibleCell() {
        let geometry = VerticalTabsSplitGlyph.Geometry(size: VerticalTabsSplitGlyph.Geometry.size)
        let cell = geometry.cell(rect(0.9, 0, 0.1, 1))
        #expect(cell.width >= VerticalTabsSplitGlyph.Geometry.minCell)
        #expect(cell.maxX <= geometry.interior.maxX)
    }

    // MARK: Focus states

    @Test func activeSplitSelectsFocusedAndOutlinesPartner() {
        let focus = VerticalTabs.paneFocus(count: 2, focused: 1, zoomed: nil, tabSelected: true)
        #expect(focus[1].isFocusedPane && !focus[1].isVisiblePartner)
        #expect(focus[0].isVisiblePartner && !focus[0].isFocusedPane)
        #expect(focus.allSatisfy { $0.isLit })
        #expect(focus[0].isPrimaryPane && !focus[1].isPrimaryPane)
    }

    @Test func zoomHidesPartners() {
        let focus = VerticalTabs.paneFocus(count: 3, focused: 0, zoomed: [0], tabSelected: true)
        #expect(focus[0].isFocusedPane && focus[0].isZoomed && focus[0].isLit)
        #expect(focus[1].isHiddenByZoom && !focus[1].isVisiblePartner && !focus[1].isLit)
        #expect(focus[2].isHiddenByZoom)
    }

    @Test func inactiveSplitIsMuted() {
        let focus = VerticalTabs.paneFocus(count: 2, focused: 1, zoomed: nil, tabSelected: false)
        #expect(focus.allSatisfy { !$0.isLit && !$0.isFocusedPane && !$0.isVisiblePartner })
        #expect(focus[1].isFocusedInTab)
    }

    @Test func badgesListPartnersAndTooltips() {
        let ids = Array(surfaces[0..<3])
        let rects = [rect(0, 0, 0.5, 1), rect(0.5, 0, 0.5, 0.5), rect(0.5, 0.5, 0.5, 0.5)]
        let focus = VerticalTabs.paneFocus(count: 3, focused: 2, zoomed: nil, tabSelected: true)
        let badges = VerticalTabs.splitBadges(ids: ids, titles: ["A", "B", "C"], rects: rects, focus: focus)
        #expect(badges?.count == 3)
        #expect(badges?[0].partners.map(\.surfaceID) == [ids[1], ids[2]])
        #expect(badges?[0].partners.last?.isFocused == true)
        #expect(badges?[0].allRects == rects)
        #expect(badges?[0].tooltip == "Split with B, C · Click to switch")

        let two = VerticalTabs.splitBadges(
            ids: Array(ids[0..<2]), titles: ["A", "B"], rects: Array(rects[0..<2]),
            focus: VerticalTabs.paneFocus(count: 2, focused: 1, zoomed: [1], tabSelected: true))
        #expect(two?[1].tooltip == "Split with A · Click to focus")
        #expect(two?[0].tooltip == "Hidden by zoomed split · Click to unzoom & focus")
        #expect(VerticalTabs.splitBadges(ids: [ids[0]], titles: ["A"], rects: [rects[0]], focus: [.init()]) == nil)
    }

    @Test func positionsNameSplits() {
        #expect(VerticalTabs.positionName(rect(0, 0, 0.5, 1)) == "Left")
        #expect(VerticalTabs.positionName(rect(0.5, 0, 0.5, 0.5)) == "Top Right")
        #expect(VerticalTabs.positionName(rect(0, 0.5, 1, 0.5)) == "Bottom")
        #expect(VerticalTabs.positionName(rect(0.33, 0, 0.34, 1)) == "Middle")
    }

    // MARK: Rows

    @Test func leafOrderSurvivesFocusChanges() {
        let before = splitTab(0, surfaces: 0, count: 2, focused: 0, selected: true)
        let after = splitTab(0, surfaces: 0, count: 2, focused: 1, selected: true)
        #expect(before.shownPanes.map(\.id) == after.shownPanes.map(\.id))
        #expect(after.focusedRowID == .surface(surfaces[1]))
    }

    @Test func shortcutsStayOnePerTab() {
        let tabs = [splitTab(0, surfaces: 0, count: 2)] + (1..<10).map { plainTab($0) }
        let sections = VerticalTabs.sections(tabs: tabs, pins: [])
        let first = tabs[0].panes
        #expect(sections.shortcutNumber(for: first[0]) == 1)
        #expect(sections.shortcutNumber(for: first[1]) == nil)
        // Ten tabs: Cmd+9 is the last tab (last_tab), not the ninth.
        #expect(sections.shortcutNumber(for: tabs[9].shownPanes[0]) == 9)
        #expect(sections.shortcutNumber(for: tabs[8].shownPanes[0]) == nil)
        #expect(sections.tab(for: .number(9))?.id == id(8))
    }

    @Test func wholeTabRowWhenSplitsAreOff() {
        let tab = plainTab(3, selected: true)
        #expect(tab.shownPanes.map(\.id) == [.tab(id(3))])
        #expect(tab.shownPanes[0].isFocusedPane && tab.shownPanes[0].isPrimaryPane)
        #expect(tab.shownPanes[0].surfaceID == nil)
    }

    @Test func duplicateSurfacesShowOnce() {
        let first = splitTab(0, surfaces: 0, count: 2)
        // Mid-promotion the second split is in both trees.
        let second = splitTab(1, surfaces: 1, count: 1)
        let tabs = VerticalTabs.dedupingPanes([first, second])
        #expect(tabs[0].panes.count == 2)
        #expect(tabs[1].panes.map(\.id) == [.tab(id(1))])
        let all = tabs.flatMap(\.shownPanes).map(\.id)
        #expect(Set(all).count == all.count)
    }

    @Test func dropLinesSkipBetweenSiblings() {
        let rows: [(id: RowID, tabID: ObjectIdentifier)] = [
            (.surface(surfaces[0]), id(0)),
            (.surface(surfaces[1]), id(1)), (.surface(surfaces[2]), id(1)), (.surface(surfaces[3]), id(1)),
            (.surface(surfaces[4]), id(2)),
        ]
        let middle = VerticalTabs.dropLine(rows: rows, target: .surface(surfaces[2]), after: false)
        #expect(middle.id == .surface(surfaces[1]) && !middle.after)
        let afterMiddle = VerticalTabs.dropLine(rows: rows, target: .surface(surfaces[2]), after: true)
        #expect(afterMiddle.id == .surface(surfaces[3]) && afterMiddle.after)
        let single = VerticalTabs.dropLine(rows: rows, target: .surface(surfaces[4]), after: false)
        #expect(single.id == .surface(surfaces[4]))
    }

    @Test func markSelectedMovesHighlightAndPartners() {
        let store = VerticalTabsStore()
        let tab = splitTab(0, surfaces: 0, count: 3, focused: 0)
        let badges = VerticalTabs.splitBadges(
            ids: Array(surfaces[0..<3]), titles: ["a", "b", "c"],
            rects: [rect(0, 0, 0.5, 1), rect(0.5, 0, 0.5, 0.5), rect(0.5, 0.5, 0.5, 0.5)],
            focus: VerticalTabs.paneFocus(count: 3, focused: 0, zoomed: nil, tabSelected: false))
        func row(_ pane: VerticalTabs.Pane, split: VerticalTabs.SplitBadge?) -> VerticalTabRow {
            VerticalTabRow(
                id: pane.id, tabID: pane.tabID, surfaceID: pane.surfaceID, title: pane.title, platform: .terminal,
                folder: nil, bell: false, age: nil, shortcut: nil, isSelected: false, split: split, isPinned: false)
        }
        store.open = tab.panes.indices.map { row(tab.panes[$0], split: badges?[$0]) }
            + [row(plainTab(1).shownPanes[0], split: nil)]
        store.markSelected(.surface(surfaces[1]))
        #expect(store.open.map(\.isSelected) == [false, true, false, false])
        #expect(store.open.map(\.isVisiblePartner) == [true, false, true, false])
        #expect(store.open[0].split?.isLit == true)
        store.markSelected(.tab(id(1)))
        #expect(store.open.map(\.isSelected) == [false, false, false, true])
        #expect(store.open.allSatisfy { !$0.isVisiblePartner })
        #expect(store.open[0].split?.isLit == false)
    }

    // MARK: Group by Project

    private func identity(_ path: String?) -> VerticalTabs.ProjectIdentity {
        guard let path else { return .other }
        return .init(id: path, label: (path as NSString).lastPathComponent, icon: nil)
    }

    private func project(
        _ tabs: [VerticalTabs.Tab], collapsed: Set<String> = []
    ) -> VerticalTabs.ProjectProjection {
        let identities = Dictionary(
            tabs.flatMap(\.shownPanes).map { ($0.id, identity($0.path)) }, uniquingKeysWith: { a, _ in a })
        return VerticalTabs.projectSections(open: tabs, rowIdentities: identities, order: [], collapsed: collapsed)
    }

    @Test func sameProjectSplitCountsTwoRowsOneTab() {
        let tab = splitTab(0, surfaces: 0, count: 2, paths: ["/p/ghostty", "/p/ghostty"])
        let result = project([tab])
        #expect(result.sections.count == 1)
        #expect(result.sections[0].panes.count == 2)
        #expect(result.sections[0].tabIDs == [id(0)])
    }

    @Test func crossProjectSplitFilesUnderBoth() {
        let split = splitTab(0, surfaces: 0, count: 2, paths: ["/p/parakeet", "/p/ghostty"])
        var ghostty = plainTab(1)
        ghostty.path = "/p/ghostty"
        let result = project([split, ghostty])
        #expect(result.sections.map(\.id) == ["/p/parakeet", "/p/ghostty"])
        #expect(result.sections[0].panes.map(\.id) == [.surface(surfaces[0])])
        #expect(result.sections[1].panes.map(\.tabID) == [id(0), id(1)])
        // The tab sits where its first split is, for Cmd+N.
        #expect(result.visualOpen.map(\.id) == [id(0), id(1)])
        let rows = result.sections.flatMap(\.panes).map(\.id)
        #expect(Set(rows).count == rows.count)
    }

    @Test func tabHidesOnlyWhenEveryRowIsCollapsed() {
        let split = splitTab(0, surfaces: 0, count: 2, paths: ["/p/parakeet", "/p/ghostty"])
        #expect(project([split], collapsed: ["/p/parakeet"]).hidden.isEmpty)
        #expect(project([split], collapsed: ["/p/parakeet", "/p/ghostty"]).hidden == [id(0)])
    }

    @Test func visualOrderFollowsFirstSplit() {
        // Tab 0's first split is in ghostty, after tab 1's parakeet section.
        let a = splitTab(0, surfaces: 0, count: 2, paths: ["/p/ghostty", "/p/parakeet"])
        var b = plainTab(1)
        b.path = "/p/parakeet"
        let result = VerticalTabs.projectSections(
            open: [a, b],
            rowIdentities: Dictionary(
                [a, b].flatMap(\.shownPanes).map { ($0.id, identity($0.path)) }, uniquingKeysWith: { x, _ in x }),
            order: ["/p/parakeet", "/p/ghostty"], collapsed: [])
        #expect(result.sections.map(\.id) == ["/p/parakeet", "/p/ghostty"])
        #expect(result.visualOpen.map(\.id) == [id(1), id(0)])
    }

    @Test func moveTabCountsASplitTabOnce() {
        let split = splitTab(0, surfaces: 0, count: 2, paths: ["/p/g", "/p/g"])
        var other = plainTab(1)
        other.path = "/p/g"
        let section = project([split, other]).sections[0]
        #expect(section.tabIDs == [id(0), id(1)])
        let move = VerticalTabs.moveTarget(id(0), by: 1, in: section.tabIDs)
        #expect(move?.target == id(1))
        #expect(move?.after == true)
    }

    @Test func focusedSplitNamesTheTabsProject() {
        let tab = splitTab(0, surfaces: 0, count: 2, focused: 1, paths: ["/p/parakeet", "/p/ghostty"])
        #expect(tab.focusedRowID == .surface(surfaces[1]))
        #expect(tab.shownPanes.first { $0.id == tab.focusedRowID }?.path == "/p/ghostty")
    }

    // MARK: Activity

    @Test func subscribingAndResizingAreNotActivity() {
        let track = VerticalTabsSurfaceTrack(surface: nil, title: "✳ Claude")
        #expect(track.lastActive == nil)
        // A divider drag re-renders but the title stays.
        #expect(!track.noteTitle("✳ Claude"))
        #expect(!track.noteTitle("🔔 ✳ Claude"))
        #expect(track.lastActive == nil)
        let now = Date()
        #expect(track.noteTitle("⠋ Claude", now: now))
        #expect(track.lastActive == now)
    }

    @Test func aNewSplitsFirstTitleIsNotActivity() {
        let track = VerticalTabsSurfaceTrack(surface: nil, title: "")
        #expect(!track.noteTitle("zsh"))
        #expect(track.lastActive == nil)
        #expect(track.noteTitle("vim"))
    }

    // MARK: Acks

    @Test func pickedSplitAcksButNotTheOneBeforeIt() {
        let now = Date()
        let pick = VerticalTabs.Agent.Pick(window: id(0), surfaceID: surfaces[1], since: now)
        // The window became key with pane 1 still first responder: no ack.
        #expect(!pick.allowsAck(window: id(0), surfaceID: surfaces[0], now: now))
        #expect(!pick.isSettled(surfaceID: surfaces[0], now: now))
        #expect(pick.allowsAck(window: id(0), surfaceID: surfaces[1], now: now))
        #expect(pick.isSettled(surfaceID: surfaces[1], now: now))
        // Another window, or a pick that never landed, doesn't hold acks.
        #expect(pick.allowsAck(window: id(1), surfaceID: surfaces[5], now: now))
        let later = now.addingTimeInterval(VerticalTabs.Agent.Pick.timeout + 0.1)
        #expect(pick.allowsAck(window: id(0), surfaceID: surfaces[0], now: later))
        #expect(pick.isSettled(surfaceID: surfaces[0], now: later))
    }

    // MARK: Renames

    @Test func renameFollowsTheSplit() {
        // A single-split tab renamed with Rename Tab, then split.
        #expect(VerticalTabs.paneOverride(surface: nil, tab: "Build", isPrimaryPane: true) == "Build")
        #expect(VerticalTabs.paneOverride(surface: nil, tab: "Build", isPrimaryPane: false) == nil)
        // Rename Split sets the split's own title, which wins and travels with it.
        #expect(VerticalTabs.paneOverride(surface: "Logs", tab: "Build", isPrimaryPane: false) == "Logs")
        #expect(VerticalTabs.paneOverride(surface: "Logs", tab: nil, isPrimaryPane: true) == "Logs")
        // Cleared.
        #expect(VerticalTabs.paneOverride(surface: "", tab: nil, isPrimaryPane: true) == nil)
    }
}
