import AppKit
import SwiftUI
import Testing
@testable import Ghostty

/// Renders the real sidebar, rows and History drawer offscreen, in dark mode
/// at 2x. Every run checks the two-line rail's measured layout and smoke
/// renders the key states. Set `TEST_RUNNER_VT_CONTACT_SHEET_OUT` (xcodebuild
/// passes it on as `VT_CONTACT_SHEET_OUT`) to a `.png` path to also write a
/// labeled contact sheet of every state.
@MainActor
struct VerticalTabsContactSheetTests {
    // MARK: Layout measurement

    /// Platform icons off under Group by Project: status leads the title and
    /// line 2's note starts at the row's leading edge, where the rail was.
    @Test func hiddenPlatformSlotGivesLineTwoTheRailsWidth() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let row = fixture.nativeAgent(title: "Fix the leading rail", note: "Merged the rail fix and pushed it")
        let withRail = try Snapshot.measure(row, fixture: fixture, config: .groupedRows(platform: true))
        let flush = try Snapshot.measure(row, fixture: fixture, config: .groupedRows(platform: false))

        let railNote = try #require(withRail.lineTwoTextX)
        let flushNote = try #require(flush.lineTwoTextX)
        #expect(railNote - flushNote >= 16, "line 2 starts at \(flushNote)pt, \(railNote)pt with the rail")
        // Flush: within a point or two of the row's padding.
        #expect(flushNote <= VerticalTabsMetrics(fontSize: 13, secondarySize: 11).rowPadding + 2)
        // Status sits before the title on line 1, so the title starts after the note.
        let flushTitle = try #require(flush.lineOneTextX)
        #expect(flushTitle >= flushNote + 6)
    }

    /// A shell row under its project with platform icons off reserves no rail.
    @Test func hiddenPlatformSlotReservesNothingOnShellRows() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let row = fixture.shell(title: "zsh", folder: "macos")
        let withRail = try Snapshot.measure(row, fixture: fixture, config: .groupedRows(platform: true))
        let flush = try Snapshot.measure(row, fixture: fixture, config: .groupedRows(platform: false))
        let railFolder = try #require(withRail.lineTwoInkX)
        let flushFolder = try #require(flush.lineTwoInkX)
        #expect(railFolder - flushFolder >= 16)
        let railTitle = try #require(withRail.lineOneTextX)
        let flushTitle = try #require(flush.lineOneTextX)
        #expect(railTitle - flushTitle >= 16)
    }

    // MARK: Smoke render and contact sheet

    @Test func keyStatesRender() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let tile = Sheet.groupedTiles(fixture)[1] // Platform off, project on.
        let image = try Snapshot.render(tile.view, size: tile.size)
        #expect(image.pixelsWide == Int(tile.size.width * 2))
        #expect(Snapshot.inkFraction(image) > 0.02)

        for tile in Sheet.waitingTiles(fixture) + Sheet.draftTiles(fixture) {
            #expect(Snapshot.inkFraction(try Snapshot.render(tile.view, size: tile.size)) > 0.02)
        }

        let drawer = try #require(Sheet.drawerTiles(fixture).last)
        let drawerImage = try Snapshot.render(drawer.view, size: drawer.size)
        #expect(Snapshot.inkFraction(drawerImage) > 0.02)
    }

    @Test func contactSheet() throws {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["TEST_RUNNER_VT_CONTACT_SHEET_OUT"] ?? env["VT_CONTACT_SHEET_OUT"], !out.isEmpty
        else { return }
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let sheet = Sheet.view(fixture)
        let image = try Snapshot.render(sheet.view, size: sheet.size)
        let png = try #require(image.representation(using: .png, properties: [:]))
        let url = URL(fileURLWithPath: out)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url)

        let drafts = Sheet.draftView(fixture)
        let draftImage = try Snapshot.render(drafts.view, size: drafts.size)
        let draftPNG = try #require(draftImage.representation(using: .png, properties: [:]))
        try draftPNG.write(to: url.deletingPathExtension().appendingPathExtension("drafts.png"))
    }
}

