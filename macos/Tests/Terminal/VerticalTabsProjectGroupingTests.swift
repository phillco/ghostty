import Foundation
import Testing
@testable import Ghostty

/// Group by Project: project identity, the projection, and its edits.
struct VerticalTabsProjectGroupingTests {
    typealias Icons = VerticalTabs.ProjectIcons
    typealias Identity = VerticalTabs.ProjectIdentity

    private let home = "/Users/p"

    private final class Token {}
    private let tokens = (0..<12).map { _ in Token() }
    private func id(_ index: Int) -> ObjectIdentifier { ObjectIdentifier(tokens[index]) }
    private func ids(_ indices: [Int]) -> [ObjectIdentifier] { indices.map(id) }

    private func tab(_ index: Int, selected: Bool = false) -> VerticalTabs.Tab {
        VerticalTabs.Tab(id: id(index), surfaceIDs: ["s\(index)"], title: "tab \(index)", isSelected: selected)
    }

    // MARK: Identity

    private var config: Icons.Config {
        Icons.parse("""
        [projects."~/src/ports/ghostty"]
        emoji = "👻"
        [projects."~"]
        emoji = "🏠"
        """, home: home)
    }

    private func identity(
        _ path: String?, config: Icons.Config? = nil, apps: [String: String] = [:],
        git: Set<String> = [], links: [String: String] = [:]
    ) -> Identity {
        Icons.identity(
            forPath: path, config: config ?? self.config, home: home, appNamed: { apps[$0] },
            gitRoot: { path in
                var dir = path
                while dir != "/", dir != self.home {
                    if git.contains(dir) { return dir }
                    dir = (dir as NSString).deletingLastPathComponent
                }
                return nil
            },
            resolve: { path in
                for (link, target) in links where path == link || path.hasPrefix(link + "/") {
                    return target + path.dropFirst(link.count)
                }
                return path
            })
    }

    @Test func configEntriesNameProjects() {
        let project = identity("/Users/p/src/ports/ghostty/macos/Sources")
        #expect(project.id == "/Users/p/src/ports/ghostty")
        #expect(project.label == "ghostty")
        #expect(project.icon?.source == .emoji("👻"))
    }

    @Test(arguments: [
        "/Users/p/src/ports/ghostty.worktrees/2026-12-02-x/src",
        "/Users/p/src/ports/ghostty/.claude/worktrees/agent-1",
    ])
    func worktreesFoldIntoTheirRepo(path: String) {
        #expect(identity(path).id == "/Users/p/src/ports/ghostty")
    }

    @Test func gitWorktreeRootsFoldToo() {
        let project = identity(
            "/Users/p/src/clarc.worktrees/feat/web", config: .init(),
            git: ["/Users/p/src/clarc.worktrees/feat"])
        #expect(project.id == "/Users/p/src/clarc")
        #expect(project.label == "clarc")
    }

    @Test func homeIsLabeledTilde() {
        let project = identity("/Users/p")
        #expect(project.id == "/Users/p")
        #expect(project.label == "~")
    }

    @Test func aHomeEntryDoesntSwallowProjects() {
        let project = identity("/Users/p/src/notes/sub", git: ["/Users/p/src/notes"])
        #expect(project.id == "/Users/p/src/notes")
        #expect(project.icon == nil)
        // With nothing more specific, the home entry still names it.
        #expect(identity("/Users/p/Downloads").id == "/Users/p")
    }

    @Test func gitRootKeepsSubfoldersTogether() {
        let a = identity("/Users/p/src/tool/src/cmd", config: .init(), git: ["/Users/p/src/tool"])
        let b = identity("/Users/p/src/tool", config: .init(), git: ["/Users/p/src/tool"])
        #expect(a == b)
        #expect(a.label == "tool")
    }

    @Test func appNamedFoldersAreProjects() {
        let project = identity(
            "/Users/p/src/PopLab/App", config: .init(), apps: ["PopLab": "/Applications/PopLab.app"])
        #expect(project.id == "/Users/p/src/PopLab")
        #expect(project.label == "PopLab")
        #expect(project.icon?.source == .app(path: "/Applications/PopLab.app"))
    }

