import AppKit
import Testing
@testable import Ghostty

/// Group by Project with manual groups in Open: the unified projection, its
/// shared order, a group card's drop zones, and drop resolution.
struct VerticalTabsOpenGroupsTests {
    typealias Identity = VerticalTabs.ProjectIdentity

    private final class Token {}
    private let tokens = (0..<12).map { _ in Token() }
    private func id(_ index: Int) -> ObjectIdentifier { ObjectIdentifier(tokens[index]) }
    private func ids(_ indices: [Int]) -> [ObjectIdentifier] { indices.map(id) }

    private let g1 = UUID()
    private let g2 = UUID()
    private var k1: String { VerticalTabs.openSectionKey(group: g1) }
    private var k2: String { VerticalTabs.openSectionKey(group: g2) }

    private func tab(_ index: Int) -> VerticalTabs.Tab {
        VerticalTabs.Tab(id: id(index), surfaceIDs: ["s\(index)"], title: "tab \(index)")
    }

    private func project(_ name: String) -> Identity { .init(id: "/p/\(name)", label: name, icon: nil) }

    /// Open tabs 0…6: 0 a, 1 b, 2 a, 3 (Other), 4 b, 5 c, 6 a. Tabs 1 and 5
    /// are in g1 (b and c: a cross-project group), 6 in g2.
    private func projection(order: [String] = [], collapsed: Set<String> = []) -> VerticalTabs.ProjectProjection {
        let identities: [ObjectIdentifier: Identity] = [
            id(0): project("a"), id(1): project("b"), id(2): project("a"), id(4): project("b"),
            id(5): project("c"), id(6): project("a"),
        ]
        let byRow = Dictionary(uniqueKeysWithValues: identities.map { (VerticalTabs.RowID.tab($0.key), $0.value) })
        return VerticalTabs.openProjection(
            open: (0...6).map(tab), rowIdentities: byRow, groupOf: [id(1): g1, id(5): g1, id(6): g2],
            order: order, collapsed: collapsed)
    }

    // MARK: Projection

    @Test func unlistedGroupsLeadAndUnlistedProjectsFollow() {
        let result = projection()
        #expect(result.keys == [k1, k2, "/p/a", "/p/b", ""])
        #expect(result.items[0] == .group(g1, tabIDs: ids([1, 5])))
        // Grouped tabs never show under a project: c has none left.
        #expect(result.sections.map(\.tabIDs) == [ids([0, 2]), ids([4]), ids([3])])
        #expect(result.visualOpen.map(\.id) == ids([1, 5, 6, 0, 2, 4, 3]))
    }

    @Test func listedItemsKeepTheirSavedOrder() {
        // g1 saved between a and b; b listed before a; g2 unlisted leads.
        let result = projection(order: ["/p/b", "/p/gone", k1, "/p/a"])
        #expect(result.keys == [k2, "/p/b", k1, "/p/a", ""])
        // Other can be placed too.
        #expect(projection(order: ["", k1]).keys == [k2, "", k1, "/p/a", "/p/b"])
    }

    @Test func collapsedProjectsHideOnlyTheirLooseTabs() {
        let result = projection(collapsed: ["/p/a", "/p/b"])
        #expect(result.hidden == Set(ids([0, 2, 4])))
        // Collapsed tabs keep their place in the visual order.
        #expect(result.visualOpen.map(\.id) == ids([1, 5, 6, 0, 2, 4, 3]))
    }

    @Test func groupKeysRoundTripAndPrune() {
        #expect(VerticalTabs.groupID(fromOpenSectionKey: k1) == g1)
        #expect(VerticalTabs.groupID(fromOpenSectionKey: "/p/a") == nil)
        #expect(VerticalTabs.groupID(fromOpenSectionKey: "group:nope") == nil)
        #expect(VerticalTabs.pruningGroupKeys(["/p/a", k1, k2, "group:nope"], groups: [g2]) == ["/p/a", k2, "group:nope"])
    }

    // MARK: Order

    @Test func explicitOrderPlacesGroupsFirstAndProjectsLast() {
        // Visible: unlisted g1 leads, listed a, b, unlisted c follows.
        let explicit = VerticalTabs.explicitOpenOrder(["/x", "/p/a", "/p/b", "/y"], visible: [k1, "/p/a", "/p/b", "/p/c"])
        #expect(explicit == ["/x", k1, "/p/a", "/p/b", "/p/c", "/y"])
        // Nothing listed yet: the sidebar's order.
        #expect(VerticalTabs.explicitOpenOrder([], visible: [k1, "/p/a"]) == [k1, "/p/a"])
        // Another window's keys keep their slots.
        #expect(VerticalTabs.explicitOpenOrder([k2, "/p/a"], visible: ["/p/a", "/p/b"]) == [k2, "/p/a", "/p/b"])
    }

