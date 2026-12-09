import Testing
@testable import Ghostty

/// Native reorders wait for AppKit to finish selecting (GH #8): requests
/// coalesce, and the pass plans from the tab group as it is by then.
struct VerticalTabsDeferredReorderTests {
    /// A main queue we turn by hand.
    private final class Queue {
        var blocks: [() -> Void] = []
        func schedule(_ block: @escaping () -> Void) { blocks.append(block) }
        func drain() {
            while !blocks.isEmpty { blocks.removeFirst()() }
        }
    }

    // MARK: reconcilingOrder

    @Test func unchangedTabsKeepTheDesiredOrder() {
        #expect(VerticalTabs.reconcilingOrder([3, 1, 2], live: [1, 2, 3]) == [3, 1, 2])
    }

    @Test func closedTabsDrop() {
        #expect(VerticalTabs.reconcilingOrder([3, 1, 2], live: [1, 3]) == [3, 1])
        #expect(VerticalTabs.reconcilingOrder([1, 2], live: []) == [])
    }

    @Test func newTabFollowsTheTabItOpenedNextTo() {
        // Cmd+T next to 1 (an interior group member): 9 lands after 1.
        #expect(VerticalTabs.reconcilingOrder([1, 2, 3, 4], live: [1, 9, 2, 3, 4]) == [1, 9, 2, 3, 4])
        // The desired order moved 1 to the end: 9 stays with it.
        #expect(VerticalTabs.reconcilingOrder([2, 3, 4, 1], live: [1, 9, 2, 3, 4]) == [2, 3, 4, 1, 9])
    }

    @Test func newTabsAtTheFrontStayFirst() {
        #expect(VerticalTabs.reconcilingOrder([2, 1], live: [9, 1, 2]) == [9, 2, 1])
    }

    @Test func severalNewTabsKeepTheirLiveOrder() {
        #expect(VerticalTabs.reconcilingOrder([2, 1], live: [1, 8, 9, 2]) == [2, 1, 8, 9])
    }

    @Test func reconciledOrderIsAlwaysAPermutationOfLive() {
        let live = [5, 1, 7, 2, 3]
        let result = VerticalTabs.reconcilingOrder([3, 3, 4, 2, 1], live: live)
        #expect(result.sorted() == live.sorted())
        #expect(result == [5, 3, 2, 1, 7])
    }

    // MARK: DeferredReorder

    @Test func requestDoesNothingUntilTheQueueTurns() {
        let queue = Queue()
        let reorder = VerticalTabs.DeferredReorder<Int>(schedule: queue.schedule)
        var passes = 0
        reorder.perform = { passes += 1 }
        reorder.request([2, 1])
        #expect(passes == 0)
        #expect(reorder.isPending)
        queue.drain()
        #expect(passes == 1)
    }

    @Test func requestsCoalesceAndTheLatestWins() {
        let queue = Queue()
        let reorder = VerticalTabs.DeferredReorder<Int>(schedule: queue.schedule)
        var seen: [[Int]?] = []
        reorder.perform = {
            seen.append(reorder.pending)
            reorder.cancel()
        }
        reorder.request([1, 2, 3])
        reorder.request([3, 2, 1])
        reorder.request([2, 3, 1])
        #expect(queue.blocks.count == 1)
        queue.drain()
        #expect(seen == [[2, 3, 1]])
        #expect(!reorder.isPending)
    }

    @Test func aRequestAfterThePassSchedulesAnother() {
        let queue = Queue()
        let reorder = VerticalTabs.DeferredReorder<Int>(schedule: queue.schedule)
        var passes = 0
        reorder.perform = {
            passes += 1
            reorder.cancel()
        }
        reorder.request([1])
        queue.drain()
        reorder.request([1])
        queue.drain()
        #expect(passes == 2)
    }

    @Test func cancelledRequestRunsNoPass() {
        let queue = Queue()
        let reorder = VerticalTabs.DeferredReorder<Int>(schedule: queue.schedule)
        var passes = 0
        reorder.perform = { passes += 1 }
        reorder.request([2, 1])
        reorder.cancel()
        queue.drain()
        #expect(passes == 0)
    }

    @Test func aRequestFromInsideThePassRunsOnALaterTurn() {
        let queue = Queue()
        let reorder = VerticalTabs.DeferredReorder<Int>(schedule: queue.schedule)
        var passes = 0
        reorder.perform = {
            passes += 1
            if passes == 1 { reorder.request([1, 2]) } else { reorder.cancel() }
        }
        reorder.request([2, 1])
        queue.blocks.removeFirst()()
        #expect(passes == 1)
        #expect(queue.blocks.count == 1)
        queue.drain()
        #expect(passes == 2)
    }

    @Test func thePassPlansFromTheLiveTabGroup() {
        let queue = Queue()
        let reorder = VerticalTabs.DeferredReorder<Int>(schedule: queue.schedule)
        // The group as AppKit has it: 1 2 3 4, with 2 and 4 one group.
        var live = [1, 2, 3, 4]
        var applied: [Int]?
        reorder.perform = {
            applied = reorder.ordered(live)
            reorder.cancel()
        }
        reorder.request([1, 2, 4, 3])
        // Before the turn: Cmd+T opens 9 after 2, and 3 closes.
        live = [1, 2, 9, 4]
        queue.drain()
        #expect(applied == [1, 2, 9, 4])
    }

    @Test func orderedIsLiveWithNothingPending() {
        let reorder = VerticalTabs.DeferredReorder<Int>(schedule: { _ in })
        #expect(reorder.ordered([3, 1, 2]) == [3, 1, 2])
        reorder.request([1, 2, 3])
        #expect(reorder.ordered([3, 1, 2]) == [1, 2, 3])
    }

    @Test func aReleasedReorderRunsNoPass() {
        let queue = Queue()
        var reorder: VerticalTabs.DeferredReorder<Int>? = .init(schedule: queue.schedule)
        var passes = 0
        reorder?.perform = { passes += 1 }
        reorder?.request([1])
        reorder = nil
        queue.drain()
        #expect(passes == 0)
    }
}