    @Test func symlinkedSpellingsMeet() {
        let links = ["/Users/p/.config/ghostty": "/Users/p/bin/config/ghostty"]
        let a = identity("/Users/p/.config/ghostty", config: .init(), links: links)
        let b = identity("/Users/p/bin/config/ghostty", config: .init())
        #expect(a == b)
    }

    @Test func symlinkedSpellingsMeetForAppProjectsToo() {
        let links = ["/Users/p/work/PopLab": "/Users/p/src/PopLab"]
        let apps = ["PopLab": "/Applications/PopLab.app"]
        let a = identity("/Users/p/work/PopLab/App", config: .init(), apps: apps, links: links)
        let b = identity("/Users/p/src/PopLab", config: .init(), apps: apps)
        #expect(a.id == b.id)
        #expect(a.id == "/Users/p/src/PopLab")
    }

    @Test func fallsBackToTheFolder() {
        let project = identity("/tmp/scratch", config: .init())
        #expect(project.id == "/tmp/scratch")
        #expect(project.label == "scratch")
    }

    @Test func noPathIsOther() {
        #expect(identity(nil) == .other)
        #expect(identity("") == .other)
        #expect(Identity.other.label == "Other")
    }

    // MARK: Projection

    private func project(_ name: String) -> Identity {
        .init(id: "/Users/p/src/\(name)", label: name, icon: nil)
    }

    /// Open tabs 0…5: 0 a, 1 b, 2 a, 3 (none), 4 b, 5 c.
    private var identities: [ObjectIdentifier: Identity] {
        [id(0): project("a"), id(1): project("b"), id(2): project("a"), id(4): project("b"), id(5): project("c")]
    }

    private func project(
        order: [String] = [], collapsed: Set<String> = [], identities: [ObjectIdentifier: Identity]? = nil
    ) -> VerticalTabs.ProjectProjection {
        VerticalTabs.projectSections(
            open: (0...5).map { tab($0) }, identities: identities ?? self.identities, order: order,
            collapsed: collapsed, home: home)
    }

    @Test func bucketsKeepManualOrderAndFirstAppearance() {
        let result = project()
        #expect(result.sections.map(\.label) == ["a", "b", "c", "Other"])
        #expect(result.sections.map { $0.tabIDs } == [ids([0, 2]), ids([1, 4]), ids([5]), ids([3])])
        #expect(result.visualOpen.map(\.id) == ids([0, 2, 1, 4, 5, 3]))
        #expect(result.hidden.isEmpty)
    }

    @Test func savedOrderLeadsAndUnlistedFollow() {
        let result = project(order: ["/Users/p/src/c", "/Users/p/src/gone", "/Users/p/src/a"])
        #expect(result.sections.map(\.label) == ["c", "a", "b", "Other"])
        // Other can be placed too.
        #expect(project(order: [""]).sections.first?.id == "")
    }

    @Test func collapsedProjectsHideTheirTabs() {
        let result = project(collapsed: ["/Users/p/src/b"])
        #expect(result.hidden == Set(ids([1, 4])))
        #expect(result.sections[1].isCollapsed)
        // Collapsed tabs keep their place in the visual order (Cmd+1…9 still count them).
        #expect(result.visualOpen.map(\.id) == ids([0, 2, 1, 4, 5, 3]))
    }

    @Test func collidingNamesShowPaths() {
        var identities = self.identities
        identities[id(5)] = .init(id: "/Users/p/work/a", label: "a", icon: nil)
        let labels = project(identities: identities).sections.map(\.label)
        #expect(labels == ["~/src/a", "b", "~/work/a", "Other"])
    }

    @Test func shortcutsAndStepsFollowTheProjection() {
        var sections = VerticalTabs.Sections(pinned: [tab(9)], open: project(collapsed: ["/Users/p/src/b"]).visualOpen)
        sections.hidden = Set(ids([1, 4]))
        #expect(sections.shortcutNumber(for: id(2)) == 3)
        #expect(sections.tab(for: .number(4))?.id == id(1))
        sections.open[1].isSelected = true // tab 2
        #expect(sections.tab(for: .next)?.id == id(5)) // skips collapsed b
    }

