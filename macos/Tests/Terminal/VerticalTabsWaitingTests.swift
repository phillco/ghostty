import AppKit
import Foundation
import Testing
@testable import Ghostty

/// `agentd`'s `waiting` status (a session waiting on background tasks or
/// child jobs, not on you) and the `Awaiting you` copy for requests.
struct VerticalTabsWaitingTests {
    typealias Agent = VerticalTabs.Agent

    private let now = Date(timeIntervalSince1970: 1_795_364_100)
    private func ms(_ secondsAgo: Double) -> Int64 { Int64((now.timeIntervalSince1970 - secondsAgo) * 1000) }

    private func session(
        _ key: String, _ status: Agent.Status, unread: Bool = false, note: Agent.Note? = nil,
        jobs: [Agent.ChildJob] = [], tasks: [Agent.BackgroundTask] = [], waitSince: Int64? = nil,
        turn: Int64? = nil, reply: Int64? = nil
    ) -> Agent.Session {
        .init(key: key, status: status, turnSinceMs: turn, lastReplyMs: reply,
              lastReplyId: reply.map { "r\($0)" } ?? "", unread: unread, note: note, childJobs: jobs,
              bgTasks: tasks, waitSinceMs: waitSince)
    }

    private func summary(_ sessions: Agent.Session...) throws -> Agent.Summary {
        try #require(Agent.summary(of: sessions))
    }

    private func task(_ id: String, _ label: String, kind: String = "command") -> Agent.BackgroundTask {
        .init(id: id, kind: kind, label: label, startedAtMs: 1)
    }

    private func row(_ summary: Agent.Summary) -> VerticalTabRow {
        let tab = ObjectIdentifier(NSObject())
        var row = VerticalTabRow(
            id: .tab(tab), tabID: tab, title: "", platform: .claude, folder: nil, bell: false, age: nil,
            shortcut: nil, isSelected: false, isPinned: false, status: summary.display)
        row.awaitingKind = summary.awaitingKind
        row.badge = summary.badge
        row.details = summary.details
        return row
    }

    // MARK: Wire

