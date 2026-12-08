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
///   Dragging a tab in the native tab bar reorders the group without a
///   `windows` notification, so with the native tab bar showing (vertical tabs
///   off) the selected tab's tab buttons are watched for moves too.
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
        var needsRepair = false
        /// A tab button moved: relabel only if the group's order changed.
        var needsOrderCheck = false
        /// The order the labels were last set for.
        var labeledOrder: [ObjectIdentifier] = []
        /// Frame observers on the selected tab bar's buttons (see above).
        var buttonObservers: [NSObjectProtocol] = []
        var watchedButtons: [ObjectIdentifier] = []

        deinit {
            observations.forEach { $0.invalidate() }
            buttonObservers.forEach { NotificationCenter.default.removeObserver($0) }
        }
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
                self?.schedule(entry, relabel: true, repair: true)
            },
            tabGroup.observe(\.isTabBarVisible, options: []) { [weak self, weak entry] _, _ in
                guard let entry else { return }
                self?.schedule(entry, repair: true)
            },
            tabGroup.observe(\.selectedWindow, options: []) { [weak self, weak entry] _, _ in
                guard let entry else { return }
                self?.schedule(entry, repair: true)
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

    private func schedule(_ entry: Entry, relabel: Bool = false, repair: Bool = false, orderCheck: Bool = false) {
        if relabel { entry.needsRelabel = true }
        if repair { entry.needsRepair = true }
        if orderCheck { entry.needsOrderCheck = true }
        guard !entry.scheduled else { return }
        entry.scheduled = true
        DispatchQueue.main.async { [weak self, weak entry] in
            guard let entry else { return }
            entry.scheduled = false
            var relabel = entry.needsRelabel
            let repair = entry.needsRepair
            let orderCheck = entry.needsOrderCheck
            entry.needsRelabel = false
            entry.needsRepair = false
            entry.needsOrderCheck = false
            guard let tabGroup = entry.tabGroup else { return }
            let order = tabGroup.windows.map(ObjectIdentifier.init)
            if orderCheck, order != entry.labeledOrder { relabel = true }
            if relabel {
                TerminalController.relabelTabs(in: tabGroup)
                entry.labeledOrder = order
            }
            if repair { (tabGroup.selectedWindow as? TerminalWindow)?.tabGroupDidChange() }
            if relabel || repair { self?.watchTabButtons(entry, in: tabGroup) }
        }
    }

    /// Watches the selected tab's native tab buttons: a drag moves them (and a
    /// relabel leaves them be, so this settles). Only the one visible tab bar,
    /// and nothing while vertical tabs hide it.
    private func watchTabButtons(_ entry: Entry, in tabGroup: NSWindowTabGroup) {
        let buttons = VerticalTabsManager.shared.isEnabled || tabGroup.windows.count < 2
            ? []
            : tabGroup.selectedWindow?.tabBarView?.descendants(withClassName: "NSTabButton") ?? []
        let ids = buttons.map(ObjectIdentifier.init)
        guard ids != entry.watchedButtons else { return }
        entry.buttonObservers.forEach { NotificationCenter.default.removeObserver($0) }
        entry.watchedButtons = ids
        entry.buttonObservers = buttons.map { button in
            button.postsFrameChangedNotifications = true
            return NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: button, queue: nil
            ) { [weak self, weak entry] _ in
                // Widths change with every tab added; only a reorder matters.
                guard let entry else { return }
                self?.schedule(entry, orderCheck: true)
            }
        }
    }
}
