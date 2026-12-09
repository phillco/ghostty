import AppKit
import Foundation
import Testing
@testable import Ghostty

struct VerticalTabsGroupsTests {
    private final class Token {}
    private let tokens = (0..<12).map { _ in Token() }
    private func id(_ index: Int) -> ObjectIdentifier { ObjectIdentifier(tokens[index]) }
    private func ids(_ indices: [Int]) -> [ObjectIdentifier] { indices.map(id) }

    private func tab(
        _ index: Int, folder: String? = nil, selected: Bool = false, group: UUID? = nil, surfaces: [String]? = nil
    ) -> VerticalTabs.Tab {
        VerticalTabs.Tab(
            id: id(index), surfaceIDs: surfaces ?? ["s\(index)"], title: "tab \(index)", folder: folder,
            isSelected: selected, groupID: group)
    }

    private let g1 = UUID()
    private let g2 = UUID()

    @Test func membershipPicksTheFirstListingGroup() {
        // Tab 0's surfaces are listed by both groups: the earlier group wins,
        // whichever of its surfaces it lists.
        let groups = [
            VerticalTabs.Group(id: g1, members: ["b", "x"]),
            VerticalTabs.Group(id: g2, members: ["a", "y"]),
        ]
        let tabs = [tab(0, surfaces: ["a", "b"]), tab(1, surfaces: ["y"]), tab(2, surfaces: ["z"]),
                    tab(3, group: g2, surfaces: ["x"])]
        let membership = VerticalTabs.groupMembership(tabs: tabs, groups: groups)
        #expect(membership == [id(0): g1, id(1): g2, id(3): g2])
    }

    /// Pinned [0, 1], unpinned [2, 3, 4, 5, 6]; group g1 = [3, 4].
    private var arrangement: VerticalTabs.Arrangement {
        .init(pinned: ids([0, 1]), unpinned: ids([2, 3, 4, 5, 6]), groupOf: [id(3): g1, id(4): g1])
    }

    /// Both invariants: every group contiguous and in one section.
    private func holdsInvariants(_ a: VerticalTabs.Arrangement) -> Bool {
        for group in a.groupIDs {
            let members = a.members(of: group)
            let indices = members.compactMap { a.native.firstIndex(of: $0) }
            guard let first = indices.first, indices == Array(first..<(first + indices.count)) else { return false }
            guard Set(members.map(a.isPinned)).count == 1 else { return false }
        }
        return true
    }

    // MARK: Colors

    @Test func autoColorTakesTheFirstUnusedThenCycles() {
        typealias Colors = VerticalTabs.GroupColor
        #expect(Colors.next(after: []) == .indigo)
        #expect(Colors.next(after: [.indigo]) == .teal)
        #expect(Colors.next(after: [.teal, .indigo]) == .amber)
        #expect(Colors.next(after: [.indigo, .amber]) == .teal)
        #expect(Colors.allCases.count == 8)
        #expect(Colors.next(after: Colors.allCases) == .indigo)
        #expect(Colors.next(after: Colors.allCases + [.indigo]) == .teal)
        #expect(Colors.next(after: Colors.allCases + Colors.allCases) == .indigo)
    }

    // MARK: Naming

    @Test(arguments: [
        (["PopLab", "PopLab"], "PopLab"),
        (["poplab", "PopLab"], "poplab"),
        (["Clarc-observer", "Clarc-mobile"], "Clarc"),
        (["Clarc", "Clarc-mobile", "clarc_web"], "Clarc"),
        (["PopLab", "PopLabWeb"], "PopLab"),
        (["ghostty", "ghostly"], ""),
        (["parrot", "PopLab"], ""),
        (["~", "~"], ""),
        (["Clarc-observer"], "Clarc-observer"),
        (["a-x", "a-y"], ""),
        (["PopLab", "PopLab", "scratch"], "PopLab"),
        (["parrot", "notes", "PopLab", "PopLab"], ""),
        (["Clarc-observer", "Clarc-mobile", "scratch"], "Clarc"),
        (["Clarc-observer", "scratch", "notes"], ""),
    ])
    func autoName(names: [String], expected: String) {
        #expect(VerticalTabs.autoGroupName(names) == expected)
    }

    @Test func autoNameIgnoresTabsWithoutAFolder() {
        #expect(VerticalTabs.autoGroupName([nil, "Clarc-mobile", nil, "Clarc-observer"]) == "Clarc")
        #expect(VerticalTabs.autoGroupName([nil, nil]) == "")
    }

    // MARK: Drop zones

    @Test func ungroupedRowsReorderAtTheEdgesAndGroupInTheMiddle() {
        func zone(_ y: Double, canGroup: Bool = true) -> VerticalTabs.DropZone {
            VerticalTabs.dropZone(y: y, height: 40, grouped: false, canMakeGroup: canGroup)
        }
        #expect(zone(2) == .before)
        #expect(zone(10) == .before)
        #expect(zone(20) == .makeGroup)
        #expect(zone(14) == .makeGroup)
        #expect(zone(27) == .makeGroup)
        #expect(zone(31) == .after)
        #expect(zone(39) == .after)
        #expect(zone(18, canGroup: false) == .before)
        #expect(zone(22, canGroup: false) == .after)
    }

    @Test func groupedRowsDropInsideExceptAtTheGroupsOuterEdges() {
        func zone(_ y: Double, first: Bool = false, last: Bool = false) -> VerticalTabs.DropZone {
            VerticalTabs.dropZone(y: y, height: 40, grouped: true, firstInGroup: first, lastInGroup: last)
        }
        #expect(zone(2) == .before)
        #expect(zone(38) == .after)
        #expect(zone(20) == .after)
        #expect(zone(2, first: true) == .beforeGroup)
        #expect(zone(12, first: true) == .before)
        #expect(zone(38, last: true) == .afterGroup)
        #expect(zone(28, last: true) == .after)
        #expect(zone(38, first: true) == .after)
    }

    // MARK: Moving tabs

    @Test func droppingOnTheCenterOfATabMakesAGroup() throws {
        let new = UUID()
        let result = try #require(arrangement.movingTab(id(6), to: id(2), zone: .makeGroup, newGroup: new))
        #expect(result.unpinned == ids([2, 6, 3, 4, 5]))
        #expect(result.members(of: new) == ids([2, 6]))
        #expect(holdsInvariants(result))
    }

    @Test func makingAGroupTakesTheTargetsSection() throws {
        let new = UUID()
        let result = try #require(arrangement.movingTab(id(5), to: id(1), zone: .makeGroup, newGroup: new))
        #expect(result.pinned == ids([0, 1, 5]))
        #expect(result.members(of: new) == ids([1, 5]))
        #expect(holdsInvariants(result))
    }

    @Test func aGroupedTabDroppedOnALooseTabsCenterLeavesForANewGroup() throws {
        let new = UUID()
        let result = try #require(arrangement.movingTab(id(3), to: id(6), zone: .makeGroup, newGroup: new))
        #expect(result.unpinned == ids([2, 4, 5, 6, 3]))
        #expect(result.members(of: g1) == ids([4]))
        #expect(result.members(of: new) == ids([6, 3]))
        #expect(holdsInvariants(result))
    }

