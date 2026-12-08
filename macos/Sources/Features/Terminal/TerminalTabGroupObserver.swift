import AppKit

/// Watches each native tab group once, however many tabs it has.
///
/// Every tab used to observe its own group (and every controller every view's
/// frame), so adding a tab to a group of 40 ran 40 appearance passes and
/// thousands of frame callbacks. Here one observer per group coalesces each burst
/// of changes into one pass on the next main-queue turn, once AppKit has settled
/// the group's order and selection:
///
/// - `windows` (tabs added, closed, moved): relabel the `goto_tab` shortcuts.
/// - `windows`, `isTabBarVisible`, `selectedWindow`: AppKit rebuilds tab bar and
///   titlebar views, so the selected tab repairs its titlebar chrome
///   (`TerminalWindow.tabGroupDidChange`). Unselected tabs aren't on screen; they
///   repair when selected, which this also observes (a background tab promoted by
///   a close never becomes main, so `becomeMain` alone can miss it).
final class TerminalTabGroupObserver {
    static let shared = TerminalTabGroupObserver()

    private final class Entry {
        weak var tabGroup: NSWindowTabGroup?
        var observations: [NSKeyValueObservation] = []
        var scheduled = false
        var needsRelabel = false

        deinit { observations.forEach { $0.invalidate() } }
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    /// Observes `window`'s tab group unless it already is. Call it when a
    /// window has joined a group (a tab bar appeared, a tab was added): a lone
    /// window's `tabGroup` getter builds AppKit's tab machinery (~18ms).
    func track(_ window: NSWindow) {
        guard let tabGroup = window.tabGroup else { return }
        let key = ObjectIdentifier(tabGroup)
        if let entry = entries[key], entry.tabGroup === tabGroup { return }

        // Groups come and go with windows; drop the gone ones as new ones appear.
        entries = entries.filter { $0.value.tabGroup != nil }

        let entry = Entry()
        entry.tabGroup = tabGroup
        entry.observations = [
            tabGroup.observe(\.windows, options: []) { [weak self, weak entry] _, _ in
                guard let entry else { return }
                self?.schedule(entry, relabel: true)
            },
            tabGroup.observe(\.isTabBarVisible, options: []) { [weak self, weak entry] _, _ in
                guard let entry else { return }
                self?.schedule(entry, relabel: false)
            },
            tabGroup.observe(\.selectedWindow, options: []) { [weak self, weak entry] _, _ in
                guard let entry else { return }
                self?.schedule(entry, relabel: false)
            },
        ]
        entries[key] = entry
    }

    /// Relabels `window`'s group on the next turn, coalesced with any change
    /// already pending (for callers that know the order may have changed).
    func setNeedsRelabel(_ window: NSWindow) {
        track(window)
        guard let tabGroup = window.tabGroup, let entry = entries[ObjectIdentifier(tabGroup)] else { return }
        schedule(entry, relabel: true)
    }

    private func schedule(_ entry: Entry, relabel: Bool) {
        if relabel { entry.needsRelabel = true }
        guard !entry.scheduled else { return }
        entry.scheduled = true
        DispatchQueue.main.async { [weak entry] in
            guard let entry else { return }
            entry.scheduled = false
            let relabel = entry.needsRelabel
            entry.needsRelabel = false
            guard let tabGroup = entry.tabGroup else { return }
            if relabel { TerminalController.relabelTabs(in: tabGroup) }
            (tabGroup.selectedWindow as? TerminalWindow)?.tabGroupDidChange()
        }
    }
}
