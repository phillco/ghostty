import Testing
@testable import Ghostty

/// `VerticalTabs.minimalMoves`: the fewest window moves for a reorder.
struct VerticalTabsReorderTests {
    private func moves(_ current: [Int], _ desired: [Int], keep: Int? = nil) -> [VerticalTabs.ReorderMove<Int>] {
        VerticalTabs.minimalMoves(from: current, to: desired, preferStationary: keep)
    }

    @Test func alreadyOrderedMovesNothing() {
        #expect(moves([1, 2, 3], [1, 2, 3]).isEmpty)
        #expect(moves([], []).isEmpty)
    }

    @Test func mismatchedElementsMoveNothing() {
        #expect(moves([1, 2, 3], [1, 2]).isEmpty)
        #expect(moves([1, 2, 3], [1, 2, 4]).isEmpty)
    }

    @Test func oneTabDraggedFromBottomToTopIsOneMove() {
        let result = moves([1, 2, 3, 4, 5, 6], [6, 1, 2, 3, 4, 5])
        #expect(result == [.init(element: 6, anchor: 1, after: false)])
        #expect(VerticalTabs.applying(result, to: [1, 2, 3, 4, 5, 6]) == [6, 1, 2, 3, 4, 5])
    }

    @Test func oneTabDraggedDownIsOneMove() {
        let result = moves([1, 2, 3, 4, 5], [2, 3, 4, 1, 5])
        #expect(result.count == 1)
        #expect(VerticalTabs.applying(result, to: [1, 2, 3, 4, 5]) == [2, 3, 4, 1, 5])
    }

    @Test func adjacentSwapKeepsTheSelectedTabStill() {
        for keep in [1, 2] {
            let result = moves([1, 2], [2, 1], keep: keep)
            #expect(result.count == 1)
            #expect(result.allSatisfy { $0.element != keep })
            #expect(VerticalTabs.applying(result, to: [1, 2]) == [2, 1])
        }
        let swap = moves([1, 2, 3, 4], [1, 3, 2, 4], keep: 3)
        #expect(swap == [.init(element: 2, anchor: 3, after: true)])
    }

    @Test func selectedTabMovesOnlyWhenNoLongestRunKeepsIt() {
        // Moving the selected tab itself to the top: it's the only one out of place.
        let result = moves([1, 2, 3, 4], [4, 1, 2, 3], keep: 4)
        #expect(result == [.init(element: 4, anchor: 1, after: false)])
    }

    @Test func leadingBlockMovesRightToLeftOntoPlacedAnchors() {
        let result = moves([1, 2, 3, 4, 5], [4, 5, 1, 2, 3], keep: 1)
        #expect(result == [
            .init(element: 5, anchor: 1, after: false),
            .init(element: 4, anchor: 5, after: false),
        ])
        #expect(VerticalTabs.applying(result, to: [1, 2, 3, 4, 5]) == [4, 5, 1, 2, 3])
    }

    @Test func everyPermutationTakesCountMinusLongestRun() {
        func permutations(_ items: [Int]) -> [[Int]] {
            guard items.count > 1 else { return [items] }
            return items.indices.flatMap { index -> [[Int]] in
                var rest = items
                let head = rest.remove(at: index)
                return permutations(rest).map { [head] + $0 }
            }
        }
        let current = [0, 1, 2, 3, 4]
        for desired in permutations(current) {
            for keep in current {
                let result = moves(current, desired, keep: keep)
                #expect(VerticalTabs.applying(result, to: current) == desired)
                let run = VerticalTabs.longestIncreasing(desired.map { current.firstIndex(of: $0)! }).count
                #expect(result.count == (desired == current ? 0 : current.count - run))
                // Each anchor is placed already when its move runs.
                var placed = Set(desired).subtracting(result.map(\.element))
                for move in result {
                    #expect(placed.contains(move.anchor))
                    placed.insert(move.element)
                }
            }
        }
    }

    @Test func longestRunThroughAPinnedIndex() {
        // 3,1,2: longest runs are {1,2} only.
        #expect(VerticalTabs.longestIncreasing([3, 1, 2]) == [1, 2])
        // 2,1: either index alone; the pinned one wins.
        #expect(VerticalTabs.longestIncreasing([2, 1], through: 0) == [0])
        #expect(VerticalTabs.longestIncreasing([2, 1], through: 1) == [1])
        // Pinned index off every longest run: some longest run anyway.
        #expect(VerticalTabs.longestIncreasing([1, 2, 0], through: 2).count == 2)
    }
}
