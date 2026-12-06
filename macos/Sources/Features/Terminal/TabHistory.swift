import AppKit
import Combine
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
///
/// A newly focused tab is pending until it stays focused for `tab-history-visit-dwell`
/// seconds (or you type into it, `tab-history-commit-on-input`), so glancing through
/// tabs doesn't record them. While pending, Back returns to the tab you glanced away from.
///
/// Each tab appears at most once, so Back never ping-pongs between two tabs.
/// Resting on a tab reached by Back, Forward or `jump(to:)` for
/// `tab-history-settle-delay` seconds promotes it to the newest entry: Back then
/// returns to the tab you came from, and every other entry keeps its place.
@MainActor
final class TabHistory: ObservableObject {
    static let shared = TabHistory(storageURL: defaultStorageURL, liveTabs: { TerminalController.all })

    static let limit = 100
    nonisolated static let defaultPromoteDelay: TimeInterval = 4
    nonisolated static let defaultVisitDwell: TimeInterval = 2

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
    private var configObserver: NSObjectProtocol?
    private static let settleDelay: TimeInterval = 1
    private var lastWritten: Data?

    /// Set while back/forward focuses a tab, so that focus isn't recorded as a new visit.
    private weak var navigating: (any TabHistoryTab)?

    /// Seconds a focused tab waits before it's recorded; `0` records at once.
    private var visitDwell: () -> TimeInterval
    /// Typing into (or scrolling) the pending tab records it at once.
    private var commitOnInput: () -> Bool
    private var commitOnScroll: () -> Bool
    /// The focused tab not yet recorded: `entries[index]` is still the tab before it.
    private weak var pendingTab: (any TabHistoryTab)?
    private var visitTimer: DispatchWorkItem?
    /// When the pending visit started, to reschedule it when the dwell changes.
    private var pendingSince: Date?

    /// Seconds of rest after a navigation before its tab is promoted; `0` never
    /// promotes. Read at each navigation, so a config reload applies to the next one.
    private var promoteDelay: () -> TimeInterval
    private var promoteTimer: DispatchWorkItem?
    /// The tab the pending promotion is for.
    private weak var promoteTab: (any TabHistoryTab)?
    /// The tab whose promotion a glance away paused: returning to it rearms it.
    private weak var pausedPromotionTab: (any TabHistoryTab)?

    /// Bumped after every change to the entries or index (prunes included), for observers.
    @Published private(set) var revision = 0

    init(
        storageURL: URL?, liveTabs: @escaping () -> [any TabHistoryTab],
        persistAllowed: @escaping () -> Bool = { true },
        promoteDelay: @escaping () -> TimeInterval = { TabHistory.defaultPromoteDelay },
        visitDwell: @escaping () -> TimeInterval = { TabHistory.defaultVisitDwell },
        commitOnInput: @escaping () -> Bool = { true },
        commitOnScroll: @escaping () -> Bool = { false }
    ) {
        self.storageURL = storageURL
        self.liveTabs = liveTabs
        self.persistAllowed = persistAllowed
        self.promoteDelay = promoteDelay
        self.visitDwell = visitDwell
        self.commitOnInput = commitOnInput
        self.commitOnScroll = commitOnScroll
    }

    /// Tabs in history order, oldest first. A closed tab reads nil until the next prune.
    var tabs: [(any TabHistoryTab)?] { entries.map(\.tab) }

    /// While a visit is pending, Back returns to the current entry, the tab you glanced away from.
    var canGoBack: Bool {
        if pendingTab != nil, index >= 0, entries[index].tab?.tabHistoryCanFocus == true { return true }
        return focusableEntry(from: index, by: -1) != nil
    }
    var canGoForward: Bool { focusableEntry(from: index, by: 1) != nil }

    /// A navigation's promotion is waiting out the delay.
    var isPromotionPending: Bool { promoteTimer != nil }

    /// A focused tab is waiting out `tab-history-visit-dwell`.
    var hasPendingVisit: Bool { pendingTab != nil }

    // MARK: Lifecycle

