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
        #expect(result.sections.map { $0.tabs.map(\.id) } == [ids([0, 2]), ids([1, 4]), ids([5]), ids([3])])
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
        let moved = VerticalTabs.movingProject("/c", to: "/a", after: false, order: order, visible: ["/a", "/b", "/c"])
        #expect(moved == ["/x", "/c", "/a", "/y", "/b"])
        #expect(VerticalTabs.movingProject("/a", to: "/b", after: true, order: [], visible: ["/a", "/b"]) == ["/b", "/a"])
        #expect(VerticalTabs.movingProject("/a", to: "/b", after: false, order: [], visible: ["/a", "/b"]) == nil)
        #expect(VerticalTabs.movingProject("/a", to: "/a", after: true, order: [], visible: ["/a"]) == nil)
    }

    @Test func aDropThatChangesNothingHereSavesNothing() {
        #expect(VerticalTabs.movingProject(
            "/a", to: "/b", after: false, order: ["/a", "/x", "/b"], visible: ["/a", "/b", "/c"]) == nil)
    }

    @Test func movingWithAFullOrderSwapsInPlace() {
        let order = ["/a", "/off", "/b", "/c"]
        let moved = VerticalTabs.movingProject("/c", to: "/a", after: false, order: order, visible: ["/a", "/b", "/c"])
        #expect(moved == ["/c", "/a", "/off", "/b"])
    }

    @Test func explicitOrderFreezesTheVisibleHeaders() {
        #expect(VerticalTabs.explicitProjectOrder([], visible: ["/a", "/b"]) == ["/a", "/b"])
        #expect(VerticalTabs.explicitProjectOrder(["/x", "/b"], visible: ["/b", "/a"]) == ["/x", "/b", "/a"])
        #expect(VerticalTabs.explicitProjectOrder(["/b", "/x", "/a"], visible: ["/b", "/a"]) == ["/b", "/x", "/a"])
        // Another window's saved order keeps its slots.
        #expect(VerticalTabs.explicitProjectOrder(["/a", "/b", "/c"], visible: ["/a", "/c", "/d"]) == ["/a", "/b", "/c", "/d"])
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

    // MARK: Non-destructive arrangement

    private let g1 = UUID()
    private let g2 = UUID()

    /// Pinned [0, 1] (group g2 = [1]); unpinned [2, 3, 4, 5]; group g1 = [3, 4].
    private var arrangement: VerticalTabs.Arrangement {
        .init(pinned: ids([0, 1]), unpinned: ids([2, 3, 4, 5]), groupOf: [id(1): g2, id(3): g1, id(4): g1])
    }

    @Test func reorderingKeepsGroups() {
        let moved = arrangement.reordering(id(3), to: id(5), after: true)
        #expect(moved?.unpinned == ids([2, 4, 5, 3]))
        #expect(moved?.groupOf[id(3)] == g1)
    }

    @Test func reorderingAPinnedTabUnpinsIt() {
        let moved = arrangement.reordering(id(1), to: id(2), after: false)
        #expect(moved?.pinned == ids([0]))
        #expect(moved?.unpinned == ids([1, 2, 3, 4, 5]))
        #expect(moved?.groupOf[id(1)] == nil)
        // Never onto a pinned tab, or nowhere.
        #expect(arrangement.reordering(id(2), to: id(0), after: true) == nil)
        #expect(arrangement.reordering(id(2), to: id(3), after: false) == nil)
    }

    @Test func groupsSurviveTurningProjectsOffAndOn() {
        // Grouping by project split g1 apart; nothing gathers it meanwhile.
        let split = arrangement.reordering(id(4), to: id(5), after: true)!
        #expect(split.unpinned == ids([2, 3, 5, 4]))
        #expect(split.normalized(gatherUnpinned: false) == split)
        // Off again: g1 gathers at its first tab, membership intact.
        let off = split.normalized()
        #expect(off.unpinned == ids([2, 3, 4, 5]))
        #expect(off.members(of: g1) == ids([3, 4]))
        // Pinned groups still gather either way.
        var pinnedSplit = split
        pinnedSplit.pinned = ids([1, 0, 6])
        pinnedSplit.groupOf[id(6)] = g2
        #expect(pinnedSplit.normalized(gatherUnpinned: false).pinned == ids([1, 6, 0]))
    }

    /// `grouped-end`: Cmd+T's tab, last natively, lands last in its project,
    /// even with a split group ahead of it and its project listed first.
    @Test func newTabAtTheEndStaysLastInItsProject() {
        let split = arrangement.reordering(id(4), to: id(5), after: true)!
        var grown = split
        grown.unpinned.append(id(6))
        let normalized = grown.normalized(previous: split, gatherUnpinned: false)
        #expect(normalized.unpinned == ids([2, 3, 5, 4, 6]))

        var identities = self.identities
        identities[id(6)] = project("a")
        let result = VerticalTabs.projectSections(
            open: (0...6).map { tab($0) }, identities: identities, order: ["/Users/p/src/a"],
            collapsed: [], home: home)
        #expect(result.sections.first?.tabs.map(\.id) == ids([0, 2, 6]))
    }

    @Test func pinningKeepsAHiddenGroupInterleaved() {
        // Open [2, 5, 3, 4]: g1 = {2, 3, 4} split by loose 5 under Group by Project.
        let a = VerticalTabs.Arrangement(pinned: [], unpinned: ids([2, 5, 3, 4]), groupOf: [id(2): g1, id(3): g1, id(4): g1])
        #expect(a.togglingPin(id(4), gatherUnpinned: false)?.unpinned == ids([2, 5, 3]))
        #expect(a.togglingPin(id(4))?.unpinned == ids([2, 3, 5]))
    }
}