// MARK: - Fixtures

/// Rows and stores built from production types; icons never touch the disk.
@MainActor
private final class Fixture {
    /// Tabs need identities that outlive the render.
    private var tabs: [NSObject] = []
    private var suites: [String] = []

    /// Call once the renders are done.
    func cleanUp() {
        for name in suites { UserDefaults().removePersistentDomain(forName: name) }
        suites = []
    }

    static let ghostty = VerticalTabs.ProjectIcon(source: .emoji("👻"), project: "ghostty")
    static let parrot = VerticalTabs.ProjectIcon(source: .sfSymbol("bird.fill"), tint: .auto, project: "parrot")
    static let poplab = VerticalTabs.ProjectIcon(source: .sfSymbol("flask.fill"), tint: .auto, project: "PopLab")

    func settings(_ config: VerticalTabsSettings.ConfigValues, historyOpen: Bool = false) -> VerticalTabsSettings {
        let name = "VerticalTabsContactSheet.\(UUID().uuidString)"
        suites.append(name)
        let settings = VerticalTabsSettings(defaults: UserDefaults(suiteName: name)!)
        settings.applyConfig(config)
        settings.historyPinned = historyOpen
        return settings
    }

    private func tab() -> ObjectIdentifier {
        let tab = NSObject()
        tabs.append(tab)
        return ObjectIdentifier(tab)
    }

    // swiftlint:disable:next function_parameter_count
    private func row(
        _ title: String, platform: VerticalTabs.Platform, folder: String?, project: String?,
        icon: VerticalTabs.ProjectIcon?, status: VerticalTabs.Agent.Display?, age: String?, shortcut: Int?,
        selected: Bool = false, bell: Bool = false
    ) -> VerticalTabRow {
        let tabID = tab()
        var row = VerticalTabRow(
            id: .tab(tabID), tabID: tabID, title: title, platform: platform, folder: folder,
            path: folder.map { "~/src/\($0)" }, projectIcon: icon, bell: bell, age: age, shortcut: shortcut,
            isSelected: selected, isPinned: false, status: status)
        row.projectLabel = project
        return row
    }

    /// A finished agent under its own project's header.
    func nativeAgent(title: String, note: String, selected: Bool = false) -> VerticalTabRow {
        var row = self.row(title, platform: .claude, folder: "ghostty", project: "ghostty", icon: nil,
                           status: .idle, age: "4m", shortcut: 1, selected: selected)
        row.badge.noteText = note
        return row
    }

    func shell(title: String, folder: String, project: String? = "ghostty", bell: Bool = false) -> VerticalTabRow {
        row(title, platform: .terminal, folder: folder, project: project, icon: nil, status: nil,
            age: "12m", shortcut: 7, bell: bell)
    }