    /// Call after AppKit state restoration and WindowSnapshot, so restored tabs have their
    /// old surface UUIDs. Restores the saved history, then saves on every change.
    func start(_ ghostty: Ghostty.App) {
        persistAllowed = { [weak ghostty] in ghostty?.config.windowSaveState != "never" }
        promoteDelay = { [weak ghostty] in ghostty?.config.tabHistorySettleDelay ?? Self.defaultPromoteDelay }
        visitDwell = { [weak ghostty] in ghostty?.config.tabHistoryVisitDwell ?? Self.defaultVisitDwell }
        commitOnInput = { [weak ghostty] in ghostty?.config.tabHistoryCommitOnInput ?? true }
        commitOnScroll = { [weak ghostty] in ghostty?.config.tabHistoryCommitOnScroll ?? false }
        // Turning settling off drops a pending promotion, even if it's turned back on before it fires.
        configObserver = NotificationCenter.default.addObserver(
            forName: .ghosttyConfigDidChange, object: nil, queue: .main
        ) { notification in
            // The new config rides along: `ghostty.config` isn't updated yet when this posts.
            guard notification.object == nil,
                  let config = notification.userInfo?[Notification.Name.GhosttyConfigChangeKey] as? Ghostty.Config
            else { return }
            let delay = config.tabHistorySettleDelay
            let dwell = config.tabHistoryVisitDwell
            MainActor.assumeIsolated {
                TabHistory.shared.settleDelayChanged(to: delay)
                TabHistory.shared.visitDwellChanged(to: dwell)
            }
        }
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
        changed()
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
        cancelPromotion()
        pausedPromotionTab = nil
        cancelPendingVisit()
    }

    // MARK: Navigation

    /// Records a tab becoming key, once it has stayed key for the visit dwell
    /// (see `commitVisit`). Returning to the current entry's tab first drops the
    /// pending visit, so a glance leaves no trace.
    func visit(_ tab: any TabHistoryTab) {
        guard !stopped else { return }
        if navigating === tab {
            navigating = nil
            return
        }
        navigating = nil

        prune()
        if index >= 0, entries[index].tab === tab {
            // Back from a glance: rest here as if it never happened, promotion included.
            if cancelPendingVisit() || pausedPromotionTab === tab { armPromotion() }
            return
        }
        if settling {
            cancelPendingVisit()
            pausedPromotionTab = nil
            settle(on: tab)
            return
        }
        if pendingTab === tab { return }

        let dwell = visitDwell()
        guard index >= 0, dwell.isFinite, dwell > 0 else {
            cancelPendingVisit()
            commitVisit(tab)
            return
        }
        let paused = promoteTimer != nil ? promoteTab : pausedPromotionTab
        cancelPromotion()
        pausedPromotionTab = paused
        cancelPendingVisit(notify: false)
        pendingTab = tab
        pendingSince = Date()
        armVisitTimer(after: dwell)
        changed()
    }

    /// `tab` stopped being key (another tab, window or app): a glance that never
    /// dwelt isn't recorded. Coming back to it starts a new dwell.
    func resigned(_ tab: any TabHistoryTab) {
        guard !stopped, pendingTab === tab else { return }
        cancelPendingVisit()
    }

    /// The user typed, pasted or dictated into `tab`: records its pending visit now.
    func noteInput(in tab: any TabHistoryTab) {
        guard !stopped, pendingTab === tab, commitOnInput() else { return }
        commitPending()
    }

    /// The user scrolled `tab`'s terminal: records its pending visit now, if configured.
    func noteScroll(in tab: any TabHistoryTab) {
        guard !stopped, pendingTab === tab, commitOnScroll() else { return }
        commitPending()
    }

    /// A config reload set the dwell to `delay`: disabled records the pending
    /// visit now; otherwise its deadline moves, counting time already spent.
    func visitDwellChanged(to delay: TimeInterval) {
        guard !stopped, pendingTab != nil else { return }
        guard delay.isFinite, delay > 0 else {
            commitPending()
            return
        }
        let elapsed = pendingSince.map { Date().timeIntervalSince($0) } ?? 0
        armVisitTimer(after: max(0, delay - elapsed))
    }

