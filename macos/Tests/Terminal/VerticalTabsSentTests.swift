import AppKit
import Foundation
import Testing
@testable import Ghostty

/// The drawer's Sent mode: ranking by your last prompt, the row's preview,
/// the three-way header, and the hover card's timing and placement.
struct VerticalTabsSentTests {
    typealias Agent = VerticalTabs.Agent
    typealias Split = VerticalTabs.SplitAttention
    typealias Tab = VerticalTabs.TabAttention
    typealias Machine = DrawerHoverTooltip<Int>

    private let now = Date(timeIntervalSince1970: 1_795_364_100)
    private let windows = (0..<6).map { _ in NSObject() }
    private func window(_ index: Int) -> ObjectIdentifier { ObjectIdentifier(windows[index]) }
    private func ms(_ secondsAgo: Double) -> Int64 { Int64((now.timeIntervalSince1970 - secondsAgo) * 1000) }
    private func ago(_ seconds: Double) -> Date { now.addingTimeInterval(-seconds) }

    private func session(
        _ key: String, _ status: Agent.Status = .idle, prompt: Double? = nil, excerpt: (String, Double)? = nil,
        unread: Bool = false, provider: String = ""
    ) -> Agent.Session {
        .init(key: key, status: status, lastPromptMs: prompt.map(ms),
              lastPrompt: excerpt.map { .init(text: $0.0, atMs: ms($0.1)) }, unread: unread, provider: provider)
    }

    private func split(_ id: UUID = UUID(), _ session: Agent.Session? = nil) -> Split {
        .init(surfaceID: id, session: session, bell: false, lastActive: nil)
    }

    private func tab(_ index: Int, host: Int = 0, order: Int? = nil, _ splits: Split...) -> Tab {
        .init(windowID: window(index), hostOrder: host, tabOrder: order ?? index, splits: splits)
    }

    // MARK: Wire

    @Test func decodesLastPromptAndToleratesItsAbsenceOrDamage() throws {
        let json = """
        [{"key":"a","lastPromptMs":1796766800000,"lastPrompt":{"text":"Hello\\nthere","atMs":1796766821000}},
         {"key":"b","lastPromptMs":1796766800000},
         {"key":"c","lastPromptMs":1796766800000,"lastPrompt":{"text":5}}]
        """
        let sessions = try JSONDecoder().decode([Agent.Session].self, from: Data(json.utf8))
        #expect(sessions[0].lastPrompt == .init(text: "Hello\nthere", atMs: 1_796_766_821_000))
        #expect(sessions[0].sentPromptMs == 1_796_766_821_000)
        #expect(sessions[1].lastPrompt == nil)
        #expect(sessions[1].sentPromptMs == 1_796_766_800_000)
        #expect(sessions[2].lastPrompt == nil)
    }

    // MARK: Ranking

    @Test func newestPromptFirstWithLastPromptMsFallback() {
        let items = VerticalTabs.sentItems([
            tab(0, split(UUID(), session("a", excerpt: ("old", 600)))),
            tab(1, split(UUID(), session("b", prompt: 30))),
            tab(2, split(UUID(), session("c", excerpt: ("new", 10)))),
        ])
        #expect(items.map(\.id) == [window(2), window(1), window(0)])
        #expect(items[0].text == "new")
        #expect(items[1].text == nil)
        #expect(items[1].sentDate == ago(30))
    }

    @Test func pairedExcerptTimeWinsOverANewerTurnStart() {
        // A slash command moved lastPromptMs; the excerpt's time still ranks it.
        let items = VerticalTabs.sentItems([
            tab(0, split(UUID(), session("a", prompt: 5, excerpt: ("real", 900)))),
            tab(1, split(UUID(), session("b", prompt: 100))),
        ])
        #expect(items.map(\.id) == [window(1), window(0)])
        #expect(items[1].sentDate == ago(900))
    }

