import Foundation
import Testing
@testable import Ghostty

@MainActor
struct TabHistoryTests {
    /// A tab whose focus is reported back as a visit, like didBecomeKey.
    private final class FakeTab: TabHistoryTab {
        let name: String
        var tabHistorySurfaceIDs: [String]
        var tabHistoryCanFocus = true
        weak var history: TabHistory?
        init(_ name: String, surfaces: [String]? = nil) {
            self.name = name
            tabHistorySurfaceIDs = surfaces ?? ["\(name)-surface"]
        }
        func tabHistoryFocus() { history?.visit(self) }
    }

    /// The live tabs of one fake app run.
    @MainActor
    private final class Run {
        var tabs: [FakeTab] = []
        var focused: FakeTab?
        let history: TabHistory
        var persistAllowed = true
        init(url: URL?, tabs: [FakeTab]) {
            self.tabs = tabs
            var live: () -> [FakeTab] = { [] }
            var allowed: () -> Bool = { true }
            history = TabHistory(storageURL: url, liveTabs: { live() }, persistAllowed: { allowed() })
            allowed = { [unowned self] in self.persistAllowed }
            live = { [unowned self] in self.tabs }
            for tab in tabs { tab.history = history }
        }
        func tab(_ name: String) -> FakeTab { tabs.first { $0.name == name }! }
        func visit(_ name: String) { history.visit(tab(name)) }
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
    private func relaunch(_ names: [String], surfaces: [String: [String]] = [:], focused: String? = nil) -> Run {
        let run = Run(url: url, tabs: names.map { FakeTab($0, surfaces: surfaces[$0]) })
        run.history.start(focused: focused.map(run.tab))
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

        // Once settled, a visit is a real one again and drops forward history.
        second.history.back()
        second.history.finishSettling()
        second.visit("A")
        #expect(second.names == ["A", "B", "C", "A"])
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
        a.history = third.history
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
}