    // MARK: Project order

    @Test func movingProjectsKeepsOffscreenSlots() {
        let order = ["/x", "/a", "/y", "/b"]
        // Visible a, b, c (c never placed): drag c before a.
        let moved = VerticalTabs.movingOpenItem("/c", to: "/a", after: false, order: order, visible: ["/a", "/b", "/c"])
        #expect(moved == ["/x", "/c", "/a", "/y", "/b"])
        #expect(VerticalTabs.movingOpenItem("/a", to: "/b", after: true, order: [], visible: ["/a", "/b"]) == ["/b", "/a"])
        #expect(VerticalTabs.movingOpenItem("/a", to: "/b", after: false, order: [], visible: ["/a", "/b"]) == nil)
        #expect(VerticalTabs.movingOpenItem("/a", to: "/a", after: true, order: [], visible: ["/a"]) == nil)
    }

    @Test func aDropThatChangesNothingHereSavesNothing() {
        #expect(VerticalTabs.movingOpenItem(
            "/a", to: "/b", after: false, order: ["/a", "/x", "/b"], visible: ["/a", "/b", "/c"]) == nil)
    }

    @Test func movingWithAFullOrderSwapsInPlace() {
        let order = ["/a", "/off", "/b", "/c"]
        let moved = VerticalTabs.movingOpenItem("/c", to: "/a", after: false, order: order, visible: ["/a", "/b", "/c"])
        #expect(moved == ["/c", "/off", "/a", "/b"])
    }

    @Test func explicitOrderFreezesTheVisibleHeaders() {
        #expect(VerticalTabs.explicitOpenOrder([], visible: ["/a", "/b"]) == ["/a", "/b"])
        #expect(VerticalTabs.explicitOpenOrder(["/x", "/b"], visible: ["/b", "/a"]) == ["/x", "/b", "/a"])
        #expect(VerticalTabs.explicitOpenOrder(["/b", "/x", "/a"], visible: ["/b", "/a"]) == ["/b", "/x", "/a"])
        // Another window's saved order keeps its slots.
        #expect(VerticalTabs.explicitOpenOrder(["/a", "/b", "/c"], visible: ["/a", "/c", "/d"]) == ["/a", "/b", "/c", "/d"])
    }

    // MARK: Move tab

    @Test func moveTabStaysInsideItsProject() {
        let rows = ids([0, 2, 7])
        func move(_ tab: Int, _ amount: Int) -> String? {
            VerticalTabs.moveTarget(id(tab), by: amount, in: rows).map {
                "\(rows.firstIndex(of: $0.target)!) \($0.after ? "after" : "before")"
            }
        }
        #expect(move(2, 1) == "2 after")
        #expect(move(2, -1) == "0 before")
        #expect(move(7, 1) == nil)
        #expect(move(0, -3) == nil)
        #expect(move(0, 5) == "2 after")
    }

    // MARK: Arrangement under Group by Project

    private let g1 = UUID()

    /// `grouped-end`: Cmd+T's tab, last natively, lands last in its project,
    /// even with its project listed first.
    @Test func newTabAtTheEndStaysLastInItsProject() {
        var identities = self.identities
        identities[id(6)] = project("a")
        let result = VerticalTabs.projectSections(
            open: (0...6).map { tab($0) }, identities: identities, order: ["/Users/p/src/a"],
            collapsed: [], home: home)
        #expect(result.sections.first?.tabIDs == ids([0, 2, 6]))
    }

    @Test func pinningFromAGroupLeavesItGathered() {
        let a = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2, 3, 4, 5]), groupOf: [id(2): g1, id(3): g1, id(4): g1])
        #expect(a.togglingPin(id(3))?.unpinned == ids([2, 4, 5]))
        #expect(a.togglingPin(id(3))?.pinned == ids([3]))
    }

    // MARK: Open placements

    private func splitTab(_ index: Int, _ splits: Int) -> VerticalTabs.Tab {
        var tab = VerticalTabs.Tab(id: id(index), surfaceIDs: (0..<splits).map { "s\(index).\($0)" }, title: "tab \(index)")
        tab.panes = (0..<splits).map { split in
            var pane = VerticalTabs.Pane(
                id: .surface(UUID()), tabID: id(index), surfaceID: nil, title: "tab \(index).\(split)")
            pane.isPrimaryPane = split == 0
            pane.isFocusedInTab = split == 0
            return pane
        }
        return tab
    }

    /// Open tabs 0…5 as `project()`, tab 6 split across a and b, with
    /// `placements` keyed by `s<n>` (`s6.0` for the split tab).
    private func placed(
        _ placements: [String: VerticalTabs.OpenPlacement], order: [String] = [], collapsed: Set<String> = []
    ) -> (VerticalTabs.ProjectProjection, [VerticalTabs.Tab]) {
        let open = (0...5).map { tab($0) } + [splitTab(6, 2)]
        var byRow: [VerticalTabs.RowID: Identity] = [:]
        for (tab, identity) in identities { byRow[.tab(tab)] = identity }
        byRow[open[6].panes[0].id] = project("a")
        byRow[open[6].panes[1].id] = project("b")
        let keys = Dictionary(uniqueKeysWithValues: open.map { ($0.id, $0.pinKey!) })
        let result = VerticalTabs.openProjection(
            open: open, rowIdentities: byRow, groupOf: [:], placements: placements, placementKeys: keys,
            savedIdentity: { VerticalTabs.savedProjectIdentity($0, home: self.home) },
            order: order, collapsed: collapsed, home: home)
        return (result, open)
    }

    @Test func aStandaloneTabIsAnOpenItemOfItsOwn() {
        let (result, _) = placed(["s2": .standalone], order: ["/Users/p/src/b", "tab:s2"])
        #expect(result.keys == ["/Users/p/src/b", "tab:s2", "/Users/p/src/a", "/Users/p/src/c", ""])
        #expect(result.items[1] == .tab(id(2), orderKey: "tab:s2"))
        #expect(result.standaloneKeys == [id(2): "tab:s2"])
        #expect(result.projectOfRow[.tab(id(2))] == nil)
        #expect(result.sections.first { $0.id == "/Users/p/src/a" }?.tabIDs == ids([0, 6]))
        // Cmd+N follows the sidebar; split tab 6 goes where its first split (in a) is.
        #expect(result.visualOpen.map(\.id) == ids([1, 4, 2, 0, 6, 5, 3]))
        // Never hidden by a collapsed project; unlisted, it leads.
        let collapsed = placed(["s2": .standalone], collapsed: ["/Users/p/src/a"]).0
        #expect(!collapsed.hidden.contains(id(2)))
        #expect(collapsed.keys.first == "tab:s2")
    }

    @Test func anAdoptedTabShowsWholeInItsHostProject() {
        // Tab 5 (c) adopted by a; the split tab 6 (a + b) by b.
        let (result, open) = placed(["s5": .project("/Users/p/src/a"), "s6.0": .project("/Users/p/src/b")])
        let a = result.sections.first { $0.id == "/Users/p/src/a" }
        let b = result.sections.first { $0.id == "/Users/p/src/b" }
        #expect(a?.tabIDs == ids([0, 2, 5]))
        #expect(a?.guests == [.tab(id(5))])
        #expect(a?.nativePanes.map(\.tabID) == ids([0, 2]))
        #expect(b?.tabIDs == ids([1, 4, 6]))
        // Only the split detected elsewhere is a guest.
        #expect(b?.guests == [open[6].panes[0].id])
        #expect(result.projectOfRow[open[6].panes[0].id] == "/Users/p/src/b")
        // c has no tabs left.
        #expect(!result.keys.contains("/Users/p/src/c"))
    }

    @Test func aProjectOfOnlyGuestsGoesByItsSavedID() {
        let (result, _) = placed(["s3": .project("/Users/p/src/gone")])
        let gone = result.sections.first { $0.id == "/Users/p/src/gone" }
        #expect(gone?.label == "gone")
        #expect(gone?.tabIDs == ids([3]))
        #expect(gone?.nativePanes.isEmpty == true)
        // A native names it when there is one.
        #expect(placed(["s3": .project("/Users/p/src/c")]).0.sections.first { $0.id == "/Users/p/src/c" }?.label
            == "c")
        #expect(VerticalTabs.savedProjectIdentity("", home: home) == .other)
        #expect(VerticalTabs.savedProjectIdentity("/Users/p", home: home).label == "~")
    }

    @Test func adoptedRowsKeepTheirOwnIconAndFolder() {
        let icon = VerticalTabs.ProjectIcon(source: .emoji("🐙"), tint: .none, project: "c")
        let section = VerticalTabs.ProjectSection(
            id: "/Users/p/src/a", label: "a", isCollapsed: false, panes: [], guests: [.tab(id(5))])
        func row(_ index: Int, folder: String) -> VerticalTabRow {
            VerticalTabRow(id: .tab(id(index)), tabID: id(index), title: "", platform: .terminal, folder: folder,
                           projectIcon: icon, bell: false, age: nil, shortcut: nil, isSelected: false, isPinned: false)
        }
        let rows = VerticalTabsGroupHost.projectRows([row(0, folder: "a"), row(5, folder: "c")], in: section)
        #expect(rows.map(\.projectLabel) == ["a", "a"])
        #expect(rows.allSatisfy { $0.inProjectGroup })
        #expect(rows[0].projectIcon == nil)
        #expect(rows[1].projectIcon == icon)
        // Its folder differs from the host's label, so line 2 still shows it.
        #expect(rows[1].folder != rows[1].projectLabel)
    }

    @Test func returnTitlesNameTheDetectedProjects() {
        let labels = ["/a": "a", "/b": "b", "": "Other"]
        #expect(VerticalTabs.returnTitle(placement: .standalone, detected: ["/a", "/a"], labels: labels)
            == "Return to a")
        #expect(VerticalTabs.returnTitle(placement: .project("/b"), detected: ["/a", "/b"], labels: labels)
            == "Return to Detected Projects")
        #expect(VerticalTabs.returnTitle(placement: .project("/a"), detected: ["/a"], labels: labels) == nil)
        #expect(VerticalTabs.returnTitle(placement: .standalone, detected: [""], labels: [:]) == "Return to Other")
    }

    @Test func standaloneTabsStepAcrossOpenItems() {
        let keys = ["/a", "tab:s1", "group:x", "/b"]
        #expect(VerticalTabs.openMoveTarget("tab:s1", by: 1, in: keys)! == ("group:x", true))
        #expect(VerticalTabs.openMoveTarget("tab:s1", by: -1, in: keys)! == ("/a", false))
        #expect(VerticalTabs.openMoveTarget("tab:s1", by: 9, in: keys)! == ("/b", true))
        #expect(VerticalTabs.openMoveTarget("/a", by: -1, in: keys) == nil)
        #expect(VerticalTabs.movingOpenItem("tab:s1", to: "group:x", after: true, order: [], visible: keys)
            == ["/a", "group:x", "tab:s1", "/b"])
    }

    // MARK: Split survival

    @Test func aPlacementFollowsItsTabWhenItsSplitGoes() {
        var tab = VerticalTabs.Tab(id: id(0), surfaceIDs: ["s2"], title: "")
        tab.claimedPlacementKey = "s1"
        // s1 moved to a new tab (1); tab 0 keeps the placement under s2.
        let promoted = VerticalTabs.Tab(id: id(1), surfaceIDs: ["s1"], title: "")
        let placements: [String: VerticalTabs.OpenPlacement] = ["s1": .standalone]
        let rekeys = VerticalTabs.placementRekeys(tabs: [promoted, tab], placements: placements)
        #expect(rekeys.map { $0.old } == ["s1"] && rekeys.map { $0.new } == ["s2"])
        #expect(VerticalTabs.placementClaims(tabs: [promoted, tab], placements: ["s2": .standalone]) == [id(0): "s2"])
        // Before re-keying, the claim keeps the moved split's new tab from taking it.
        var stays = tab
        stays.surfaceIDs = ["s1", "s2"]
        #expect(VerticalTabs.placementClaims(tabs: [promoted, stays], placements: placements) == [id(0): "s1"])
        // Unclaimed (a relaunch): any split with a placement.
        #expect(VerticalTabs.placementClaims(tabs: [VerticalTabs.Tab(id: id(2), surfaceIDs: ["x", "s9"], title: "")],
                                             placements: ["s9": .project("/a")]) == [id(2): "s9"])
    }

    private func withFreshDefaults(_ body: (UserDefaults) -> Void) {
        let name = "VerticalTabsProjectGroupingTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }

    @Test func rekeyingMovesThePlacementItsSlotAndItsSeenTime() {
        withFreshDefaults { defaults in
            let settings = VerticalTabsSettings(defaults: defaults)
            settings.openPlacements = ["s1": .standalone, "s3": .project("/a")]
            settings.projectOrder = ["/a", "tab:s1", "/b"]
            settings.rekeyPlacement(old: "s1", new: "s2")
            #expect(settings.openPlacements == ["s2": .standalone, "s3": .project("/a")])
            #expect(settings.projectOrder == ["/a", "tab:s2", "/b"])
            let seen = defaults.dictionary(forKey: "VerticalTabsOpenPlacementsSeen") as? [String: Double]
            #expect(seen?["s2"] != nil && seen?["s1"] == nil)
            // Relaunched: all of it persisted.
            let relaunched = VerticalTabsSettings(defaults: defaults)
            #expect(relaunched.openPlacements == settings.openPlacements)
            #expect(relaunched.projectOrder == ["/a", "tab:s2", "/b"])
        }
    }

    @Test func placementsPersistExpireAndPruneOpenOrder() {
        withFreshDefaults { defaults in
            let settings = VerticalTabsSettings(defaults: defaults)
            settings.openPlacements = ["s1": .standalone, "s2": .standalone, "s3": .project("")]
            settings.projectOrder = ["tab:s1", "/a", "tab:s2", "tab:gone"]
            // A tab no longer standalone (or never placed) leaves Open's order.
            settings.openPlacements["s2"] = .project("/a")
            #expect(settings.projectOrder == ["tab:s1", "/a"])
            // Another process wrote them: reload picks them up.
            let other = VerticalTabsSettings(defaults: defaults)
            settings.openPlacements = [:]
            other.reloadFromDefaults()
            #expect(other.openPlacements.isEmpty)

            // Unseen for the pin expiry: dropped at launch, with its slot.
            let old = Date().timeIntervalSince1970 - 15 * 86_400
            let data = try? JSONEncoder().encode(["s1": VerticalTabs.OpenPlacement.standalone, "s4": .standalone])
            defaults.set(data, forKey: "VerticalTabsOpenPlacements")
            defaults.set(["s1": old, "s4": Date().timeIntervalSince1970], forKey: "VerticalTabsOpenPlacementsSeen")
            defaults.set(["tab:s1", "/a", "tab:s4", "tab:s9"], forKey: "VerticalTabsProjectOrder")
            let relaunched = VerticalTabsSettings(defaults: defaults)
            #expect(relaunched.openPlacements == ["s4": .standalone])
            #expect(relaunched.projectOrder == ["/a", "tab:s4"])
        }
    }

    @Test func placementsAreCodable() throws {
        let placements: [String: VerticalTabs.OpenPlacement] = ["a": .standalone, "b": .project("/x"), "c": .project("")]
        let data = try JSONEncoder().encode(placements)
        #expect(try JSONDecoder().decode([String: VerticalTabs.OpenPlacement].self, from: data) == placements)
    }
}
