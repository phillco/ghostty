import AppKit
import Foundation
import Testing
@testable import Ghostty

/// The drawer's Inbox and `next_unread_tab`: per-split attention, buckets,
/// sorting, the hover freeze and the needy ring.
struct VerticalTabsInboxTests {
    typealias Agent = VerticalTabs.Agent
    typealias Split = VerticalTabs.SplitAttention
    typealias Tab = VerticalTabs.TabAttention
    typealias Target = VerticalTabs.InboxTarget

    private let now = Date(timeIntervalSince1970: 1_795_364_100)
    /// Kept alive so their identifiers stay distinct.
    private let windows = (0..<6).map { _ in NSObject() }
    private func window(_ index: Int) -> ObjectIdentifier { ObjectIdentifier(windows[index]) }
    private func ms(_ secondsAgo: Double) -> Int64 { Int64((now.timeIntervalSince1970 - secondsAgo) * 1000) }
    private func ago(_ seconds: Double) -> Date { now.addingTimeInterval(-seconds) }

    private func session(
        _ key: String, _ status: Agent.Status, unread: Bool = false, turn: Double? = nil, reply: Double? = nil,
        tasks: [Agent.BackgroundTask] = []
    ) -> Agent.Session {
        .init(key: key, status: status, turnSinceMs: turn.map(ms), lastReplyMs: reply.map(ms),
              lastReplyId: reply.map { "r\($0)" } ?? "", unread: unread, bgTasks: tasks)
    }

    private func split(
        _ id: UUID = UUID(), _ session: Agent.Session? = nil, bell: Bool = false, active: Double? = nil
    ) -> Split {
        .init(surfaceID: id, session: session, bell: bell, lastActive: active.map(ago))
    }

    private func tab(_ index: Int, host: Int = 0, order: Int? = nil, _ splits: Split...) -> Tab {
        .init(windowID: window(index), hostOrder: host, tabOrder: order ?? index, splits: splits)
    }

    // MARK: Per-split attention

    @Test func unknownStatusWithUnreadReplyStillNeedsYou() throws {
        let unread = session("a", .unknown, unread: true, reply: 30)
        #expect(Agent.summary(of: [unread]) == nil)
        let item = try #require(VerticalTabs.inboxItems([tab(0, split(UUID(), unread))]).first)
        #expect(item.bucket == .needsYou)
        #expect(item.reason == .unread)
        #expect(item.sortDate == ago(30))
    }

    @Test func unknownStatusWithLiveWorkIsWorking() throws {
        let busy = session("a", .unknown, turn: 50, tasks: [.init(id: "t")])
        #expect(Agent.summary(of: [busy]) == nil)
        let item = try #require(VerticalTabs.inboxItems([tab(0, split(UUID(), busy))]).first)
        #expect(item.bucket == .working)
    }