    /// Group by Project: a project's native agents in every state, an
    /// adopted guest from another project, and shells.
    func groupedStore() -> VerticalTabsStore {
        let done = nativeAgent(title: "Fix the leading rail", note: "Merged the rail fix and pushed it", selected: true)
        var working = row("Run the VT suite", platform: .codex, folder: "ghostty", project: "ghostty", icon: nil,
                          status: .working, age: "2m", shortcut: 2)
        working.badge.noteText = "xcodebuild test on bedroom-mini"
        working.badge.progress = "2/5"
        working.badge.jobs = 2
        var waiting = row("Pick a test host", platform: .agy, folder: "ghostty", project: "ghostty", icon: nil,
                          status: .awaiting, age: "1m", shortcut: 3)
        waiting.awaitingKind = "question"
        waiting.badge.primaryNoteText = "Which host should run the suite?"
        var failed = row("Build the core", platform: .claude, folder: "ghostty", project: "ghostty", icon: nil,
                         status: .error, age: "9m", shortcut: 4)
        failed.errorDetail = "zig build: missing symbol _ghostty_surface_new"
        var long = row("A very long tab title that has to truncate somewhere", platform: .claude, folder: "ghostty",
                       project: "ghostty", icon: nil, status: .idle, age: "3h", shortcut: 5)
        long.badge.noteText = "Wrote a long summary of everything that happened in this session, far past the edge"
        long.edge = .unread
        var guest = row("Parrot sync", platform: .claude, folder: "parrot", project: "ghostty",
                        icon: Self.parrot, status: .idle, age: "20m", shortcut: 6)
        guest.badge.noteText = "Adopted from parrot"
        let zsh = shell(title: "zsh", folder: "macos")
        let poplab = row("PopLab dev server", platform: .terminal, folder: "PopLab", project: "PopLab",
                         icon: nil, status: nil, age: "1d", shortcut: 8, bell: true)

        let ghosttyRows = [done, working, waiting, failed, long, guest, zsh]
        let store = VerticalTabsStore()
        store.groupsByProject = true
        store.open = ghosttyRows + [poplab]
        store.openItems = [
            .project(.init(id: "/src/ghostty", label: "ghostty", icon: Self.ghostty, path: "~/src/ghostty",
                           isCollapsed: false, rows: ghosttyRows, tabCount: ghosttyRows.count)),
            .project(.init(id: "/src/PopLab", label: "PopLab", icon: Self.poplab, path: "~/src/PopLab",
                           isCollapsed: false, rows: [poplab], tabCount: 1)),
        ]
        return store
    }

    /// Every agent state side by side, built from real `agentd` sessions:
    /// working, awaiting (bare and with a kind), each waiting line, idle.
    func waitingStore() -> VerticalTabsStore {
        typealias Agent = VerticalTabs.Agent
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        func task(_ id: String, _ label: String) -> Agent.BackgroundTask {
            .init(id: id, kind: "command", label: label, startedAtMs: nowMs - 300_000)
        }
        func agentRow(
            _ title: String, _ platform: VerticalTabs.Platform, shortcut: Int, edge: Agent.EdgeMark? = nil,
            _ sessions: [Agent.Session]
        ) -> VerticalTabRow {
            let summary = Agent.summary(of: sessions)
            var row = self.row(title, platform: platform, folder: "ghostty", project: nil, icon: Self.ghostty,
                               status: summary?.display, age: Agent.ageText(summary: summary, fallback: nil,
                                                                             now: Date()), shortcut: shortcut)
            row.awaitingKind = summary?.awaitingKind ?? ""
            row.badge = summary?.badge ?? .init()
            row.details = summary?.details ?? []
            row.edge = edge
            return row
        }
        let rows = [
            agentRow("Run the VT suite", .codex, shortcut: 1, [
                .init(key: "w", status: .working, turnSinceMs: nowMs - 28_000,
                      note: .init(state: "active", text: "xcodebuild test on studio"))]),
            agentRow("Pick a test host", .claude, shortcut: 2, [
                .init(key: "a1", status: .awaiting, turnSinceMs: nowMs - 65_000)]),
            agentRow("Approve the push", .claude, shortcut: 3, [
                .init(key: "a2", status: .awaiting, awaitingKind: "approval", turnSinceMs: nowMs - 12_000)]),
            agentRow("Plan the waiting state", .claude, shortcut: 4, [
                .init(key: "w1", status: .waiting, bgTasks: [task("t1", "plan-review")],
                      waitSinceMs: nowMs - 20_000)]),
            agentRow("Fan out the reviews", .claude, shortcut: 5, [
                .init(key: "w2", status: .waiting, bgTasks: [task("t1", "plan-review"), task("t2", "lint")],
                      waitSinceMs: nowMs - 540_000)]),
            agentRow("Ship the rail fix", .codex, shortcut: 6, [
                .init(key: "w3", status: .waiting,
                      note: .init(state: "waiting", text: "Codex acceptance on nas"),
                      childJobs: [.init(name: "rail-fix-rev")], waitSinceMs: nowMs - 180_000)]),
            agentRow("Watch the jobs", .claude, shortcut: 7, [
                .init(key: "w4", status: .waiting, childJobs: [.init(name: "a"), .init(name: "b")],
                      waitSinceMs: nowMs - 60_000)]),
            agentRow("Split: wait + request", .claude, shortcut: 8, edge: .unread, [
                .init(key: "w5", status: .waiting, bgTasks: [task("t1", "plan-review")], waitSinceMs: nowMs - 30_000),
                .init(key: "u5", status: .idle, lastReplyMs: nowMs - 30_000, lastReplyId: "r", unread: true,
                      note: .init(state: "needs-you", text: "Pick a test host"))]),
            agentRow("Fix the leading rail", .claude, shortcut: 9, [
                .init(key: "i", status: .idle, lastReplyMs: nowMs - 240_000,
                      note: .init(state: "done", text: "Merged the rail fix"))]),
        ]
        let store = VerticalTabsStore()
        store.open = rows
        return store
    }

