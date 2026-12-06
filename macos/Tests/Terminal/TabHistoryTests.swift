import Foundation
import Testing
@testable import Ghostty

@MainActor
struct TabHistoryTests {
    /// A tab whose focus is reported back as a visit, like didBecomeKey: only
    /// when it wasn't already key, as AppKit does.
    private final class FakeTab: TabHistoryTab {
        let name: String
        var tabHistorySurfaceIDs: [String]
        var tabHistoryCanFocus = true
        weak var run: Run?
        init(_ name: String, surfaces: [String]? = nil) {
            self.name = name
            tabHistorySurfaceIDs = surfaces ?? ["\(name)-surface"]
        }
        func tabHistoryFocus() { run?.focus(self) }
    }

    /// The live tabs of one fake app run.
    @MainActor
    private final class Run {
        var tabs: [FakeTab] = []
        var focused: FakeTab?
        let history: TabHistory
        var persistAllowed = true
        /// `tab-history-settle-delay`, read at each navigation.
        var delay: TimeInterval
        /// `tab-history-visit-dwell`; `0` (most tests) records each visit at once.
        var dwell: TimeInterval
        var commitOnInput = true
        var commitOnScroll = false
        init(url: URL?, tabs: [FakeTab], delay: TimeInterval = TabHistory.defaultPromoteDelay,
             dwell: TimeInterval = 0) {
            self.tabs = tabs
            self.delay = delay
            self.dwell = dwell
            var live: () -> [FakeTab] = { [] }
            var allowed: () -> Bool = { true }
            var promoteDelay: () -> TimeInterval = { 0 }
            var visitDwell: () -> TimeInterval = { 0 }
            var onInput: () -> Bool = { true }
            var onScroll: () -> Bool = { false }
            history = TabHistory(
                storageURL: url, liveTabs: { live() }, persistAllowed: { allowed() },
                promoteDelay: { promoteDelay() }, visitDwell: { visitDwell() },
                commitOnInput: { onInput() }, commitOnScroll: { onScroll() })
            allowed = { [unowned self] in self.persistAllowed }
            live = { [unowned self] in self.tabs }
            promoteDelay = { [unowned self] in self.delay }
            visitDwell = { [unowned self] in self.dwell }
            onInput = { [unowned self] in self.commitOnInput }
            onScroll = { [unowned self] in self.commitOnScroll }
            for tab in tabs { tab.run = self }
        }
        func tab(_ name: String) -> FakeTab { tabs.first { $0.name == name }! }
        /// The user (or AppKit) makes `name` key.
        func visit(_ name: String) {
            focused = tab(name)
            history.visit(tab(name))
        }
        /// A focus request: no didBecomeKey for the tab already key.
        func focus(_ tab: FakeTab) {
            guard focused !== tab else { return }
            focused = tab
            history.visit(tab)
        }
        func close(_ name: String) { tabs.removeAll { $0.name == name } }
        var names: [String] { history.tabs.map { ($0 as? FakeTab)?.name ?? "nil" } }
        var current: String? { history.index >= 0 ? names[history.index] : nil }
    }

    private let dir: URL
    private var url: URL { dir.appendingPathComponent("tab-history.json") }

