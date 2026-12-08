import Foundation
import Testing
@testable import Ghostty

struct VerticalTabsScrubTests {
    private final class Token {}
    private let tokens = (0..<8).map { _ in Token() }
    private func id(_ index: Int) -> ObjectIdentifier { ObjectIdentifier(tokens[index]) }

    private func tab(_ index: Int, selected: Bool = false) -> VerticalTabs.Tab {
        VerticalTabs.Tab(id: id(index), surfaceIDs: ["s\(index)"], title: "tab \(index)", isSelected: selected)
    }

    /// Tabs 0…count-1 in Open, `selected` selected, `hidden` in collapsed groups.
    private func sections(_ count: Int = 5, selected: Int = 0, hidden: Set<Int> = []) -> VerticalTabs.Sections {
        var result = VerticalTabs.sections(tabs: (0..<count).map { tab($0, selected: $0 == selected) }, pins: [])
        result.hidden = Set(hidden.map(id))
        return result
    }

    private typealias Scrub = VerticalTabs.Scrub

    // MARK: Stepping from a tab

    @Test func stepsFromAGivenTabNotTheSelection() {
        let s = sections(selected: 0)
        #expect(s.tab(for: .next, from: id(2))?.id == id(3))
        #expect(s.tab(for: .previous, from: id(2))?.id == id(1))
        // Wraps both ways.
        #expect(s.tab(for: .next, from: id(4))?.id == id(0))
        #expect(s.tab(for: .previous, from: id(0))?.id == id(4))
        // An unknown tab falls back to the selection.
        #expect(s.tab(for: .next, from: id(7))?.id == id(1))
        #expect(s.tab(for: .next, from: nil)?.id == id(1))
    }

    @Test func stepFromSkipsHiddenTabs() {
        let s = sections(selected: 0, hidden: [2, 3])
        #expect(s.tab(for: .next, from: id(1))?.id == id(4))
        #expect(s.tab(for: .previous, from: id(4))?.id == id(1))
    }

    @Test func aSplitTabStepsOnceAndHighlightsItsFocusedSplit() {
        // Tab 1 has two split rows; stepping treats it as one tab.
        var split = tab(1)
        let a = UUID(), b = UUID()
        var first = VerticalTabs.Pane(id: .surface(a), tabID: id(1), surfaceID: a, title: "a")
        first.isFocusedInTab = false
        var second = VerticalTabs.Pane(id: .surface(b), tabID: id(1), surfaceID: b, title: "b")
        second.isFocusedInTab = true
        second.isPrimaryPane = false
        split.panes = [first, second]
        let s = VerticalTabs.sections(tabs: [tab(0, selected: true), split, tab(2)], pins: [])
        var scrub = Scrub()
        guard case .highlight(let target, _)? = scrub.step(.next, kind: .hold, at: 1, in: s) else {
            Issue.record("expected a highlight")
            return
        }
        #expect(target == id(1))
        #expect(s.visual.first { $0.id == target }?.focusedRowID == .surface(b))
        #expect(scrub.step(.next, kind: .hold, at: 1.05, in: s) == .highlight(id(2), settle: Scrub.holdSettle))
    }

    // MARK: Taps

    @Test func aSingleTapSwitchesImmediately() {
        var scrub = Scrub()
        #expect(scrub.step(.next, kind: .tap, at: 10, in: sections()) == .switchNow(id(1)))
        #expect(!scrub.isActive)
    }

    @Test func deliberateDoubleTapsBothSwitch() {
        var scrub = Scrub()
        #expect(scrub.step(.next, kind: .tap, at: 10, in: sections(selected: 0)) == .switchNow(id(1)))
        scrub.stepEnded(at: 10.08)
        #expect(scrub.step(.next, kind: .tap, at: 10.22, in: sections(selected: 1)) == .switchNow(id(2)))
        #expect(!scrub.isActive)
    }