    /// Unsent drafts from real `agentd` sessions: alone, beside `⚙2`, on a
    /// split, and a provisional (already italic) title; one clean row for contrast.
    func draftStore() -> VerticalTabsStore {
        typealias Agent = VerticalTabs.Agent
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        func agentRow(_ title: String, shortcut: Int, provisional: Bool = false,
                      _ sessions: [Agent.Session]) -> VerticalTabRow {
            let summary = Agent.summary(of: sessions)
            var row = self.row(title, platform: .claude, folder: "ghostty", project: nil, icon: Self.ghostty,
                               status: summary?.display, age: Agent.ageText(summary: summary, fallback: nil,
                                                                             now: Date()), shortcut: shortcut)
            row.badge = summary?.badge ?? .init()
            row.details = summary?.details ?? []
            row.isProvisionalTitle = provisional
            return row
        }
        let rows = [
            agentRow("Draft alone", shortcut: 1, [
                .init(key: "d1", status: .idle, lastReplyMs: nowMs - 240_000, hasDraft: true)]),
            agentRow("Draft beside jobs", shortcut: 2, [
                .init(key: "d2", status: .idle, lastReplyMs: nowMs - 120_000,
                      childJobs: [.init(name: "a"), .init(name: "b")], hasDraft: true)]),
            agentRow("Split draft, working", shortcut: 3, [
                .init(key: "d3", status: .working, turnSinceMs: nowMs - 40_000,
                      note: .init(state: "active", text: "xcodebuild test on studio")),
                .init(key: "d3b", status: .idle, hasDraft: true)]),
            agentRow("Provisional title", shortcut: 4, provisional: true, [
                .init(key: "d4", status: .idle, lastReplyMs: nowMs - 60_000, hasDraft: true)]),
            agentRow("No draft, jobs", shortcut: 5, [
                .init(key: "d5", status: .idle, lastReplyMs: nowMs - 300_000,
                      childJobs: [.init(name: "a"), .init(name: "b")])]),
        ]
        let store = VerticalTabsStore()
        store.open = rows
        return store
    }