    private func armVisitTimer(after delay: TimeInterval) {
        visitTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.commitPending() }
        }
        visitTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Drops the pending visit. Returns whether there was one.
    @discardableResult
    private func cancelPendingVisit(notify: Bool = true) -> Bool {
        visitTimer?.cancel()
        visitTimer = nil
        pendingSince = nil
        guard pendingTab != nil else { return false }
        pendingTab = nil
        if notify { changed() }
        return true
    }

    /// Records the pending tab, if it's still open and focusable.
    private func commitPending() {
        let target = pendingTab
        visitTimer?.cancel()
        visitTimer = nil
        pendingSince = nil
        pendingTab = nil
        guard !stopped, let target else { return }
        prune()
        guard liveTabs().contains(where: { $0 === target }), target.tabHistoryCanFocus,
              index < 0 || entries[index].tab !== target
        else {
            changed()
            return
        }
        commitVisit(target)
    }

    /// Drops any forward entries, like a browser, and moves the tab's earlier
    /// entry to the end, so each tab appears once.
    private func commitVisit(_ tab: any TabHistoryTab) {
        cancelPromotion()
        pausedPromotionTab = nil
        entries.removeSubrange((index + 1)...)
        entries.removeAll { $0.tab === tab }
        entries.append(Entry(tab: tab))
        if entries.count > Self.limit {
            entries.removeFirst(entries.count - Self.limit)
        }
        index = entries.count - 1
        save()
        changed()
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
        changed()
    }

    /// The entry showing `tab` closest to `index`, preferring the earlier one on a tie.
    private func nearestEntry(of tab: any TabHistoryTab) -> Int? {
        entries.indices.filter { entries[$0].tab === tab }.min { abs($0 - index) < abs($1 - index) }
    }

    /// While a visit is pending, returns to the current entry (the tab glanced
    /// away from) instead of stepping back past it.
    @discardableResult
    func back() -> Bool {
        guard !stopped else { return false }
        if pendingTab != nil {
            prune()
            if pendingTab != nil, index >= 0, entries[index].tab?.tabHistoryCanFocus == true {
                navigate(to: index)
                return true
            }
        }
        return move(by: -1)
    }

    @discardableResult
    func forward() -> Bool { move(by: 1) }

    private func move(by delta: Int) -> Bool {
        guard !stopped else { return false }
        prune()
        guard let i = focusableEntry(from: index, by: delta) else { return false }
        navigate(to: i)
        return true
    }

    /// Goes straight to entry `entryIndex` (an index into `tabs`), like that many
    /// Back or Forward presses: the entries after it stay.
    func jump(to entryIndex: Int) {
        guard !stopped, entries.indices.contains(entryIndex),
              let target = entries[entryIndex].tab else { return }
        prune()
        // The current entry is a destination only while glancing elsewhere.
        guard let i = entries.firstIndex(where: { $0.tab === target }), i != index || pendingTab != nil,
              target.tabHistoryCanFocus else { return }
        navigate(to: i)
    }

    /// The first focusable entry stepping `delta` from `start`.
    private func focusableEntry(from start: Int, by delta: Int) -> Int? {
        var i = start + delta
        while entries.indices.contains(i) {
            if let tab = entries[i].tab, tab.tabHistoryCanFocus { return i }
            i += delta
        }
        return nil
    }

    // MARK: Closing

    /// For `tab-close-focus = history`: the tab Back would reach from `closing`
    /// among `eligible` tabs (its window's), or nil to leave the pick to AppKit.
    /// Steps back from `closing`'s entry, or from the current entry when it has
    /// none (a tab that never settled), never forward.
    func closeTarget(
        for closing: any TabHistoryTab, eligible: (any TabHistoryTab) -> Bool
    ) -> (any TabHistoryTab)? {
        guard !stopped else { return nil }
        prune()
        // A pending tab's own entry is stale: it closes back to the tab it was glanced from.
        let start = closing === pendingTab
            ? index + 1
            : entries.firstIndex { $0.tab === closing } ?? (index + 1)
        var i = start - 1
        while i >= 0 {
            if let tab = entries[i].tab, tab !== closing, tab.tabHistoryCanFocus, eligible(tab) { return tab }
            i -= 1
        }
        return nil
    }

    /// Focuses `target` before `closing` closes, as Back then close would: `closing`'s
    /// entry goes now and the current entry becomes `target`'s, later entries kept.
    /// The focus isn't a new visit, so closing never records AppKit's neighbor.
    func focusBeforeClosing(_ closing: any TabHistoryTab, on target: any TabHistoryTab) {
        guard !stopped, target !== closing else { return }
        cancelPendingVisit()
        entries.removeAll { $0.tab === closing }
        prune()
        guard let i = entries.firstIndex(where: { $0.tab === target }) else { return }
        navigate(to: i)
    }

    /// Makes entry `i` current and focuses its tab, ending any pending visit. The
    /// pending tab is already key: it gets no didBecomeKey to swallow.
    private func navigate(to i: Int) {
        guard let tab = entries[i].tab else { return }
        let alreadyKey = pendingTab === tab
        cancelPendingVisit(notify: false)
        index = i
        save()
        navigating = alreadyKey ? nil : tab
        armPromotion()
        changed()
        if !alreadyKey { tab.tabHistoryFocus() }
    }

    // MARK: Promotion

    /// After a navigation landing before the newest entry, waits out the delay
    /// (restarting it if one was pending) before promoting the current tab.
    private func armPromotion() {
        cancelPromotion()
        pausedPromotionTab = nil
        let delay = promoteDelay()
        guard index >= 0, index < entries.count - 1, delay.isFinite, delay > 0 else { return }
        promoteTab = entries[index].tab
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.promote() }
        }
        promoteTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// A config reload set the delay to `delay`: disabled cancels the pending promotion.
    func settleDelayChanged(to delay: TimeInterval) {
        if !(delay.isFinite && delay > 0) {
            cancelPromotion()
            pausedPromotionTab = nil
        }
    }

    private func cancelPromotion() {
        promoteTimer?.cancel()
        promoteTimer = nil
        promoteTab = nil
    }

    /// Moves the current entry to the end, keeping every other entry in order:
    /// `[D, C, A, B]` resting on C becomes `[D, A, B, C]`, so Back returns to B.
    private func promote() {
        let target = promoteTab
        promoteTimer = nil
        promoteTab = nil
        // Settling turned off (a config reload) while this was pending.
        let delay = promoteDelay()
        guard !stopped, let target, delay.isFinite, delay > 0 else { return }
        prune()
        guard index >= 0, index < entries.count - 1, entries[index].tab === target else { return }
        entries.append(entries.remove(at: index))
        index = entries.count - 1
        save()
        changed()
    }

    // MARK: Pruning

    /// Drops closed tabs now (a tab's window closed), so observers stop showing them.
    func pruneClosedTabs() {
        guard !stopped else { return }
        prune()
    }

    /// Removes closed tabs, keeping `index` on the same entry (or the nearest earlier one).
    /// A repeated tab keeps one entry; see `compact`.
    private func prune() {
        let open = Set(liveTabs().map { ObjectIdentifier($0) })
        let before = entries.map { $0.tab.map(ObjectIdentifier.init) }
        let oldIndex = index
        (entries, index) = Self.compact(entries.map { $0.tab }, index: index) {
            open.contains(ObjectIdentifier($0))
        }
        if promoteTimer != nil, index >= entries.count - 1 { cancelPromotion() }
        if let pendingTab, !open.contains(ObjectIdentifier(pendingTab)) {
            cancelPendingVisit()
        } else if pendingTab == nil, visitTimer != nil {
            cancelPendingVisit()
        }
        if index != oldIndex || entries.map({ $0.tab.map(ObjectIdentifier.init) }) != before { changed() }
    }

    /// Keeps tabs passing `keep` and maps `index` to its entry or the nearest earlier
    /// survivor (else the first, or -1 when empty). A tab left in several entries
    /// (a history saved before entries were unique) keeps one: the current entry,
    /// else its nearest forward entry, else its most recent back entry.
    private static func compact(
        _ tabs: [(any TabHistoryTab)?], index: Int, keep: (any TabHistoryTab) -> Bool
    ) -> ([Entry], Int) {
        let (kept, newIndex) = unique(tabs, index: index, id: { ObjectIdentifier($0) }, keep: keep)
        return (kept.map { Entry(tab: $0) }, newIndex)
    }

    /// `compact` over any IDs, for tests.
    static func unique<T>(
        _ items: [T?], index: Int, id: (T) -> ObjectIdentifier, keep: (T) -> Bool = { _ in true }
    ) -> ([T], Int) {
        var survivors: [T] = []
        var newIndex = -1
        for (i, item) in items.enumerated() {
            guard let item, keep(item) else { continue }
            survivors.append(item)
            if i <= index { newIndex = survivors.count - 1 }
        }
        // No current entry (a corrupt save): the newest one is current.
        if newIndex < 0, !survivors.isEmpty { newIndex = index >= 0 ? 0 : survivors.count - 1 }
        guard newIndex >= 0 else { return ([], -1) }

        var seen: Set<ObjectIdentifier> = [id(survivors[newIndex])]
        let forward = survivors[(newIndex + 1)...].filter { seen.insert(id($0)).inserted }
        let back = survivors[..<newIndex].reversed().filter { seen.insert(id($0)).inserted }
        return (Array(back.reversed()) + [survivors[newIndex]] + forward, back.count)
    }

    private func changed() { revision &+= 1 }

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
        var (kept, newIndex) = Self.compact(tabs, index: clamped) { _ in true }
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
