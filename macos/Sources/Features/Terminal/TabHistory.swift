import AppKit
import OSLog

/// A tab as `TabHistory` sees it. `TerminalController` in the app; fakes in tests.
@MainActor
protocol TabHistoryTab: AnyObject {
    /// Stable surface UUIDs of the tab's panes, which survive a restart via state restoration.
    var tabHistorySurfaceIDs: [String] { get }
    var tabHistoryCanFocus: Bool { get }
    /// Makes the tab key. Its didBecomeKey visit is swallowed as navigation.
    func tabHistoryFocus()
}

extension TerminalController: TabHistoryTab {
    var tabHistorySurfaceIDs: [String] { surfaceTree.map { $0.id.uuidString } }
    var tabHistoryCanFocus: Bool { window != nil }
    func tabHistoryFocus() { window?.makeKeyAndOrderFront(nil) }
}

/// App-wide back/forward history of focused terminal tabs (each tab is a window).
/// Spans windows, so going back can return to a tab in another window. Saved to
/// tab-history.json as each tab's surface UUIDs, so it survives a restart.
@MainActor
final class TabHistory {
    static let shared = TabHistory(storageURL: defaultStorageURL, liveTabs: { TerminalController.all })

    static let limit = 100

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.mitchellh.ghostty",
        category: "TabHistory")

    /// Debug builds share the release bundle's Application Support folder; leave Phil's history alone.
    private static var defaultStorageURL: URL? {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["GHOSTTY_TAB_HISTORY"] == "1" else { return nil }
        #endif
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier else { return nil }
        return dir.appendingPathComponent(bundleID).appendingPathComponent("tab-history.json")
    }

    struct Saved: Codable, Equatable {
        struct Entry: Codable, Equatable { var surfaces: [String] }
        var version = 1
        var index: Int
        var entries: [Entry]
    }

    private struct Entry {
        weak var tab: (any TabHistoryTab)?
    }

    private let storageURL: URL?
    /// window-save-state allows saving. Read at each save, so a config reload applies.
    private var persistAllowed: () -> Bool = { true }
    private let liveTabs: () -> [any TabHistoryTab]

    private var entries: [Entry] = []
    private(set) var index = -1

    /// Saving starts once `start` has restored, and ends at `stop`.
    private var saving = false
    /// After `stop`, quit teardown can't change (or save) the history.
    private var stopped = false
    /// Until the first key or mouse press after `start` (at most `settleDelay`), focus changes
    /// come from restoration (AppKit, or WindowSnapshot recreating tabs), not the user: they
    /// move to the tab's entry instead of cutting history.
    private var settling = false
    private var inputMonitor: Any?
    private static let settleDelay: TimeInterval = 1
    private var lastWritten: Data?

    /// Set while back/forward focuses a tab, so that focus isn't recorded as a new visit.
    private var navigating: (any TabHistoryTab)?

    init(
        storageURL: URL?, liveTabs: @escaping () -> [any TabHistoryTab],
        persistAllowed: @escaping () -> Bool = { true }
    ) {
        self.storageURL = storageURL
        self.liveTabs = liveTabs
        self.persistAllowed = persistAllowed
    }

    /// Tabs in history order, for tests.
    var tabs: [(any TabHistoryTab)?] { entries.map(\.tab) }

    // MARK: Lifecycle

    /// Call after AppKit state restoration and WindowSnapshot, so restored tabs have their
    /// old surface UUIDs. Restores the saved history, then saves on every change.
    func start(_ ghostty: Ghostty.App) {
        persistAllowed = { [weak ghostty] in ghostty?.config.windowSaveState != "never" }
        start(focused: NSApp.keyWindow?.windowController as? TerminalController)
        guard settling else { return }
        // Local monitors run before the event is dispatched, so a Cmd+1 or tab click ends
        // settling before its own focus change arrives.
        inputMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { event in
            MainActor.assumeIsolated { TabHistory.shared.finishSettling() }
            return event
        }
    }

    /// `focused` is the tab already key, whose didBecomeKey came before we were listening.
    func start(focused: (any TabHistoryTab)?) {
        guard storageURL != nil, !stopped else { return }
        if persistAllowed() { restore() }
        saving = true
        settling = true
        if let focused { visit(focused) }
        save()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay) { [weak self] in
            self?.finishSettling()
        }
    }

    func finishSettling() {
        settling = false
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
    }

    /// Saves while every window is still open (the quit may still be cancelled).
    func willQuit() {
        guard saving else { return }
        prune()
        save()
    }

    /// Freezes the history, so windows torn down while quitting don't rewrite it.
    func stop() {
        stopped = true
        saving = false
    }

    // MARK: Navigation

    /// Records a tab becoming key. Drops any forward entries, like a browser.
    func visit(_ tab: any TabHistoryTab) {
        guard !stopped else { return }
        if navigating === tab {
            navigating = nil
            return
        }
        navigating = nil

        prune()
        if index >= 0, entries[index].tab === tab { return }
        if settling {
            settle(on: tab)
            return
        }

        entries.removeSubrange((index + 1)...)
        entries.append(Entry(tab: tab))
        if entries.count > Self.limit {
            entries.removeFirst(entries.count - Self.limit)
        }
        index = entries.count - 1
        save()
    }

    /// Moves to `tab`'s entry, or adds it after the current one, keeping later entries.
    private func settle(on tab: any TabHistoryTab) {
        if let i = nearestEntry(of: tab) {
            index = i
        } else {
            index += 1
            entries.insert(Entry(tab: tab), at: index)
            if entries.count > Self.limit {
                let drop = entries.count - Self.limit
                entries.removeFirst(drop)
                index = max(index - drop, 0)
            }
        }
        save()
    }

    /// The entry showing `tab` closest to `index`, preferring the earlier one on a tie.
    private func nearestEntry(of tab: any TabHistoryTab) -> Int? {
        entries.indices.filter { entries[$0].tab === tab }.min { abs($0 - index) < abs($1 - index) }
    }

    func back() { move(by: -1) }
    func forward() { move(by: 1) }

    private func move(by delta: Int) {
        guard !stopped else { return }
        prune()
        var i = index + delta
        while entries.indices.contains(i) {
            if let tab = entries[i].tab, tab.tabHistoryCanFocus {
                index = i
                save()
                navigating = tab
                tab.tabHistoryFocus()
                return
            }
            i += delta
        }
    }

    /// Removes closed tabs, keeping `index` on the same entry (or the nearest earlier one).
    /// Neighbors left showing the same tab merge, so a step always changes tabs.
    private func prune() {
        let open = Set(liveTabs().map { ObjectIdentifier($0) })
        (entries, index) = Self.compact(entries.map { $0.tab }, index: index) {
            $0.map { open.contains(ObjectIdentifier($0)) } ?? false
        }
    }

    /// Keeps tabs passing `keep`, merging neighbors that are the same tab, and maps `index`
    /// to its entry or the nearest earlier survivor (else the first, or -1 when empty).
    private static func compact(
        _ tabs: [(any TabHistoryTab)?], index: Int, keep: ((any TabHistoryTab)?) -> Bool
    ) -> ([Entry], Int) {
        var kept: [Entry] = []
        var newIndex = -1
        for (i, tab) in tabs.enumerated() {
            guard let tab, keep(tab) else { continue }
            if kept.last?.tab !== tab { kept.append(Entry(tab: tab)) }
            if i <= index { newIndex = kept.count - 1 }
        }
        if newIndex < 0, !kept.isEmpty, index >= 0 { newIndex = 0 }
        return (kept, newIndex)
    }

    // MARK: Persistence

    private func save() {
        guard saving, let storageURL, persistAllowed() else { return }
        let saved = Saved(index: index, entries: entries.map {
            Saved.Entry(surfaces: $0.tab?.tabHistorySurfaceIDs ?? [])
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(saved), data != lastWritten else { return }
        do {
            try FileManager.default.createDirectory(
                at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: storageURL, options: .atomic)
            lastWritten = data
        } catch {
            Self.logger.error("tab history save failed: \(error, privacy: .public)")
        }
    }

    /// Replaces the history with the saved one, matched to live tabs by surface UUID.
    private func restore() {
        guard let storageURL, FileManager.default.fileExists(atPath: storageURL.path) else { return }
        let saved: Saved
        let data: Data
        do {
            data = try Data(contentsOf: storageURL)
            saved = try JSONDecoder().decode(Saved.self, from: data)
        } catch {
            Self.logger.error("tab history unreadable; starting empty: \(error, privacy: .public)")
            return
        }
        guard saved.version == 1 else {
            Self.logger.error("tab history version \(saved.version, privacy: .public) unsupported; starting empty")
            return
        }
        // An unchanged history then isn't rewritten at launch.
        lastWritten = data

        var live: [String: any TabHistoryTab] = [:]
        for tab in liveTabs() {
            for id in tab.tabHistorySurfaceIDs where live[id] == nil { live[id] = tab }
        }
        let tabs = saved.entries.map { $0.surfaces.lazy.compactMap { live[$0] }.first }
        let clamped = min(saved.index, saved.entries.count - 1)
        var (kept, newIndex) = Self.compact(tabs, index: clamped) { $0 != nil }
        if kept.count > Self.limit {
            let drop = kept.count - Self.limit
            kept.removeFirst(drop)
            newIndex = max(newIndex - drop, 0)
        }
        entries = kept
        index = kept.isEmpty ? -1 : newIndex
        Self.logger.notice(
            "restored \(kept.count, privacy: .public) of \(saved.entries.count, privacy: .public) history entries")
    }
}