    @Test func decodesWaitingStatusTasksWaitSinceAndAutoNotes() throws {
        let line = #"""
        {"type":"snapshot","sessions":[{"key":"k","status":"waiting","waitSinceMs":1796604055000,\#
        "bgTasks":[{"id":"task-425","kind":"command","label":"plan-review","startedAtMs":1796604055000},\#
        {"id":"t2","kind":"agent"}],\#
        "note":{"state":"waiting","text":"Waiting on plan-review","auto":true}}]}
        """#
        var state = Agent.Snapshot()
        state.apply(try #require(Agent.Frame.decode(Data(line.utf8))))
        let session = try #require(state.sessions["k"])
        #expect(session.status == .waiting)
        #expect(session.waitSinceMs == 1_796_604_055_000)
        #expect(session.bgTasks == [
            .init(id: "task-425", kind: "command", label: "plan-review", startedAtMs: 1_796_604_055_000),
            .init(id: "t2", kind: "agent", label: "", startedAtMs: nil),
        ])
        #expect(session.bgTasks[1].shownLabel == "agent")
        #expect(session.note?.auto == true)
    }

    @Test func olderDaemonsWithoutTheNewFieldsStillDecode() throws {
        var state = Agent.Snapshot()
        let line = #"{"type":"snapshot","sessions":[{"key":"k","status":"idle","note":{"state":"done","text":"x"}}]}"#
        state.apply(try #require(Agent.Frame.decode(Data(line.utf8))))
        let session = try #require(state.sessions["k"])
        #expect(session.bgTasks.isEmpty)
        #expect(session.waitSinceMs == nil)
        #expect(session.note?.auto == nil)
    }

    // MARK: Priority

    @Test(arguments: [
        ([Agent.Status.waiting, .awaiting], Agent.Display.awaiting),
        ([.waiting, .error], .error),
        ([.waiting, .working], .working),
        ([.idle, .waiting], .waiting),
        ([.waiting, .idle], .waiting),
        ([.waiting, .unknown], .waiting),
    ])
    func waitingRanksBetweenWorkingAndUnread(statuses: [Agent.Status], expected: Agent.Display) throws {
        let sessions = statuses.enumerated().map { session("s\($0.offset)", $0.element) }
        #expect(try #require(Agent.summary(of: sessions)).display == expected)
        // An unread reply beside a wait: still waiting, with the unread bar.
        let unread = session("u", .idle, unread: true)
        #expect(try summary(unread, session("w", .waiting)).display == .waiting)
        #expect(Agent.EdgeMark([unread, session("w", .waiting)]) == .unread)
    }

    @Test func waitingIsCalmNotActive() throws {
        #expect(Agent.Display.unread < .waiting && Agent.Display.waiting < .working)
        #expect(!Agent.Display.waiting.isActive)
        #expect(Agent.Display.waiting.isBusy)
        // No status dot, no compact amber mark: the row stays calm.
        #expect(!VerticalTabsAgentBadges.showsStatusDot(.waiting))
        #expect(VerticalTabsAgentBadges.CompactGlyph(.waiting) == .platform)
        #expect(VerticalTabsAgentBadges.rollupDotStatus([.waiting, .idle]) == nil)
        #expect(VerticalTabsAgentBadges.StatusDot.label(.waiting) == "Waiting")
        // Ties go to the focused split.
        #expect(try summary(session("f", .waiting), session("o", .waiting)).primaryKey == "f")
    }

    // MARK: Close Idle Tabs

    private let tokens = (0..<6).map { _ in NSObject() }
    private func id(_ index: Int) -> ObjectIdentifier { ObjectIdentifier(tokens[index]) }

    private func makeTabs(idleFor seconds: TimeInterval) -> [VerticalTabs.Tab] {
        tokens.indices.map { index in
            var tab = VerticalTabs.Tab(
                id: id(index), surfaceIDs: ["s\(index)"], title: "\(index)", folder: nil, platform: .terminal,
                bell: false, isSelected: false)
            tab.idleSince = now.addingTimeInterval(-seconds)
            return tab
        }
    }

    @Test func closeIdleTabsSparesEveryKindOfWait() throws {
        var tabs = makeTabs(idleFor: 5_000)
        // A lone waiting session.
        tabs[0].agent = Agent.summary(of: [session("w", .waiting)])
        // A non-focused split waits while the focused one is idle.
        tabs[1].agent = Agent.summary(of: [session("f", .idle), session("bg", .waiting)])
        // A split under an error, waiting on a task.
        tabs[2].agent = Agent.summary(of: [session("e", .error), session("t", .idle, tasks: [task("1", "x")])])
        // Idle with a child job still running.
        tabs[3].agent = Agent.summary(of: [session("j", .idle, jobs: [.init(name: "build")])])
        // Idle with a finished job: closable.
        tabs[4].agent = Agent.summary(of: [session("d", .idle, jobs: [.init(name: "old", status: "done")])])
        // An `unknown` status still carrying live work: no summary, still spared.
        let unknown = [session("u", .unknown, tasks: [task("1", "x")])]
        #expect(Agent.summary(of: unknown) == nil)
        tabs[5].hasLiveWork = Agent.hasLiveWork(unknown)
        #expect(tabs[1].agent?.display == .waiting)
        #expect(tabs[1].agent?.primaryKey == "bg")
        let sections = VerticalTabs.sections(tabs: tabs, pins: [])
        #expect(sections.idleTabIDs(olderThan: 3_600, now: now, selectedID: nil) == [id(4)])
        #expect(!Agent.hasLiveWork([session("u", .unknown, jobs: [.init(name: "old", status: "done")])]))
    }

    @Test func closeIdleTabsSpareWorkingButNotLingeringFinishingJobs() {
        var tabs = Array(makeTabs(idleFor: 5_000).prefix(3))
        let working: [Bool?] = [nil, false, true]
        for (index, value) in working.enumerated() {
            let jobs = [Agent.ChildJob(name: "finishing", status: "finishing", working: value)]
            let sessions = [session("s\(index)", .idle, jobs: jobs)]
            tabs[index].agent = Agent.summary(of: sessions)
            tabs[index].hasLiveWork = Agent.hasLiveWork(sessions)
        }
        let sections = VerticalTabs.sections(tabs: tabs, pins: [])
        #expect(sections.idleTabIDs(olderThan: 3_600, now: now, selectedID: nil) == [id(0), id(1)])
    }

    @Test func closeIdleTabsRechecksAfterTheConfirmation() throws {
        var tabs = makeTabs(idleFor: 5_000)
        let before = VerticalTabs.sections(tabs: tabs, pins: [])
        let offered = Set(before.idleTabIDs(olderThan: 3_600, now: now, selectedID: nil))
        #expect(offered.count == 6)
        // While the sheet is open: one tab starts a background task, another
        // a wait in a sibling split, a third is selected.
        tabs[0].agent = Agent.summary(of: [session("w", .waiting, tasks: [task("1", "plan-review")])])
        tabs[2].agent = Agent.summary(of: [session("f", .idle), session("s", .waiting)])
        let after = VerticalTabs.sections(tabs: tabs, pins: [])
        let closing = after.idleTabIDs(offered: offered, olderThan: 3_600, now: now, selectedID: id(5))
        #expect(closing == [id(1), id(3), id(4)])
        // Never more than was offered.
        #expect(after.idleTabIDs(offered: [id(3)], olderThan: 3_600, now: now, selectedID: nil) == [id(3)])
    }

    // MARK: Summary

    @Test func tasksAggregateAcrossSplitsDedupedPerSession() throws {
        let one = session("a", .waiting, tasks: [task("1", "plan-review"), task("2", "build")], waitSince: ms(300))
        let sibling = session("b", .waiting, tasks: [task("1", "other")], waitSince: ms(120))
        // The same session matched by two splits counts its tasks once.
        let result = try summary(one, sibling, one)
        #expect(result.bgTasks.map(\.label) == ["plan-review", "build", "other"])
        #expect(result.badge.tasks == ["plan-review", "build", "other"])
        // The earliest wait.
        #expect(result.waitSince == Date(timeIntervalSince1970: Double(ms(300)) / 1000))
        #expect(result.details == ["🕒 plan-review [command]", "🕒 build [command]", "🕒 other [command]"])
        #expect(result.hasActiveSplit)
    }

    @Test func waitingAgeIsCalmAndTicksEachMinute() throws {
        let fresh = try summary(session("w", .waiting, waitSince: ms(20), turn: ms(900), reply: ms(800)))
        #expect(fresh.turnSince == nil)
        #expect(Agent.ageText(summary: fresh, fallback: nil, now: now) == "now")
        let tick = try #require(fresh.nextTick(now: now))
        #expect(abs(tick - 40) < 0.01)
        // `now` → `1m` → `2m`, never a `28s` stopwatch.
        let later = now.addingTimeInterval(tick)
        #expect(Agent.ageText(summary: fresh, fallback: nil, now: later) == "1m")
        #expect(abs(try #require(fresh.nextTick(now: later)) - 60) < 0.01)
        #expect(Agent.ageText(summary: fresh, fallback: nil, now: later.addingTimeInterval(60)) == "2m")
        // Hours tick hourly.
        #expect(abs(Agent.nextAgeTick(since: now.addingTimeInterval(-3_700), now: now) - 3_500) < 0.01)
        // Without `waitSinceMs`: the last activity, and no tick of its own.
        let bare = try summary(session("w", .waiting, reply: ms(180)))
        #expect(Agent.ageText(summary: bare, fallback: nil, now: now) == "3m")
        #expect(bare.nextTick(now: now) == nil)
        // Working still ticks each second; idle never.
        #expect(try summary(session("k", .working, turn: ms(28.25))).nextTick(now: now).map { abs($0 - 0.75) < 0.01 } == true)
        #expect(try summary(session("i", .idle, reply: ms(30))).nextTick(now: now) == nil)
    }

    // MARK: Line 2

    @Test func waitingLineNamesOneTaskOrCountsThem() throws {
        let one = try summary(session("w", .waiting, tasks: [task("1", "plan-review")]))
        #expect(VerticalTabsAgentBadges.waitingLine(one.badge) == .init(lead: true, detail: "plan-review"))
        #expect(VerticalTabsAgentBadges.statusText(row(one)) == "Waiting · plan-review")
        let two = try summary(session("w", .waiting, tasks: [task("1", "a"), task("2", "b")]))
        #expect(VerticalTabsAgentBadges.waitingLine(two.badge).detail == "2 tasks")
        // Tasks outrank jobs; the `⚙N` pill then stays.
        let both = try summary(session("w", .waiting, jobs: [.init(name: "rev")], tasks: [task("1", "a")]))
        #expect(VerticalTabsAgentBadges.waitingLine(both.badge) == .init(lead: true, detail: "a"))
    }

    @Test func waitingOnJobsNamesThemAndDropsTheDuplicatePill() throws {
        let one = try summary(session("w", .waiting, jobs: [.init(name: "bg-task-rev"), .init(name: "x", status: "done")]))
        #expect(VerticalTabsAgentBadges.waitingLine(one.badge)
            == .init(lead: true, detail: "bg-task-rev", namesJobs: true))
        let two = try summary(session("w", .waiting, jobs: [.init(name: "a"), .init(name: "b", status: "blocked")]))
        #expect(VerticalTabsAgentBadges.waitingLine(two.badge) == .init(lead: true, detail: "2 jobs", namesJobs: true))
        #expect(VerticalTabsAgentBadges.statusText(row(two)) == "Waiting · 2 jobs")
        // A blocked job keeps its amber pill; running-only jobs drop the duplicate.
        #expect(!VerticalTabsAgentBadges.hidesJobsPill(.waiting, badge: two.badge))
        let running = try summary(session("w", .waiting, jobs: [.init(name: "a"), .init(name: "b")]))
        #expect(VerticalTabsAgentBadges.hidesJobsPill(.waiting, badge: running.badge))
        #expect(!VerticalTabsAgentBadges.hidesJobsPill(.working, badge: running.badge))
        // Nothing to name: a bare `Waiting`.
        let bare = try summary(session("w", .waiting))
        #expect(VerticalTabsAgentBadges.waitingLine(bare.badge) == .init(lead: true))
        #expect(VerticalTabsAgentBadges.statusText(row(bare)) == "Waiting")
    }

    @Test func aWaitingSplitsOwnNoteLeadsAndKeepsThePill() throws {
        // Self-authored (`agentd note -s waiting`) with a running job: note, plus `⚙1`.
        let own = Agent.Note(state: "waiting", text: "Codex reviewing the plan", progress: "1/2")
        let mine = try summary(session("w", .waiting, note: own, jobs: [.init(name: "rev")]))
        #expect(VerticalTabsAgentBadges.waitingLine(mine.badge)
            == .init(lead: false, detail: "Codex reviewing the plan", progress: "1/2"))
        #expect(mine.badge.jobs == 1)
        // The nudger's `waiting` echo shows the same way.
        let echo = Agent.Note(state: "waiting", text: "Waiting on plan-review", auto: true)
        let nudged = try summary(session("w", .waiting, note: echo, tasks: [task("1", "plan-review")]))
        #expect(VerticalTabsAgentBadges.waitingLine(nudged.badge).detail == "Waiting on plan-review")
        // A stale note never shows.
        let stale = Agent.Note(state: "done", text: "Old", stale: true)
        let old = try summary(session("w", .waiting, note: stale, tasks: [task("1", "plan-review")]))
        #expect(VerticalTabsAgentBadges.waitingLine(old.badge).detail == "plan-review")
        // A sibling's `done` note isn't the waiting split's line.
        let sibling = try summary(session("w", .waiting, tasks: [task("1", "plan-review")]),
                                  session("i", .idle, note: .init(state: "done", text: "Merged")))
        #expect(VerticalTabsAgentBadges.waitingLine(sibling.badge).detail == "plan-review")
    }

    @Test(arguments: ["done", "needs-you"])
    func obsoleteNudgerNotesAreDroppedWhileWaiting(state: String) throws {
        let auto = Agent.Note(state: state, text: "Finished the review", auto: true)
        let waiting = try summary(session("w", .waiting, note: auto, tasks: [task("1", "plan-review")]))
        #expect(waiting.badge.noteText == nil)
        #expect(waiting.badge.primaryNoteText == nil)
        #expect(waiting.details == ["🕒 plan-review [command]"])
        #expect(VerticalTabsAgentBadges.waitingLine(waiting.badge).detail == "plan-review")
        // Not while idle, and never the agent's own note.
        #expect(try summary(session("i", .idle, note: auto)).badge.noteText == "Finished the review")
        let own = Agent.Note(state: state, text: "Mine")
        #expect(try summary(session("w", .waiting, note: own)).badge.primaryNoteText == "Mine")
    }

    @Test func aSiblingsRequestSurfacesOnAWaitingRow() throws {
        let request = Agent.Note(state: "needs-you", text: "Pick a test host", progress: "2/3")
        let result = try summary(session("w", .waiting, tasks: [task("1", "plan-review")]),
                                 session("u", .idle, unread: true, note: request))
        #expect(result.display == .waiting)
        #expect(result.badge.noteState == "needs-you")
        #expect(VerticalTabsAgentBadges.LineStatusMark.attentionSymbol(result.badge.noteState) != nil)
        #expect(VerticalTabsAgentBadges.waitingLine(result.badge)
            == .init(lead: false, detail: "Pick a test host", progress: "2/3"))
        #expect(result.badge.kind == .attention)
    }

    @Test func waitingRailUsesTheClockSymbol() {
        #expect(VerticalTabsAgentBadges.LineStatusMark.waitingSymbol.name == "clock")
        #expect(VerticalTabsAgentBadges.LineStatusMark.noteSymbol("waiting")?.name == "clock")
    }

    // MARK: Compact rows and tooltip

    @Test func aTaskOnlyWaitStillDrawsACompactBadge() throws {
        let one = try summary(session("w", .waiting, tasks: [task("1", "plan-review")]))
        #expect(one.badge.kind == .waiting)
        #expect(!one.badge.isEmpty)
        #expect(one.badge.text == nil) // The clock alone.
        let two = try summary(session("w", .waiting, tasks: [task("1", "a"), task("2", "b")]))
        #expect(two.badge.text == "2")
        // Jobs keep their `⚙N`; an active note doesn't hide the clock.
        let jobs = try summary(session("w", .waiting, note: .init(state: "active", text: "x"), jobs: [.init(name: "j")]))
        #expect(jobs.badge.kind == .waiting)
        #expect(jobs.badge.text == "⚙1")
        // A live note keeps the count; a note's progress takes its place.
        let noted = try summary(session("w", .waiting, note: .init(state: "waiting", text: "Reviewing"),
                                        jobs: [.init(name: "j")], tasks: [task("1", "a"), task("2", "b")]))
        #expect(noted.badge.text == "2 ⚙1")
        let progressed = try summary(session("w", .waiting, note: .init(state: "waiting", text: "R", progress: "1/3"),
                                             tasks: [task("1", "a"), task("2", "b")]))
        #expect(progressed.badge.text == "1/3")
                // A sibling's `done` note doesn't make the row look finished.
        let done = try summary(session("w", .waiting, tasks: [task("1", "a")]),
                               session("i", .idle, note: .init(state: "done", text: "Merged", icon: "✅")))
        #expect(done.badge.kind == .waiting)
        #expect(done.badge.icon == nil)
        // Idle with no note stays empty.
        #expect(try summary(session("i", .idle)).badge.isEmpty)
    }

    @Test func tooltipListsTasksNotesAndJobs() throws {
        let result = try summary(session(
            "w", .waiting, note: .init(state: "waiting", text: "Reviewing"), jobs: [.init(name: "rev")],
            tasks: [task("1", "plan-review")]))
        #expect(result.details == ["waiting: Reviewing", "🕒 plan-review [command]", "⚙ rev — running"])
        #expect(VerticalTabsAgentBadges.statusText(row(result)) == "Waiting")
    }

    // MARK: Awaiting you

    @Test func awaitingCopyReadsAwaitingYouOrAwaitingDetail() throws {
        #expect(VerticalTabsAgentBadges.awaitingLead(hasDetail: false) == "Awaiting you")
        #expect(VerticalTabsAgentBadges.awaitingLead(hasDetail: true) == "Awaiting")
        #expect(VerticalTabsAgentBadges.awaitingText(detail: nil) == "Awaiting you")
        #expect(VerticalTabsAgentBadges.awaitingText(detail: "Approval") == "Awaiting · Approval")

        var awaiting = session("a", .awaiting)
        #expect(VerticalTabsAgentBadges.statusText(row(try summary(awaiting))) == "Awaiting you")
        awaiting.awaitingKind = "approval"
        #expect(VerticalTabsAgentBadges.statusText(row(try summary(awaiting))) == "Awaiting · Approval")
        awaiting.awaitingKind = "question"
        #expect(VerticalTabsAgentBadges.statusText(row(try summary(awaiting))) == "Awaiting · Question")
        awaiting.note = .init(state: "needs-you", text: "Approve Bash")
        #expect(VerticalTabsAgentBadges.statusText(row(try summary(awaiting))) == "Awaiting · Approve Bash")
    }
}