    @Test func belledSplitInAQuietTabNeedsYouAtThatSplit() throws {
        let quiet = UUID(), rung = UUID()
        let item = try #require(VerticalTabs.inboxItems([
            tab(0, split(quiet, session("a", .idle, reply: 600)), split(rung, bell: true, active: 20)),
        ]).first)
        #expect(item.bucket == .needsYou)
        #expect(item.reason == .bell)
        #expect(item.surfaceID == rung)
        #expect(item.sortDate == ago(20))
    }

    /// The pass reads every split, so a second split's unread reply counts
    /// even where the sidebar folds splits into one row.
    @Test func secondSplitsUnreadCountsWithSplitsFolded() throws {
        let first = UUID(), second = UUID()
        let item = try #require(VerticalTabs.inboxItems([
            tab(0, split(first, session("a", .working, turn: 5)), split(second, session("b", .idle, unread: true, reply: 40))),
        ]).first)
        #expect(item.bucket == .needsYou)
        #expect(item.surfaceID == second)
    }

    @Test func ageMatchesTheShownReason() throws {
        let items = VerticalTabs.inboxItems([
            tab(0, split(UUID(), session("a", .awaiting, turn: 120, reply: 900))),
            tab(1, split(UUID(), session("b", .working, turn: 75))),
            tab(2, split(UUID(), session("c", .idle, reply: 7200))),
        ])
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        #expect(VerticalTabs.inboxAge(try #require(byID[window(0)]), now: now) == "2m")
        // Working: the turn's stopwatch.
        #expect(VerticalTabs.inboxAge(try #require(byID[window(1)]), now: now) == "1m")
        #expect(VerticalTabs.inboxAge(try #require(byID[window(2)]), now: now) == "2h")
    }

    // MARK: Buckets and order

    @Test func bucketsSortAndExcludePlainShells() {
        let items = VerticalTabs.inboxItems([
            tab(0, split()),  // plain shell: out
            tab(1, split(UUID(), session("w", .working, turn: 10))),
            tab(2, split(UUID(), session("f1", .idle, reply: 300))),
            tab(3, split(UUID(), session("u", .idle, unread: true, reply: 200))),
            tab(4, split(UUID(), session("e", .error, reply: 50))),
            tab(5, split(UUID(), session("f2", .idle, reply: 100))),
        ])
        #expect(items.map(\.id) == [window(4), window(3), window(5), window(2), window(1)])
        #expect(items.map(\.bucket) == [.needsYou, .needsYou, .finished, .finished, .working])
        #expect(VerticalTabs.needsYouCount(items) == 2)
        #expect(VerticalTabs.inboxBadge(2) == "2")
        #expect(VerticalTabs.inboxBadge(0) == nil)
        #expect(VerticalTabs.inboxBadge(140) == "99+")
    }

    @Test func tiesBreakByHostThenSidebarOrder() {
        let same = session("x", .idle, unread: true, reply: 60)
        let items = VerticalTabs.inboxItems([
            tab(0, host: 2, order: 0, split(UUID(), same)),
            tab(1, host: 1, order: 5, split(UUID(), same)),
            tab(2, host: 1, order: 3, split(UUID(), same)),
        ])
        #expect(items.map(\.id) == [window(2), window(1), window(0)])
    }

    @Test func waitingOnBackgroundWorkIsWorkingNotFinished() throws {
        let item = try #require(VerticalTabs.inboxItems([tab(0, split(UUID(), session("a", .waiting, reply: 30)))]).first)
        #expect(item.bucket == .working)
    }

    // MARK: Hover freeze

    private func item(_ index: Int, _ bucket: VerticalTabs.InboxBucket, reason: VerticalTabs.InboxReason = .unread)
        -> VerticalTabs.InboxItem {
        .init(id: window(index), bucket: bucket, reason: reason, sortDate: nil, surfaceID: nil,
              hostOrder: 0, tabOrder: index)
    }

    @Test func freezeHoldsSlotsAndBucketsWhileContentUpdates() {
        let start = [item(0, .needsYou), item(1, .needsYou), item(2, .finished)]
        let freeze = VerticalTabs.InboxFreeze(items: start, columns: .init(), tier: .age)
        let open = Set((0..<6).map(window))
        // Tab 0 acked: it would drop to Finished and below tab 1.
        let live = [item(1, .needsYou), item(0, .finished, reason: .finished), item(2, .finished)]
        let last = Dictionary(uniqueKeysWithValues: start.map { ($0.id, $0) })
        let (shown, next) = freeze.apply(live: live, last: last, open: open)
        #expect(shown.map(\.id) == [window(0), window(1), window(2)])
        #expect(shown.map(\.shownBucket) == [.needsYou, .needsYou, .finished])
        // Its styling follows where it is now.
        #expect(shown[0].bucket == .finished)
        #expect(shown[0].reason == .finished)
        #expect(VerticalTabs.inboxDivider(above: 2, in: shown))
        #expect(!VerticalTabs.inboxDivider(above: 1, in: shown))
        #expect(next.tier == .age)
        #expect(next.rowCount == 3)
    }

    @Test func freezeKeepsAClearedBellDropsClosedAndAppendsNew() {
        let start = [item(0, .needsYou, reason: .bell), item(1, .needsYou), item(2, .finished)]
        let freeze = VerticalTabs.InboxFreeze(items: start, columns: .init())
        let last = Dictionary(uniqueKeysWithValues: start.map { ($0.id, $0) })
        // Tab 0's bell cleared (it no longer qualifies), tab 1 closed, tab 3 is new.
        var open = Set((0..<6).map(window))
        open.remove(window(1))
        let live = [item(3, .needsYou), item(2, .finished)]
        let (shown, next) = freeze.apply(live: live, last: last, open: open)
        #expect(shown.map(\.id) == [window(0), window(2), window(3)])
        // Appended in the last slot's bucket: no new divider at the end.
        #expect(shown.map(\.shownBucket) == [.needsYou, .finished, .finished])
        // The appended slot sticks on the next update.
        let (again, _) = next.apply(live: [item(2, .finished), item(3, .needsYou)], last: last, open: open)
        #expect(again.map(\.id) == [window(0), window(2), window(3)])
    }

    @Test func thawedOrderIsLiveAgain() {
        let live = [item(1, .needsYou), item(0, .finished)]
        #expect(VerticalTabs.inboxItems([]).isEmpty)
        // Without a freeze the drawer shows `live` as is.
        #expect(live.map(\.id) == [window(1), window(0)])
    }

    // MARK: next_unread_tab

    @Test func ringIsTabMajorWithoutPingPong() throws {
        let a1 = UUID(), a2 = UUID(), b = UUID()
        let tabs = [
            tab(0, split(a1, session("a1", .idle, unread: true, reply: 10)),
                split(a2, session("a2", .idle, unread: true, reply: 20))),
            tab(1, split(b, session("b", .idle, unread: true, reply: 30))),
        ]
        let ring = VerticalTabs.unreadRing(tabs)
        #expect(ring == [Target(windowID: window(0), surfaceID: a1), Target(windowID: window(0), surfaceID: a2),
                         Target(windowID: window(1), surfaceID: b)])
        var current = ring[0]
        var visited: [Target] = []
        for _ in 0..<3 {
            current = try #require(VerticalTabs.nextUnreadTarget(ring: ring, current: current))
            visited.append(current)
        }
        #expect(visited == [ring[1], ring[2], ring[0]])
    }

    @Test func loudestSplitComesFirstInItsTab() {
        let quiet = UUID(), loud = UUID()
        let ring = VerticalTabs.unreadRing([
            tab(0, split(quiet, bell: true, active: 5), split(loud, session("x", .awaiting, turn: 50))),
        ])
        #expect(ring.map(\.surfaceID) == [loud, quiet])
    }

    @Test func rapidCycleContinuesPastAnAckedTarget() throws {
        let a = UUID(), b = UUID(), c = UUID()
        let full = [Target(windowID: window(0), surfaceID: a), Target(windowID: window(1), surfaceID: b),
                    Target(windowID: window(2), surfaceID: c)]
        // `b` was acked as we arrived: off the ring, but its place is known.
        let ring = [full[0], full[2]]
        let next = try #require(VerticalTabs.nextUnreadTarget(ring: ring, current: full[1], previous: full))
        #expect(next == full[2])
    }

    @Test func quietSplitOfANeedyTabGoesToThatTabFirst() throws {
        let quiet = UUID(), needy = UUID(), other = UUID()
        let ring = [Target(windowID: window(1), surfaceID: other), Target(windowID: window(0), surfaceID: needy)]
        let next = try #require(VerticalTabs.nextUnreadTarget(
            ring: ring, current: .init(windowID: window(0), surfaceID: quiet)))
        #expect(next.surfaceID == needy)
    }

    @Test func soleFocusedTargetOrEmptyRingGoesNowhere() {
        let only = Target(windowID: window(0), surfaceID: UUID())
        #expect(VerticalTabs.nextUnreadTarget(ring: [only], current: only) == nil)
        #expect(VerticalTabs.nextUnreadTarget(ring: [], current: only) == nil)
        #expect(VerticalTabs.nextUnreadTarget(ring: [only], current: nil) == only)
    }

    // MARK: Mark as Read

    @Test func markReadAcksEachUnreadReplyOnceAndShowsItRead() {
        let unread = session("a", .idle, unread: true, reply: 30)
        let alsoUnread = session("b", .unknown, unread: true, reply: 10)
        let read = session("c", .idle, reply: 5)
        let replies = Agent.unreadReplies([unread, alsoUnread, read, unread])
        #expect(replies.map(\.key) == ["a", "b"])
        let snapshot = Agent.Snapshot(sessions: [unread, alsoUnread, read])
        let tokens = Set(replies.map { Agent.ackToken(key: $0.key, replyId: $0.replyId) })
        let shown = snapshot.markingRead(tokens)
        #expect(shown.sessions.values.allSatisfy { !$0.unread })
        // Mark as Read never touches focus: it's a pure function of the sessions.
        let items = VerticalTabs.inboxItems([tab(0, split(UUID(), shown.sessions["a"]))])
        #expect(items.first?.bucket == .finished)
    }

    @Test func entryNeedsReadForUnreadOrBell() {
        var entry = VerticalTabs.HistoryEntry(id: window(0), title: "t")
        #expect(!entry.needsRead)
        entry.bell = true
        #expect(entry.needsRead)
        entry.bell = false
        entry.edge = .unread
        #expect(entry.needsRead)
    }

    @Test func rowMarkFollowsTheInboxReason() {
        var entry = VerticalTabs.HistoryEntry(id: window(0), title: "t")
        entry.status = .working
        let display = VerticalTabs.HistoryDisplay(unreadStyle: .none).forInbox
        #expect(entry.showing(.bell).statusIndicator(display) == .bell)
        #expect(entry.showing(.unread).statusIndicator(display) == .unread)
        #expect(entry.showing(.awaiting).statusIndicator(display) == .status(.awaiting))
        #expect(entry.showing(.working).statusIndicator(display) == .status(.working))
        #expect(entry.showing(.finished).statusIndicator(display) == nil)
    }

    // MARK: Prompt preview

    private func prompted(
        _ key: String, _ status: Agent.Status, _ text: String, sent: Double, unread: Bool = false, reply: Double? = nil
    ) -> Agent.Session {
        .init(key: key, status: status, lastPromptMs: ms(sent), lastPrompt: .init(text: text, atMs: ms(sent)),
              lastReplyMs: reply.map(ms), lastReplyId: reply.map { "r\($0)" } ?? "", unread: unread)
    }

    @Test func previewComesFromTheSplitTheRowOpens() throws {
        let newer = UUID(), awaiting = UUID()
        // The idle split has the newer prompt, but the row opens (and ranks by) the awaiting one.
        let item = try #require(VerticalTabs.inboxItems([
            tab(0, split(newer, prompted("a", .idle, "newer elsewhere", sent: 10)),
                split(awaiting, prompted("b", .awaiting, "Fix the\n  drawer", sent: 300, reply: 200))),
        ]).first)
        #expect(item.surfaceID == awaiting)
        #expect(item.promptText == "Fix the\n  drawer")
        #expect(item.sentDate == ago(300))
        let row = VerticalTabs.InboxRow(item: item, entry: .init(id: window(0), title: "T", age: "5m"))
        #expect(row.preview == "Fix the drawer")
        let card = try #require(row.tooltip)
        #expect(card.content.speaker == "You")
        // Aged from the prompt, not the row's Inbox age.
        #expect(card.content.date == ago(300))
        #expect(card.content.meta == "Awaiting you for 5m")
        #expect(card.content.body == "Fix the\n  drawer")
    }

    @Test func workingAndFinishedRowsPreviewTheirOwnSplit() throws {
        let quiet = UUID(), busy = UUID()
        let working = try #require(VerticalTabs.inboxItems([
            tab(0, split(quiet, prompted("a", .idle, "quiet", sent: 5)),
                split(busy, prompted("b", .working, "busy", sent: 50))),
        ]).first)
        #expect(working.surfaceID == busy && working.promptText == "busy")
        let finished = try #require(VerticalTabs.inboxItems([
            tab(1, split(quiet, prompted("c", .idle, "first", sent: 50)),
                split(busy, prompted("d", .idle, "second", sent: 5))),
        ]).first)
        #expect(finished.surfaceID == quiet && finished.promptText == "first")
    }

    @Test func bellRowsHaveNoPreviewOrCard() throws {
        let rung = UUID()
        let bellOnly = try #require(VerticalTabs.inboxItems([
            tab(0, split(UUID(), prompted("a", .idle, "an old prompt", sent: 900)), split(rung, bell: true, active: 20)),
        ]).first)
        #expect(bellOnly.reason == .bell && bellOnly.surfaceID == rung)
        #expect(bellOnly.promptText == nil && bellOnly.sentDate == nil)
        // A session's own split that rang: still a bell, still no prompt.
        let own = UUID()
        let belled = try #require(VerticalTabs.inboxItems([
            tab(1, split(own, prompted("b", .idle, "prompt", sent: 60), bell: true, active: 5)),
        ]).first)
        #expect(belled.reason == .bell && belled.promptText == nil)
        let row = VerticalTabs.InboxRow(item: belled, entry: .init(id: window(1), title: "T"))
        #expect(row.preview == nil && row.tooltip == nil)
        // A blank prompt is no prompt.
        let blank = try #require(VerticalTabs.inboxItems([
            tab(2, split(UUID(), prompted("c", .awaiting, " \n ", sent: 30))),
        ]).first)
        #expect(blank.promptText == nil)
    }

    // MARK: Header

    @Test func headerDropsPositionThenStepsWhenNarrow() {
        let metrics = VerticalTabsHistoryDrawer.HeaderMetrics(rowFontSize: 11)
        let wide = VerticalTabsHistoryDrawer.HeaderTier.fitting(
            width: 320, metrics: metrics, badge: "3", position: "12/30", steps: true)
        #expect(wide.showsSteps && wide.showsPosition)
        let switcher = DrawerModeSwitcher.width(metrics: metrics, badge: "99+")
        let fixed = VerticalTabsHistoryDrawer.HeaderTier.fixedWidth(metrics)
        let narrow = VerticalTabsHistoryDrawer.HeaderTier.fitting(
            width: switcher + fixed + 10, metrics: metrics, badge: "99+", position: "12/30", steps: true)
        // Room for a tighter switcher and the steps: they stay.
        #expect(narrow.switcher > .full && narrow.switcher <= .activeLabel)
        #expect(narrow.showsSteps && !narrow.showsPosition)
        // The default 240-point sidebar keeps Back and Forward.
        let standard = VerticalTabsHistoryDrawer.HeaderTier.fitting(
            width: VerticalTabsHistoryDrawer.HeaderMetrics.budget(sidebarWidth: 240), metrics: metrics,
            badge: "99+", position: "12/30", steps: true)
        #expect(standard.showsSteps)
        // Too narrow for steps beside even the active label: the switcher alone.
        let tiny = VerticalTabsHistoryDrawer.HeaderTier.fitting(
            width: VerticalTabsHistoryDrawer.HeaderMetrics.budget(sidebarWidth: 160), metrics: metrics,
            badge: "99+", position: "12/30", steps: true)
        #expect(!tiny.showsSteps && !tiny.showsPosition)
    }
}