    /// A flat list: standalone rows with their own project icons, and a group card.
    func flatStore(history: Bool = false) -> VerticalTabsStore {
        let group = UUID()
        var done = row("Fix the leading rail", platform: .claude, folder: "ghostty", project: nil,
                       icon: Self.ghostty, status: .idle, age: "4m", shortcut: 1, selected: true)
        done.badge.noteText = "Merged the rail fix and pushed it"
        var working = row("Train the model", platform: .codex, folder: "parrot", project: nil, icon: Self.parrot,
                          status: .working, age: "2m", shortcut: 2)
        working.badge.noteText = "Epoch 3 of 10"
        working.badge.jobs = 1
        var waiting = row("Pick a test host", platform: .agy, folder: "PopLab", project: nil, icon: Self.poplab,
                          status: .awaiting, age: "1m", shortcut: 3)
        waiting.awaitingKind = "question"
        waiting.badge.primaryNoteText = "Which host should run the suite?"
        waiting.groupID = group
        var failed = row("Build the core", platform: .claude, folder: "ghostty", project: nil, icon: Self.ghostty,
                         status: .error, age: "9m", shortcut: 4)
        failed.errorDetail = "zig build: missing symbol"
        failed.groupID = group
        let zsh = row("zsh", platform: .terminal, folder: "Downloads", project: nil, icon: nil, status: nil,
                      age: "12m", shortcut: 5, bell: true)

        let store = VerticalTabsStore()
        store.open = [done, working, waiting, failed, zsh]
        store.groups = [group: .init(id: group, name: "Review", color: .teal, isCollapsed: false,
                                     isPinned: false, count: 2)]
        if history {
            store.open = [done, working, zsh]
            store.groups = [:]
            func entry(_ row: VerticalTabRow, _ color: VerticalTabs.GroupColor?) -> VerticalTabs.HistoryEntry {
                .init(id: row.tabID, title: row.title, groupColor: color, platform: row.platform,
                      projectIcon: row.projectIcon, folder: row.folder, age: row.age, status: row.status,
                      edge: row.edge, bell: row.bell)
            }
            store.history = .init(
                entries: [entry(failed, .coral), entry(waiting, .teal), entry(zsh, nil), entry(working, nil),
                          entry(done, nil)],
                current: 4, canGoBack: true, canGoForward: false)
        }
        return store
    }
}

private extension VerticalTabsSettings.ConfigValues {
    static func groupedRows(platform: Bool, project: Bool = true) -> Self {
        var config = Self()
        config.groupByProject = true
        config.showPlatformIcons = platform
        config.showProjectIcons = project
        config.showHistory = false
        config.width = 260
        return config
    }

    static func flat(platform: Bool, large: Bool, width: CGFloat = 260, compact: Bool = false) -> Self {
        var config = Self()
        config.showPlatformIcons = platform
        config.largeProjectIcons = large
        config.rowStyle = compact ? .compact : .twoLine
        config.showHistory = false
        config.width = width
        return config
    }
}

// MARK: - Contact sheet

@MainActor
private enum Sheet {
    struct Tile {
        let label: String
        let view: AnyView
        let size: CGSize
    }

    static let width: CGFloat = 260

    private static func sidebar(
        _ label: String, _ store: VerticalTabsStore, _ settings: VerticalTabsSettings, width: CGFloat = width,
        height: CGFloat
    ) -> Tile {
        Tile(label: label, view: AnyView(VerticalTabsSidebar(store: store, settings: settings)
            .frame(width: width, height: height)
            .background(Snapshot.backdrop)), size: CGSize(width: width, height: height))
    }

    static func groupedTiles(_ fixture: Fixture) -> [Tile] {
        return [(true, true), (false, true), (true, false), (false, false)].map { platform, project in
            let label = "Platform \(platform ? "ON" : "OFF"), Project \(project ? "ON" : "OFF")"
            return sidebar(label, fixture.groupedStore(),
                           fixture.settings(.groupedRows(platform: platform, project: project)), height: 430)
        }
    }

    static func flatTiles(_ fixture: Fixture) -> [Tile] {
        return [(true, true), (false, true), (true, false), (false, false)].map { platform, large in
            let label = "Platform \(platform ? "ON" : "OFF"), \(large ? "Large" : "Small") Project Icons"
            return sidebar(label, fixture.flatStore(), fixture.settings(.flat(platform: platform, large: large)),
                           height: 300)
        }
    }