    @Test func newestSplitSuppliesStatusAndClickTarget() throws {
        let quiet = UUID(), loud = UUID(), latest = UUID()
        let item = try #require(VerticalTabs.sentItems([
            tab(0,
                split(quiet, session("a", .idle, excerpt: ("first", 300))),
                split(loud, session("b", .awaiting, excerpt: ("second", 200))),
                split(latest, session("c", .working, excerpt: ("third", 20), provider: "codex"))),
        ]).first)
        #expect(item.surfaceID == latest)
        #expect(item.display == .working)
        #expect(item.text == "third")
        #expect(item.sentDate == ago(20))
        let entry = VerticalTabs.HistoryEntry(id: window(0), title: "T", platform: .terminal, status: .awaiting)
        let row = VerticalTabs.SentRow(item: item, entry: entry, now: now)
        #expect(row.entry.status == .working)
        #expect(row.entry.platform == .codex)
        #expect(row.entry.age == "now")
    }

    @Test func tiedPromptsGoToTheEarlierSplitThenWindowAndTabOrder() throws {
        let first = UUID(), second = UUID()
        let items = VerticalTabs.sentItems([
            tab(3, host: 1, order: 0, split(UUID(), session("x", prompt: 50))),
            tab(2, host: 0, order: 5, split(UUID(), session("y", prompt: 50))),
            tab(1, host: 0, order: 2, split(first, session("z", prompt: 50)), split(second, session("w", prompt: 50))),
        ])
        #expect(items.map(\.id) == [window(1), window(2), window(3)])
        #expect(items[0].surfaceID == first)
    }

    @Test func plainShellsAndUnpromptedSessionsAreLeftOut() {
        let items = VerticalTabs.sentItems([
            tab(0, split()),
            tab(1, split(UUID(), session("a", .idle))),
            tab(2, split(), split(UUID(), session("b", prompt: 60))),
        ])
        #expect(items.map(\.id) == [window(2)])
    }

    @Test func rowPreviewIsOneLine() throws {
        let item = try #require(VerticalTabs.sentItems([
            tab(0, split(UUID(), session("a", excerpt: ("  Fix the\n\n  drawer\t now  \n", 120)))),
        ]).first)
        let row = VerticalTabs.SentRow(item: item, entry: .init(id: window(0), title: "T"), now: now)
        #expect(row.preview == "Fix the drawer now")
        #expect(row.entry.age == "2m")
        let blank = VerticalTabs.SentItem(
            id: window(1), surfaceID: UUID(), sentDate: now, text: " \n\t", hostOrder: 0, tabOrder: 0)
        #expect(VerticalTabs.SentRow(item: blank, entry: .init(id: window(1), title: "T"), now: now).preview == nil)
    }

    @Test func sentDisplayHidesFoldersAndKeepsStatus() {
        let display = VerticalTabs.HistoryDisplay(showStatus: false, showFolders: true, unreadStyle: .none).forSent
        #expect(!display.showFolders)
        #expect(display.showStatus)
        #expect(display.unreadStyle != .none)
    }

    // MARK: Inline preview

    @Test func previewFitsWholeOrAsARealPrefixNeverALoneEllipsis() {
        func width(_ available: CGFloat, title: CGFloat, preview: CGFloat) -> CGFloat? {
            VerticalTabs.sentPreviewWidth(available: available, title: title, gap: 5, preview: preview, minPrefix: 30)
        }
        // Short title: the whole preview, or as much as fits.
        #expect(width(200, title: 40, preview: 100) == 100)
        #expect(width(200, title: 40, preview: 400) == 155)
        // A short preview that fits whole draws even in little room.
        #expect(width(70, title: 40, preview: 20) == 20)
        // Too little room for a real prefix: none at all.
        #expect(width(70, title: 40, preview: 400) == nil)
        // The title fills (or overflows) the row.
        #expect(width(120, title: 120, preview: 50) == nil)
        #expect(width(120, title: 118, preview: 1) == nil)
        #expect(width(120, title: 40, preview: 0) == nil)
    }

    // MARK: Drawer mode

    @Test func sentModePersistsAndReloads() throws {
        let name = "vtabs-sent-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = VerticalTabsSettings(defaults: defaults)
        #expect(settings.drawerMode == .history)
        settings.drawerMode = .sent
        #expect(VerticalTabsSettings(defaults: defaults).drawerMode == .sent)
        defaults.set("inbox", forKey: "VerticalTabsDrawerMode")
        settings.reloadFromDefaults()
        #expect(settings.drawerMode == .inbox)
        defaults.set("sent", forKey: "VerticalTabsDrawerMode")
        settings.reloadFromDefaults()
        #expect(settings.drawerMode == .sent)
    }

    // MARK: Header

    /// The header's budget at sidebar width `width`, as the drawer computes it.
    private func budget(_ width: CGFloat, _ metrics: VerticalTabsHistoryDrawer.Metrics) -> CGFloat {
        width - 2 * VerticalTabsMetrics.sidebarGutter - metrics.rowPadding - 2
    }

    @Test(arguments: [VerticalTabsSettings.DrawerMode.history, .inbox, .sent])
    func headerCompactsTheSwitcherDownToTheNarrowestSidebar(mode: VerticalTabsSettings.DrawerMode) {
        typealias Tier = VerticalTabsHistoryDrawer.HeaderTier
        for fontSize: CGFloat in [11, 13, 16] {
            let metrics = VerticalTabsHistoryDrawer.Metrics(sidebarFontSize: fontSize)
            let pin = 2 * Tier.spacing + metrics.stepButtonWidth
            var last = DrawerModeSwitcher.Style.full
            for width in stride(from: CGFloat(420), through: 100, by: -4) {
                let room = budget(width, metrics)
                let tier = Tier.fitting(
                    width: room, metrics: metrics, mode: mode, badge: "99+",
                    position: mode == .history ? "12/30" : nil, steps: mode == .history)
                // Narrower never widens the switcher.
                #expect(tier.switcher >= last)
                last = tier.switcher
                let switcher = DrawerModeSwitcher.width(
                    metrics: metrics, badge: "99+", mode: mode, style: tier.switcher)
                if width >= 160 {
                    // Switcher and a full-size pin always fit a real sidebar.
                    #expect(switcher + pin <= room, "width \(width) font \(fontSize) \(tier)")
                }
                if tier.showsSteps { #expect(switcher + pin + 2 * (metrics.stepButtonWidth + Tier.spacing) <= room) }
            }
        }
    }

    @Test func headerShowsEveryLabelWhenWideAndTrimsLabelsWhenNarrow() {
        let metrics = VerticalTabsHistoryDrawer.Metrics(sidebarFontSize: 13)
        let wide = VerticalTabsHistoryDrawer.HeaderTier.fitting(
            width: budget(300, metrics), metrics: metrics, mode: .sent, badge: "99+", position: nil, steps: false)
        #expect(wide.switcher == .full)
        let narrow = VerticalTabsHistoryDrawer.HeaderTier.fitting(
            width: budget(160, metrics), metrics: metrics, mode: .sent, badge: "99+", position: nil, steps: false)
        #expect(narrow.switcher > .full)
        #expect(narrow.switcher <= .icons, "the count still shows at the minimum width")
        // Every style is narrower than the last.
        let widths = DrawerModeSwitcher.Style.allCases.map {
            DrawerModeSwitcher.width(metrics: metrics, badge: "99+", mode: .history, style: $0)
        }
        #expect(widths == widths.sorted(by: >))
        #expect(DrawerModeSwitcher.titles.map(\.1) == ["History", "Inbox", "Sent"])
    }

    // MARK: Hover card timing

    @Test func firstHoverWaitsThenShows() {
        var machine = Machine()
        let t0 = now
        #expect(machine.hover(1, now: t0) == .schedule(Machine.delay))
        #expect(machine.hover(1, now: t0.addingTimeInterval(0.05)) == .nothing)
        // An early timer re-arms for the rest.
        if case .schedule(let left) = machine.fire(now: t0.addingTimeInterval(0.1)) {
            #expect(abs(left - 0.1) < 0.01)
        } else {
            Issue.record("expected a re-arm")
        }
        #expect(machine.fire(now: t0.addingTimeInterval(0.2)) == .show(1))
        #expect(machine.shownID == 1)
    }

    @Test func movingRowsBeforeTheDelayRestartsIt() {
        var machine = Machine()
        _ = machine.hover(1, now: now)
        #expect(machine.hover(2, now: now.addingTimeInterval(0.15)) == .schedule(Machine.delay))
        #expect(machine.fire(now: now.addingTimeInterval(0.2)) != .show(2))
        #expect(machine.fire(now: now.addingTimeInterval(0.35)) == .show(2))
    }

    @Test func warmHandoffSwapsAtOnce() {
        var machine = Machine()
        _ = machine.hover(1, now: now)
        _ = machine.fire(now: now.addingTimeInterval(0.2))
        #expect(machine.hover(2, now: now.addingTimeInterval(0.3)) == .show(2))
        #expect(machine.hover(2, now: now.addingTimeInterval(0.31)) == .nothing)
        // Leaving through a gap: hides, and the next row within the window is instant.
        #expect(machine.hover(nil, now: now.addingTimeInterval(0.4)) == .hide)
        #expect(machine.hover(3, now: now.addingTimeInterval(0.5)) == .show(3))
        // After the window, cold again.
        #expect(machine.hover(nil, now: now.addingTimeInterval(1)) == .hide)
        #expect(machine.hover(4, now: now.addingTimeInterval(1.5)) == .schedule(Machine.delay))
    }

    @Test func leavingBeforeTheDelayCancels() {
        var machine = Machine()
        _ = machine.hover(1, now: now)
        #expect(machine.hover(nil, now: now.addingTimeInterval(0.1)) == .nothing)
        #expect(machine.fire(now: now.addingTimeInterval(0.2)) == .nothing)
        #expect(machine.phase == .idle)
    }

    @Test func dismissIsColdAndAClickedRowStaysQuietUntilLeft() {
        var machine = Machine()
        _ = machine.hover(1, now: now)
        _ = machine.fire(now: now.addingTimeInterval(0.2))
        #expect(machine.dismiss(suppressing: 1) == .hide)
        #expect(machine.hover(1, now: now.addingTimeInterval(0.25)) == .nothing)
        #expect(machine.pendingID == nil)
        // Another row: cold, not warm.
        #expect(machine.hover(2, now: now.addingTimeInterval(0.3)) == .schedule(Machine.delay))
        // Back to the clicked row: it may show again.
        #expect(machine.hover(1, now: now.addingTimeInterval(0.35)) == .schedule(Machine.delay))
        #expect(machine.dismiss() == .nothing)
    }

    @Test func aPlainDismissKeepsAClickedRowQuiet() {
        var machine = Machine()
        _ = machine.hover(1, now: now)
        _ = machine.fire(now: now.addingTimeInterval(0.2))
        // The mouse-down quiets the row; the click's own dismiss follows.
        _ = machine.dismiss(suppressing: 1)
        _ = machine.dismiss()
        #expect(machine.suppressed == 1)
        #expect(machine.hover(1, now: now.addingTimeInterval(0.3)) == .nothing)
        #expect(machine.pendingID == nil)
    }

    // MARK: Hover card placement

    private let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    @Test func cardFloatsRightOfTheSidebarAtTheRowsTop() {
        let sidebar = CGRect(x: 100, y: 100, width: 220, height: 300)
        let row = CGRect(x: 100, y: 300, width: 220, height: 20)
        let frame = Machine.frame(size: CGSize(width: 340, height: 120), row: row, sidebar: sidebar, visible: screen)
        #expect(frame == CGRect(x: 326, y: 200, width: 340, height: 120))
        #expect(!frame.intersects(sidebar))
    }

    @Test func cardFlipsLeftNearTheScreensRightEdge() {
        let sidebar = CGRect(x: 1650, y: 100, width: 220, height: 300)
        let row = CGRect(x: 1650, y: 300, width: 220, height: 20)
        let frame = Machine.frame(size: CGSize(width: 340, height: 120), row: row, sidebar: sidebar, visible: screen)
        #expect(frame.maxX == 1644)
        #expect(!frame.intersects(sidebar))
    }

    @Test func cardClampsIntoTheVisibleFrame() {
        let visible = CGRect(x: 0, y: 40, width: 600, height: 400)
        // Row near the bottom: the card rises to stay on screen.
        let low = Machine.frame(
            size: CGSize(width: 300, height: 200), row: CGRect(x: 0, y: 50, width: 200, height: 20),
            sidebar: CGRect(x: 0, y: 40, width: 200, height: 400), visible: visible)
        #expect(low.minY == 48)
        // Neither side fits: clamped inside, narrowed to the screen.
        let wide = Machine.frame(
            size: CGSize(width: 900, height: 900), row: CGRect(x: 200, y: 300, width: 200, height: 20),
            sidebar: CGRect(x: 200, y: 40, width: 200, height: 400), visible: visible)
        #expect(wide == visible.insetBy(dx: 8, dy: 8))
    }

    @Test func cardBodyFoldsBlankRuns() {
        #expect(SentTooltipCard.body("  \n\nOne\n\n\n\nTwo\n  three \n\n") == "One\n\nTwo\n  three")
        #expect(SentTooltipCard.body(" \n ") == nil)
        #expect(SentTooltipCard.body(nil) == nil)
    }
}
