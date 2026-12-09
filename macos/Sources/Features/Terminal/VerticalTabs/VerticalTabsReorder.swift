import Foundation

extension VerticalTabs {
    /// One step of a reorder: take `element` out and put it next to `anchor`,
    /// which is already where it belongs.
    struct ReorderMove<Element: Hashable>: Equatable {
        let element: Element
        let anchor: Element
        let after: Bool
    }

    /// The fewest single-element moves that turn `current` into `desired`
    /// (the same elements): every element of a longest run already in
    /// order stays put, and each other one moves once, next to a neighbor
    /// that's already placed. So dragging one tab moves one tab.
    ///
    /// `preferStationary` (the selected tab) stays put whenever some longest
    /// run includes it: moving the selected window makes AppKit select
    /// another one meanwhile.
    ///
    /// Empty when the orders differ in their elements.
    static func minimalMoves<Element: Hashable>(
        from current: [Element], to desired: [Element], preferStationary: Element? = nil
    ) -> [ReorderMove<Element>] {
        guard current.count == desired.count, current != desired else { return [] }
        var index: [Element: Int] = [:]
        for (position, element) in current.enumerated() { index[element] = position }
        guard index.count == current.count, Set(desired) == Set(current) else { return [] }
        // Each desired element's place in `current`: a longest increasing
        // run of these is the longest run already in order.
        let places = desired.map { index[$0]! }
        let stays = longestIncreasing(places, through: preferStationary.flatMap { desired.firstIndex(of: $0) })

        var moves: [ReorderMove<Element>] = []
        guard let firstStay = stays.min() else { return [] }
        // Before the first stationary element: right to left, each before
        // the one after it, which is placed by then.
        for position in stride(from: firstStay - 1, through: 0, by: -1) {
            moves.append(.init(element: desired[position], anchor: desired[position + 1], after: false))
        }
        // After it: left to right, each after the one before it.
        for position in (firstStay + 1)..<desired.count where !stays.contains(position) {
            moves.append(.init(element: desired[position], anchor: desired[position - 1], after: true))
        }
        return moves
    }

    /// The indices of a longest strictly increasing subsequence of `values`,
    /// one through index `through` when a longest one can be.
    static func longestIncreasing(_ values: [Int], through pinned: Int? = nil) -> Set<Int> {
        let count = values.count
        guard count > 0 else { return [] }
        // Longest run ending at, and starting at, each index (n is a tab count: quadratic is fine).
        var ending = [Int](repeating: 1, count: count)
        var starting = [Int](repeating: 1, count: count)
        for i in 0..<count {
            for j in 0..<i where values[j] < values[i] { ending[i] = max(ending[i], ending[j] + 1) }
        }
        for i in stride(from: count - 1, through: 0, by: -1) {
            for j in (i + 1)..<count where values[j] > values[i] { starting[i] = max(starting[i], starting[j] + 1) }
        }
        let longest = ending.max() ?? 0
        let through = pinned.flatMap { ending[$0] + starting[$0] - 1 == longest ? $0 : nil }
            ?? (0..<count).first { ending[$0] + starting[$0] - 1 == longest }!

        var result: Set<Int> = [through]
        // Back from `through`: each earlier link one shorter and smaller.
        var at = through
        while ending[at] > 1 {
            at = (0..<at).last { values[$0] < values[at] && ending[$0] == ending[at] - 1 }!
            result.insert(at)
        }
        at = through
        while starting[at] > 1 {
            at = ((at + 1)..<count).first { values[$0] > values[at] && starting[$0] == starting[at] - 1 }!
            result.insert(at)
        }
        return result
    }

    /// `order` after `moves`, as AppKit applies them; for tests and checks.
    static func applying<Element: Hashable>(_ moves: [ReorderMove<Element>], to order: [Element]) -> [Element] {
        var result = order
        for move in moves {
            result.removeAll { $0 == move.element }
            guard let anchor = result.firstIndex(of: move.anchor) else { continue }
            result.insert(move.element, at: move.after ? anchor + 1 : anchor)
        }
        return result
    }
}

extension VerticalTabs {
    /// `desired` brought up to date with the tab group as it is now (`live`):
    /// tabs closed since are dropped, and tabs added since sit right after
    /// the live tab before them (first when none), so a new tab stays where
    /// AppKit opened it relative to its neighbor.
    static func reconcilingOrder<Element: Hashable>(_ desired: [Element], live: [Element]) -> [Element] {
        let alive = Set(live)
        var result: [Element] = []
        var placed = Set<Element>()
        for element in desired where alive.contains(element) && placed.insert(element).inserted {
            result.append(element)
        }
        guard result.count < alive.count else { return result }
        for (position, element) in live.enumerated() where !placed.contains(element) {
            let previous = live[..<position].last
            let index = previous.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            result.insert(element, at: index)
            placed.insert(element)
        }
        return result
    }

    /// A native tab order the sidebar wants, applied on a later main-queue
    /// turn instead of now. Selection, main/key and new-tab callbacks all run
    /// while AppKit is still selecting a window; removing and re-adding the
    /// group's windows then throws inside `NSWindowStackController` (GH #8).
    ///
    /// Requests coalesce: the latest order wins, and one pass runs for any
    /// number of them. The pass (`perform`) reads the tab group afresh.
    final class DeferredReorder<Element: Hashable> {
        /// The order wanted last; nil once applied or dropped.
        private(set) var pending: [Element]?
        private var scheduled = false
        private let schedule: (@escaping () -> Void) -> Void
        /// The pass: recompute the order from the live tab group and apply it.
        var perform: (() -> Void)?

        init(schedule: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }) {
            self.schedule = schedule
        }

        var isPending: Bool { pending != nil }

        func request(_ order: [Element]) {
            pending = order
            guard !scheduled else { return }
            scheduled = true
            schedule { [weak self] in
                guard let self else { return }
                self.scheduled = false
                guard self.pending != nil else { return }
                self.perform?()
            }
        }

        /// `live` as the pending order would leave it (unchanged when none).
        func ordered(_ live: [Element]) -> [Element] {
            pending.map { VerticalTabs.reconcilingOrder($0, live: live) } ?? live
        }

        func cancel() { pending = nil }
    }
}