    static func compactTiles(_ fixture: Fixture) -> [Tile] {
        return [true, false].flatMap { platform in
            [Sheet.width, 160].map { width in
                sidebar("Compact, Platform \(platform ? "ON" : "OFF"), \(Int(width))pt", fixture.flatStore(),
                        fixture.settings(.flat(platform: platform, large: false, width: width, compact: true)),
                        width: width, height: 236)
            }
        }
    }

    static func waitingTiles(_ fixture: Fixture) -> [Tile] {
        [
            sidebar("Agent states, two-line", fixture.waitingStore(),
                    fixture.settings(.flat(platform: true, large: false)), height: 520),
            sidebar("Agent states, compact", fixture.waitingStore(),
                    fixture.settings(.flat(platform: true, large: false, compact: true)), height: 300),
        ]
    }

    static func drawerTiles(_ fixture: Fixture) -> [Tile] {
        var plain = VerticalTabsSettings.ConfigValues.flat(platform: true, large: false)
        plain.showHistory = true
        var rich = plain
        rich.historyFontSize = 15
        rich.historyShowStatus = true
        rich.historyShowGroupDot = true
        rich.historyShowProjectIcons = true
        rich.historyShowPlatformIcons = true
        rich.historyShowIdleTime = true
        return [
            sidebar("History drawer (default)", fixture.flatStore(history: true),
                    fixture.settings(plain, historyOpen: true), height: 330),
            sidebar("History drawer (15pt, all indicators)", fixture.flatStore(history: true),
                    fixture.settings(rich, historyOpen: true), height: 440),
        ]
    }

    static func draftTiles(_ fixture: Fixture) -> [Tile] {
        VerticalTabsSettings.DraftStyle.allCases.flatMap { style in
            [false, true].map { compact in
                var config = VerticalTabsSettings.ConfigValues.flat(platform: true, large: false, compact: compact)
                config.draftStyle = style
                return sidebar("Draft: \(style.rawValue), \(compact ? "compact" : "two-line")", fixture.draftStore(),
                               fixture.settings(config), height: compact ? 200 : 290)
            }
        }
    }

    /// Only the draft indicator styles, for comparing them side by side.
    static func draftView(_ fixture: Fixture) -> (view: AnyView, size: CGSize) {
        let tiles = draftTiles(fixture)
        return grid([("Two-line", tiles.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)),
                     ("Compact", tiles.enumerated().filter { $0.offset % 2 == 1 }.map(\.element))])
    }

    static func view(_ fixture: Fixture) -> (view: AnyView, size: CGSize) {
        grid([
            ("Group by Project", groupedTiles(fixture)),
            ("Flat list, large & small icons", flatTiles(fixture)),
            ("Compact & History", compactTiles(fixture) + drawerTiles(fixture)),
            ("Working · Awaiting · Waiting · Idle", waitingTiles(fixture)),
            ("Unsent drafts", draftTiles(fixture).enumerated().filter { $0.offset % 2 == 0 }.map(\.element)),
        ])
    }

    private static func grid(_ columns: [(String, [Tile])]) -> (view: AnyView, size: CGSize) {
        let gap: CGFloat = 28
        let labelHeight: CGFloat = 22
        let heights = columns.map { column in
            column.1.reduce(labelHeight) { $0 + labelHeight + $1.size.height + gap }
        }
        let size = CGSize(width: gap + CGFloat(columns.count) * (width + gap), height: gap + (heights.max() ?? 0))
        let view = HStack(alignment: .top, spacing: gap) {
            ForEach(columns.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 0) {
                    Text(columns[index].0).font(.system(size: 15, weight: .bold)).frame(height: labelHeight)
                    ForEach(columns[index].1.indices, id: \.self) { tileIndex in
                        let tile = columns[index].1[tileIndex]
                        Text(tile.label).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(height: labelHeight, alignment: .bottom)
                        tile.view
                            .overlay(Rectangle().strokeBorder(Color.white.opacity(0.15)))
                            .padding(.bottom, gap)
                    }
                }
                .frame(width: width, alignment: .leading)
            }
        }
        .padding(gap)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(Color(white: 0.06))
        return (AnyView(view), size)
    }
}