    @Test func rapidTapsScrubAfterTheFirst() {
        var scrub = Scrub()
        #expect(scrub.step(.next, kind: .tap, at: 10, in: sections(selected: 0)) == .switchNow(id(1)))
        scrub.stepEnded(at: 10.05)
        #expect(scrub.step(.next, kind: .tap, at: 10.1, in: sections(selected: 1))
                == .highlight(id(2), settle: Scrub.tapSettle))
        // Later taps continue from the highlight, not the selection.
        #expect(scrub.step(.next, kind: .tap, at: 10.3, in: sections(selected: 1))
                == .highlight(id(3), settle: Scrub.tapSettle))
        #expect(scrub.finish() == id(3))
        #expect(!scrub.isActive)
    }

    @Test func aTapQueuedBehindASlowSwitchScrubs() {
        var scrub = Scrub()
        _ = scrub.step(.next, kind: .tap, at: 10, in: sections(selected: 0))
        // The switch took 300 ms; this tap was pressed during it.
        scrub.stepEnded(at: 10.3)
        #expect(scrub.isRapid(at: 10.2))
        #expect(!scrub.isRapid(at: 10.31))
    }

    // MARK: Holds

    @Test func aHoldScrubsAndCommitsOnce() {
        var scrub = Scrub()
        let s = sections(8, selected: 0)
        // Talon: the first press is a tap, repeats follow after 180 ms at 50 ms.
        var switches = 0
        if case .switchNow = scrub.step(.next, kind: .tap, at: 0, in: s) { switches += 1 }
        scrub.stepEnded(at: 0.05)
        let after = sections(8, selected: 1)
        var highlights: [ObjectIdentifier] = []
        for n in 0..<5 {
            switch scrub.step(.next, kind: .hold, at: 0.18 + 0.05 * Double(n), in: after) {
            case .highlight(let target, let settle)?:
                #expect(settle == Scrub.holdSettle)
                highlights.append(target)
            case .switchNow?: switches += 1
            case nil: Issue.record("no step")
            }
        }
        // Intermediate tabs are never switched to (no visit, no ack).
        #expect(switches == 1)
        #expect(highlights == [2, 3, 4, 5, 6].map(id))
        #expect(scrub.finish() == id(6))
        #expect(scrub.finish() == nil)
    }

    @Test func holdSettleOutlastsTheRepeatCadence() {
        #expect(Scrub.holdSettle > 0.06 * 3)
        #expect(Scrub.tapSettle >= Scrub.rapidTap)
    }

    @Test func rapidReversalLandsExactly() {
        var scrub = Scrub()
        let s = sections(8, selected: 2)
        for n in 0..<3 { _ = scrub.step(.next, kind: .hold, at: Double(n) * 0.05, in: s) }
        #expect(scrub.target == id(5))
        for n in 3..<5 { _ = scrub.step(.previous, kind: .hold, at: Double(n) * 0.05, in: s) }
        #expect(scrub.finish() == id(3))
    }

    @Test func scrubWrapsAround() {
        var scrub = Scrub()
        let s = sections(4, selected: 2)
        let targets = (0..<4).compactMap { n -> ObjectIdentifier? in
            guard case .highlight(let t, _)? = scrub.step(.next, kind: .hold, at: Double(n) * 0.05, in: s)
            else { return nil }
            return t
        }
        #expect(targets == [3, 0, 1, 2].map(id))
        // Back where it started: the caller sees the selection and switches nothing.
        #expect(scrub.finish() == id(2))
    }

    @Test func cancelLeavesNoTargetAndFreshTiming() {
        var scrub = Scrub()
        _ = scrub.step(.next, kind: .hold, at: 1, in: sections())
        scrub.cancel()
        #expect(!scrub.isActive)
        #expect(scrub.finish() == nil)
        #expect(scrub.step(.next, kind: .tap, at: 1.05, in: sections()) == .switchNow(id(1)))
    }

    // MARK: Refreshes and closed tabs

    @Test func refreshKeepsALiveTarget() {
        var scrub = Scrub()
        _ = scrub.step(.next, kind: .hold, at: 1, in: sections(selected: 0))
        _ = scrub.step(.next, kind: .hold, at: 1.05, in: sections(selected: 0))
        scrub.resolve(alive: Set((0..<5).map(id)))
        #expect(scrub.target == id(2))
    }

    @Test func aClosedTargetMovesToItsNearestNeighbor() {
        var scrub = Scrub()
        _ = scrub.step(.next, kind: .hold, at: 1, in: sections(selected: 1))
        _ = scrub.step(.next, kind: .hold, at: 1.05, in: sections(selected: 1))
        #expect(scrub.target == id(3))
        // 3 closed: 4 is as near as 2; the later one wins.
        scrub.resolve(alive: Set([0, 1, 2, 4].map(id)))
        #expect(scrub.target == id(4))
        // 4 closed too, and 2 is hidden: 1 then.
        scrub.resolve(alive: Set([0, 1, 2].map(id)), hidden: [id(2)])
        #expect(scrub.target == id(1))
    }

    @Test func everythingClosedCancels() {
        var scrub = Scrub()
        _ = scrub.step(.next, kind: .hold, at: 1, in: sections(2, selected: 0))
        scrub.resolve(alive: [])
        #expect(!scrub.isActive)
    }
}
