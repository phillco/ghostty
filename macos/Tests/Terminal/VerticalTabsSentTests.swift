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

    private typealias Header = VerticalTabsHistoryDrawer.HeaderMetrics
    private typealias Tier = VerticalTabsHistoryDrawer.HeaderTier

    /// The header's sizes for drawer rows in `rowFont`.
    private func header(_ rowFont: CGFloat) -> Header { Header(rowFontSize: rowFont) }

    @Test func headerScalesWithTheRowFontWithinBounds() {
        #expect(header(10).fontSize == Header.minFontSize)
        #expect(header(11).fontSize == Header.minFontSize)
        #expect(header(14).fontSize > header(12).fontSize)
        #expect(header(15).fontSize >= 13.5)
        #expect(header(16).fontSize == Header.maxFontSize)
        #expect(header(30).fontSize == Header.maxFontSize)
        // Roomier than the rows' old 2.3× header, never under 30.
        for font: CGFloat in [10, 13, 16] {
            #expect(header(font).height >= 30)
            #expect(header(font).height >= (header(font).fontSize * 2.6).rounded())
            #expect((20...22).contains(header(font).buttonWidth))
        }
        #expect(Header.budget(sidebarWidth: 160) == 138)
    }

    @Test(arguments: [VerticalTabsSettings.DrawerMode.history, .inbox, .sent])
    func headerNeverOverflowsAtAnyRealSidebarWidth(mode: VerticalTabsSettings.DrawerMode) {
        for rowFont: CGFloat in [11, 15, 16] {
            let metrics = header(rowFont)
            for width: CGFloat in [160, 220, 300] {
                let room = Header.budget(sidebarWidth: width)
                let tier = Tier.fitting(
                    width: room, metrics: metrics, mode: mode, badge: "99+",
                    position: mode == .history ? "12/30" : nil, steps: mode == .history)
                let switcher = DrawerModeSwitcher.width(
                    metrics: metrics, badge: "99+", mode: mode, style: tier.switcher)
                // Switcher, `⋯` and pin, each control after its gap.
                var used = switcher + Tier.fixedWidth(metrics)
                #expect(used <= room, "width \(width) row font \(rowFont) \(tier)")
                if tier.showsSteps { used += 2 * (metrics.buttonWidth + Tier.spacing) }
                #expect(used <= room, "width \(width) row font \(rowFont) \(tier)")
            }
        }
    }

    @Test(arguments: [VerticalTabsSettings.DrawerMode.history, .inbox, .sent])
    func headerCompactsTheSwitcherDownToTheNarrowestSidebar(mode: VerticalTabsSettings.DrawerMode) {
        for rowFont: CGFloat in [11, 13, 16] {
            let metrics = header(rowFont)
            var last = DrawerModeSwitcher.Style.full
            for width in stride(from: CGFloat(420), through: 100, by: -4) {
                let room = Header.budget(sidebarWidth: width)
                let tier = Tier.fitting(
                    width: room, metrics: metrics, mode: mode, badge: "99+",
                    position: mode == .history ? "12/30" : nil, steps: mode == .history)
                // Narrower never widens the switcher.
                #expect(tier.switcher >= last)
                last = tier.switcher
                let switcher = DrawerModeSwitcher.width(
                    metrics: metrics, badge: "99+", mode: mode, style: tier.switcher)
                if width >= 160 {
                    #expect(switcher + Tier.fixedWidth(metrics) <= room, "width \(width) font \(rowFont) \(tier)")
                }
                if tier.showsSteps {
                    #expect(switcher + Tier.fixedWidth(metrics) + 2 * (metrics.buttonWidth + Tier.spacing) <= room)
                }
            }
        }
    }

    @Test func headerShowsEveryLabelWhenWideAndTrimsLabelsWhenNarrow() {
        let metrics = header(11)
        let wide = Tier.fitting(
            width: Header.budget(sidebarWidth: 300), metrics: metrics, mode: .sent, badge: "99+",
            position: nil, steps: false)
        #expect(wide.switcher == .full)
        let narrow = Tier.fitting(
            width: Header.budget(sidebarWidth: 160), metrics: metrics, mode: .sent, badge: "99+",
            position: nil, steps: false)
        #expect(narrow.switcher > .full)
        #expect(narrow.switcher <= .icons, "the count still shows at the minimum width")
        // Every style is narrower than the last.
        for rowFont: CGFloat in [11, 16] {
            let widths = DrawerModeSwitcher.Style.allCases.map {
                DrawerModeSwitcher.width(metrics: header(rowFont), badge: "99+", mode: .history, style: $0)
            }
            #expect(widths == widths.sorted(by: >))
        }
        #expect(DrawerModeSwitcher.titles.map(\.1) == ["History", "Inbox", "Sent"])
    }

    @Test func textSizesRunTenToSixteen() {
        #expect(VerticalTabsHistoryMenu.textSizes == [10, 11, 12, 13, 14, 15, 16])
    }

    // MARK: Hover card timing

    @Test func showsAtOnceAndSwapsRowToRow() {
        var machine = Machine()
        #expect(Machine.delay == 0)
        #expect(machine.hover(1) == .show(1))
        #expect(machine.hover(1) == .nothing)
        #expect(machine.hover(2) == .show(2))
        #expect(machine.hover(nil) == .hide)
        #expect(machine.hover(nil) == .nothing)
        #expect(machine.hover(3) == .show(3))
        #expect(machine.shownID == 3)
    }

    @Test func aClickedRowStaysQuietUntilLeft() {
        var machine = Machine()
        _ = machine.hover(1)
        #expect(machine.dismiss(suppressing: 1) == .hide)
        #expect(machine.hover(1) == .nothing)
        #expect(machine.shownID == nil)
        // Another row shows at once; back on the clicked row, it may show again.
        #expect(machine.hover(2) == .show(2))
        #expect(machine.hover(1) == .show(1))
        #expect(machine.dismiss() == .hide)
        #expect(machine.dismiss() == .nothing)
    }

    @Test func aPlainDismissKeepsAClickedRowQuiet() {
        var machine = Machine()
        _ = machine.hover(1)
        // The mouse-down quiets the row; the click's own dismiss follows.
        _ = machine.dismiss(suppressing: 1)
        _ = machine.dismiss()
        #expect(machine.suppressed == 1)
        #expect(machine.hover(1) == .nothing)
        // Leaving lifts it.
        _ = machine.hover(nil)
        #expect(machine.hover(1) == .show(1))
    }

    @Test func scrollingHidesUntilTheListSettles() {
        var machine = Machine()
        _ = machine.hover(1)
        #expect(machine.scrolled() == .hide)
        // Rows sliding under the pointer, or the pointer moving, never re-show mid-scroll.
        for id in [1, 2, 2, 3] { #expect(machine.hover(id) == .nothing) }
        #expect(machine.scrolled() == .nothing)
        machine.settled()
        #expect(machine.hover(3) == .show(3))
        #expect(Machine.scrollSettle > 0 && Machine.scrollSettle <= 0.25)
    }

    @Test func anOpenMenuBlocksTheCardUntilItCloses() {
        var machine = Machine()
        _ = machine.hover(1)
        #expect(machine.menuTracking(true) == .hide)
        #expect(machine.hover(1) == .nothing)
        #expect(machine.hover(2) == .nothing)
        #expect(machine.menuTracking(false) == .nothing)
        #expect(machine.hover(2) == .show(2))
        // A right-clicked row stays quiet through its menu and after.
        _ = machine.dismiss(suppressing: 2)
        _ = machine.menuTracking(true)
        _ = machine.menuTracking(false)
        #expect(machine.hover(2) == .nothing)
    }

    @MainActor @Test func onlyTheOwningListClearsTheCardOnTeardown() {
        let tooltip = VerticalTabsHoverTooltip()
        let outgoing = DrawerTooltipTracker.TrackerView()
        outgoing.tooltip = tooltip
        tooltip.owner = outgoing
        // The next mode's list mounts before the old one unmounts.
        let incoming = DrawerTooltipTracker.TrackerView()
        incoming.tooltip = tooltip
        tooltip.owner = incoming
        outgoing.resign()
        #expect(tooltip.owner === incoming)
        incoming.resign()
        #expect(tooltip.owner == nil)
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
        #expect(DrawerTooltipContent.body("  \n\nOne\n\n\n\nTwo\n  three \n\n") == "One\n\nTwo\n  three")
        #expect(DrawerTooltipContent.body(" \n ") == nil)
        #expect(DrawerTooltipContent.body(nil) == nil)
    }

    // MARK: Card content

    @Test func sentCardIsYoursAgedFromThePrompt() throws {
        let item = try #require(VerticalTabs.sentItems([
            tab(0, split(UUID(), session("a", .awaiting, excerpt: ("Fix\nthe drawer", 120)))),
        ]).first)
        var entry = VerticalTabs.HistoryEntry(id: window(0), title: "Drawer")
        entry.folder = "ghostty"
        let card = try #require(VerticalTabs.SentRow(item: item, entry: entry, now: now).tooltip)
        #expect(card.id == window(0))
        #expect(card.content.title == "Drawer")
        #expect(card.content.speaker == "You")
        #expect(card.content.date == ago(120))
        #expect(card.content.byline(now: now) == "You · 2m ago")
        #expect(card.content.byline(now: ago(110)) == "You · just now")
        #expect(card.content.body == "Fix\nthe drawer")
        #expect(card.content.meta == "ghostty · Awaiting you")
        // No indexed text: no card, so the row keeps its native tooltip.
        let bare = VerticalTabs.SentItem(
            id: window(1), surfaceID: UUID(), sentDate: now, text: nil, hostOrder: 0, tabOrder: 0)
        #expect(VerticalTabs.SentRow(item: bare, entry: .init(id: window(1), title: "T"), now: now).tooltip == nil)
    }

    // MARK: History replies

    private func replying(
        _ key: String, _ text: String, _ secondsAgo: Double, provider: String = "claude"
    ) -> Agent.Session {
        .init(key: key, status: .idle, lastReplyMs: ms(secondsAgo),
              lastReply: .init(text: text, atMs: ms(secondsAgo)), provider: provider)
    }

    @Test func decodesLastReplyAndToleratesItsAbsenceOrDamage() throws {
        let json = """
        [{"key":"a","lastReplyMs":1796766800000,"lastReply":{"text":"Done.\\nTests pass","atMs":1796766821000}},
         {"key":"b","lastReplyMs":1796766800000},
         {"key":"c","lastReply":{"text":5}}]
        """
        let sessions = try JSONDecoder().decode([Agent.Session].self, from: Data(json.utf8))
        #expect(sessions[0].lastReply == .init(text: "Done.\nTests pass", atMs: 1_796_766_821_000))
        #expect(sessions[1].lastReply == nil)
        #expect(sessions[2].lastReply == nil)
        let split = split(UUID(), sessions[0])
        #expect(split.replyText == "Done.\nTests pass")
        #expect(split.replyTextDate == Agent.date(ms: 1_796_766_821_000))
        // `replyDate` stays `lastReplyMs`, which the Inbox sorts unread replies by.
        #expect(split.replyDate == Agent.date(ms: 1_796_766_800_000))
    }

    @Test func historyReplyIsTheNewestNonBlankAcrossSplits() throws {
        let reply = try #require(VerticalTabs.historyReply(tab(0,
            split(UUID(), replying("a", "older", 300)),
            split(UUID(), replying("b", "newest", 20, provider: "codex")),
            split(UUID(), replying("c", "  \n\t ", 5)),
            split())))
        #expect(reply.text == "newest")
        #expect(reply.preview == "newest")
        #expect(reply.date == ago(20))
        #expect(reply.platform == .codex)
        // A tie goes to the earlier split in tree order.
        let tie = try #require(VerticalTabs.historyReply(tab(0,
            split(UUID(), replying("a", "first", 60)), split(UUID(), replying("b", "second", 60)))))
        #expect(tie.text == "first")
        // Plain shells and sessions without a reply have none.
        #expect(VerticalTabs.historyReply(tab(0, split(), split(UUID(), session("x", prompt: 10)))) == nil)
    }

    @Test func aReplyInAnUnfocusedSplitAloneRefreshesHistory() {
        func state(_ tabs: [Tab]) -> VerticalTabs.HistoryState {
            let replies = VerticalTabs.historyReplies(tabs)
            let entries: [VerticalTabs.HistoryEntry?] = tabs.map { tab in
                var entry = VerticalTabs.HistoryEntry(id: tab.windowID, title: "T")
                entry.reply = replies[tab.windowID]
                return entry
            }
            return .init(entries: entries, current: 0, canGoBack: false, canGoForward: false)
        }
        let focused = UUID(), background = UUID()
        let before = state([tab(0,
            split(focused, replying("a", "focused", 100)), split(background, replying("b", "old", 200)))])
        // Only the background split's reply moved: status, title and unread are unchanged.
        let after = state([tab(0,
            split(focused, replying("a", "focused", 100)), split(background, replying("b", "fresh", 10)))])
        #expect(before != after)
        #expect(after.rows.first?.entry.reply?.text == "fresh")
    }

    @Test func historyCardSpeaksForTheAgentAgedFromItsReply() throws {
        var entry = VerticalTabs.HistoryEntry(id: window(0), title: "Build", age: "3h")
        entry.reply = VerticalTabs.historyReply(tab(0, split(UUID(), replying("a", "All green.", 180))))
        let row = VerticalTabs.HistoryRow(entry: entry, entryIndex: 0, role: .current)
        let card = try #require(row.tooltip(hasPendingVisit: false))
        #expect(card.content.speaker == "Claude")
        #expect(card.content.date == ago(180))
        #expect(card.content.byline(now: now) == "Claude · 3m ago")
        #expect(card.content.body == "All green.")
        #expect(card.content.meta == nil)
        // The pending-visit hint moves from the native tooltip into the card.
        let pending = try #require(row.tooltip(hasPendingVisit: true))
        #expect(pending.content.meta?.contains("Click to return") == true)
        // A plain shell's row has no card.
        let shell = VerticalTabs.HistoryRow(entry: .init(id: window(1), title: "zsh"), entryIndex: 1, role: .back)
        #expect(shell.tooltip(hasPendingVisit: false) == nil)
        #expect(DrawerTooltipContent.speaker(.terminal) == "Agent")
        #expect(DrawerTooltipContent.speaker(.agy) == "AGY")
    }

    // MARK: Preview layout

    @Test func folderLabelIsNeverCrushedByAPreview() {
        func widths(_ available: CGFloat, title: CGFloat, preview: CGFloat?, folder: CGFloat?)
            -> PreviewTitleLayout.Widths {
            PreviewTitleLayout.widths(
                available: available, title: title, preview: preview, trailing: folder, gap: 5, minPrefix: 30)
        }
        // A long title and preview: the folder keeps its width; the title truncates; no preview.
        let tight = widths(200, title: 150, preview: 300, folder: 60)
        #expect(tight == .init(title: 135, preview: nil, trailing: 60))
        // Room to spare: all three, the preview filling what's left.
        let roomy = widths(300, title: 80, preview: 300, folder: 60)
        #expect(roomy == .init(title: 80, preview: 150, trailing: 60))
        #expect(roomy.title + 5 + (roomy.preview ?? 0) + 5 + (roomy.trailing ?? 0) == 300)
        // Short preview: drawn whole.
        #expect(widths(300, title: 80, preview: 40, folder: 60).preview == 40)
        // No folder: the old title-then-preview layout.
        #expect(widths(200, title: 40, preview: 400, folder: nil) == .init(title: 40, preview: 155, trailing: nil))
        #expect(widths(200, title: 40, preview: nil, folder: 60) == .init(title: 40, preview: nil, trailing: 60))
    }
}