    init() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TabHistoryTests-\(UUID().uuidString)")
    }

    /// A relaunch: fresh tabs that kept their surface UUIDs.
    private func relaunch(
        _ names: [String], surfaces: [String: [String]] = [:], focused: String? = nil,
        delay: TimeInterval = TabHistory.defaultPromoteDelay
    ) -> Run {
        let run = Run(url: url, tabs: names.map { FakeTab($0, surfaces: surfaces[$0]) }, delay: delay)
        run.focused = focused.map(run.tab)
        run.history.start(focused: focused.map(run.tab))
        return run
    }

    /// A launch whose restore settling is over, so visits are real ones.
    private func fresh(
        _ names: [String], delay: TimeInterval = TabHistory.defaultPromoteDelay, dwell: TimeInterval = 0
    ) -> Run {
        let run = relaunch(names, delay: delay)
        run.dwell = dwell
        run.history.finishSettling()
        return run
    }

    private func saved() throws -> TabHistory.Saved {
        try JSONDecoder().decode(TabHistory.Saved.self, from: Data(contentsOf: url))
    }

    private func write(_ json: String) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
    }

    @Test func roundTripAcrossRestart() throws {
        let first = relaunch(["A", "B", "C"])
        first.visit("A"); first.visit("B"); first.visit("C")
        #expect(try saved() == .init(index: 2, entries: [
            .init(surfaces: ["A-surface"]), .init(surfaces: ["B-surface"]), .init(surfaces: ["C-surface"]),
        ]))
        first.history.willQuit()
        first.history.stop()

        let second = relaunch(["A", "B", "C"], focused: "C")
        #expect(second.names == ["A", "B", "C"])
        #expect(second.current == "C")
        second.history.back()
        #expect(second.current == "B")
        #expect(try saved().index == 1)
        second.history.back()
        #expect(second.current == "A")
        second.history.forward()
        #expect(second.current == "B")
        #expect(try saved().index == 1)
    }

    @Test func forwardHistoryKeptWhenSavedTabReopensKey() throws {
        let first = relaunch(["A", "B", "C"])
        first.visit("A"); first.visit("B"); first.visit("C")
        first.history.back()
        #expect(first.current == "B")

        // Key during start.
        let second = relaunch(["A", "B", "C"], focused: "B")
        #expect(second.names == ["A", "B", "C"])
        #expect(second.current == "B")
        // didBecomeKey arriving a tick later.
        second.visit("B")
        #expect(second.names == ["A", "B", "C"])
        second.history.forward()
        #expect(second.current == "C")
    }

    /// WindowSnapshot recreating a missing tab can leave a tab other than the saved current
    /// one key, at start or a tick later. That moves within history; it doesn't cut it.
    @Test func restoreFocusElsewhereKeepsForwardHistory() throws {
        let first = relaunch(["A", "B", "C", "D"])
        first.visit("A"); first.visit("B"); first.visit("C"); first.visit("D")
        first.history.back(); first.history.back()
        #expect(first.current == "B")

        let second = relaunch(["A", "B", "C", "D"], focused: "C")
        #expect(second.names == ["A", "B", "C", "D"])
        #expect(second.current == "C")
        second.visit("D")  // a later restore-driven focus
        #expect(second.names == ["A", "B", "C", "D"])
        second.visit("B")
        #expect(second.current == "B")
        second.history.forward()
        #expect(second.current == "C")
        second.history.forward()
        #expect(second.current == "D")
        #expect(try saved().index == 3)

        // Once settled, a visit is a real one again: it drops forward history
        // and moves A's older entry to the end.
        second.history.back()
        second.history.finishSettling()
        second.visit("A")
        #expect(second.names == ["B", "C", "A"])
    }

    /// A restore-focused tab new to the history goes after the current entry, keeping the rest.
    @Test func restoreFocusOnNewTabKeepsForwardHistory() throws {
        let first = relaunch(["A", "B", "C"])
        first.visit("A"); first.visit("B"); first.visit("C")
        first.history.back()

        let second = relaunch(["A", "B", "C", "D"], focused: "D")
        #expect(second.names == ["A", "B", "D", "C"])
        #expect(second.current == "D")
        second.history.back()
        #expect(second.current == "B")
        #expect(try saved().entries.count == 4)
    }

    @Test func saveStateNeverStopsSavingAfterReload() throws {
        let run = relaunch(["A", "B", "C"])
        run.visit("A"); run.visit("B")
        let before = try Data(contentsOf: url)
        run.persistAllowed = false
        run.visit("C")
        run.history.willQuit()
        #expect(try Data(contentsOf: url) == before)
        #expect(run.current == "C")

        run.persistAllowed = true
        run.history.back()
        #expect(try saved().entries.count == 3)
    }

    @Test func saveStateNeverAtLaunchSkipsRestore() throws {
        let first = relaunch(["A", "B"])
        first.visit("A"); first.visit("B")
        let second = Run(url: url, tabs: [FakeTab("A"), FakeTab("B")])
        second.persistAllowed = false
        second.history.start(focused: nil)
        #expect(second.names.isEmpty)
    }

    @Test func closedTabsDroppedAndNeighborsMergedOnRestore() throws {
        let first = relaunch(["A", "B", "C"])
        first.visit("A"); first.visit("B"); first.visit("A"); first.visit("C")
        first.history.back()
        #expect(first.current == "A")

        let second = relaunch(["A", "C"])
        #expect(second.names == ["A", "C"])
        #expect(second.current == "A")

        // Only B survives behind A: [A, B, A] -> [A].
        let third = Run(url: url, tabs: [])
        try write(#"{"version":1,"index":2,"entries":[{"surfaces":["A"]},{"surfaces":["B"]},{"surfaces":["A"]}]}"#)
        let a = FakeTab("A", surfaces: ["A"])
        third.tabs = [a]
        a.run = third
        third.history.start(focused: nil)
        #expect(third.names == ["A"])
        #expect(third.current == "A")
    }

    @Test func indexFallsBackToNearestEarlierSurvivor() throws {
        let first = relaunch(["A", "B", "C"])
        first.visit("A"); first.visit("B"); first.visit("C")
        first.history.back()  // index on B

        let second = relaunch(["A", "C"])
        #expect(second.names == ["A", "C"])
        #expect(second.current == "A")

        let third = relaunch(["C"])
        #expect(third.names == ["C"])
        #expect(third.current == "C")

        let fourth = relaunch([])
        #expect(fourth.names.isEmpty)
        #expect(fourth.history.index == -1)
    }

    @Test func splitMatchesBySurvivingPane() throws {
        let first = relaunch(["A", "B"], surfaces: ["A": ["a1", "a2"]])
        first.visit("A"); first.visit("B")
        #expect(try saved().entries.first?.surfaces == ["a1", "a2"])

        let second = relaunch(["A", "B"], surfaces: ["A": ["a2"]], focused: "B")
        #expect(second.names == ["A", "B"])
        second.history.back()
        #expect(second.current == "A")
    }

    @Test func unchangedHistoryNotRewrittenAtLaunch() throws {
        let first = relaunch(["A", "B"])
        first.visit("A"); first.visit("B")
        first.history.willQuit()
        let inode = { try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int }
        let before = try inode()

        let second = relaunch(["A", "B"], focused: "B")
        second.history.willQuit()
        #expect(try inode() == before)
    }

    @Test func saveRefreshesSurfacesFromLiveTabs() throws {
        let run = relaunch(["A", "B"])
        run.visit("A"); run.visit("B")
        run.tab("A").tabHistorySurfaceIDs = ["A-surface", "A-split"]
        run.history.willQuit()
        #expect(try saved().entries.first?.surfaces == ["A-surface", "A-split"])
    }

    @Test func pruneMergesNeighborsSoBackChangesTabs() throws {
        let run = relaunch(["A", "B", "C"])
        run.visit("C"); run.visit("A"); run.visit("B"); run.visit("A")
        run.close("B")
        run.history.back()
        #expect(run.names == ["C", "A"])
        #expect(run.current == "C")
    }

    @Test func stopFreezesHistoryOnDisk() throws {
        let run = relaunch(["A", "B", "C"])
        run.visit("A"); run.visit("B"); run.visit("C")
        run.history.willQuit()
        let before = try Data(contentsOf: url)

        run.history.stop()
        run.close("C")
        run.visit("A")
        run.history.back()
        run.history.willQuit()
        #expect(try Data(contentsOf: url) == before)
        #expect(run.history.index == 2)
    }

    @Test func willQuitFlushesPrunedState() throws {
        let run = relaunch(["A", "B", "C"])
        run.visit("A"); run.visit("B"); run.visit("C")
        run.close("B")
        run.history.willQuit()
        #expect(try saved().entries.map(\.surfaces) == [["A-surface"], ["C-surface"]])
        #expect(try saved().index == 1)
    }

    @Test(arguments: [
        "not json",
        #"{"version":2,"index":0,"entries":[{"surfaces":["A-surface"]}]}"#,
        #"{"version":1,"entries":"nope"}"#,
    ])
    func unreadableFileStartsEmpty(json: String) throws {
        try write(json)
        let run = relaunch(["A", "B"])
        #expect(run.names.isEmpty)
        run.visit("A"); run.visit("B")
        #expect(try saved().entries.count == 2)
    }

    @Test func missingFileStartsEmpty() throws {
        let run = relaunch(["A"], focused: "A")
        #expect(run.names == ["A"])
        #expect(try saved().index == 0)
    }

    @Test func noStorageMeansNoFileButHistoryWorks() throws {
        let run = Run(url: nil, tabs: [FakeTab("A"), FakeTab("B")])
        run.history.start(focused: nil)
        run.visit("A"); run.visit("B")
        run.history.back()
        #expect(run.current == "A")
        run.history.willQuit()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func limitEnforcedOnSaveAndRestore() throws {
        let names = (0..<(TabHistory.limit + 20)).map { "T\($0)" }
        let run = relaunch(names)
        names.forEach(run.visit)
        #expect(try saved().entries.count == TabHistory.limit)
        #expect(try saved().index == TabHistory.limit - 1)

        let entries = names.map { #"{"surfaces":["\#($0)-surface"]}"# }.joined(separator: ",")
        try write(#"{"version":1,"index":\#(names.count - 1),"entries":[\#(entries)]}"#)
        let second = relaunch(names)
        #expect(second.names.count == TabHistory.limit)
        #expect(second.names.last == names.last)
        #expect(second.current == names.last)
    }

    // MARK: Unique entries

    @Test func visitsKeepOneEntryPerTab() throws {
        let run = fresh(["A", "B", "C"])
        for name in ["C", "A", "B", "A", "B", "A"] { run.visit(name) }
        #expect(run.names == ["C", "B", "A"])
        #expect(run.current == "A")
        // No A ↔ B trap: Back walks every tab.
        run.history.back()
        #expect(run.current == "B")
        run.history.back()
        #expect(run.current == "C")
    }

    @Test func visitMidStackDropsForwardThenMovesTheTab() throws {
        let run = fresh(["A", "B", "C", "D"])
        for name in ["A", "B", "C", "D"] { run.visit(name) }
        run.history.back(); run.history.back()
        #expect(run.current == "B")
        run.visit("A")
        #expect(run.names == ["B", "A"])
        #expect(run.current == "A")
    }

    /// A history saved before entries were unique.
    @Test(arguments: [
        // [A, B, A] on the second A: the older A goes.
        (#"{"version":1,"index":2,"entries":[{"surfaces":["A"]},{"surfaces":["B"]},{"surfaces":["A"]}]}"#,
         ["B", "A"], "A"),
        // On C: the nearest forward B stays, the back B goes.
        (#"{"version":1,"index":2,"entries":[{"surfaces":["A"]},{"surfaces":["B"]},{"surfaces":["C"]},{"surfaces":["B"]},{"surfaces":["D"]}]}"#,
         ["A", "C", "B", "D"], "C"),
        // On B: the most recent back A stays.
        (#"{"version":1,"index":3,"entries":[{"surfaces":["A"]},{"surfaces":["C"]},{"surfaces":["A"]},{"surfaces":["B"]},{"surfaces":["D"]}]}"#,
         ["C", "A", "B", "D"], "B"),
        // The current tab's other entries go, forward and back.
        (#"{"version":1,"index":1,"entries":[{"surfaces":["A"]},{"surfaces":["B"]},{"surfaces":["C"]},{"surfaces":["A"]}]}"#,
         ["B", "C", "A"], "B"),
    ])
    func restoreDeduplicatesOldHistory(json: String, names: [String], current: String) throws {
        try write(json)
        let run = Run(url: url, tabs: ["A", "B", "C", "D"].map { FakeTab($0, surfaces: [$0]) })
        run.history.start(focused: nil)
        #expect(run.names == names)
        #expect(run.current == current)
        #expect(Set(run.names).count == run.names.count)
        // Rewritten unique.
        #expect(try saved().entries.map(\.surfaces) == names.map { [$0] })
        #expect(!run.history.isPromotionPending)
    }

    @Test func uniqueKeepsCurrentThenForwardThenBack() {
        final class Item {}
        let (a, b, c) = (Item(), Item(), Item())
        let (kept, index) = TabHistory.unique([a, b, a, nil, c, b], index: 2, id: { ObjectIdentifier($0) })
        // On the second a: forward c and b stay, so the back b goes.
        #expect(kept.map(ObjectIdentifier.init) == [a, c, b].map(ObjectIdentifier.init))
        #expect(index == 0)
    }

    // MARK: Jump

    @Test func jumpKeepsForwardEntries() throws {
        let run = fresh(["A", "B", "C", "D"])
        for name in ["A", "B", "C", "D"] { run.visit(name) }
        run.history.jump(to: 0)
        #expect(run.current == "A")
        #expect(run.names == ["A", "B", "C", "D"])
        #expect(try saved().index == 0)
        run.history.jump(to: 2)
        #expect(run.current == "C")
        run.history.forward()
        #expect(run.current == "D")
        // Out of range, or the current entry: nothing happens.
        let revision = run.history.revision
        run.history.jump(to: 9)
        run.history.jump(to: -1)
        run.history.jump(to: 3)
        #expect(run.current == "D")
        #expect(run.history.revision == revision)
    }

    @Test func jumpSkipsAnUnfocusableTab() throws {
        let run = fresh(["A", "B", "C"])
        for name in ["A", "B", "C"] { run.visit(name) }
        run.tab("A").tabHistoryCanFocus = false
        run.history.jump(to: 0)
        #expect(run.current == "C")
    }

    @Test func jumpToAClosedTabsEntryDoesNothing() throws {
        let run = fresh(["A", "B", "C"])
        for name in ["A", "B", "C"] { run.visit(name) }
        run.close("A")
        run.history.jump(to: 0)
        #expect(run.current == "C")
    }

    @Test func backAndForwardAvailability() throws {
        let run = fresh(["A", "B"])
        #expect(!run.history.canGoBack && !run.history.canGoForward)
        run.visit("A"); run.visit("B")
        #expect(run.history.canGoBack && !run.history.canGoForward)
        run.history.back()
        #expect(!run.history.canGoBack && run.history.canGoForward)
    }

    @Test func changesBumpTheRevision() throws {
        let run = fresh(["A", "B", "C"])
        var last = run.history.revision
        func bumped() -> Bool {
            defer { last = run.history.revision }
            return run.history.revision != last
        }
        run.visit("A"); #expect(bumped())
        run.visit("B"); #expect(bumped())
        run.visit("B"); #expect(!bumped())
        run.history.back(); #expect(bumped())
        run.history.back(); #expect(!bumped())  // nothing further back
        run.history.forward(); #expect(bumped())
        run.close("A")
        run.history.pruneClosedTabs(); #expect(bumped())
        run.history.pruneClosedTabs(); #expect(!bumped())
    }

    // MARK: Promotion

    private let short: TimeInterval = 0.05

    private func rest(_ seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    @Test func oneBackThenRestSwapsTheLastTwo() async throws {
        let run = fresh(["X", "A", "B"], delay: short)
        for name in ["X", "A", "B"] { run.visit(name) }
        run.history.back()
        #expect(run.current == "A")
        #expect(run.history.isPromotionPending)
        try await rest(short * 4)
        #expect(run.names == ["X", "B", "A"])
        #expect(run.current == "A")
        #expect(!run.history.isPromotionPending)
        #expect(try saved().index == 2)
        // Back returns to the tab you came from.
        run.history.back()
        #expect(run.current == "B")
    }

    @Test func severalBacksThenRestPromotesOnlyTheCurrentTab() async throws {
        let run = fresh(["D", "C", "A", "B"], delay: short)
        for name in ["D", "C", "A", "B"] { run.visit(name) }
        run.history.back(); run.history.back()
        #expect(run.current == "C")
        try await rest(short * 4)
        #expect(run.names == ["D", "A", "B", "C"])
        #expect(run.current == "C")
        run.history.back()
        #expect(run.current == "B")
        run.history.back()
        #expect(run.current == "A")
        run.history.back()
        #expect(run.current == "D")
    }

    @Test func aJumpThenRestPromotes() async throws {
        let run = fresh(["A", "B", "C"], delay: short)
        for name in ["A", "B", "C"] { run.visit(name) }
        run.history.jump(to: 0)
        try await rest(short * 4)
        #expect(run.names == ["B", "C", "A"])
        #expect(run.current == "A")
    }

    @Test func navigatingAgainRestartsTheDelay() async throws {
        // Wide margins: the suite runs in parallel and sleeps overshoot.
        let run = fresh(["A", "B", "C", "D"], delay: 3)
        for name in ["A", "B", "C", "D"] { run.visit(name) }
        run.history.back()
        try await rest(1.5)
        run.history.back()
        try await rest(2)
        // Past the first Back's deadline, before the second's: not yet.
        #expect(run.names == ["A", "B", "C", "D"])
        #expect(run.history.isPromotionPending)
        try await rest(2)
        #expect(run.names == ["A", "C", "D", "B"])
        #expect(run.current == "B")
    }

    @Test func reachingTheNewestEntryCancels() async throws {
        let run = fresh(["A", "B"], delay: short)
        run.visit("A"); run.visit("B")
        run.history.back()
        run.history.forward()
        #expect(!run.history.isPromotionPending)
        try await rest(short * 4)
        #expect(run.names == ["A", "B"])
        #expect(run.current == "B")
    }

    @Test func aDirectVisitCancels() async throws {
        let run = fresh(["A", "B", "C"], delay: short)
        run.visit("A"); run.visit("B")
        run.history.back()
        run.visit("C")
        #expect(!run.history.isPromotionPending)
        try await rest(short * 4)
        #expect(run.names == ["A", "C"])
    }

    @Test func closingTheNewerTabsCancels() async throws {
        let run = fresh(["A", "B", "C"], delay: short)
        for name in ["A", "B", "C"] { run.visit(name) }
        run.history.back()
        run.close("C")
        run.history.pruneClosedTabs()
        #expect(!run.history.isPromotionPending)
        #expect(run.current == "B")
    }

    @Test func closingTheCurrentTabMeansNoPromotion() async throws {
        let run = fresh(["A", "B", "C"], delay: short)
        for name in ["A", "B", "C"] { run.visit(name) }
        run.history.back()
        run.close("B")
        try await rest(short * 4)
        run.history.pruneClosedTabs()
        #expect(run.names == ["A", "C"])
        #expect(run.current == "A")
    }

    @Test func stopCancels() async throws {
        let run = fresh(["A", "B"], delay: short)
        run.visit("A"); run.visit("B")
        run.history.back()
        run.history.stop()
        #expect(!run.history.isPromotionPending)
        try await rest(short * 4)
        #expect(run.names == ["A", "B"])
    }

    @Test func zeroDelayNeverPromotes() async throws {
        let run = fresh(["A", "B"], delay: 0)
        run.visit("A"); run.visit("B")
        run.history.back()
        #expect(!run.history.isPromotionPending)
        try await rest(short * 2)
        #expect(run.names == ["A", "B"])
        #expect(run.current == "A")
    }

    @Test func aConfigReloadAppliesToTheNextNavigation() async throws {
        let run = fresh(["A", "B", "C"], delay: 0)
        for name in ["A", "B", "C"] { run.visit(name) }
        run.history.back()
        #expect(!run.history.isPromotionPending)
        run.delay = short  // reloaded config
        run.history.back()
        #expect(run.history.isPromotionPending)
        try await rest(short * 4)
        #expect(run.names == ["B", "C", "A"])
    }

    @Test func disablingWhilePendingCancels() async throws {
        let run = fresh(["A", "B"], delay: short)
        run.visit("A"); run.visit("B")
        run.history.back()
        run.delay = 0  // reloaded config
        try await rest(short * 4)
        #expect(run.names == ["A", "B"])
        #expect(run.current == "A")
    }

    @Test func disablingThenReenablingBeforeTheDeadlineCancels() async throws {
        let run = fresh(["A", "B"], delay: short)
        run.visit("A"); run.visit("B")
        run.history.back()
        run.delay = 0
        run.history.settleDelayChanged(to: 0)  // the config reload
        run.delay = short
        run.history.settleDelayChanged(to: short)
        #expect(!run.history.isPromotionPending)
        try await rest(short * 4)
        #expect(run.names == ["A", "B"])
    }

    @Test func promotionSurvivesARestartAndRestoreDoesntArmIt() async throws {
        let first = fresh(["A", "B", "C"], delay: short)
        for name in ["A", "B", "C"] { first.visit(name) }
        first.history.back(); first.history.back()
        try await rest(short * 4)
        #expect(first.names == ["B", "C", "A"])
        first.history.back()  // on C, mid-stack, pending
        first.history.willQuit()
        first.history.stop()

        let second = relaunch(["A", "B", "C"], focused: "C", delay: short)
        #expect(second.names == ["B", "C", "A"])
        #expect(second.current == "C")
        // Launch isn't a navigation.
        #expect(!second.history.isPromotionPending)
        try await rest(short * 4)
        #expect(second.names == ["B", "C", "A"])
    }

    // MARK: tab-close-focus = history

    /// Closes selected `name` as `TerminalController.closeTabImmediately` does, in a
    /// window holding `window`'s tabs: history's pick first, else AppKit's `neighbor`
    /// becomes key (recording a visit). Returns the pick.
    @discardableResult
    private func closeSelected(
        _ name: String, in run: Run, window: Set<String>, neighbor: String? = nil
    ) -> String? {
        let closing = run.tab(name)
        let target = run.history.closeTarget(for: closing) {
            window.contains(($0 as? FakeTab)?.name ?? "")
        } as? FakeTab
        if let target { run.history.focusBeforeClosing(closing, on: target) }
        run.close(name)
        run.history.pruneClosedTabs()
        // AppKit only picks a neighbor when the closing tab was still selected.
        if target == nil, let neighbor { run.visit(neighbor) }
        return target?.name
    }

    @Test func closeSelectedFocusesThePreviousTab() {
        let run = fresh(["A", "B", "C", "D"])
        for name in ["A", "C", "B", "D"] { run.visit(name) }
        // AppKit would pick C, D's neighbor; history picks B.
        #expect(closeSelected("D", in: run, window: ["A", "B", "C", "D"]) == "B")
        #expect(run.names == ["A", "C", "B"])
        #expect(run.current == "B")
        #expect(!run.history.canGoForward)
        run.history.back()
        #expect(run.current == "C")
    }

    @Test func closeSkipsOtherWindowsEntries() {
        let run = fresh(["A", "B", "X"])
        for name in ["A", "X", "B"] { run.visit(name) }
        #expect(closeSelected("B", in: run, window: ["A", "B"]) == "A")
        // As Back past X, then close: X stays ahead of A.
        #expect(run.names == ["A", "X"])
        #expect(run.current == "A")
    }

    @Test func closeFromMidHistoryKeepsForwardEntries() {
        let run = fresh(["A", "B", "C", "D"])
        for name in ["A", "B", "C", "D"] { run.visit(name) }
        run.history.back(); run.history.back()
        #expect(run.current == "B")
        #expect(closeSelected("B", in: run, window: ["A", "B", "C", "D"]) == "A")
        #expect(run.names == ["A", "C", "D"])
        #expect(run.current == "A")
        run.history.forward()
        #expect(run.current == "C")
    }

    /// Back then close leaves the same history as closing with `history`.
    @Test func closeMatchesBackThenClose() {
        let viaClose = fresh(["A", "B", "C", "D"])
        let viaBack = fresh(["A", "B", "C", "D"])
        for run in [viaClose, viaBack] { for name in ["A", "B", "C", "D"] { run.visit(name) } }
        viaBack.history.back()
        viaBack.close("D")
        viaBack.history.pruneClosedTabs()
        closeSelected("D", in: viaClose, window: ["A", "B", "C", "D"])
        #expect(viaClose.names == viaBack.names)
        #expect(viaClose.current == viaBack.current)
    }

    @Test func closeOldestFallsBackToAppKit() {
        let run = fresh(["A", "B", "X"])
        for name in ["A", "X"] { run.visit(name) }
        run.visit("B")
        run.history.back(); run.history.back()
        #expect(run.current == "A")
        // Nothing of A's window before it (X is elsewhere): AppKit's neighbor, B.
        #expect(closeSelected("A", in: run, window: ["A", "B"], neighbor: "B") == nil)
        #expect(run.names == ["X", "B"])
        #expect(run.current == "B")
    }

    @Test func closeNeverPicksAnotherWindowsTab() {
        let run = fresh(["A", "X"])
        run.visit("X"); run.visit("A")
        #expect(closeSelected("A", in: run, window: ["A"]) == nil)
        #expect(run.names == ["X"])
    }

    /// Close Group closing C then B: C's pick skips B (closing too), so
    /// focus goes straight to A and B never becomes key.
    @Test func closeSkipsTabsClosingTogether() {
        let run = fresh(["A", "B", "C"])
        for name in ["A", "B", "C"] { run.visit(name) }
        #expect(closeSelected("C", in: run, window: ["A", "C"]) == "A")
        run.close("B")
        run.history.pruneClosedTabs()
        #expect(run.names == ["A"])
        #expect(run.current == "A")
    }

    @Test func closeSkipsUnfocusableTabs() {
        let run = fresh(["A", "B", "C"])
        for name in ["A", "B", "C"] { run.visit(name) }
        run.tab("B").tabHistoryCanFocus = false
        #expect(closeSelected("C", in: run, window: ["A", "B", "C"]) == "A")
    }

    /// A tab never recorded (made key while settling elsewhere, or never key)
    /// closes back to the current entry.
    @Test func closeATabMissingFromHistory() {
        let run = fresh(["A", "B", "N"])
        run.visit("A"); run.visit("B")
        #expect(closeSelected("N", in: run, window: ["A", "B", "N"]) == "B")
        #expect(run.names == ["A", "B"])
        #expect(run.current == "B")
    }

    /// The target's own didBecomeKey (possibly repeated) isn't a new visit, and
    /// AppKit closing a background tab picks nothing.
    @Test func closeRecordsNoSpuriousVisit() {
        let run = fresh(["A", "B", "C", "D"])
        for name in ["A", "B", "C", "D"] { run.visit(name) }
        run.history.back(); run.history.back()
        let revision = run.history.revision
        closeSelected("B", in: run, window: ["A", "B", "C", "D"])
        run.visit("A")
        #expect(run.names == ["A", "C", "D"])
        #expect(run.current == "A")
        #expect(run.history.revision > revision)
    }

    /// A background close (sidebar ×, Close Other Tabs) only prunes.
    @Test func backgroundCloseOnlyPrunes() {
        #expect(!TerminalController.closeFocusesHistory(.history, isSelected: false, tabCount: 3))
        #expect(!TerminalController.closeFocusesHistory(.history, isSelected: true, tabCount: 1))
        #expect(!TerminalController.closeFocusesHistory(.adjacent, isSelected: true, tabCount: 3))
        #expect(TerminalController.closeFocusesHistory(.history, isSelected: true, tabCount: 2))
        let run = fresh(["A", "B", "C"])
        for name in ["A", "B", "C"] { run.visit(name) }
        run.close("B")
        run.history.pruneClosedTabs()
        #expect(run.names == ["A", "C"])
        #expect(run.current == "C")
    }

    /// Undo of a close brings the tab back as a new one: a plain visit.
    @Test func undoCloseVisitsTheRestoredTab() {
        let run = fresh(["A", "B", "C"])
        for name in ["A", "B", "C"] { run.visit(name) }
        closeSelected("C", in: run, window: ["A", "B", "C"])
        let restored = FakeTab("C2")
        restored.run = run
        run.tabs.append(restored)
        run.visit("C2")
        #expect(run.names == ["A", "B", "C2"])
        run.history.back()
        #expect(run.current == "B")
    }

    // MARK: Visit dwell

    /// Long enough never to fire during a test.
    private let long: TimeInterval = 30

    @Test func dwellExpiryCommits() async throws {
        let run = fresh(["A", "B"], dwell: short)
        run.visit("A")
        run.visit("B")
        #expect(run.names == ["A"])
        #expect(run.history.hasPendingVisit)
        try await rest(short * 4)
        #expect(run.names == ["A", "B"])
        #expect(run.current == "B")
        #expect(!run.history.hasPendingVisit)
        #expect(try saved().index == 1)
    }

    @Test func theFirstVisitCommitsAtOnce() {
        let run = fresh(["A"], dwell: long)
        run.visit("A")
        #expect(run.names == ["A"])
        #expect(!run.history.hasPendingVisit)
    }

    @Test func zeroDwellCommitsAtOnce() {
        let run = fresh(["A", "B"], dwell: 0)
        run.visit("A"); run.visit("B")
        #expect(run.names == ["A", "B"])
        #expect(!run.history.hasPendingVisit)
    }

    @Test func glancesAreSkippedAndKeepForwardHistory() async throws {
        let run = fresh(["A", "B", "C", "D", "E"])
        for name in ["A", "B", "C"] { run.visit(name) }
        run.history.back()
        #expect(run.current == "B")
        run.dwell = short
        run.visit("D")
        run.visit("E")
        run.visit("B")  // back where we started
        #expect(!run.history.hasPendingVisit)
        try await rest(short * 4)
        #expect(run.names == ["A", "B", "C"])
        #expect(run.current == "B")
        #expect(run.history.canGoForward)
    }

    @Test func onlyTheTabYouStayOnIsRecorded() async throws {
        let run = fresh(["A", "B", "C"], dwell: short)
        run.visit("A")
        run.visit("B")
        run.visit("C")
        try await rest(short * 4)
        #expect(run.names == ["A", "C"])
    }

    @Test func aPendingVisitBumpsTheRevisionAndEnablesBack() {
        let run = fresh(["A", "B"], dwell: long)
        run.visit("A")
        #expect(!run.history.canGoBack)
        let revision = run.history.revision
        run.visit("B")
        #expect(run.history.revision != revision)
        #expect(run.history.canGoBack)
    }

    @Test func backWhilePendingReturnsToTheCommittedTab() {
        let run = fresh(["A", "B"], dwell: long)
        run.visit("A")
        run.visit("B")
        #expect(run.history.back())
        #expect(run.focused?.name == "A")
        #expect(run.current == "A")
        #expect(run.names == ["A"])
        #expect(!run.history.hasPendingVisit)
        #expect(!run.history.isPromotionPending)  // A is the newest entry
    }

    @Test func backFromAGlanceAtAnOlderEntryRearmsPromotion() {
        let run = fresh(["A", "B", "C", "D"], delay: long)
        for name in ["A", "B", "C"] { run.visit(name) }
        run.history.back()
        #expect(run.history.isPromotionPending)
        run.dwell = long
        run.visit("D")
        #expect(!run.history.isPromotionPending)
        run.history.back()
        #expect(run.current == "B")
        #expect(run.focused?.name == "B")
        #expect(run.history.isPromotionPending)
    }

    /// A → B → C, Back to B, glance at D, leave it (focus lost), click B: B still promotes.
    @Test func returningAfterALostGlanceResumesPromotion() async throws {
        let run = fresh(["A", "B", "C", "D"], delay: short)
        for name in ["A", "B", "C"] { run.visit(name) }
        run.history.back()
        run.dwell = long
        run.visit("D")
        run.history.resigned(run.tab("D"))
        #expect(!run.history.isPromotionPending)
        run.visit("B")
        #expect(run.history.isPromotionPending)
        try await rest(short * 4)
        #expect(run.names == ["A", "C", "B"])
        run.history.back()
        #expect(run.current == "C")
    }

    @Test func disablingPromotionWhilePausedForgetsIt() {
        let run = fresh(["A", "B", "C", "D"], delay: long)
        for name in ["A", "B", "C"] { run.visit(name) }
        run.history.back()
        run.dwell = long
        run.visit("D")
        run.history.settleDelayChanged(to: 0)
        run.history.settleDelayChanged(to: long)
        run.history.resigned(run.tab("D"))
        run.visit("B")
        #expect(!run.history.isPromotionPending)
    }

    @Test func closingAPausedTabDoesntPassItsPromotionOn() {
        let run = fresh(["A", "B", "C", "D"], delay: long)
        for name in ["A", "B", "C"] { run.visit(name) }
        run.history.back()
        run.dwell = long
        run.visit("D")
        run.history.resigned(run.tab("D"))
        run.close("B")
        run.history.pruneClosedTabs()
        #expect(run.current == "A")
        run.visit("A")
        #expect(!run.history.isPromotionPending)
    }

    @Test func backWithAnUnfocusableCommittedTabStepsFurther() {
        let run = fresh(["A", "B", "C"])
        run.visit("A"); run.visit("B")
        run.dwell = long
        run.visit("C")
        run.tab("B").tabHistoryCanFocus = false
        #expect(run.history.canGoBack)
        #expect(run.history.back())
        #expect(run.current == "A")
        #expect(!run.history.hasPendingVisit)
    }

    @Test func anUnavailableForwardLeavesTheDwellRunning() async throws {
        let run = fresh(["A", "B"], dwell: short)
        run.visit("A")
        run.visit("B")
        #expect(!run.history.forward())
        #expect(run.history.hasPendingVisit)
        try await rest(short * 4)
        #expect(run.names == ["A", "B"])
    }

    @Test func forwardToThePendingTabNeedsNoFocusEvent() {
        let run = fresh(["A", "B", "C"])
        run.visit("A"); run.visit("B")
        run.history.back()
        run.dwell = long
        run.visit("B")  // B is Forward's entry, and now key
        #expect(run.history.hasPendingVisit)
        #expect(run.history.forward())
        #expect(run.current == "B")
        #expect(!run.history.hasPendingVisit)
        // Nothing waits on a didBecomeKey: the next visit is a real one.
        run.dwell = 0
        run.visit("C")
        #expect(run.names == ["A", "B", "C"])
    }

    @Test func jumpToThePendingTabNeedsNoFocusEvent() {
        let run = fresh(["A", "B", "C"])
        for name in ["A", "B", "C"] { run.visit(name) }
        run.dwell = long
        run.visit("A")  // A has an old entry
        run.history.jump(to: 0)
        #expect(run.current == "A")
        #expect(run.names == ["A", "B", "C"])
        #expect(!run.history.hasPendingVisit)
        run.dwell = 0
        run.visit("B")
        #expect(run.names == ["A", "B"])
    }

    @Test func jumpToTheCurrentEntryWhilePendingReturnsToIt() {
        let run = fresh(["A", "B", "C"])
        run.visit("A"); run.visit("B")
        run.dwell = long
        run.visit("C")
        run.history.jump(to: 1)
        #expect(run.focused?.name == "B")
        #expect(run.current == "B")
        #expect(run.names == ["A", "B"])
        #expect(!run.history.hasPendingVisit)
        // Without a pending visit, the current row isn't a destination.
        let revision = run.history.revision
        run.history.jump(to: 1)
        #expect(run.history.revision == revision)
    }

    @Test func closingAPendingTabWithAnOlderEntryReturnsToTheCommittedTab() {
        let run = fresh(["A", "B", "C"])
        for name in ["A", "B", "C"] { run.visit(name) }
        run.dwell = long
        run.visit("A")
        #expect(closeSelected("A", in: run, window: ["A", "B", "C"]) == "C")
        #expect(run.names == ["B", "C"])
        #expect(run.current == "C")
    }

    @Test func closingAPendingTabWithANewerEntryReturnsToTheCommittedTab() {
        let run = fresh(["A", "B", "C"])
        for name in ["A", "B", "C"] { run.visit(name) }
        run.history.back(); run.history.back()
        #expect(run.current == "A")
        run.dwell = long
        run.visit("C")
        #expect(closeSelected("C", in: run, window: ["A", "B", "C"]) == "A")
        #expect(run.names == ["A", "B"])
        #expect(run.current == "A")
        #expect(!run.history.hasPendingVisit)
    }

    @Test func leavingForAnotherAppSkipsTheGlance() async throws {
        let run = fresh(["A", "B", "C", "D"])
        for name in ["A", "B", "C"] { run.visit(name) }
        run.history.back()
        run.dwell = short
        run.visit("D")
        run.history.resigned(run.tab("A"))  // not the pending tab: no effect
        #expect(run.history.hasPendingVisit)
        run.history.resigned(run.tab("D"))  // another app became active
        run.focused = nil
        #expect(!run.history.hasPendingVisit)
        try await rest(short * 4)
        #expect(run.names == ["A", "B", "C"])
        #expect(run.current == "B")
        // Coming back starts a new dwell.
        run.visit("D")
        #expect(run.history.hasPendingVisit)
        try await rest(short * 4)
        #expect(run.names == ["A", "B", "D"])
    }

    @Test func inputCommitsAtOnceWhenEnabled() {
        let run = fresh(["A", "B"], dwell: long)
        run.visit("A"); run.visit("B")
        run.commitOnInput = false
        run.history.noteInput(in: run.tab("B"))
        #expect(run.history.hasPendingVisit)
        run.commitOnInput = true
        run.history.noteInput(in: run.tab("A"))  // not the pending tab
        #expect(run.history.hasPendingVisit)
        run.history.noteInput(in: run.tab("B"))
        #expect(!run.history.hasPendingVisit)
        #expect(run.names == ["A", "B"])
        #expect(run.current == "B")
    }

    @Test func scrollCommitsOnlyWhenEnabled() {
        let run = fresh(["A", "B"], dwell: long)
        run.visit("A"); run.visit("B")
        run.history.noteScroll(in: run.tab("B"))
        #expect(run.history.hasPendingVisit)
        run.commitOnScroll = true
        run.history.noteScroll(in: run.tab("B"))
        #expect(run.names == ["A", "B"])
    }

    @Test func reloadingTheDwellToZeroCommits() {
        let run = fresh(["A", "B"], dwell: long)
        run.visit("A"); run.visit("B")
        run.dwell = 0
        run.history.visitDwellChanged(to: 0)
        #expect(run.names == ["A", "B"])
        #expect(!run.history.hasPendingVisit)
    }

    @Test func shorteningTheDwellCountsTimeAlreadySpent() async throws {
        let run = fresh(["A", "B"], dwell: long)
        run.visit("A"); run.visit("B")
        run.dwell = short
        run.history.visitDwellChanged(to: short)
        #expect(run.history.hasPendingVisit)
        try await rest(short * 4)
        #expect(run.names == ["A", "B"])
    }

    @Test func aClosedPendingTabIsNeverRecorded() async throws {
        let run = fresh(["A", "B"], dwell: short)
        run.visit("A"); run.visit("B")
        run.close("B")
        run.history.pruneClosedTabs()
        #expect(!run.history.hasPendingVisit)
        try await rest(short * 4)
        #expect(run.names == ["A"])
    }

    @Test func aPendingTabClosedWithoutAPruneIsNeverRecorded() async throws {
        let run = fresh(["A", "B"], dwell: short)
        run.visit("A"); run.visit("B")
        run.close("B")
        try await rest(short * 4)
        #expect(run.names == ["A"])
        #expect(!run.history.hasPendingVisit)
    }

    @Test func stopCancelsThePendingVisitButWillQuitDoesnt() async throws {
        let run = fresh(["A", "B"], dwell: short)
        run.visit("A"); run.visit("B")
        run.history.willQuit()
        #expect(run.history.hasPendingVisit)
        run.history.stop()
        #expect(!run.history.hasPendingVisit)
        try await rest(short * 4)
        #expect(run.names == ["A"])
    }
}
