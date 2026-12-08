import Foundation

extension VerticalTabs {
    /// How a previous/next step arrived: a single press, or a held key's repeat.
    enum StepKind: Equatable {
        /// A press: a menu command, a keybind, or a `tap` datagram.
        case tap
        /// A held key's repeat (`repeat` datagram): always scrubs.
        case hold
    }

    /// Previous/next fast-scrub: a held key (or a quick run of taps) moves
    /// only the sidebar's highlight, and the window switch happens once, on
    /// the tab it settles on. A lone tap switches at once.
    ///
    /// Times are `ProcessInfo.systemUptime` seconds, like `NSEvent.timestamp`.
    struct Scrub: Equatable {
        /// A tap this soon after the last step's input continues a scrub.
        static let rapidTap: TimeInterval = 0.14
        /// A tap-started scrub commits after this quiet.
        static let tapSettle: TimeInterval = 0.15
        /// A held scrub commits after this quiet if no `commit` arrives:
        /// well above the 50/60 ms repeat cadence.
        static let holdSettle: TimeInterval = 0.25

        /// The tab the highlight sits on; nil while no scrub runs.
        private(set) var target: ObjectIdentifier?
        /// The sidebar's tab order when `target` was picked, for finding a
        /// neighbor if it closes.
        private(set) var order: [ObjectIdentifier] = []
        /// The last directional step's input time, and when its work ended.
        private(set) var lastInput: TimeInterval?
        private(set) var lastEnd: TimeInterval?

        enum Step: Equatable {
            /// Not scrubbing: switch to this tab now.
            case switchNow(ObjectIdentifier)
            /// Scrubbing: highlight this tab and commit after `settle` of quiet.
            case highlight(ObjectIdentifier, settle: TimeInterval)
        }

        var isActive: Bool { target != nil }

        /// A tap close behind the last step, or pressed while it was still
        /// switching (queued behind it), continues as a scrub.
        func isRapid(at input: TimeInterval) -> Bool {
            if let lastInput, input - lastInput < Self.rapidTap { return true }
            if let lastEnd, input < lastEnd { return true }
            return false
        }

        mutating func step(
            _ shortcut: Shortcut, kind: StepKind, at input: TimeInterval, in sections: Sections
        ) -> Step? {
            let scrubbing = isActive || kind == .hold || isRapid(at: input)
            lastInput = input
            guard let next = sections.tab(for: shortcut, from: target) else { return nil }
            guard scrubbing else { return .switchNow(next.id) }
            target = next.id
            order = sections.visual.map(\.id)
            return .highlight(next.id, settle: kind == .hold ? Self.holdSettle : Self.tapSettle)
        }

        /// A step's (or commit's) window switch finished at `time`: input
        /// that arrived before then was queued behind it.
        mutating func stepEnded(at time: TimeInterval) {
            lastEnd = time
        }

        /// Ends the scrub, returning the tab to land on (nil: none ran).
        /// Timing is kept: a tap just after still continues quickly.
        mutating func finish() -> ObjectIdentifier? {
            defer {
                target = nil
                order = []
            }
            return target
        }

        /// Drops the scrub without landing anywhere; the next tap is a
        /// fresh single press.
        mutating func cancel() {
            target = nil
            order = []
            lastInput = nil
            lastEnd = nil
        }

        /// After tabs closed: a target that's gone moves to its nearest
        /// surviving neighbor in the order it was picked from (`alive`
        /// minus `hidden`), else the scrub cancels.
        mutating func resolve(alive: Set<ObjectIdentifier>, hidden: Set<ObjectIdentifier> = []) {
            guard let target, !alive.contains(target) else { return }
            let candidates = alive.subtracting(hidden)
            if let index = order.firstIndex(of: target) {
                for distance in 1..<max(order.count, 1) {
                    for candidate in [index + distance, index - distance]
                    where order.indices.contains(candidate) && candidates.contains(order[candidate]) {
                        self.target = order[candidate]
                        return
                    }
                }
            }
            cancel()
        }
    }
}