    /// A collapsed pill's middle drops at the end of its group (`.after` its
    /// last tab): from another group, into a pinned group's section.
    @Test func aTabDroppedOnAPillMovesFromItsGroupIntoThatOne() throws {
        var a = arrangement
        a.groupOf[id(0)] = g2
        a.groupOf[id(1)] = g2
        let result = try #require(a.movingTab(id(4), to: id(1), zone: .after))
        #expect(result.pinned == ids([0, 1, 4]))
        #expect(result.members(of: g2) == ids([0, 1, 4]))
        #expect(result.members(of: g1) == ids([3]))
        #expect(holdsInvariants(result))
    }

    @Test func aGroupedTargetCantMakeANewGroup() {
        #expect(arrangement.movingTab(id(6), to: id(3), zone: .makeGroup) == nil)
    }

    @Test func droppingBesideAGroupedRowJoinsTheGroup() throws {
        let result = try #require(arrangement.movingTab(id(6), to: id(3), zone: .after))
        #expect(result.unpinned == ids([2, 3, 6, 4, 5]))
        #expect(result.members(of: g1) == ids([3, 6, 4]))
        #expect(holdsInvariants(result))
    }

    @Test func droppingIntoAPinnedGroupPinsTheTab() throws {
        var a = arrangement
        a.groupOf = [id(0): g2, id(1): g2]
        let result = try #require(a.movingTab(id(5), to: id(1), zone: .after))
        #expect(result.pinned == ids([0, 1, 5]))
        #expect(result.members(of: g2) == ids([0, 1, 5]))
        #expect(holdsInvariants(result))
    }

    @Test func draggingAPinnedTabIntoAnOpenGroupUnpinsIt() throws {
        let result = try #require(arrangement.movingTab(id(0), to: id(3), zone: .before))
        #expect(result.pinned == ids([1]))
        #expect(result.unpinned == ids([2, 0, 3, 4, 5, 6]))
        #expect(result.members(of: g1) == ids([0, 3, 4]))
    }

    @Test func reorderingInsideAGroupKeepsItThere() throws {
        let result = try #require(arrangement.movingTab(id(3), to: id(4), zone: .after))
        #expect(result.unpinned == ids([2, 4, 3, 5, 6]))
        #expect(result.members(of: g1) == ids([4, 3]))
    }

    @Test func droppingOutsideTheGroupsEdgesUngroups() throws {
        let after = try #require(arrangement.movingTab(id(3), to: id(4), zone: .afterGroup))
        #expect(after.unpinned == ids([2, 4, 3, 5, 6]))
        #expect(after.groupOf[id(3)] == nil)
        #expect(after.members(of: g1) == ids([4]))

        let before = try #require(arrangement.movingTab(id(6), to: id(3), zone: .beforeGroup))
        #expect(before.unpinned == ids([2, 6, 3, 4, 5]))
        #expect(before.groupOf[id(6)] == nil)
        #expect(holdsInvariants(before))
    }

    @Test func droppingBesideALooseRowLeavesTheGroup() throws {
        let result = try #require(arrangement.movingTab(id(4), to: id(5), zone: .after))
        #expect(result.unpinned == ids([2, 3, 5, 4, 6]))
        #expect(result.groupOf[id(4)] == nil)
        #expect(holdsInvariants(result))
    }

    @Test func droppingAtTheSamePlaceChangesNothing() {
        #expect(arrangement.movingTab(id(2), to: id(3), zone: .beforeGroup) == nil)
        #expect(arrangement.movingTab(id(3), to: id(3), zone: .after) == nil)
        #expect(arrangement.movingTab(id(3), to: id(4), zone: .before) == nil)
    }

    @Test func everyTabDropKeepsTheInvariants() {
        let zones: [VerticalTabs.DropZone] = [.before, .after, .makeGroup, .beforeGroup, .afterGroup]
        var a = arrangement
        a.groupOf[id(0)] = g2
        a.groupOf[id(1)] = g2
        for source in 0...6 {
            for target in 0...6 {
                for zone in zones {
                    if let result = a.movingTab(id(source), to: id(target), zone: zone) {
                        #expect(holdsInvariants(result), "\(source) → \(target) \(zone)")
                        #expect(result.native.count == 7)
                    }
                }
            }
        }
    }

    // MARK: Moving groups

    @Test func aGroupMovesAsABlock() throws {
        let result = try #require(arrangement.movingGroup(g1, to: id(6), after: true))
        #expect(result.unpinned == ids([2, 5, 6, 3, 4]))
        let up = try #require(arrangement.movingGroup(g1, to: id(2), after: false))
        #expect(up.unpinned == ids([3, 4, 2, 5, 6]))
        #expect(holdsInvariants(result) && holdsInvariants(up))
    }

    @Test func aGroupDroppedInPinnedPinsEveryTab() throws {
        let result = try #require(arrangement.movingGroup(g1, to: id(0), after: true))
        #expect(result.pinned == ids([0, 3, 4, 1]))
        #expect(result.unpinned == ids([2, 5, 6]))
        #expect(holdsInvariants(result))
    }

    @Test func aGroupNeverLandsInsideAnother() throws {
        var a = arrangement
        a.groupOf[id(5)] = g2
        a.groupOf[id(6)] = g2
        // Onto g2's first row, before or after: g2 stays whole.
        let after = try #require(a.movingGroup(g1, to: id(5), after: true))
        #expect(after.unpinned == ids([2, 5, 6, 3, 4]))
        let before = try #require(a.movingGroup(g2, to: id(4), after: false))
        #expect(before.unpinned == ids([2, 5, 6, 3, 4]))
        #expect(holdsInvariants(after) && holdsInvariants(before))
    }

    @Test func aGroupOntoItselfIsNothing() {
        #expect(arrangement.movingGroup(g1, to: id(3), after: true) == nil)
        #expect(arrangement.movingGroup(g1, to: id(2), after: true) == nil)
    }

    // MARK: Pins

    @Test func aTabDroppedOnASectionHeaderLeavesItsGroup() throws {
        let pinned = try #require(arrangement.movingTab(id(3), intoSection: true))
        #expect(pinned.pinned == ids([0, 1, 3]))
        #expect(pinned.groupOf[id(3)] == nil)
        let open = try #require(arrangement.movingTab(id(0), intoSection: false))
        #expect(open.unpinned == ids([0, 2, 3, 4, 5, 6]))
        #expect(arrangement.movingTab(id(2), intoSection: false) == nil)
        #expect(holdsInvariants(pinned) && holdsInvariants(open))
    }

