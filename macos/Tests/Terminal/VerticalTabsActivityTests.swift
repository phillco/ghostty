import AppKit
import Combine
import Foundation
import Testing
@testable import Ghostty

@MainActor
struct VerticalTabsActivityTests {
    @MainActor
    private final class Fixture {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled], backing: .buffered, defer: true)
        let bell = CurrentValueSubject<Bool, Never>(false)
        let rings = PassthroughSubject<Void, Never>()
        var changes = 0
        lazy var tracker = WindowTracker(
            window: window, bell: bell.eraseToAnyPublisher(), rings: rings.eraseToAnyPublisher()
        ) { [unowned self] in
            changes += 1
        }

        init(title: String = "zsh") {
            window.isReleasedWhenClosed = false
            window.title = title
            _ = tracker
        }
    }

    private let past = Date(timeIntervalSince1970: 1_000)
    private let hour: TimeInterval = 3_600

    private func eligible(_ f: Fixture, panes: [Date?] = [], now: Date) -> Bool {
        let tab = VerticalTabs.Tab(
            id: ObjectIdentifier(f.window), surfaceIDs: [], title: f.window.title,
            idleSince: f.tracker.idleSince(paneActivity: panes))
        let sections = VerticalTabs.Sections(open: [tab])
        return sections.idleTabIDs(olderThan: hour, now: now, selectedID: nil) == [tab.id]
    }

    @Test func reassigningTheSameTitleIsNotActivity() {
        let f = Fixture()
        f.tracker.lastActive = past
        var raw = 0
        let observation = f.window.observe(\.title) { _, _ in raw += 1 }
        // What Ghostty does on focus: reapply the unchanged title.
        f.window.title = "zsh"
        f.window.title = "zsh"
        observation.invalidate()
        #expect(raw == 2)  // KVO itself fires anyway; the tracker must filter
        #expect(f.tracker.lastActive == past)
        #expect(f.changes == 0)
    }

    @Test func aRealTitleChangeIsActivity() {
        let f = Fixture()
        f.tracker.lastActive = past
        f.window.title = "⠋ claude"
        #expect(f.tracker.lastActive! > past)
        #expect(f.changes == 1)
    }

    @Test func windowTrackerIgnoresStartupTitles() {
        let f = Fixture(title: "")
        let placeholder = "Resuming \u{2063}…"
        f.window.title = "zsh"
        f.window.title = placeholder
        f.window.title = "Still resuming \u{2063}…"
        #expect(f.tracker.lastActive == nil)

        let track = VerticalTabsSurfaceTrack(surface: nil, title: "")
        #expect(!track.noteTitle("zsh"))
        #expect(!track.noteTitle(placeholder))
        #expect(!track.noteTitle("Decoded placeholder", isPlaceholder: true))
        #expect(track.lastActive == nil)
    }

    @Test func togglingTheBellPrefixIsNotActivity() {
        let f = Fixture()
        f.tracker.lastActive = past
        f.window.title = "🔔 zsh"
        f.window.title = "zsh"  // focusing the tab clears the bell
        #expect(f.tracker.lastActive == past)
    }

    @Test func everyBellRingIsActivity() {
        let f = Fixture()
        f.tracker.lastActive = past
        f.bell.send(true)
        #expect(f.tracker.lastBell == nil)
        f.rings.send()
        #expect(f.tracker.lastBell! > past)
        #expect(f.tracker.lastActive == past)
        #expect(f.tracker.shownActive == f.tracker.lastBell)

        // A repeat ring while the badge is still set still counts.
        f.tracker.lastBell = past
        f.rings.send()
        #expect(f.tracker.lastBell! > past)
    }

    @Test func theBellBadgeAloneIsNotActivity() {
        let f = Fixture()
        f.tracker.lastActive = past
        f.bell.send(true)
        f.bell.send(false)  // focusing the tab clears the bell
        #expect(f.tracker.lastActive == past)
        #expect(f.tracker.lastBell == nil)
        #expect(f.changes == 2)  // still refreshes so the badge shows and goes away
    }

    @Test func idleAgeFallsBackToLastLeftThenFirstLeft() {
        let f = Fixture()
        #expect(f.tracker.shownActive == nil)
        f.tracker.firstLeft = past
        #expect(f.tracker.shownActive == past)
        let left = past.addingTimeInterval(30)
        f.tracker.lastLeft = left
        #expect(f.tracker.shownActive == left)
        let later = past.addingTimeInterval(60)
        f.tracker.lastActive = later
        #expect(f.tracker.shownActive == later)
    }

    @Test func closeIdleAgeRestartsAfterASustainedVisitEndedWithNextTab() {
        let fixture = Fixture()
        let tracker = fixture.tracker
        tracker.lastActive = past
        tracker.lastEntered = past
        let departure = past.addingTimeInterval(7_200)
        tracker.recordDeparture(at: departure, dwell: 1, directional: true)
        #expect(tracker.idleSince() == departure)
        #expect(tracker.shownActive == past)

        let glance = departure.addingTimeInterval(3_600)
        tracker.lastEntered = glance
        tracker.recordDeparture(at: glance.addingTimeInterval(0.5), dwell: 1, directional: true)
        #expect(tracker.idleSince() == departure)
    }

    @Test func restoredAgentUsesItsOwnActivityDespiteStartupTitleChanges() {
        let f = Fixture(title: "")
        let track = VerticalTabsSurfaceTrack(surface: nil, title: "")
        let now = Date()
        f.window.title = "zsh"
        f.window.title = "claude"
        #expect(f.tracker.lastActive != nil)
        #expect(!track.noteTitle("zsh", now: now))
        #expect(track.noteTitle("claude", now: now))
        // Glancing at a restored tab for the first time also must not
        // replace its actual activity with a newer firstLeft.
        f.tracker.lastEntered = now
        f.tracker.recordDeparture(at: now.addingTimeInterval(0.5), dwell: 1, directional: true)
        #expect(f.tracker.firstLeft != nil)
        let panes = [track.idleSince(agentLastActive: past)]
        #expect(f.tracker.idleSince(paneActivity: panes) == past)
        #expect(eligible(f, panes: panes, now: now))
    }

    @Test func anExplicitPickProtectsAVisitShorterThanTheDirectionalDwell() {
        let f = Fixture()
        let pick = past.addingTimeInterval(2 * hour)
        let leave = pick.addingTimeInterval(10)
        #expect(eligible(f, panes: [past], now: pick))
        f.tracker.noteExplicitPick()
        f.tracker.recordArrival(at: pick, directional: false)
        f.tracker.recordDeparture(at: leave, dwell: 30, directional: true)
        #expect(f.tracker.idleSince(paneActivity: [past]) == leave)
        #expect(!eligible(f, panes: [past], now: leave))

        let glance = leave.addingTimeInterval(2 * hour)
        f.tracker.recordArrival(at: glance, directional: true)
        f.tracker.recordDeparture(at: glance.addingTimeInterval(0.5), dwell: 30, directional: true)
        #expect(eligible(f, panes: [past], now: glance))
    }

    @Test func mixedTabRespectsARecentlyActiveShellSplit() {
        let f = Fixture()
        let agent = VerticalTabsSurfaceTrack(surface: nil, title: "claude")
        let shell = VerticalTabsSurfaceTrack(surface: nil, title: "zsh")
        let now = past.addingTimeInterval(86_400)
        let recent = now.addingTimeInterval(-60)
        #expect(shell.noteTitle("vim", now: recent))
        let panes = [agent.idleSince(agentLastActive: past), shell.idleSince(agentLastActive: nil)]
        #expect(f.tracker.idleSince(paneActivity: panes) == recent)
        #expect(!eligible(f, panes: panes, now: now))
    }

    @Test func aHistoryPickProtectsTheVisitWithoutChangingUnreadDwell() {
        let f = Fixture()
        f.tracker.noteUnvisitedBackground(at: past)
        let arrival = past.addingTimeInterval(2 * hour)
        let leave = arrival.addingTimeInterval(10)
        f.tracker.recordArrival(at: arrival, directional: true)
        // Clicking the History row for the current tab may not move focus.
        f.tracker.noteExplicitPick()
        #expect(f.tracker.enteredDirectionally)
        f.tracker.recordDeparture(at: leave, dwell: 30, directional: true)
        #expect(f.tracker.idleSince(paneActivity: [nil]) == leave)
        #expect(!eligible(f, panes: [nil], now: leave))
    }

    @Test func aBellKeepsAnIdleAgentTabOpen() {
        let f = Fixture()
        let agent = VerticalTabsSurfaceTrack(surface: nil, title: "claude")
        f.rings.send()
        let ring = f.tracker.lastBell
        let now = Date()
        #expect(ring != nil)
        #expect(!eligible(f, panes: [agent.idleSince(agentLastActive: past)], now: now))

        // The split's own bell activity survives a move to a different tab.
        agent.lastBell = ring
        let destination = Fixture()
        let panes = [agent.idleSince(agentLastActive: past)]
        #expect(destination.tracker.idleSince(paneActivity: panes) == ring)
        #expect(!eligible(destination, panes: panes, now: now))
    }

    @Test func untouchedShellUsesFirstLeftAtTheCutoff() {
        let f = Fixture()
        f.tracker.lastEntered = past.addingTimeInterval(-0.5)
        f.tracker.recordDeparture(at: past, dwell: 1, directional: true)
        #expect(f.tracker.idleSince(paneActivity: [nil]) == past)
        #expect(!eligible(f, panes: [nil], now: past.addingTimeInterval(hour - 1)))
        #expect(eligible(f, panes: [nil], now: past.addingTimeInterval(hour)))

        // For a tab without a tracked pane, firstLeft never overrides its
        // known terminal activity either.
        f.tracker.lastActive = past.addingTimeInterval(-60)
        #expect(f.tracker.idleSince() == f.tracker.lastActive)
    }

    @Test func anUntouchedBackgroundShellAgesBeforeItsFirstVisit() {
        let f = Fixture(title: "")
        f.tracker.noteUnvisitedBackground(at: past)
        f.window.title = "zsh"
        let cutoff = past.addingTimeInterval(hour)
        f.tracker.noteUnvisitedBackground(at: cutoff)
        #expect(f.tracker.firstLeft == nil)
        #expect(!eligible(f, panes: [nil], now: cutoff.addingTimeInterval(-1)))
        #expect(eligible(f, panes: [nil], now: cutoff))

        // A first directional glance must not overwrite an aged baseline.
        f.tracker.lastEntered = cutoff
        let leave = cutoff.addingTimeInterval(0.5)
        f.tracker.recordDeparture(at: leave, dwell: 1, directional: true)
        #expect(f.tracker.idleSince(paneActivity: [nil]) == past)
        #expect(eligible(f, panes: [nil], now: leave))
    }

    @Test func titleChangeIsActivityRules() {
        #expect(!VerticalTabs.titleChangeIsActivity(from: "zsh", to: "zsh"))
        #expect(!VerticalTabs.titleChangeIsActivity(from: "zsh", to: "🔔 zsh"))
        #expect(!VerticalTabs.titleChangeIsActivity(from: "🔔 zsh", to: "zsh"))
        #expect(VerticalTabs.titleChangeIsActivity(from: "⠋ claude", to: "⠙ claude"))
        #expect(VerticalTabs.titleChangeIsActivity(from: "zsh", to: "vim"))
        #expect(!VerticalTabs.titleChangeIsActivity(from: nil, to: "zsh"))
    }
}