// MARK: - Offscreen rendering

@MainActor
private enum Snapshot {
    /// A dark terminal behind the sidebar, as the window draws it.
    static let backdrop = Color(red: 0.11, green: 0.11, blue: 0.12)

    struct RenderError: Error {}

    /// Hosts the view in a dark offscreen window, so `NSViewRepresentable`s
    /// draw and `NSAppearance` resolves, and draws it at 2x.
    static func render<V: View>(_ view: V, size: CGSize) throws -> NSBitmapImageRep {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // SwiftUI settles preferences and `ViewThatFits` over a few passes.
        for _ in 0..<3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host.layoutSubtreeIfNeeded()
        }
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw RenderError() }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        window.close()
        return rep
    }

    struct RowMeasure {
        /// Points from the row's leading edge to the first bright neutral
        /// pixel (title or note text) on each line, and to any ink on line 2.
        var lineOneTextX: CGFloat?
        var lineTwoTextX: CGFloat?
        var lineTwoInkX: CGFloat?
    }

    /// One row at the sidebar's width (minus its gutters), split at its middle into lines.
    static func measure(
        _ row: VerticalTabRow, fixture: Fixture, config: VerticalTabsSettings.ConfigValues
    ) throws -> RowMeasure {
        let settings = fixture.settings(config)
        let store = VerticalTabsStore()
        store.groupsByProject = config.groupByProject
        let width = (config.width ?? Sheet.width) - 2 * VerticalTabsMetrics.sidebarGutter
        let preview = VerticalTabsRowPreview(row: row, store: store, settings: settings)
        let height = NSHostingView(rootView: preview.frame(width: width)).fittingSize.height
        let image = try render(preview.frame(width: width, height: height).background(backdrop),
                               size: CGSize(width: width, height: height))
        let mid = image.pixelsHigh / 2
        return RowMeasure(
            lineOneTextX: leftmost(image, rows: 0..<mid, where: isText),
            lineTwoTextX: leftmost(image, rows: mid..<image.pixelsHigh, where: isText),
            lineTwoInkX: leftmost(image, rows: mid..<image.pixelsHigh, where: isInk))
    }

    private static func leftmost(
        _ image: NSBitmapImageRep, rows: Range<Int>, where match: (NSColor) -> Bool
    ) -> CGFloat? {
        for x in 0..<image.pixelsWide {
            for y in rows {
                if let color = image.colorAt(x: x, y: y), match(color) { return CGFloat(x) / 2 }
            }
        }
        return nil
    }

    private static let background: (r: CGFloat, g: CGFloat, b: CGFloat) = (0.11, 0.11, 0.12)

    /// Title and note text: bright and unsaturated, unlike the colored marks.
    private static func isText(_ color: NSColor) -> Bool {
        guard let rgb = color.usingColorSpace(.deviceRGB) else { return false }
        let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        guard let low = channels.min(), let high = channels.max() else { return false }
        return low > 0.5 && high - low < 0.08
    }

    /// Anything clearly off the backdrop.
    static func isInk(_ color: NSColor) -> Bool {
        guard let rgb = color.usingColorSpace(.deviceRGB) else { return false }
        return abs(rgb.redComponent - background.r) + abs(rgb.greenComponent - background.g)
            + abs(rgb.blueComponent - background.b) > 0.3
    }

    static func inkFraction(_ image: NSBitmapImageRep) -> Double {
        var ink = 0, total = 0
        for y in stride(from: 0, to: image.pixelsHigh, by: 3) {
            for x in stride(from: 0, to: image.pixelsWide, by: 3) {
                total += 1
                if let color = image.colorAt(x: x, y: y), isInk(color) { ink += 1 }
            }
        }
        return total == 0 ? 0 : Double(ink) / Double(total)
    }
}