    @Test func aGroupDroppedOnAnEmptyPinnedSectionPinsIt() throws {
        let a = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2, 3, 4]), groupOf: [id(3): g1, id(4): g1])
        let result = try #require(a.settingGroup(g1, pinned: true))
        #expect(result.pinned == ids([3, 4]))
        #expect(result.unpinned == ids([2]))
    }

    @Test func pinningAGroupMovesEveryTab() throws {
        let pinned = try #require(arrangement.settingGroup(g1, pinned: true))
        #expect(pinned.pinned == ids([0, 1, 3, 4]))
        #expect(pinned.unpinned == ids([2, 5, 6]))
        let unpinned = try #require(pinned.settingGroup(g1, pinned: false))
        #expect(unpinned.pinned == ids([0, 1]))
        #expect(unpinned.unpinned == ids([3, 4, 2, 5, 6]))
    }

    @Test func pinningOneTabOfAGroupTakesItOut() throws {
        let result = try #require(arrangement.togglingPin(id(3)))
        #expect(result.pinned == ids([0, 1, 3]))
        #expect(result.groupOf[id(3)] == nil)
        #expect(result.members(of: g1) == ids([4]))
        #expect(holdsInvariants(result))
    }

    @Test func pinningAGroupsOnlyTabTakesTheGroup() throws {
        var a = arrangement
        a.groupOf = [id(5): g2]
        let result = try #require(a.togglingPin(id(5)))
        #expect(result.pinned == ids([0, 1, 5]))
        #expect(result.groupOf[id(5)] == g2)
    }

    @Test func unpinningAPinnedGroupMemberLeadsOpen() throws {
        var a = arrangement
        a.groupOf = [id(0): g2, id(1): g2]
        let result = try #require(a.togglingPin(id(0)))
        #expect(result.pinned == ids([1]))
        #expect(result.unpinned == ids([0, 2, 3, 4, 5, 6]))
        #expect(result.groupOf[id(0)] == nil)
    }

    @Test func pinsTakeTheVisibleOrder() {
        let tabs = (0...4).map { tab($0) }
        var pins = VerticalTabs.Pins(keys: ["s0", "gone", "s1"])
        pins.setVisible([tabs[1], tabs[3], tabs[0]], among: tabs)
        #expect(pins.keys == ["s1", "s3", "s0", "gone"])
        pins.setVisible([tabs[3]], among: tabs)
        #expect(pins.keys == ["s3", "gone"])
        pins.setVisible([], among: tabs)
        #expect(pins.keys == ["gone"])
        pins.setVisible([tabs[2]], among: tabs)
        #expect(pins.keys == ["gone", "s2"])
    }

    // MARK: Normalizing

    @Test func normalizingGathersAGroupAtItsFirstTab() {
        var a = arrangement
        a.unpinned = ids([3, 2, 5, 4, 6])
        let result = a.normalized()
        #expect(result.unpinned == ids([3, 4, 2, 5, 6]))
        #expect(holdsInvariants(result))
    }

    @Test func aGroupStraddlingTheSectionsKeepsTheMajoritysSection() {
        var a = arrangement
        a.groupOf = [id(1): g1, id(3): g1, id(4): g1]
        let result = a.normalized()
        #expect(result.groupOf[id(1)] == nil)
        #expect(result.members(of: g1) == ids([3, 4]))

        var tie = arrangement
        tie.groupOf = [id(1): g2, id(5): g2]
        let tied = tie.normalized()
        #expect(tied.members(of: g2) == ids([1]))
        #expect(holdsInvariants(result) && holdsInvariants(tied))
    }

    @Test func moveTabStepsAcrossAGroupInsteadOfSnappingBack() {
        // C (5) moved left into A–B (g1 = 3, 4): it lands before the group.
        let before = arrangement
        var moved = arrangement
        moved.unpinned = ids([2, 3, 5, 4, 6])
        #expect(moved.normalized(previous: before).unpinned == ids([2, 5, 3, 4, 6]))
        // C (2) moved right into the group: it lands after it.
        var right = arrangement
        right.unpinned = ids([3, 2, 4, 5, 6])
        #expect(right.normalized(previous: before).unpinned == ids([3, 4, 2, 5, 6]))
        // With no earlier order, gathering stays at the first tab.
        #expect(moved.normalized().unpinned == ids([2, 3, 4, 5, 6]))
    }

    @Test func aTabRejoiningItsGroupTakesTheGroupsSection() {
        // g1 = A (2) here, pinned while B (5) was in another window; B comes back unpinned.
        let before = VerticalTabs.Arrangement(pinned: ids([2]), unpinned: ids([3]), groupOf: [id(2): g1])
        let back = VerticalTabs.Arrangement(pinned: ids([2]), unpinned: ids([3, 5]), groupOf: [id(2): g1, id(5): g1])
        let result = back.normalized(previous: before)
        #expect(result.pinned == ids([2, 5]))
        #expect(result.unpinned == ids([3]))
        #expect(result.groupOf[id(5)] == g1)
        // Without history, the old majority rule applies.
        #expect(back.normalized().groupOf[id(5)] == nil)
    }

    @Test func refreshingTwiceIsStable() {
        let once = arrangement.normalized()
        #expect(once == arrangement)
        #expect(once.normalized() == once)
    }

    @Test func removingATabPlacesItAfterItsGroup() throws {
        var a = arrangement
        a.groupOf[id(5)] = g1
        let result = try #require(a.removingFromGroup(id(3)))
        #expect(result.unpinned == ids([2, 4, 5, 3, 6]))
        #expect(result.groupOf[id(3)] == nil)
        #expect(holdsInvariants(result))
    }

    @Test func ungroupingLeavesTabsInPlace() {
        let result = arrangement.ungrouping(g1)
        #expect(result.native == arrangement.native)
        #expect(result.groupOf.isEmpty)
    }

    // MARK: Membership and records

    @Test func aClaimedGroupWinsOverSurfaceKeys() {
        let groups = [
            VerticalTabs.Group(id: g1, members: ["s1"]),
            VerticalTabs.Group(id: g2, members: ["s2", "s3"]),
        ]
        let tabs = [tab(1, group: g2), tab(2), tab(3, group: UUID()), tab(4)]
        let membership = VerticalTabs.groupMembership(tabs: tabs, groups: groups)
        #expect(membership[id(1)] == g2)
        #expect(membership[id(2)] == g2)
        // A claim on a group that's gone ungroups the tab; keys don't resurrect it.
        #expect(membership[id(3)] == nil)
        #expect(membership[id(4)] == nil)
    }

    @Test func newGroupsGetTheNextColorAndAnAutoName() {
        let tabs = [tab(2, folder: "Clarc-observer"), tab(6, folder: "Clarc-mobile"), tab(3), tab(4)]
        let existing = VerticalTabs.Group(id: g1, color: .indigo, members: ["s3", "s4"])
        let new = UUID()
        var a = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2, 6, 3, 4]), groupOf: [id(3): g1, id(4): g1])
        a.groupOf[id(2)] = new
        a.groupOf[id(6)] = new
        let result = VerticalTabs.reconcileGroups([existing], arrangement: a, tabs: tabs, renaming: [new])
        let record = result.groups.first { $0.id == new }
        #expect(record?.color == .teal)
        #expect(record?.name == "Clarc")
        #expect(record?.members == ["s2", "s6"])
        #expect(record?.nameIsAuto == true)
    }

    @Test func aRenamedGroupKeepsItsName() {
        let tabs = [tab(2, folder: "parrot"), tab(3, folder: "parrot")]
        let group = VerticalTabs.Group(id: g1, name: "", nameIsAuto: false, members: ["s2"])
        let a = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2, 3]), groupOf: [id(2): g1, id(3): g1])
        let result = VerticalTabs.reconcileGroups([group], arrangement: a, tabs: tabs, renaming: [g1])
        #expect(result.groups.first?.name == "")
        let auto = VerticalTabs.Group(id: g1, name: "", nameIsAuto: true, members: ["s2"])
        #expect(VerticalTabs.reconcileGroups([auto], arrangement: a, tabs: tabs, renaming: [g1]).groups.first?.name
            == "parrot")
        // Unrelated folders: a headerless card.
        let mixed = [tab(2, folder: "parrot"), tab(3, folder: "PopLab")]
        #expect(VerticalTabs.reconcileGroups([auto], arrangement: a, tabs: mixed, renaming: [g1]).groups.first?.name
            == "")
    }

    @Test func groupsLiveOnWithOneTabAndDissolveAtNone() {
        let tabs = [tab(2), tab(3)]
        // g1 lost s9 (closed); g2 was made for one tab.
        let a = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2, 3]), groupOf: [id(2): g1, id(3): g2])
        let dragged = VerticalTabs.Group(id: g1, members: ["s2", "s9"])
        let single = VerticalTabs.Group(id: g2, members: ["s3"])
        let context = VerticalTabs.GroupKeyContext(seen: ["s2", "s3", "s9"])
        let result = VerticalTabs.reconcileGroups([dragged, single], arrangement: a, tabs: tabs, context: context)
        #expect(result.groups.map(\.id) == [g1, g2])
        #expect(result.groups.first?.members == ["s2"])
        #expect(result.groupOf == [id(2): g1, id(3): g2])

        // Its last tab closed or removed: the group goes.
        let empty = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2]))
        #expect(VerticalTabs.reconcileGroups([single], arrangement: empty, tabs: [tab(2)], context: context)
            .groups.isEmpty)
        let removed = try? #require(a.removingFromGroup(id(3)))
        #expect(removed.map {
            VerticalTabs.reconcileGroups([dragged, single], arrangement: $0, tabs: tabs, context: context)
                .groups.map(\.id)
        } == [g1])
    }

    @Test func keysOfTabsNotRestoredYetStay() {
        let tabs = [tab(2), tab(3)]
        let a = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2, 3]), groupOf: [id(2): g1])
        let group = VerticalTabs.Group(id: g1, members: ["s2", "later", "closed", "other-window"])
        let context = VerticalTabs.GroupKeyContext(
            elsewhere: ["other-window": id(9)], seen: ["s2", "s3", "closed"])
        let result = VerticalTabs.reconcileGroups([group], arrangement: a, tabs: tabs, context: context)
        #expect(result.groups.first?.members == ["s2", "later", "other-window"])
        // Another window's group, untouched by this one.
        let away = VerticalTabs.Group(id: g2, members: ["other-window", "other-2"])
        let kept = VerticalTabs.reconcileGroups(
            [away], arrangement: .init(pinned: [], unpinned: ids([2, 3])), tabs: tabs,
            context: .init(elsewhere: ["other-window": id(9), "other-2": id(9)]))
        #expect(kept.groups == [away])
    }

    @Test func aGroupSplitAcrossWindowsKeepsEveryKeyInAStableOrder() {
        // This window holds s2; s1 and s3 live in another window (a tab moved, or
        // a temporary detach for fullscreen): nothing is dropped.
        let group = VerticalTabs.Group(id: g1, members: ["s1", "s2", "s3"])
        let a = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2]), groupOf: [id(2): g1])
        let context = VerticalTabs.GroupKeyContext(elsewhere: ["s1": id(9), "s3": id(9)], seen: ["s1", "s2", "s3"])
        let result = VerticalTabs.reconcileGroups([group], arrangement: a, tabs: [tab(2)], context: context)
        #expect(result.groups.first?.members == ["s1", "s2", "s3"])
        #expect(result.groupOf == [id(2): g1])
    }

    @Test func aClosedTabsKeyWaitsForUndo() {
        let group = VerticalTabs.Group(id: g1, name: "Clarc", nameIsAuto: false, color: .coral, members: ["s2", "s3"])
        let none = VerticalTabs.Arrangement(pinned: [], unpinned: ids([4]))
        // Both tabs just closed (Close Group): the record waits.
        let waiting = VerticalTabs.reconcileGroups(
            [group], arrangement: none, tabs: [tab(4)],
            context: .init(seen: ["s2", "s3", "s4"], recentlyGone: ["s2", "s3"]))
        #expect(waiting.groups.map(\.id) == [g1])
        // Undo brings the surfaces back: they regroup by key, name and color intact.
        let restored = [tab(2), tab(3), tab(4)]
        let membership = VerticalTabs.groupMembership(tabs: restored, groups: waiting.groups)
        #expect(membership == [id(2): g1, id(3): g1])
        #expect(waiting.groups.first?.color == .coral)
        // Past the undo window the group goes.
        let gone = VerticalTabs.reconcileGroups(
            waiting.groups, arrangement: none, tabs: [tab(4)], context: .init(seen: ["s2", "s3", "s4"]))
        #expect(gone.groups.isEmpty)
    }

    @Test func recordsRoundTripAndToleratesMissingFields() throws {
        let group = VerticalTabs.Group(
            id: g1, name: "Clarc", nameIsAuto: false, color: .sage, isCollapsed: true, members: ["a", "b"],
            lastSeen: 12)
        let data = try JSONEncoder().encode([group])
        #expect(try JSONDecoder().decode([VerticalTabs.Group].self, from: data) == [group])
        let sparse = Data(#"[{"id":"\#(g2.uuidString)","color":"chartreuse","members":["x"]}]"#.utf8)
        let decoded = try JSONDecoder().decode([VerticalTabs.Group].self, from: sparse)
        #expect(decoded == [VerticalTabs.Group(id: g2, color: .indigo, members: ["x"])])
    }

    @Test func groupsPersistInSettings() throws {
        let suite = "VerticalTabsGroupsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = VerticalTabsSettings(defaults: defaults)
        let group = VerticalTabs.Group(id: g1, name: "PopLab", color: .coral, members: ["a", "b"],
                                       lastSeen: Date().timeIntervalSince1970)
        settings.groups = [group]
        #expect(VerticalTabsSettings(defaults: defaults).groups == [group])
        // Long unseen groups expire like pins.
        settings.groups = [VerticalTabs.Group(id: g2, members: ["a", "b"], lastSeen: 1)]
        #expect(VerticalTabsSettings(defaults: defaults).groups.isEmpty)
    }

    // MARK: Collapsed groups and tab cycling

    /// Rows 0…5, selected 1; 2 and 3 hidden in a collapsed group.
    private func sections(selected: Int, hidden: [Int]) -> VerticalTabs.Sections {
        var sections = VerticalTabs.Sections()
        sections.open = (0...5).map { tab($0, selected: $0 == selected) }
        sections.hidden = Set(ids(hidden))
        return sections
    }

    @Test func nextAndPreviousSkipCollapsedGroups() {
        let s = sections(selected: 1, hidden: [2, 3])
        #expect(s.tab(for: .next)?.id == id(4))
        #expect(s.tab(for: .previous)?.id == id(0))
        let fromFour = sections(selected: 4, hidden: [2, 3])
        #expect(fromFour.tab(for: .previous)?.id == id(1))
    }

    @Test func cyclingWrapsAroundPastCollapsedGroups() {
        let last = sections(selected: 5, hidden: [0, 1])
        #expect(last.tab(for: .next)?.id == id(2))
        let first = sections(selected: 2, hidden: [0, 1])
        #expect(first.tab(for: .previous)?.id == id(5))
        let wrapBack = sections(selected: 2, hidden: [0, 1, 4, 5])
        #expect(wrapBack.tab(for: .previous)?.id == id(3))
        #expect(wrapBack.tab(for: .next)?.id == id(3))
    }

    @Test func theOnlyVisibleTabStaysSelected() {
        let s = sections(selected: 0, hidden: [1, 2, 3, 4, 5])
        #expect(s.tab(for: .next)?.id == id(0))
        #expect(s.tab(for: .previous)?.id == id(0))
        // Selected tab itself hidden (collapsed with nothing else to go to).
        let all = sections(selected: 0, hidden: [0, 1, 2, 3, 4, 5])
        #expect(all.tab(for: .next)?.id == id(1))
    }

    @Test func numberShortcutsStillReachCollapsedTabs() {
        let s = sections(selected: 0, hidden: [2, 3])
        #expect(s.tab(for: .number(3))?.id == id(2))
        #expect(s.shortcutNumber(for: id(4)) == 5)
    }

    @Test func collapsingTheSelectedGroupFindsTheNearestVisibleTab() {
        let rows = (0...5).map { tab($0) }
        #expect(VerticalTabs.nearestVisible(to: id(2), in: rows, hidden: Set(ids([2, 3])))?.id == id(1))
        #expect(VerticalTabs.nearestVisible(to: id(3), in: rows, hidden: Set(ids([2, 3])))?.id == id(4))
        #expect(VerticalTabs.nearestVisible(to: id(0), in: rows, hidden: Set(ids([0, 1])))?.id == id(2))
        #expect(VerticalTabs.nearestVisible(to: id(0), in: rows, hidden: Set(ids([0, 1, 2, 3, 4, 5]))) == nil)
    }

    // MARK: New tab directory

    /// A fake file system: these folders exist, and these hold a `.git`.
    private func newTabDirectory(
        _ pwds: [String?], selected: Int? = nil, dirs: Set<String>, git: Set<String> = []
    ) -> String? {
        VerticalTabs.groupWorkingDirectory(
            pwds: pwds, selected: selected, home: "/Users/me",
            directoryExists: dirs.contains, hasGitEntry: git.contains)
    }

    private let src = "/Users/me/src"

    @Test func newTabGoesWhereEveryTabIs() {
        let ghostty = "\(src)/ports/ghostty"
        #expect(newTabDirectory([ghostty, ghostty + "/", ghostty], dirs: [ghostty]) == ghostty)
    }

    @Test func newTabFollowsTheMajorityOverAStrayTab() {
        let ghostty = "\(src)/ports/ghostty"
        // The stray tab is last (the anchor) and selected: the majority still wins.
        #expect(newTabDirectory([ghostty, ghostty, "/Users/me"], selected: 2, dirs: [ghostty, "/Users/me"]) == ghostty)
    }

    @Test func distinctFoldersInOneCheckoutMeetAtItsRoot() {
        let root = "\(src)/agentic"
        let dirs: Set = [root, "\(root)/ag", "\(root)/agentd"]
        #expect(newTabDirectory(["\(root)/ag", "\(root)/agentd"], dirs: dirs, git: [root]) == root)
        // The root itself counts as in the checkout.
        #expect(newTabDirectory([root, "\(root)/ag/cmd"], dirs: dirs.union(["\(root)/ag/cmd"]), git: [root]) == root)
    }

    @Test func unrelatedReposNeverMeetAboveThem() {
        let a = "\(src)/one", b = "\(src)/two"
        // Even with a dotfiles repo at home, or `src` existing.
        let pick = newTabDirectory([a, b], dirs: [a, b, src, "/Users/me"], git: [a, b, "/Users/me"])
        #expect(pick == b)
        // Plain folders outside any repo don't climb either.
        #expect(newTabDirectory(["/tmp/x", "/tmp/y"], dirs: ["/tmp/x", "/tmp/y", "/tmp"]) == "/tmp/y")
        // One repo and one plain folder: no shared root.
        #expect(newTabDirectory([a, "/tmp/x"], dirs: [a, "/tmp/x"], git: [a]) == "/tmp/x")
    }

    @Test func aCheckoutHoldingHomeIsNoRoot() {
        // Tied folders outside home, under a repo that also holds home.
        let base = "/data", home = "/data/home"
        let a = "\(base)/shared/a", b = "\(base)/shared/b"
        let pick = VerticalTabs.groupWorkingDirectory(
            pwds: [a, b], selected: 0, home: home,
            directoryExists: [base, a, b, home].contains, hasGitEntry: [base].contains)
        #expect(pick == a)
    }

    @Test func worktreesAreTheirOwnCheckouts() {
        // `main` holds a `.git` folder; each worktree's `.git` is a file. Both
        // count as entries, so worktrees stop at their own roots.
        let main = "\(src)/ports/ghostty"
        let wt1 = "\(src)/ports/ghostty.worktrees/a", wt2 = "\(src)/ports/ghostty.worktrees/b"
        let dirs: Set = [main, wt1, wt2, "\(wt1)/macos", "\(wt1)/src", "\(src)/ports/ghostty.worktrees"]
        let git: Set = [main, wt1, wt2]
        #expect(newTabDirectory(["\(wt1)/macos", "\(wt1)/src"], dirs: dirs, git: git) == wt1)
        #expect(newTabDirectory([wt1, wt2], dirs: dirs, git: git) == wt2)
        #expect(newTabDirectory([main, wt1], dirs: dirs, git: git) == wt1)
    }

    @Test func aTieGoesToTheSelectedTabThenTheLast() {
        let a = "/tmp/a", b = "/tmp/b", c = "/tmp/c"
        let dirs: Set = [a, b, c]
        #expect(newTabDirectory([a, b, c], selected: 0, dirs: dirs) == a)
        #expect(newTabDirectory([a, b, c], selected: nil, dirs: dirs) == c)
        // A selected tab outside the leaders doesn't break the tie.
        #expect(newTabDirectory([a, b, a, b, c], selected: 4, dirs: dirs) == b)
        // The last leader, skipping tabs with no directory.
        #expect(newTabDirectory([a, b, nil], dirs: dirs) == b)
    }

    @Test func missingFoldersDontCount() {
        let a = "/tmp/a", gone = "/tmp/deleted-worktree"
        #expect(newTabDirectory([gone, gone, a], dirs: [a]) == a)
        #expect(newTabDirectory([gone, "", nil], dirs: [a]) == nil)
        #expect(newTabDirectory([nil, nil], dirs: [a]) == nil)
        #expect(newTabDirectory([], dirs: [a]) == nil)
        // The checkout root must exist too.
        let root = "/tmp/repo"
        #expect(newTabDirectory(["\(root)/x", "\(root)/y"], dirs: ["\(root)/x", "\(root)/y"], git: [root]) == "\(root)/y")
    }

    @Test func aSymlinkIntoACheckoutStillFindsItsRoot() {
        let root = "\(src)/agentic", link = "/Users/me/ag"
        let pick = VerticalTabs.groupWorkingDirectory(
            pwds: [link, "\(root)/agentd"], home: "/Users/me",
            directoryExists: [root, link, "\(root)/agentd"].contains, hasGitEntry: [root].contains,
            resolvingSymlinks: { $0 == link ? "\(root)/ag" : $0 })
        #expect(pick == root)
    }

    @Test func twoSpellingsOfOneFolderVoteTogether() {
        let root = "\(src)/agentic", sub = "\(root)/ag", link = "/Users/me/ag"
        let pick = VerticalTabs.groupWorkingDirectory(
            pwds: [link, sub, "\(root)/agentd"], home: "/Users/me",
            directoryExists: [root, link, sub, "\(root)/agentd"].contains, hasGitEntry: [root].contains,
            resolvingSymlinks: { $0 == link ? sub : $0 })
        #expect(pick == sub)
        // Alone, the shortcut and its target are one folder, not a tie at the root.
        let alone = VerticalTabs.groupWorkingDirectory(
            pwds: [link, sub], home: "/Users/me",
            directoryExists: [root, link, sub].contains, hasGitEntry: [root].contains,
            resolvingSymlinks: { $0 == link ? sub : $0 })
        #expect(alone == sub)
    }

    @Test func fileURLsAndTrailingSlashesNormalize() {
        let a = "/tmp/a"
        #expect(newTabDirectory(["file:///tmp/a/", "/tmp/a//", "/tmp/b"], dirs: [a, "/tmp/b"]) == a)
    }

    @Test func realFileSystemDefaultsFindAWorktreeFile() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("vtabs-newtab-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let wt = base.appendingPathComponent("wt")
        for sub in ["a", "b"] {
            try FileManager.default.createDirectory(
                at: wt.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try Data("gitdir: /elsewhere\n".utf8).write(to: wt.appendingPathComponent(".git"))
        let root = wt.standardizedFileURL.path
        let pick = VerticalTabs.groupWorkingDirectory(pwds: [root + "/a", root + "/b", root + "/gone"])
        // The temporary folder is behind a symlink (`/var` → `/private/var`).
        #expect(pick == wt.resolvingSymlinksInPath().path)
    }

    // MARK: New tab in a group

    private func index(of tabID: ObjectIdentifier) -> Int? { tokens.indices.first { id($0) == tabID } }

    /// What a refresh makes of a new tab claimed into a group: it joins at the end.
    private func arrive(
        _ new: Int, after anchor: Int, in old: VerticalTabs.Arrangement, group: UUID
    ) -> VerticalTabs.Arrangement {
        var native = old.native
        native.insert(id(new), at: (native.firstIndex(of: id(anchor)) ?? native.count - 1) + 1)
        let tabs = native.compactMap { tabID in
            index(of: tabID).map { tab($0, group: $0 == new ? group : old.groupOf[tabID]) }
        }
        let groups = old.groupIDs.map { VerticalTabs.Group(id: $0) }
        let groupOf = VerticalTabs.groupMembership(tabs: tabs, groups: groups)
        // Pins are by tab: a new tab isn't pinned yet.
        let pinned = old.pinned
        return VerticalTabs.Arrangement(
            pinned: pinned, unpinned: native.filter { !pinned.contains($0) }, groupOf: groupOf
        ).normalized(previous: old)
    }

    @Test func aNewTabJoinsItsGroupAtTheEnd() {
        let one = arrive(7, after: 4, in: arrangement, group: g1)
        #expect(one.members(of: g1) == ids([3, 4, 7]))
        #expect(one.unpinned == ids([2, 3, 4, 7, 5, 6]))
        #expect(holdsInvariants(one))
        // A second `+` before anything else changes: anchored on the first new tab.
        let two = arrive(8, after: 7, in: one, group: g1)
        #expect(two.members(of: g1) == ids([3, 4, 7, 8]))
        #expect(holdsInvariants(two))
        let records = VerticalTabs.reconcileGroups(
            [VerticalTabs.Group(id: g1, members: ["s3", "s4"])], arrangement: two,
            tabs: two.native.compactMap { index(of: $0).map { tab($0) } })
        #expect(records.groups.first?.members == ["s3", "s4", "s7", "s8"])
    }

    @Test func aNewTabInAPinnedGroupIsPinnedWithIt() {
        let pinnedGroup = VerticalTabs.Arrangement(
            pinned: ids([0, 1]), unpinned: ids([2, 3]), groupOf: [id(0): g1, id(1): g1])
        let result = arrive(7, after: 1, in: pinnedGroup, group: g1)
        #expect(result.pinned == ids([0, 1, 7]))
        #expect(result.members(of: g1) == ids([0, 1, 7]))
        #expect(holdsInvariants(result))
    }

    // MARK: Inherited group (Cmd+T from a grouped tab)

    @Test func inheritedGroupAnchorsOnTheParentOrTheGroupsEnd() {
        let a = VerticalTabs.Arrangement(
            pinned: ids([0, 1]), unpinned: ids([2, 3, 4, 5, 6]),
            groupOf: [id(0): g2, id(1): g2, id(3): g1, id(4): g1, id(5): g1])
        #expect(a.inheritedGroup(forNewTabFrom: id(3), atEnd: false)
            == .init(group: g1, anchor: id(3), isPinned: false))
        #expect(a.inheritedGroup(forNewTabFrom: id(3), atEnd: true)
            == .init(group: g1, anchor: id(5), isPinned: false))
        #expect(a.inheritedGroup(forNewTabFrom: id(0), atEnd: false)
            == .init(group: g2, anchor: id(0), isPinned: true))
        #expect(a.inheritedGroup(forNewTabFrom: id(0), atEnd: true)
            == .init(group: g2, anchor: id(1), isPinned: true))
        // Loose parents (and unknown ones) keep the stock placement.
        #expect(a.inheritedGroup(forNewTabFrom: id(2), atEnd: false) == nil)
        #expect(a.inheritedGroup(forNewTabFrom: id(6), atEnd: true) == nil)
        #expect(a.inheritedGroup(forNewTabFrom: id(9), atEnd: true) == nil)
        // A one-tab group: both positions follow its only tab.
        let one = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2, 3, 4]), groupOf: [id(3): g1])
        #expect(one.inheritedGroup(forNewTabFrom: id(3), atEnd: false)?.anchor == id(3))
        #expect(one.inheritedGroup(forNewTabFrom: id(3), atEnd: true)?.anchor == id(3))
    }

    @Test func pinInsertGoesRightAfterItsAnchor() {
        var pins = VerticalTabs.Pins(keys: ["a", "b", "c"])
        pins.insert("n", after: "a")
        #expect(pins.keys == ["a", "n", "b", "c"])
        pins.insert("m", after: "c")
        #expect(pins.keys == ["a", "n", "b", "c", "m"])
        // No anchor pin (or one no longer listed): the end.
        pins.insert("x", after: nil)
        pins.insert("y", after: "gone")
        #expect(pins.keys == ["a", "n", "b", "c", "m", "x", "y"])
        // Already listed: moves rather than duplicating.
        pins.insert("a", after: "c")
        #expect(pins.keys == ["n", "b", "c", "a", "m", "x", "y"])
    }

    @Test func pinInsertRekeysAPromotedSplitsParentFirst() {
        // The parent was pinned under split P, which became the new tab.
        var next = VerticalTabs.Pins(keys: ["a", "P", "b"])
        next.insert("P", after: "P", rekeying: (old: "P", new: "Q"))
        #expect(next.keys == ["a", "Q", "P", "b"])
        // At the group's end, the anchor is another tab's pin.
        var end = VerticalTabs.Pins(keys: ["P", "x", "b"])
        end.insert("P", after: "x", rekeying: (old: "P", new: "Q"))
        #expect(end.keys == ["Q", "x", "P", "b"])
        // A parent pinned under another split keeps its key.
        var kept = VerticalTabs.Pins(keys: ["a", "R", "b"])
        kept.insert("P", after: "R", rekeying: (old: "R", new: "Q"))
        #expect(kept.keys == ["a", "R", "P", "b"])
    }

    @Test func undoingAPromotionsPinRestoresTheParentsPin() throws {
        /// Inserts like a promotion, then undoes it after `meanwhile`.
        func undone(
            _ before: [String], after anchor: String, stale: (old: String, new: String),
            meanwhile: (inout VerticalTabs.Pins) -> Void = { _ in }
        ) throws -> [String] {
            var pins = VerticalTabs.Pins(keys: before)
            pins.insert("P", after: anchor, rekeying: stale)
            let undo = try #require(pins.insertUndo("P", before: before))
            meanwhile(&pins)
            pins.undoInsert(undo)
            return pins.keys
        }
        // The parent's own key split moved: undo drops the new pin and gives
        // the parent its key back, in its slot.
        #expect(try undone(["a", "P", "b"], after: "P", stale: ("P", "Q")) == ["a", "P", "b"])
        #expect(try undone(["P", "x", "b"], after: "x", stale: ("P", "Q")) == ["P", "x", "b"])
        // Another split moved: only its new pin goes.
        #expect(try undone(["a", "R", "b"], after: "R", stale: ("R", "Q")) == ["a", "R", "b"])
        // A pin made meanwhile isn't taken for the re-key.
        #expect(try undone(["a", "P", "b"], after: "P", stale: ("P", "Q")) { $0.keys.append("X") }
            == ["a", "P", "b", "X"])
        // The parent unpinned meanwhile stays unpinned.
        #expect(try undone(["a", "P", "b"], after: "P", stale: ("P", "Q")) {
            $0.keys.removeAll { $0 == "Q" }
            $0.keys.append("X")
        } == ["a", "b", "X"])
        // Nothing changed: nothing to undo.
        #expect(VerticalTabs.Pins(keys: ["a"]).insertUndo("P", before: ["a"]) == nil)
    }

    /// Builds the tabs as a refresh would: surfaces, claimed pin keys and groups.
    private func liveTabs(
        _ order: [ObjectIdentifier], surfaces: [Int: [String]], pins: [String: Int],
        groups: [ObjectIdentifier: UUID]
    ) -> [VerticalTabs.Tab] {
        order.compactMap { tabID in
            guard let i = index(of: tabID) else { return nil }
            return VerticalTabs.Tab(
                id: tabID, surfaceIDs: surfaces[i] ?? ["s\(i)"], title: "tab \(i)",
                claimedPinKey: pins.first { $0.value == i }?.key, groupID: groups[tabID])
        }
    }

    /// Cmd+T (or a promoted split) from `parent`, following
    /// `TerminalController.newTab` and `claimInheritedGroup`: attach the new
    /// tab after the placement's anchor, claim the group and (pinned) the
    /// pin, then refresh as the sidebar would. `promoted`: the new tab is the
    /// parent's first split, moved out.
    private func inherit(
        _ new: Int, from parent: Int, in old: VerticalTabs.Arrangement, atEnd: Bool, pins: [String],
        surfaces: [Int: [String]] = [:], promoted: Bool = false
    ) -> (arrangement: VerticalTabs.Arrangement, live: [ObjectIdentifier], pins: [String])? {
        let before = liveTabs(old.native, surfaces: surfaces, pins: [:], groups: old.groupOf)
        var claims: [String: Int] = [:]
        for match in VerticalTabs.pinMatches(tabs: before, pins: pins) {
            if let i = index(of: match.tab) { claims[match.key] = i }
        }
        guard let placement = old.inheritedGroup(forNewTabFrom: id(parent), atEnd: atEnd) else { return nil }
        var surfaces = surfaces
        let parentSurfaces = surfaces[parent] ?? ["s\(parent)"]
        if promoted {
            surfaces[new] = [parentSurfaces[0]]
            surfaces[parent] = Array(parentSurfaces.dropFirst())
        }
        let key = surfaces[new]?.first ?? "s\(new)"
        var live = old.native
        live.insert(id(new), at: live.firstIndex(of: placement.anchor)! + 1)
        var newPins = VerticalTabs.Pins(keys: pins)
        if placement.isPinned {
            let parentKey = claims.first { $0.value == parent }?.key
            let stale = parentKey.flatMap { old in surfaces[parent]?.first.map { (old: old, new: $0) } }
            let anchorKey = index(of: placement.anchor).flatMap { i in claims.first { $0.value == i }?.key }
            newPins.insert(key, after: anchorKey, rekeying: stale)
            if let stale, stale.old == key {
                claims[stale.old] = nil
                claims[stale.new] = parent
            }
            claims[key] = new
        }
        var groups = old.groupOf
        groups[id(new)] = placement.group
        let tabs = liveTabs(live, surfaces: surfaces, pins: claims, groups: groups)
        let pinned = VerticalTabs.sections(tabs: tabs, pins: newPins.keys).pinned.map(\.id)
        let records = old.groupIDs.map { VerticalTabs.Group(id: $0) }
        let arrangement = VerticalTabs.Arrangement(
            pinned: pinned, unpinned: live.filter { !pinned.contains($0) },
            groupOf: VerticalTabs.groupMembership(tabs: tabs, groups: records)
        ).normalized(previous: old)
        return (arrangement, live, newPins.keys)
    }

    @Test func cmdTInAGroupOpensNextToTheParent() throws {
        // Open: 2, [3 4 5], 6.
        let old = VerticalTabs.Arrangement(
            pinned: ids([0, 1]), unpinned: ids([2, 3, 4, 5, 6]), groupOf: [id(3): g1, id(4): g1, id(5): g1])
        let result = try #require(inherit(7, from: 4, in: old, atEnd: false, pins: ["s0", "s1"]))
        #expect(result.arrangement.members(of: g1) == ids([3, 4, 7, 5]))
        // Already where the windows stand: no deferred reorder.
        #expect(result.arrangement.native == result.live)
        #expect(result.arrangement.pinned == ids([0, 1]))
        #expect(result.pins == ["s0", "s1"])
        #expect(holdsInvariants(result.arrangement))
    }

    @Test func cmdTInAGroupAtEndOpensAfterTheGroupsLastTab() throws {
        let old = VerticalTabs.Arrangement(
            pinned: [], unpinned: ids([2, 3, 4, 5, 6]), groupOf: [id(3): g1, id(4): g1, id(5): g1])
        let result = try #require(inherit(7, from: 3, in: old, atEnd: true, pins: []))
        #expect(result.arrangement.members(of: g1) == ids([3, 4, 5, 7]))
        #expect(result.arrangement.unpinned == ids([2, 3, 4, 5, 7, 6]))
        #expect(result.arrangement.native == result.live)
    }

    @Test func cmdTInAOneTabGroup() throws {
        let old = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2, 3, 4]), groupOf: [id(3): g1])
        for atEnd in [false, true] {
            let result = try #require(inherit(7, from: 3, in: old, atEnd: atEnd, pins: []))
            #expect(result.arrangement.members(of: g1) == ids([3, 7]))
            #expect(result.arrangement.native == result.live)
        }
    }

    @Test func cmdTFromALooseTabInheritsNothing() {
        let old = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2, 3]), groupOf: [id(3): g1])
        #expect(inherit(7, from: 2, in: old, atEnd: false, pins: []) == nil)
    }

    @Test func cmdTInAPinnedGroupPinsTheTabInPlace() throws {
        // Pinned: 0, [1 2 3], then Open 4, 5.
        let old = VerticalTabs.Arrangement(
            pinned: ids([0, 1, 2, 3]), unpinned: ids([4, 5]), groupOf: [id(1): g1, id(2): g1, id(3): g1])
        let pins = ["s0", "s1", "s2", "s3"]
        let current = try #require(inherit(7, from: 2, in: old, atEnd: false, pins: pins))
        #expect(current.pins == ["s0", "s1", "s2", "s7", "s3"])
        #expect(current.arrangement.pinned == ids([0, 1, 2, 7, 3]))
        #expect(current.arrangement.members(of: g1) == ids([1, 2, 7, 3]))
        #expect(current.arrangement.native == current.live)

        let end = try #require(inherit(7, from: 1, in: old, atEnd: true, pins: pins))
        #expect(end.pins == ["s0", "s1", "s2", "s3", "s7"])
        #expect(end.arrangement.pinned == ids([0, 1, 2, 3, 7]))
        #expect(end.arrangement.members(of: g1) == ids([1, 2, 3, 7]))
        #expect(end.arrangement.native == end.live)
        #expect(holdsInvariants(end.arrangement))
    }

    @Test func promotingAPinnedTabsKeySplitKeepsBothPinned() throws {
        // Tab 2 is pinned under its first split "p", which moves to a new tab.
        let old = VerticalTabs.Arrangement(
            pinned: ids([1, 2, 3]), unpinned: ids([4]), groupOf: [id(1): g1, id(2): g1, id(3): g1])
        let surfaces = [2: ["p", "q"]]
        let pins = ["s1", "p", "s3"]
        let current = try #require(inherit(
            7, from: 2, in: old, atEnd: false, pins: pins, surfaces: surfaces, promoted: true))
        #expect(current.pins == ["s1", "q", "p", "s3"])
        #expect(current.arrangement.pinned == ids([1, 2, 7, 3]))
        #expect(current.arrangement.members(of: g1) == ids([1, 2, 7, 3]))
        #expect(current.arrangement.native == current.live)

        let end = try #require(inherit(
            7, from: 2, in: old, atEnd: true, pins: pins, surfaces: surfaces, promoted: true))
        #expect(end.pins == ["s1", "q", "s3", "p"])
        #expect(end.arrangement.pinned == ids([1, 2, 3, 7]))
        #expect(end.arrangement.native == end.live)
    }

    @Test func anInheritedTabKeepsAnAutoNamedGroupsName() throws {
        let old = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2, 3]), groupOf: [id(2): g1, id(3): g1])
        let result = try #require(inherit(7, from: 3, in: old, atEnd: false, pins: []))
        let tabs = result.live.compactMap { tabID in
            index(of: tabID).map { tab($0, folder: $0 == 7 ? nil : "PopLab") }
        }
        // A refresh renames nothing: only commands that change a group do.
        let records = VerticalTabs.reconcileGroups(
            [VerticalTabs.Group(id: g1, name: "PopLab", members: ["s2", "s3"])],
            arrangement: result.arrangement, tabs: tabs)
        #expect(records.groups.first?.name == "PopLab")
        #expect(records.groups.first?.members == ["s2", "s3", "s7"])
    }

    // MARK: Sidebar items

    @Test func runsOfGroupedRowsBecomeCards() {
        func row(_ index: Int, _ group: UUID?) -> VerticalTabRow {
            VerticalTabRow(
                id: .tab(id(index)), tabID: id(index), title: "", platform: .terminal, folder: nil, bell: false, age: nil, shortcut: nil,
                isSelected: false, isPinned: false, groupID: group)
        }
        let info = { (group: UUID) in
            VerticalTabGroupInfo(id: group, name: "", color: .indigo, isCollapsed: false, isPinned: false, count: 2)
        }
        let items = VerticalTabsSidebarItem.items(
            [row(0, nil), row(1, g1), row(2, g1), row(3, g2), row(4, nil)], groups: [g1: info(g1), g2: info(g2)])
        #expect(items.count == 4)
        if case .group(let first, let rows) = items[1] {
            #expect(first.id == g1)
            #expect(rows.map(\.tabID) == ids([1, 2]))
        } else {
            Issue.record("expected a card")
        }
        if case .group(let second, let rows) = items[2] {
            #expect(second.id == g2)
            #expect(rows.map(\.tabID) == ids([3]))
        } else {
            Issue.record("expected a card")
        }
    }

    // MARK: Emphasis

    @Test func onlyTheSelectionsGroupKeepsItsFullTint() {
        typealias Em = VerticalTabsGroupStyle.Emphasis
        let active = Em.of(containsSelection: true, lit: false, intensity: 1, inactiveIntensity: 0.5)
        let activeHovered = Em.of(containsSelection: true, lit: true, intensity: 1, inactiveIntensity: 0.5)
        let inactive = Em.of(containsSelection: false, lit: false, intensity: 1, inactiveIntensity: 0.5)
        let lit = Em.of(containsSelection: false, lit: true, intensity: 1, inactiveIntensity: 0.5)
        #expect(active == activeHovered)
        // Inactive steps back about half; hover brings it partway, not all the way.
        #expect(inactive.fillOpacity == VerticalTabsGroupStyle.fillOpacity / 2)
        #expect(inactive.borderOpacity == VerticalTabsGroupStyle.borderOpacity / 2)
        #expect(inactive.saturation < lit.saturation && lit.saturation < active.saturation)
        #expect(inactive.label < lit.label && lit.label < active.label)
        #expect(inactive.label >= 0.7)
        // Names and counts fade less than the marks: the final opacity of an
        // inactive name and of every header count is at least 0.85, for
        // light-mode contrast.
        #expect(inactive.nameOpacity == 0.85)
        #expect(inactive.nameOpacity > inactive.label)
        #expect(inactive.nameOpacity < lit.nameOpacity && lit.nameOpacity < active.nameOpacity)
        #expect(Em.countOpacity >= 0.85)
        #expect(inactive.pillCountOpacity >= 0.85 && active.pillCountOpacity == 1)
        // A collapsed pill holding the selection reads louder than the rest.
        #expect(active.pillFillOpacity > lit.pillFillOpacity)
        #expect(lit.pillFillOpacity > inactive.pillFillOpacity)
    }

    @Test func groupIntensityPreservesLegibilityAndCanMatchSelected() {
        typealias Emphasis = VerticalTabsGroupStyle.Emphasis
        let muted = Emphasis.of(containsSelection: false, lit: false, intensity: 1, inactiveIntensity: 0.5)
        #expect(muted.surface == 0.5)
        #expect(muted.saturation == 0.5)
        let active = Emphasis.of(containsSelection: true, lit: false, intensity: 2.5, inactiveIntensity: 1)
        let inactive = Emphasis.of(containsSelection: false, lit: true, intensity: 2.5, inactiveIntensity: 1)
        #expect(active == inactive)
        #expect(active.borderOpacity == 0.75)
        let neutral = Emphasis.of(containsSelection: true, lit: false, intensity: 0, inactiveIntensity: 0)
        #expect(neutral.fillOpacity == 0)
        #expect(neutral.borderOpacity == 0)
        #expect(neutral.saturation == 0)
        #expect(neutral.nameOpacity == active.nameOpacity)
    }

    @Test func mutedTintKeepsItsHue() {
        let full = VerticalTabsGroupStyle.nsColor(.teal).usingColorSpace(.deviceRGB)!
        let muted = VerticalTabsGroupStyle.nsColor(.teal, saturationScale: 0.5).usingColorSpace(.deviceRGB)!
        #expect(abs(full.hueComponent - muted.hueComponent) < 0.01)
        #expect(muted.saturationComponent < full.saturationComponent * 0.6)
    }
}
