import AppKit

/// App-wide back/forward history of focused terminal tabs (each tab is a window).
/// Spans windows, so going back can return to a tab in another window.
@MainActor
final class TabHistory {
    static let shared = TabHistory()

    private static let limit = 100

    private struct Entry {
        weak var controller: TerminalController?
    }

    private var entries: [Entry] = []
    private var index = -1

    /// Set while back/forward focuses a tab, so that focus isn't recorded as a new visit.
    private var navigating: TerminalController?

    /// Records a tab becoming key. Drops any forward entries, like a browser.
    func visit(_ controller: TerminalController) {
        if navigating === controller {
            navigating = nil
            return
        }
        navigating = nil

        prune()
        if index >= 0, entries[index].controller === controller { return }

        entries.removeSubrange((index + 1)...)
        entries.append(Entry(controller: controller))
        if entries.count > Self.limit {
            entries.removeFirst(entries.count - Self.limit)
        }
        index = entries.count - 1
    }

    func back() { move(by: -1) }
    func forward() { move(by: 1) }

    private func move(by delta: Int) {
        prune()
        var i = index + delta
        while entries.indices.contains(i) {
            if let controller = entries[i].controller, let window = controller.window {
                index = i
                navigating = controller
                window.makeKeyAndOrderFront(nil)
                return
            }
            i += delta
        }
    }

    /// Removes closed tabs, keeping `index` on the same entry (or the nearest earlier one).
    private func prune() {
        let open = Set(TerminalController.all.map(ObjectIdentifier.init))
        var kept: [Entry] = []
        var newIndex = -1
        for (i, entry) in entries.enumerated() {
            guard let controller = entry.controller, open.contains(ObjectIdentifier(controller)) else { continue }
            kept.append(entry)
            if i <= index { newIndex = kept.count - 1 }
        }
        entries = kept
        index = newIndex
    }
}