    @Test func movingAGroupBetweenProjects() {
        let visible = [k1, "/p/a", "/p/b", "/p/c"]
        let moved = VerticalTabs.movingOpenItem(k1, to: "/p/b", after: true, order: [], visible: visible)
        #expect(moved == ["/p/a", "/p/b", k1, "/p/c"])
        // And it stays there, by its saved slot.
        let next = projection(order: moved ?? [])
        #expect(next.keys.firstIndex(of: k1) == next.keys.firstIndex(of: "/p/b")! + 1)
    }

    @Test func movingAProjectAcrossAGroup() {
        let visible = [k1, "/p/a", "/p/b"]
        #expect(VerticalTabs.movingOpenItem("/p/b", to: k1, after: false, order: [], visible: visible)
            == ["/p/b", k1, "/p/a"])
        // To the top of Open.
        #expect(VerticalTabs.movingOpenItem("/p/a", to: nil, after: false, order: [], visible: visible)
            == ["/p/a", k1, "/p/b"])
        // Already there: nothing to save.
        #expect(VerticalTabs.movingOpenItem(k1, to: nil, after: false, order: [], visible: visible) == nil)
    }

    @Test func movesKeepOtherWindowsKeys() {
        // k2 lives in another window (or is pinned here): its slot survives.
        let order = ["/p/a", k2, "/p/b"]
        let moved = VerticalTabs.movingOpenItem("/p/b", to: "/p/a", after: false, order: order, visible: ["/p/a", "/p/b"])
        #expect(moved == ["/p/b", k2, "/p/a"])
    }

    /// commit-scout: Open was a, g1, b; g1 pinned for now; b moved above a;
    /// unpinned, g1 comes back between them, not at the end.
    /// commit-scout: saved a, h (pinned here), b; a new group g dropped
    /// below b takes no slot, so h stays between a and b.
    @Test func aNewItemTakesNoSlotFromAHiddenOne() {
        let moved = VerticalTabs.movingOpenItem(k1, to: "/p/b", after: true, order: ["/p/a", k2, "/p/b"],
                                                visible: [k1, "/p/a", "/p/b"])
        #expect(moved == ["/p/a", k2, "/p/b", k1])
    }

    /// commit-scout: saved a, h (pinned here), b, with new project c shown
    /// below b; b dragged below c: h stays between a and the untouched c.
    @Test func aSavedItemMovesPastANewOneWithoutCarryingIt() {
        let moved = VerticalTabs.movingOpenItem("/p/b", to: "/p/c", after: true, order: ["/p/a", k2, "/p/b"],
                                                visible: ["/p/a", "/p/b", "/p/c"])
        #expect(moved == ["/p/a", k2, "/p/c", "/p/b"])
    }

    @Test func aPinnedGroupKeepsItsSlotWhileOthersMove() {
        let moved = VerticalTabs.movingOpenItem("/p/b", to: "/p/a", after: false, order: ["/p/a", k1, "/p/b"],
                                                visible: ["/p/a", "/p/b"])
        #expect(moved == ["/p/b", k1, "/p/a"])
    }

    /// Pinning a group in one window keeps its key (another window may still
    /// show it in Open); unpinning brings it back to that slot.
    @Test func pinnedGroupKeepsItsSlotForUnpinning() {
        let order = ["/p/a", k1, "/p/b"]
        // Pinned here: g1 isn't in Open, and nothing rewrites its key.
        #expect(VerticalTabs.explicitOpenOrder(order, visible: ["/p/a", "/p/b"]) == order)
        // Unpinned again: back between a and b.
        #expect(projection(order: order).keys == [k2, "/p/a", k1, "/p/b", ""])
    }

    // MARK: Arrangement edits

    @Test func makingAGroupAcrossProjectsAndLeavingIt() {
        let arrangement = VerticalTabs.Arrangement(pinned: [], unpinned: ids([0, 1, 2]))
        // Tab 2 (one project) onto tab 0 (another): a new group of the two.
        let grouped = arrangement.movingTab(id(2), to: id(0), zone: .makeGroup, newGroup: g1)
        #expect(grouped?.unpinned == ids([0, 2, 1]))
        #expect(grouped?.members(of: g1) == ids([0, 2]))
        // Back to its project: out of the group, to Open's start.
        let out = grouped?.movingTab(id(2), intoSection: false)
        #expect(out?.groupOf[id(2)] == nil)
        // Or beside a loose tab of its own project: also out of the group.
        let beside = grouped?.movingTab(id(2), to: id(1), zone: .after)
        #expect(beside?.groupOf[id(2)] == nil)
        #expect(beside?.unpinned == ids([0, 1, 2]))
    }

    @Test func moveTabStepsWithinItsGroup() {
        let arrangement = VerticalTabs.Arrangement(
            pinned: [], unpinned: ids([0, 1, 2, 3]), groupOf: [id(1): g1, id(2): g1])
        let members = arrangement.members(of: g1)
        // The group's last tab stops at its end.
        #expect(VerticalTabs.moveTarget(id(2), by: 1, in: members) == nil)
        let up = VerticalTabs.moveTarget(id(2), by: -1, in: members)
        #expect(up?.target == id(1))
        #expect(arrangement.movingTab(id(2), to: id(1), zone: .before)?.unpinned == ids([0, 2, 1, 3]))
    }

    // MARK: Card zones

    /// Edge 6, header 6…22, rows 22…50 and 50…94, edge 94…100.
    private func layout(gap: Double = 12, collapsed: Bool = false, header: Bool = true) -> VerticalTabs.CardLayout {
        .init(height: 100, edge: gap / 2, gap: gap, isCollapsed: collapsed,
              header: header ? .init(top: 6, bottom: 22) : nil,
              rows: collapsed ? [] : [.init(top: 22, bottom: 50), .init(top: 50, bottom: 94)])
    }

    private func rank(_ zone: VerticalTabs.CardZone) -> Double {
        switch zone {
        case .outside(let after): return after ? 100 : -1
        case .header: return 0
        case let .row(index, fraction): return Double(1 + index) + fraction / 2
        case .join: return 50
        }
    }

    @Test func expandedCardZonesRunTopToBottom() {
        for gap in [4.0, 12, 20] {
            var last = -2.0
            for y in stride(from: 0.0, through: 100, by: 0.5) {
                let value = rank(VerticalTabs.cardZone(y: y, in: layout(gap: gap)))
                #expect(value >= last, "y \(y) gap \(gap)")
                last = value
            }
        }
    }

    @Test func expandedCardZones() {
        let card = layout()
        #expect(VerticalTabs.cardZone(y: 3, in: card) == .outside(after: false))
        // The header never flips back to outside: before the group is the gap only.
        #expect(VerticalTabs.cardZone(y: 7, in: card) == .header)
        #expect(VerticalTabs.cardZone(y: 21, in: card) == .header)
        #expect(VerticalTabs.cardZone(y: 22.5, in: card) == .row(0, fraction: 0.5 / 28))
        #expect(VerticalTabs.cardZone(y: 93.9, in: card).isRow(1))
        #expect(VerticalTabs.cardZone(y: 97, in: card) == .outside(after: true))
        // Headerless: the padding above the first row is the first row's.
        #expect(VerticalTabs.cardZone(y: 8, in: layout(header: false)) == .row(0, fraction: 0))
    }

    @Test func aThinGapTakesAStripOfTheCard() {
        let thin = layout(gap: 4)
        #expect(VerticalTabs.cardZone(y: 5, in: thin) == .outside(after: false))
        #expect(VerticalTabs.cardZone(y: 7, in: thin) == .header)
        #expect(VerticalTabs.cardZone(y: 96, in: thin) == .outside(after: true))
        // The usual gap keeps the whole card.
        #expect(VerticalTabs.cardZone(y: 7, in: layout()) == .header)
    }

    @Test func collapsedPillThirds() {
        let pill = layout(collapsed: true)
        #expect(VerticalTabs.cardZone(y: 3, in: pill) == .outside(after: false))
        #expect(VerticalTabs.cardZone(y: 20, in: pill) == .outside(after: false))
        #expect(VerticalTabs.cardZone(y: 50, in: pill) == .join)
        #expect(VerticalTabs.cardZone(y: 80, in: pill) == .outside(after: true))
    }

    // MARK: Store

    private func row(
        _ index: Int, split: Int? = nil, group: UUID? = nil, pinned: Bool = false, label: String? = nil
    ) -> VerticalTabRow {
        VerticalTabRow(
            id: split.map { _ in .surface(UUID()) } ?? .tab(id(index)), tabID: id(index), title: "tab \(index)",
            platform: .terminal, folder: nil, bell: false, age: nil, shortcut: nil, isSelected: false,
            isPinned: pinned, groupID: group, projectLabel: label)
    }

    private func info(_ project: String, _ rows: [VerticalTabRow], collapsed: Bool = false) -> VerticalTabProjectInfo {
        .init(id: "/p/\(project)", label: project, isCollapsed: collapsed, rows: rows)
    }

    /// Pinned: 0, then pinned group g2 = [7]. Open: g1 = [1, 5] (a card),
    /// then projects a = [2, 6] and b = [4].
    private func store() -> VerticalTabsStore {
        let store = VerticalTabsStore()
        store.groupsByProject = true
        store.pinned = [row(0, pinned: true), row(7, group: g2, pinned: true)]
        let card = [row(1, group: g1), row(5, group: g1)]
        let a = [row(2, label: "a"), row(6, label: "a")]
        let b = [row(4, label: "b")]
        store.openItems = [.group(g1, rows: card), .project(info("a", a)), .project(info("b", b))]
        store.open = store.openItems.flatMap(\.rows)
        store.groups = [
            g1: .init(id: g1, name: "Mixed", color: .teal, isCollapsed: false, isPinned: false, count: 2),
            g2: .init(id: g2, name: "Pins", color: .amber, isCollapsed: false, isPinned: true, count: 1),
        ]
        for row in a { store.projectOf[row.id] = "/p/a" }
        for row in b { store.projectOf[row.id] = "/p/b" }
        store.detectedProjectOfRow = store.projectOf
        store.detectedProjectOfRow[.tab(id(0))] = "/p/a"
        store.detectedProjectOfRow[.tab(id(1))] = "/p/b"
        store.detectedProjectOfRow[.tab(id(5))] = "/p/c"
        store.detectedProjectOfRow[.tab(id(7))] = "/p/b"
        store.indexRows()
        return store
    }

    @MainActor @Test func indexesGroupsAndSplitRuns() {
        let store = VerticalTabsStore()
        let first = row(0, split: 0), second = row(0, split: 1), third = row(1)
        store.open = [first, second, third]
        store.indexRows()
        #expect(store.splitRunBounds[second.id]?.first == first.id)
        #expect(store.splitRunBounds[first.id]?.last == second.id)
        #expect(store.splitRunBounds[third.id]?.first == third.id)

        let grouped = self.store()
        #expect(grouped.groupTabIDs[g1] == ids([1, 5]))
        #expect(grouped.pinnedGroupIDs == [g2])
        #expect(grouped.pinnedTabIDs == Set(ids([0, 7])))
        #expect(grouped.groupOfTab[id(5)] == g1)
    }

    @MainActor @Test func controlsLeaveAFirstGroupCardAlone() {
        let store = self.store()
        #expect(store.controlsInFirstHeader) // Pinned leads.
        store.pinned = []
        #expect(!store.controlsInFirstHeader) // A group card leads Open.
        store.openItems.removeFirst()
        #expect(store.controlsInFirstHeader) // A project leads.
        store.groupsByProject = false
        #expect(!store.controlsInFirstHeader)
    }

    // MARK: Drops

    private typealias Drop = VerticalTabsGroupHost.Drop

    @MainActor private func resolve(
        _ store: VerticalTabsStore, _ target: VerticalTabsDrop.Target, y: CGFloat, height: CGFloat = 30,
        card: VerticalTabs.CardLayout = .init(), cardRows: [VerticalTabRow] = []
    ) -> VerticalTabsDrop.Resolved? {
        VerticalTabsDrop(target: target, height: height, card: card, cardRows: cardRows, store: store).resolve(y: y)
    }

    @MainActor @Test func tabsJoinAnOpenGroupFromAnyProject() {
        let store = self.store()
        let cardRows = store.openItems[0].rows
        _ = store.drag.dragTab(id(2), row: .tab(id(2)))
        // Header: the group's start, shown as a line before its first row.
        let header = resolve(store, .card(g1), y: 10, card: layout(), cardRows: cardRows)
        #expect(header?.drop == .tab(id(2), onto: id(1), zone: .before))
        #expect(header?.indicator == .init(mark: .line(.tab(id(1)), after: false), group: g1))
        // Lower half of the last row.
        let row = resolve(store, .card(g1), y: 90, card: layout(), cardRows: cardRows)
        #expect(row?.drop == .tab(id(2), onto: id(5), zone: .after))
        // Outside: a standalone row just above the card.
        #expect(resolve(store, .card(g1), y: 2, card: layout(), cardRows: cardRows)?.drop
            == .tabToOpen(id(2), at: .before(k1)))
        store.drag.endDrag()
    }

    @MainActor @Test func aGroupedTabLeavesRightThere() {
        let store = self.store()
        let cardRows = store.openItems[0].rows
        _ = store.drag.dragTab(id(5), row: .tab(id(5)))
        let outside = resolve(store, .card(g1), y: 98, card: layout(), cardRows: cardRows)
        #expect(outside?.drop == .tabToOpen(id(5), at: .after(k1)))
        #expect(outside?.indicator.mark == .groupEdge(g1, after: true))
        #expect(resolve(store, .section(pinned: false), y: 5)?.drop == .tabToOpen(id(5), at: .top))
        // Its own row: nothing moves, and the drag isn't refused.
        let own = resolve(store, .card(g1), y: 80, card: layout(), cardRows: cardRows)
        #expect(own != nil && own?.drop == nil)
        store.drag.endDrag()

        // Tab 1 is in b: either header takes it to its top, adopted by a.
        _ = store.drag.dragTab(id(1), row: .tab(id(1)))
        #expect(resolve(store, .project("/p/b"), y: 15)?.drop == .tabToProject(id(1), project: "/p/b", onto: nil, after: false))
        #expect(resolve(store, .project("/p/a"), y: 15)?.drop == .tabToProject(id(1), project: "/p/a", onto: nil, after: false))
        store.drag.endDrag()
    }

    @MainActor @Test func looseTabsReorderInTheirProjectAndGroupAcross() {
        let store = self.store()
        _ = store.drag.dragTab(id(2), row: .tab(id(2)))
        // Same project: reorder at the edges, group in the middle.
        #expect(resolve(store, .row(.tab(id(6)), tab: id(6)), y: 2)?.drop
            == .tabToProject(id(2), project: "/p/a", onto: id(6), after: false))
        #expect(resolve(store, .row(.tab(id(6)), tab: id(6)), y: 15)?.drop == .tab(id(2), onto: id(6), zone: .makeGroup))
        // Another project: the same, adopting it there.
        let across = resolve(store, .row(.tab(id(4)), tab: id(4)), y: 2)
        #expect(across?.drop == .tabToProject(id(2), project: "/p/b", onto: id(4), after: false))
        #expect(across?.indicator.mark == .line(.tab(id(4)), after: false))
        #expect(resolve(store, .row(.tab(id(4)), tab: id(4)), y: 15)?.drop == .tab(id(2), onto: id(4), zone: .makeGroup))
        // Open's top floats it standalone.
        #expect(resolve(store, .section(pinned: false), y: 5)?.drop == .tabToOpen(id(2), at: .top))
        store.drag.endDrag()
    }

    @MainActor @Test func groupsAndProjectsReorderOpen() {
        let store = self.store()
        _ = store.drag.dragGroup(g1)
        // Onto a project row (its second): after that project.
        let onRow = resolve(store, .row(.tab(id(6)), tab: id(6)), y: 5)
        #expect(onRow?.drop == .openItem(k1, onto: "/p/a", after: true))
        #expect(onRow?.indicator.mark == .projectEdge("/p/a", after: true))
        // Onto an expanded project's header: before it.
        #expect(resolve(store, .project("/p/b"), y: 25)?.drop == .openItem(k1, onto: "/p/b", after: false))
        store.drag.endDrag()

        // A pinned group unpins into its drop spot.
        _ = store.drag.dragGroup(g2)
        #expect(resolve(store, .project("/p/b"), y: 5)?.drop == .unpinGroup(g2, onto: "/p/b", after: false))
        let onCard = resolve(store, .card(g1), y: 10, card: layout(), cardRows: store.openItems[0].rows)
        #expect(onCard?.drop == .unpinGroup(g2, onto: k1, after: false))
        store.drag.endDrag()

        // A project header around a group card; never into Pinned's.
        _ = store.drag.dragProject("/p/b")
        let header = resolve(store, .card(g1), y: 10, card: layout(), cardRows: store.openItems[0].rows)
        #expect(header?.drop == .openItem("/p/b", onto: k1, after: false))
        let below = resolve(store, .card(g1), y: 98, card: layout(), cardRows: store.openItems[0].rows)
        #expect(below?.drop == .openItem("/p/b", onto: k1, after: true))
        #expect(resolve(store, .card(g2), y: 50, card: layout(), cardRows: []) == nil)
        #expect(resolve(store, .section(pinned: true), y: 5) == nil)
        store.drag.endDrag()
    }

    /// sc#7f2a: a split tab's two rows are one span, so a drag moving down
    /// never jumps back before it.
    @MainActor @Test func aSplitTabInACardIsOneSpan() {
        let store = VerticalTabsStore()
        store.open = [row(1, split: 0, group: g1), row(1, split: 1, group: g1), row(5, group: g1)]
        store.indexRows()
        let card = VerticalTabs.CardLayout(
            height: 140, edge: 6, gap: 12,
            rows: [.init(top: 10, bottom: 50), .init(top: 50, bottom: 90), .init(top: 90, bottom: 130)])
        _ = store.drag.dragTab(id(2), row: .tab(id(2)))
        func drop(_ y: CGFloat) -> Drop? {
            resolve(store, .card(g1), y: y, card: card, cardRows: store.open)?.drop
        }
        #expect(drop(45) == .tab(id(2), onto: id(1), zone: .before))
        #expect(drop(55) == .tab(id(2), onto: id(1), zone: .after))
        #expect(drop(85) == .tab(id(2), onto: id(1), zone: .after))
        store.drag.endDrag()
    }

    @MainActor @Test func groupDragsResolveAHeaderToBefore() {
        let store = VerticalTabsStore()
        store.open = [row(1, group: g1), row(5, group: g1), row(2, group: g2), row(3, group: g2)]
        store.groups = [g1: .init(id: g1, name: "A", color: .teal, isCollapsed: false, isPinned: false, count: 2)]
        store.indexRows()
        _ = store.drag.dragGroup(g2)
        let rows = Array(store.open.prefix(2))
        // Even the header's lower half goes before the group.
        #expect(resolve(store, .card(g1), y: 20, card: layout(), cardRows: rows)?.drop == .group(g2, onto: id(1), after: false))
        #expect(resolve(store, .card(g1), y: 80, card: layout(), cardRows: rows)?.drop == .group(g2, onto: id(1), after: true))
        // Over itself: no move, no refusal.
        let own = resolve(store, .card(g2), y: 50, card: layout(), cardRows: [])
        #expect(own != nil && own?.drop == nil)
        store.drag.endDrag()
    }

    @MainActor @Test func endingADragClearsIt() {
        let store = VerticalTabsStore()
        _ = store.drag.dragTab(id(0), row: .tab(id(0)))
        #expect(store.drag.isDragging && store.drag.isActive && store.drag.token != nil)
        store.drag.drop = .init(mark: .none)
        store.drag.holdForDrop()
        store.drag.targetExited(.section(pinned: false))
        #expect(store.drag.drop != nil)
        store.drag.endDrag()
        #expect(!store.drag.isDragging && !store.drag.isActive && store.drag.drop == nil && store.drag.token == nil)
    }

    // MARK: Placing Open items

    private func place(
        _ key: String, _ destination: VerticalTabs.OpenDestination, order: [String], visible: [String]
    ) -> [String]? {
        VerticalTabs.placingOpenItem(key, at: destination, order: order, visible: visible)
    }

    @Test func aTabFloatedToTheTopIsSavedThereEvenUnsaved() {
        // Nothing saved yet; unlisted groups would otherwise lead it.
        let order = place("tab:x", .top, order: [], visible: [k1, "/p/a", "/p/b"])
        #expect(order == ["tab:x", k1, "/p/a", "/p/b"])
        #expect(place("tab:x", .tail, order: [], visible: [k1, "/p/a", ""]) == [k1, "/p/a", "", "tab:x"])
        // A missing anchor (closed meanwhile) places nothing.
        #expect(place("tab:x", .before("/p/gone"), order: [], visible: ["/p/a"]) == nil)
    }

    @Test func placingKeepsHiddenSlots() {
        // k2 is another window's (or pinned here): it stays between a and b.
        #expect(place("tab:x", .before("/p/b"), order: ["/p/a", k2, "/p/b"], visible: ["/p/a", "/p/b"])
            == ["/p/a", "tab:x", k2, "/p/b"])
        // A moved standalone tab trades its saved slot.
        #expect(place("tab:x", .before("/p/a"), order: ["/p/a", k2, "tab:x"], visible: ["/p/a", "tab:x"])
            == ["tab:x", k2, "/p/a"])
        // A pinned group unpinned into Open uses its hidden slot, not a second one.
        #expect(place(k1, .before("/p/a"), order: ["/p/a", k1, "/p/b"], visible: ["/p/a", "/p/b"])
            == [k1, "/p/a", "/p/b"])
        // The 9676a912 rule still holds for a new item below b.
        #expect(place(k1, .after("/p/b"), order: ["/p/a", k2, "/p/b"], visible: [k1, "/p/a", "/p/b"])
            == ["/p/a", k2, "/p/b", k1])
    }

    @Test func aGroupMadeFromAStandaloneTabTakesItsSlot() {
        #expect(place(k1, .replacing("tab:t"), order: ["/p/a", "tab:t", "/p/b"], visible: ["/p/a", "tab:t", "/p/b"])
            == ["/p/a", k1, "/p/b"])
        // Never saved: next to its neighbors all the same.
        #expect(place(k1, .replacing("tab:t"), order: [], visible: ["tab:t", "/p/a"]) == [k1, "/p/a"])
    }

    @Test func aGroupsOnlyTabFloatedAtItsEdgeTakesItsPlace() {
        // g1's only tab dropped below its card: g1 then dissolves and its key is pruned.
        let placed = place("tab:x", .after(k1), order: [], visible: ["/p/a", k1, "/p/b"])
        #expect(placed == ["/p/a", k1, "tab:x", "/p/b"])
        let pruned = VerticalTabs.pruningOpenKeys(placed ?? [], groups: [], placements: ["x": .standalone])
        #expect(pruned == ["/p/a", "tab:x", "/p/b"])
        // A project's only tab floated above it: the project's saved slot stays for later.
        #expect(place("tab:x", .before("/p/b"), order: ["/p/a", "/p/b"], visible: ["/p/a", "/p/b"])
            == ["/p/a", "tab:x", "/p/b"])
        // A tab key no longer standalone is pruned.
        #expect(VerticalTabs.pruningOpenKeys(["tab:x", "/p/a"], groups: [], placements: ["x": .project("/p/a")])
            == ["/p/a"])
    }

    @Test func explicitOrderLeadsWithStandaloneTabs() {
        #expect(VerticalTabs.explicitOpenOrder(["/p/a"], visible: ["tab:x", k1, "/p/a", "/p/b"])
            == ["tab:x", k1, "/p/a", "/p/b"])
        #expect(VerticalTabs.tabKey(fromOpenSectionKey: "tab:s1") == "s1")
        #expect(VerticalTabs.tabKey(fromOpenSectionKey: k1) == nil)
    }

    @Test func projectHeaderZones() {
        // A 30pt header whose top 8pt is its gap.
        #expect(VerticalTabs.projectHeaderZone(y: 3, height: 30, gap: 8, collapsed: false) == .before)
        #expect(VerticalTabs.projectHeaderZone(y: 12, height: 30, gap: 8, collapsed: false) == .header)
        #expect(VerticalTabs.projectHeaderZone(y: 28, height: 30, gap: 8, collapsed: false) == .header)
        #expect(VerticalTabs.projectHeaderZone(y: 28, height: 30, gap: 8, collapsed: true) == .after)
        // A thin gap still gets a strip.
        #expect(VerticalTabs.projectHeaderZone(y: 5, height: 30, gap: 2, collapsed: false) == .before)
    }

    // MARK: Placement drops

    /// `store()`, plus a standalone tab 3 (a split: two rows) after b, and
    /// tab 8 adopted into a from c.
    private func placedStore() -> VerticalTabsStore {
        let store = self.store()
        let split = [row(3, split: 0), row(3, split: 1)]
        guard case .project(var a) = store.openItems[1] else { return store }
        a.rows.append(row(8, label: "a"))
        store.openItems[1] = .project(a)
        store.openItems.append(.tab("tab:s3", rows: split))
        store.open = store.openItems.flatMap(\.rows)
        store.projectOf[.tab(id(8))] = "/p/a"
        store.detectedProjectOfRow[.tab(id(8))] = "/p/c"
        store.standaloneKeyOfTab[id(3)] = "tab:s3"
        store.indexRows()
        return store
    }

    @MainActor @Test func projectRowsTakeTabsFromAnyProject() {
        let store = placedStore()
        _ = store.drag.dragTab(id(4), row: .tab(id(4)))
        // b's tab onto a's row: the edges adopt it there, the middle groups.
        let before = resolve(store, .row(.tab(id(6)), tab: id(6)), y: 2)
        #expect(before?.drop == .tabToProject(id(4), project: "/p/a", onto: id(6), after: false))
        #expect(before?.indicator.mark == .line(.tab(id(6)), after: false))
        #expect(resolve(store, .row(.tab(id(6)), tab: id(6)), y: 28)?.drop
            == .tabToProject(id(4), project: "/p/a", onto: id(6), after: true))
        #expect(resolve(store, .row(.tab(id(6)), tab: id(6)), y: 15)?.drop == .tab(id(4), onto: id(6), zone: .makeGroup))
        // Its header adopts it at the top; its gap floats it above.
        #expect(resolve(store, .project("/p/a"), y: 15)?.drop == .tabToProject(id(4), project: "/p/a", onto: nil, after: false))
        #expect(resolve(store, .project("/p/a"), y: 2)?.drop == .tabToOpen(id(4), at: .before("/p/a")))
        store.drag.endDrag()

        // Already first and all in a: its own header moves nothing.
        _ = store.drag.dragTab(id(2), row: .tab(id(2)))
        let own = resolve(store, .project("/p/a"), y: 15)
        #expect(own != nil && own?.drop == nil)
        store.drag.endDrag()
    }

    @MainActor @Test func aSplitAcrossProjectsCanBeAdoptedByEither() {
        let store = placedStore()
        // Tab 9: first in a (its first split), second split in b.
        guard case .project(var a) = store.openItems[1], case .project(var b) = store.openItems[2] else { return }
        let first = row(9, split: 0, label: "a"), second = row(9, split: 1, label: "b")
        a.rows.insert(first, at: 0)
        b.rows.append(second)
        store.openItems[1] = .project(a)
        store.openItems[2] = .project(b)
        store.open = store.openItems.flatMap(\.rows)
        store.projectOf[first.id] = "/p/a"
        store.projectOf[second.id] = "/p/b"
        store.indexRows()
        _ = store.drag.dragTab(id(9), row: first.id)
        #expect(resolve(store, .project("/p/a"), y: 15)?.drop == .tabToProject(id(9), project: "/p/a", onto: nil, after: false))
        store.drag.endDrag()
    }

    @MainActor @Test func aGroupCardsEdgeFloatsAnyTab() {
        let store = placedStore()
        let cardRows = store.openItems[0].rows
        for tab in [5, 2, 0, 3] {
            _ = store.drag.dragTab(id(tab), row: .tab(id(tab)))
            let below = resolve(store, .card(g1), y: 98, card: layout(), cardRows: cardRows)
            #expect(below?.drop == .tabToOpen(id(tab), at: .after(k1)))
            #expect(below?.indicator.mark == .groupEdge(g1, after: true))
            #expect(resolve(store, .card(g1), y: 2, card: layout(), cardRows: cardRows)?.drop
                == .tabToOpen(id(tab), at: .before(k1)))
            store.drag.endDrag()
        }
    }

    @MainActor @Test func standaloneRowsPlaceBesideThemOrGroup() {
        let store = placedStore()
        let top = store.openItems.last!.rows[0].id, bottom = store.openItems.last!.rows[1].id
        _ = store.drag.dragTab(id(2), row: .tab(id(2)))
        // Its two rows are one span: top of the first, bottom of the last.
        #expect(resolve(store, .row(top, tab: id(3)), y: 3)?.drop == .tabToOpen(id(2), at: .before("tab:s3")))
        #expect(resolve(store, .row(top, tab: id(3)), y: 27)?.drop == .tab(id(2), onto: id(3), zone: .makeGroup))
        #expect(resolve(store, .row(bottom, tab: id(3)), y: 3)?.drop == .tab(id(2), onto: id(3), zone: .makeGroup))
        let after = resolve(store, .row(bottom, tab: id(3)), y: 27)
        #expect(after?.drop == .tabToOpen(id(2), at: .after("tab:s3")))
        #expect(after?.indicator.mark == .line(bottom, after: true))
        // Open's top header, and below everything.
        #expect(resolve(store, .section(pinned: false), y: 5)?.drop == .tabToOpen(id(2), at: .top))
        #expect(resolve(store, .tail, y: 5)?.drop == .tabToOpen(id(2), at: .tail))
        store.drag.endDrag()

        // Groups and projects reorder around it.
        _ = store.drag.dragGroup(g1)
        #expect(resolve(store, .row(bottom, tab: id(3)), y: 27)?.drop == .openItem(k1, onto: "tab:s3", after: true))
        #expect(resolve(store, .tail, y: 5)?.drop == .openItem(k1, onto: nil, after: true))
        store.drag.endDrag()
        _ = store.drag.dragProject("/p/a")
        #expect(resolve(store, .row(top, tab: id(3)), y: 3)?.drop == .openItem("/p/a", onto: "tab:s3", after: false))
        #expect(resolve(store, .section(pinned: false), y: 5)?.drop == .openItem("/p/a", onto: nil, after: false))
        store.drag.endDrag()
        _ = store.drag.dragGroup(g2)
        #expect(resolve(store, .row(top, tab: id(3)), y: 3)?.drop == .unpinGroup(g2, onto: "tab:s3", after: false))
        store.drag.endDrag()
    }

    @MainActor @Test func controlsLeaveALeadingStandaloneTabAlone() {
        let store = placedStore()
        store.pinned = []
        store.openItems = [store.openItems.last!] + store.openItems.dropLast()
        #expect(!store.controlsInFirstHeader)
    }

    @MainActor @Test func aPinnedTabAdoptsIntoAProjectRow() {
        // A pinned tab dropped on a project row adopts it there too.
        let store = placedStore()
        _ = store.drag.dragTab(id(0), row: .tab(id(0)))
        #expect(resolve(store, .row(.tab(id(4)), tab: id(4)), y: 2)?.drop
            == .tabToProject(id(0), project: "/p/b", onto: id(4), after: false))
        store.drag.endDrag()
    }
}

private extension VerticalTabs.CardZone {
    func isRow(_ index: Int) -> Bool {
        if case .row(index, _) = self { return true }
        return false
    }
}
