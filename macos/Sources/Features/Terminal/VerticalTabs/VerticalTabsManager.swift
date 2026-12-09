import AppKit
import Combine
import GhosttyKit
import SwiftUI

/// Hosts the vertical tab sidebar.
///
/// `NSWindowTabGroup` stays the tab model: every tab is still a `TerminalWindow`,
/// so tab history, goto/move tab, AppleScript and splits keep working. In vertical
/// mode the native tab bar accessory is hidden and every terminal container gets the
/// same leading inset, so switching tabs never resizes a PTY. Each tab group owns one
/// live sidebar, which moves into whichever window of the group is selected.
final class VerticalTabsManager: NSObject {
    static let shared = VerticalTabsManager()

    let settings = VerticalTabsSettings.shared

    private var hosts: [ObjectIdentifier: VerticalTabsGroupHost] = [:]
    private var trackers: [ObjectIdentifier: WindowTracker] = [:]
    private var observers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var ageTimer: Timer?
    private var historyCancellable: AnyCancellable?
    private var historyRefreshScheduled = false
    private var groupsCancellable: AnyCancellable?
    private var started = false
    /// Set once the app is quitting: closing windows then mustn't dissolve groups.
    private(set) var isTerminating = false
    /// Surface keys seen on a live tab since launch; see `GroupKeyContext.seen`.
    private var seenGroupKeys = Set<String>()
    /// Live surface keys at the last check, and when keys stopped being live.
    private var liveGroupKeys = Set<String>()
    private var goneGroupKeys: [String: Date] = [:]
    /// Each split's own title activity, platform and directory, by surface;
    /// kept here (not per window) so they follow a split to another tab.
    private var surfaceTracks: [UUID: VerticalTabsSurfaceTrack] = [:]
    /// A split picked in a sidebar, until it has focus; see `Agent.Pick`.
    private var pick: VerticalTabs.Agent.Pick?
    /// Bumped by every tab/split jump: a newer one cancels an older one's
    /// wait for an unzoomed split to attach.
    private var focusGeneration = 0
    /// `next_unread_tab`'s last ring and the jump in flight, so a burst of
    /// presses walks on from where the last one went before focus lands.
    private var unreadRing: [VerticalTabs.InboxTarget] = []
    private var unreadJump: (target: VerticalTabs.InboxTarget, at: Date)?
    private static let unreadJumpSettle: TimeInterval = 1
    /// The sidebar a previous/next scrub is running in; later steps, the
    /// commit and the cancel all go to it, whichever window is main by then.
    private(set) weak var scrubHost: VerticalTabsGroupHost?

    /// How long a closed tab's group membership waits for an undo.
    private var groupUndoGrace: TimeInterval {
        let timeout = (NSApp.delegate as? AppDelegate)?.ghostty.config.undoTimeout ?? .seconds(5)
        return max(5, Double(timeout.components.seconds)) + 5
    }

    // MARK: agentd state

    /// What `agentd` last reported; empty while it isn't running.
    private(set) var agentSnapshot = VerticalTabs.Agent.Snapshot()
    private var agentClient: VerticalTabsAgentClient?
    /// Each sidebar's grouped sessions; the client gets them merged, so one
    /// window's report never replaces another's.
    private var tabGroupReports: [ObjectIdentifier: [String: VerticalTabs.Agent.TabGroup]] = [:]
    /// A one-shot refresh for when an active turn's elapsed age next changes.
    private var agentTickTimer: Timer?
    /// The visibly focused split, and since when; see `evaluateAck`.
    private var ackFocus: VerticalTabs.Agent.Focus?
    /// The window holding `ackFocus`; leaving it ends that visit's dwell.
    private weak var ackFocusWindow: TerminalWindow?
    /// Acks sent per reply (`ackToken`), so refreshes never resend early.
    private var ackSent: [String: VerticalTabs.Agent.AckAttempt] = [:]
    private var ackTimer: Timer?
    /// Replies acked but not yet confirmed read by agentd, and when; rows
    /// show them read meanwhile. An ack agentd never confirms (failed saves,
    /// retries exhausted) shows unread again after `optimisticReadTTL`.
    private var optimisticReads: [String: Date] = [:]
    /// Redraws when the earliest unconfirmed read expires.
    private var optimisticExpiryTimer: Timer?
    private static let optimisticReadTTL: TimeInterval =
        VerticalTabs.Agent.ackRetryAfter * Double(VerticalTabs.Agent.ackMaxAttempts) + 5

    /// `agentSnapshot` as rows show it: with optimistic reads applied.
    var displayedAgentSnapshot: VerticalTabs.Agent.Snapshot {
        let now = Date()
        let live = optimisticReads.filter { now.timeIntervalSince($0.value) < Self.optimisticReadTTL }
        return agentSnapshot.markingRead(Set(live.keys))
    }

    var isEnabled: Bool { settings.enabled }

    /// How long a tab reached by previous/next must stay selected before its
    /// reply acks, and before leaving it stamps its idle age.
    private var recentsDwell: TimeInterval { settings.config.recentsDwell }

    /// The leading inset a terminal container should use right now. Windows that
    /// can't tab (hidden titlebar) never get a sidebar, so they get no gutter.
    func leadingInset(for window: NSWindow) -> CGFloat {
        isEnabled && window.tabbingMode != .disallowed ? settings.width : 0
    }

    // MARK: Lifecycle

    /// Call once at launch, after the main menu loads.
    func start() {
        guard !started else { return }
        started = true

        installMenuItems()

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main
        ) { [weak self] n in
            guard let window = n.object as? TerminalWindow else { return }
            self?.windowDidBecomeMain(window)
        })
        observers.append(center.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.isTerminating = true
        })
        observers.append(center.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] n in
            guard let window = n.object as? TerminalWindow else { return }
            self?.trackers[ObjectIdentifier(window)] = nil
            DispatchQueue.main.async { self?.refreshAll() }
        })
        // Restored or background windows may never become main; give their
        // groups a sidebar once they finish loading.
        // Only that window's group, and only if nothing tracks it by then (a
        // new tab becomes main, and has a sidebar, well before).
        observers.append(center.addObserver(
            forName: TerminalWindow.terminalDidAwake, object: nil, queue: .main
        ) { [weak self] n in
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak window = n.object as? TerminalWindow] in
                guard let self, let window else { return }
                self.refreshIfUntracked(window)
            }
        })

        // A sibling tab doesn't lay out at the new size until it's selected, so
        // its PTY resize (and the agent's full redraw) would land on screen.
        observers.append(center.addObserver(
            forName: NSWindow.didEndLiveResizeNotification, object: nil, queue: .main
        ) { [weak self] n in
            guard let window = n.object as? TerminalWindow else { return }
            self?.syncSiblingFrames(of: window)
        })

        // A ring is its split's activity (a split hidden by zoom rings too).
        observers.append(center.addObserver(
            forName: .ghosttyBellDidRing, object: nil, queue: .main
        ) { [weak self] n in
            guard let surface = n.object as? Ghostty.SurfaceView else { return }
            self?.surfaceTracks[surface.id]?.lastBell = Date()
        })

        // `vertical-tabs-*` keys live-reload with the rest of the config.
        observers.append(center.addObserver(
            forName: .ghosttyConfigDidChange, object: nil, queue: .main
        ) { [weak self] n in
            // Surface-scoped changes carry an object; only the app config counts.
            guard n.object == nil,
                  let config = n.userInfo?[Notification.Name.GhosttyConfigChangeKey] as? Ghostty.Config
            else { return }
            self?.applyConfig(config)
        })
        if let config = (NSApp.delegate as? AppDelegate)?.ghostty.config { applyConfig(config) }

        // `project-icons.toml` live-reloads on its own (it isn't Ghostty config).
        VerticalTabsProjectIconStore.shared.onChange = { [weak self] in self?.refreshAll() }
        VerticalTabsProjectIconStore.shared.start()

        // Another app took over mid-scrub: drop it where it is. Switching
        // now would order a window front over that app.
        observers.append(center.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.cancelScrub()
        })
        // Another window (another group, a panel) took over: the scrub is
        // dropped, never landed later over it.
        observers.append(center.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] n in
            guard let self, let host = scrubHost, let window = n.object as? NSWindow else { return }
            if window.tabGroup == nil || window.tabGroup !== host.tabGroup { cancelScrub() }
        })

        // Acknowledging a reply needs to know which split is visibly focused.
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                if let window = n.object as? NSWindow, self?.isReordering(window) == true { return }
                self?.evaluateAck()
            })
        }

        // `ghostty-test-mirror` rewrites our prefs while we run, then posts this.
        distributedObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: Self.reloadPrefsNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.reloadPrefs()
        })

        // Every sidebar's History drawer follows `TabHistory`.
        historyCancellable = MainActor.assumeIsolated {
            TabHistory.shared.$revision.dropFirst()
                .sink { [weak self] _ in self?.scheduleHistoryRefresh() }
        }

        // A group renamed in one window renames it in every window's report.
        // `$groups` fires before the change lands, so read it after.
        groupsCancellable = settings.$groups.dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.sendTabGroups() } }

        if isEnabled { applyEnabled() }
    }

    private func applyConfig(_ config: Ghostty.Config) {
        let previousWidth = settings.width
        let previous = settings.config
        settings.applyConfig(.init(config))
        guard isEnabled else { return }
        if settings.width != previousWidth {
            applyWidth()
        } else if previous.groupByProject != settings.config.groupByProject
                    || previous.largeProjectIcons != settings.config.largeProjectIcons
                    || previous.showSplits != settings.config.showSplits {
            // Rows, sections and the native order all follow these.
            refreshAll()
        }
    }

    /// Posted (distributed) by tools that write our `VerticalTabs*` defaults.
    static let reloadPrefsNotification = Notification.Name(
        "\(Bundle.main.bundleIdentifier ?? "io.phillip.ghostty-phil").vertical-tabs.reload-prefs")

    func reloadPrefs() {
        settings.reloadFromDefaults()
        applyEnabled()
    }

    func toggle() {
        settings.enabled.toggle()
        applyEnabled()
    }

    private func applyEnabled() {
        for window in terminalWindows {
            window.terminalViewContainerForVerticalTabs?.leadingInset = leadingInset(for: window)
            syncTabBar(of: window)
            // The native tabs' accessories (color, shortcut, zoom) only exist
            // while the native tab bar can show.
            window.syncTabAccessoryView()
        }
        if !isEnabled {
            // Shortcut labels aren't kept up to date while vertical tabs are on.
            TerminalController.relabelAllTabGroups()
        }
        layOutBackgroundTabs()

        if isEnabled {
            ageTimer?.invalidate()
            let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.refreshAll() }
            timer.tolerance = 10
            RunLoop.main.add(timer, forMode: .common)
            ageTimer = timer
            startAgentClient()
            refreshAll()
        } else {
            ageTimer?.invalidate()
            ageTimer = nil
            stopAgentClient()
            // A rename field may have focus; the terminal gets it back.
            // Other controls (a Find field) keep theirs.
            let sidebarFocused = terminalWindows.filter { window in
                hosts.values.contains { $0.contains(window.firstResponder) }
            }
            hosts.values.forEach { $0.tearDown() }
            hosts = [:]
            trackers.values.forEach { $0.removeBackdrop() }
            trackers = [:]
            for window in sidebarFocused {
                if let surface = window.terminalController?.focusedSurface {
                    window.makeFirstResponder(surface)
                }
            }
        }
    }

    // MARK: Hooks called from terminal windows

    func sidebarHasFocus(in window: TerminalWindow) -> Bool {
        guard let tabGroup = window.tabGroup else { return false }
        return hosts[ObjectIdentifier(tabGroup)]?.contains(window.firstResponder) ?? false
    }

    @MainActor func dismissHistoryPeek(for event: NSEvent) -> Bool {
        guard HistoryPeekMonitor.isPlainEscape(event),
              let window = event.window as? TerminalWindow, let tabGroup = window.tabGroup,
              tabGroup.selectedWindow === window else { return false }
        return hosts[ObjectIdentifier(tabGroup)]?.store.dismissHistoryPeek() ?? false
    }

    /// Hides or restores AppKit's native tab bar accessory for this window.
    func syncTabBar(of window: TerminalWindow) {
        for controller in window.titlebarAccessoryViewControllers where window.isTabBar(controller) {
            if controller.isHidden != isEnabled { controller.isHidden = isEnabled }
        }
    }

    /// Selects a goto_tab target in vertical mode: numbers address Pinned then
    /// Open; previous/next step through the sidebar's rows.
    /// Returns false when vertical tabs don't handle it (native order applies).
    func select(_ shortcut: VerticalTabs.Shortcut, in tabGroup: NSWindowTabGroup) -> Bool {
        guard isEnabled else { return false }
        if shortcut == .previous || shortcut == .next {
            // A held keybind's repeats scrub, like the nav socket's `repeat`.
            let event = NSApp.currentEvent
            let held = event?.type == .keyDown && event?.isARepeat == true
            return step(shortcut, kind: held ? .hold : .tap, in: tabGroup, at: Self.inputTime())
        }
        // A number picks outright: any scrub is dropped, not landed.
        cancelScrub()
        let host = host(for: tabGroup)
        host.refresh()
        guard let target = host.window(for: shortcut) else { return false }
        let id = ObjectIdentifier(target)
        if let target = target as? TerminalWindow { markExplicitSelection(target) }
        host.expandGroup(of: id)
        target.makeKeyAndOrderFront(nil)
        // Cmd+N to the tab already selected changes no focus to trigger it.
        evaluateAck()
        return true
    }

    /// When the input behind the current command happened: its key event's
    /// time when that's what's being handled, else now. A stale event (an
    /// AX menu press handled long after the last key) doesn't count.
    private static func inputTime() -> TimeInterval {
        let now = ProcessInfo.processInfo.systemUptime
        if let event = NSApp.currentEvent, event.type == .keyDown, now - event.timestamp < 0.25 {
            return event.timestamp
        }
        return now
    }

    /// A previous/next step (menu, keybind, or the nav socket). A lone tap
    /// switches now; a held key's repeats, or taps in quick succession,
    /// scrub: only the highlight moves until the commit. Returns false when
    /// vertical tabs don't handle it (native order applies).
    func step(
        _ shortcut: VerticalTabs.Shortcut, kind: VerticalTabs.StepKind, in tabGroup: NSWindowTabGroup,
        at input: TimeInterval
    ) -> Bool {
        guard isEnabled else { return false }
        // A scrub belongs to the group it started in; a step for another
        // (another window became main) lands that one first.
        if let other = scrubHost, other.tabGroup !== tabGroup { commitScrub(other) }
        let host = host(for: tabGroup)
        switch host.step(shortcut, kind: kind, at: input) {
        case nil:
            return false
        case .highlight?:
            scrubHost = host
        case .switchNow(let id)?:
            guard let target = host.window(id) else { return false }
            switchDirectionally(to: target, in: host)
            host.stepEnded()
        }
        return true
    }

    /// Selects a previous/next target: its reply waits out the dwell.
    private func switchDirectionally(to target: TerminalWindow, in host: VerticalTabsGroupHost) {
        let id = ObjectIdentifier(target)
        // Marked before the switch: `windowDidBecomeMain` may run inside it.
        host.directionalTarget = id
        target.makeKeyAndOrderFront(nil)
        // A refused switch (or one notifying later) must not mark a later one.
        DispatchQueue.main.async { [weak host] in
            if host?.directionalTarget == id { host?.directionalTarget = nil }
        }
    }

    /// Lands a scrub on the tab it settled on (one switch, so the tabs it
    /// passed are never visited or acked). `host` defaults to the scrubbing one.
    func commitScrub(_ host: VerticalTabsGroupHost? = nil) {
        guard let host = host ?? scrubHost else { return }
        if scrubHost === host { scrubHost = nil }
        guard let target = host.finishScrub() else { return }
        switchDirectionally(to: target, in: host)
        // AppKit refused: the highlight goes back to what's selected.
        if target.tabGroup?.selectedWindow !== target { host.refresh() }
        host.stepEnded()
    }

    /// Drops a scrub without switching: an explicit pick replaced it, or the app went inactive.
    func cancelScrub() {
        guard let host = scrubHost else { return }
        scrubHost = nil
        host.cancelScrub()
    }

    /// A key typed mid-scrub lands the scrub first, so it reaches the
    /// terminal being landed on, not the one being left. Returns the event
    /// to dispatch (readdressed to the landing window). Modifier-only
    /// changes aren't key downs; previous/next chords keep scrubbing.
    @MainActor func commitScrub(before event: NSEvent) -> NSEvent {
        guard let host = scrubHost, event.type == .keyDown else { return event }
        switch keyRole(event) {
        case .step:
            return event
        case .pick:
            // Outright navigation (Cmd+N, History Back, a new tab) replaces the
            // scrub: it's dropped, not visited first.
            cancelScrub()
            return event
        case .other:
            break
        }
        // A key for another window (a panel, another group) isn't the scrub's.
        guard let window = event.window, window.tabGroup != nil, window.tabGroup === host.tabGroup else {
            cancelScrub()
            return event
        }
        commitScrub()
        guard let key = NSApp.keyWindow, event.window !== key else { return event }
        return NSEvent.keyEvent(
            with: event.type, location: event.locationInWindow, modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: key.windowNumber, context: nil,
            characters: event.characters ?? "", charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
    }

    private enum KeyRole {
        /// previous/next: the scrub goes on.
        case step
        /// Outright navigation: goto_tab, History Back/Forward, a new tab, ...
        case pick
        case other
    }

    private static let stepActions: Set<String> = ["next_tab", "previous_tab"]
    /// Actions that pick a tab (or window) themselves, whatever their parameter.
    private static let pickActions: Set<String> = [
        "goto_tab", "last_tab", "next_unread_tab", "tab_history_back", "tab_history_forward",
        "goto_window", "toggle_tab_overview", "new_tab", "new_window",
    ]

    /// What a key does to a scrub, classified by the action it's bound to before
    /// it's dispatched: a previous/next step (a Ghostty binding, or Window › Show
    /// Previous/Next Tab's equivalent), outright navigation, or anything else.
    @MainActor private func keyRole(_ event: NSEvent) -> KeyRole {
        if let surface = (NSApp.keyWindow as? TerminalWindow)?.terminalController?.focusedSurface?.surfaceModel {
            var key = event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
            let action = (event.characters ?? "").withCString { text in
                key.text = text
                return surface.keyBindingActionName(key)
            }
            if let action, Self.stepActions.contains(action) { return .step }
            if let action, Self.pickActions.contains(action) { return .pick }
        }
        return isMenuNavigationKey(event) ? .step : .other
    }

    /// Window › Show Previous/Next Tab's key equivalent.
    private func isMenuNavigationKey(_ event: NSEvent) -> Bool {
        let actions: Set<Selector> = [#selector(NSWindow.selectNextTab(_:)), #selector(NSWindow.selectPreviousTab(_:))]
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        func matches(_ menu: NSMenu?) -> Bool {
            menu?.items.contains { item in
                if let action = item.action, actions.contains(action), !item.keyEquivalent.isEmpty,
                   item.keyEquivalent.lowercased() == chars,
                   item.keyEquivalentModifierMask.intersection([.command, .option, .control, .shift]) == mods {
                    return true
                }
                return matches(item.submenu)
            } ?? false
        }
        return matches(NSApp.mainMenu)
    }

    /// `move_tab` under Group by Project: the tab steps within its project.
    /// Returns false when the native move applies.
    func moveTab(_ window: NSWindow, by amount: Int) -> Bool {
        guard isEnabled, let tabGroup = window.tabGroup else { return false }
        return host(for: tabGroup).moveTab(ObjectIdentifier(window), by: amount)
    }

    /// Shows a tab picked outright from elsewhere (AppleScript `select tab`):
    /// a collapsed group holding it expands, even if it was already selected.
    func reveal(_ window: NSWindow) {
        guard isEnabled, let tabGroup = window.tabGroup else { return }
        let host = host(for: tabGroup)
        host.refresh()
        host.expandGroup(of: ObjectIdentifier(window))
    }

    /// The user picked this tab outright (sidebar click, Cmd+1…9): its
    /// reply acks without the dwell, even if a walk landed on it before.
    /// A picked split acks only once it has focus, never the split before it.
    func markExplicitSelection(_ window: TerminalWindow, surface: Ghostty.SurfaceView? = nil) {
        let track = tracker(for: window)
        track.noteExplicitPick()
        track.enteredDirectionally = false
        pick = surface.map { .init(window: ObjectIdentifier(window), surfaceID: $0.id, since: Date()) }
    }

    /// A step (`next_unread_tab`) landed here: its reply waits out the
    /// dwell, even when the tab is already selected in its own window (no
    /// `windowDidBecomeMain` arrival marks it then). A picked split holds
    /// off the split it replaces while an unzoom settles.
    func markDirectionalSelection(_ window: TerminalWindow, surface: Ghostty.SurfaceView? = nil) {
        tracker(for: window).enteredDirectionally = true
        pick = surface.map { .init(window: ObjectIdentifier(window), surfaceID: $0.id, since: Date()) }
    }

    func beginFocusJump() -> Int {
        focusGeneration += 1
        return focusGeneration
    }

    func isCurrentFocusJump(_ generation: Int) -> Bool { generation == focusGeneration }

    /// A tab no sidebar shows: italic when its focused split's terminal title
    /// is `ag`'s placeholder (that split's title is `window.title`), never
    /// for a rename (a split's own rename clears its flag) or a fallback title.
    private static func isPlaceholderTitle(_ window: TerminalWindow, parsed: VerticalTabs.ParsedTitle) -> Bool {
        guard !parsed.text.isEmpty, let controller = window.terminalController,
              (controller.titleOverride ?? "").isEmpty else { return false }
        return controller.focusedSurface?.isPlaceholderTitle ?? false
    }

    // MARK: Splits

    /// A split's track if one exists; never makes one.
    func existingSurfaceTrack(_ id: UUID) -> VerticalTabsSurfaceTrack? { surfaceTracks[id] }

    /// A split's track, made (and its title watched) on first sight.
    func surfaceTrack(for surface: Ghostty.SurfaceView) -> VerticalTabsSurfaceTrack {
        if let track = surfaceTracks[surface.id], track.surface === surface { return track }
        let track = VerticalTabsSurfaceTrack(surface: surface, title: MainActor.assumeIsolated { surface.title })
        let id = surface.id
        // Only changes after now: subscribing (at launch, or a new split) isn't activity.
        // The placeholder flag counts too, so a style-only change still redraws.
        track.titleCancellable = MainActor.assumeIsolated {
            VerticalTabs.surfaceTitleChanges(title: surface.$title, isPlaceholder: surface.$isPlaceholderTitle)
        }
            .sink { [weak self] title in self?.surfaceTitleDidChange(id, to: title) }
        surfaceTracks[id] = track
        return track
    }

    private func surfaceTitleDidChange(_ id: UUID, to title: VerticalTabs.TerminalTitle) {
        guard isEnabled, let track = surfaceTracks[id] else { return }
        track.noteTitle(title.text, isPlaceholder: title.isPlaceholder)
        // An unfocused split's title never reaches its window's title.
        if let group = track.surface?.window?.tabGroup, let host = hosts[ObjectIdentifier(group)] {
            host.scheduleRefresh()
        } else {
            hosts.values.forEach { $0.scheduleRefresh() }
        }
    }

    /// Follows a tab's splits: rows appear, go, zoom and resize with them.
    /// A divider drag only resizes, so it subscribes nothing new.
    func watchSplits(of controller: BaseTerminalController, tracker: WindowTracker) {
        guard tracker.watchedController !== controller else { return }
        tracker.watchedController = controller
        tracker.treeShape = .init(controller.surfaceTree)
        controller.surfaceTree.forEach { _ = surfaceTrack(for: $0) }
        tracker.treeCancellable = controller.$surfaceTree
            .dropFirst()
            .sink { [weak self, weak tracker, weak controller] tree in
                // `@Published` fires before the change lands: `tree` is the new one.
                guard let self, let tracker else { return }
                tree.forEach { _ = self.surfaceTrack(for: $0) }
                let shape = WindowTracker.TreeShape(tree)
                let reshaped = shape != tracker.treeShape
                tracker.treeShape = shape
                guard let group = controller?.window?.tabGroup, let host = self.hosts[ObjectIdentifier(group)] else {
                    return
                }
                // Splits added, closed or zoomed show now; a resize can wait.
                if reshaped {
                    DispatchQueue.main.async { [weak host] in host?.refresh() }
                } else {
                    host.scheduleRefresh()
                }
            }
    }

    /// Forgets splits that closed (or sit only in an undo stack).
    private func pruneSurfaceTracks() {
        let live = Set(terminalWindows.flatMap { $0.terminalController.map { Array($0.surfaceTree).map(\.id) } ?? [] })
        surfaceTracks = surfaceTracks.filter { $0.value.surface != nil && live.contains($0.key) }
    }

    /// A split's working directory changed (OSC 7): its row's folder, icon
    /// and project group follow now, not on the age timer.
    func pwdDidChange(_ surface: Ghostty.SurfaceView) {
        guard isEnabled else { return }
        if let group = surface.window?.tabGroup, let host = hosts[ObjectIdentifier(group)] {
            host.scheduleRefresh()
        } else {
            // A split hidden by zoom has no window: any sidebar may show it.
            hosts.values.forEach { $0.scheduleRefresh() }
        }
    }

    // MARK: Windows

    private var terminalWindows: [TerminalWindow] {
        NSApp.windows.compactMap { $0 as? TerminalWindow }
    }

    /// Whether `window`'s tab group is being reordered by its sidebar: its
    /// windows become main or key only as they move, which is no visit.
    func isReordering(_ window: NSWindow) -> Bool {
        guard let group = window.tabGroup else { return false }
        return hosts[ObjectIdentifier(group)]?.isReordering ?? false
    }

    private func windowDidBecomeMain(_ window: TerminalWindow) {
        guard isEnabled, window.tabbingMode != .disallowed, let tabGroup = window.tabGroup else { return }
        let host = host(for: tabGroup)
        guard !host.isReordering else { return }
        let now = Date()
        let id = ObjectIdentifier(window)
        let directional = host.directionalTarget == id
        host.directionalTarget = nil

        let previous = host.lastSelectedWindow.flatMap { $0.tabGroup === tabGroup ? $0 : nil }
        if let previous, previous !== window {
            tracker(for: previous).recordDeparture(at: now, dwell: recentsDwell, directional: directional)
        }
        // A jump from another window into the tab its own window already
        // shows is still a step: it keeps the dwell, and its own arrival.
        if previous !== window || directional {
            tracker(for: window).recordArrival(at: now, directional: directional)
        }
        host.lastSelectedWindow = window
        // No `lastActive` stamp: a glance or a walk past a tab isn't activity.
        syncTabBar(of: window)
        let inset = leadingInset(for: window)
        if window.terminalViewContainerForVerticalTabs?.leadingInset != inset {
            window.terminalViewContainerForVerticalTabs?.leadingInset = inset
        }
        // Rows first, then the move: the sidebar's first frame in this window
        // already shows this tab selected. AppKit is still selecting it here:
        // any native reorder this wants runs on a later turn (GH #8).
        host.refresh()
        // The dwell (or none) for this arrival is known now.
        evaluateAck()
    }

    /// Lays out tabs that aren't on screen, one per runloop turn, so their
    /// surfaces resize (and their PTYs get SIGWINCH) now rather than when
    /// they're next selected.
    private func layOutBackgroundTabs() {
        let hidden = terminalWindows.filter { window in
            guard let group = window.tabGroup else { return false }
            return group.selectedWindow !== window
        }
        for window in hidden {
            DispatchQueue.main.async { [weak window] in
                guard let window, window.tabGroup?.selectedWindow !== window else { return }
                window.contentView?.layoutSubtreeIfNeeded()
            }
        }
    }

    /// After a live resize, gives the window's sibling tabs its frame (AppKit
    /// otherwise applies it on selection) and lays them out in the background.
    private func syncSiblingFrames(of window: TerminalWindow) {
        guard window.styleMask.contains(.fullScreen) == false,
              let siblings = window.tabGroup?.windows, siblings.count > 1 else { return }
        let frame = window.frame
        for sibling in siblings where sibling !== window {
            DispatchQueue.main.async { [weak sibling, weak window] in
                guard let sibling, let window, sibling.tabGroup === window.tabGroup,
                      sibling.tabGroup?.selectedWindow !== sibling else { return }
                if sibling.frame != frame { sibling.setFrame(frame, display: false) }
                sibling.contentView?.layoutSubtreeIfNeeded()
            }
        }
    }

    private func host(for tabGroup: NSWindowTabGroup) -> VerticalTabsGroupHost {
        let key = ObjectIdentifier(tabGroup)
        if let host = hosts[key], host.tabGroup === tabGroup { return host }
        // A reused identifier: the old group is gone, and so are its groups.
        if let stale = hosts[key] { reportTabGroups(nil, from: stale) }
        let host = VerticalTabsGroupHost(tabGroup: tabGroup, manager: self)
        hosts[key] = host
        return host
    }

    /// The sidebar already showing `window`'s tab group, if vertical tabs are on.
    func existingHost(of window: NSWindow) -> VerticalTabsGroupHost? {
        guard isEnabled, let tabGroup = window.tabGroup,
              let host = hosts[ObjectIdentifier(tabGroup)], host.tabGroup === tabGroup else { return nil }
        return host
    }

    /// Gives `window`'s group a sidebar if it has none yet (a restored or
    /// background window that never became main).
    private func refreshIfUntracked(_ window: TerminalWindow) {
        guard isEnabled, window.tabbingMode != .disallowed, let tabGroup = window.tabGroup else { return }
        if let host = hosts[ObjectIdentifier(tabGroup)], host.tabGroup === tabGroup { return }
        // `refreshAll` also tears down hosts whose groups emptied meanwhile.
        refreshAll()
    }

    func refreshAll() {
        guard isEnabled else { return }
        pruneSurfaceTracks()

        // Make sure every group with a visible window has a host.
        for window in terminalWindows where window.tabbingMode != .disallowed {
            guard let tabGroup = window.tabGroup, tabGroup.selectedWindow === window else { continue }
            _ = host(for: tabGroup)
        }

        for (key, host) in hosts {
            if host.tabGroup?.windows.isEmpty ?? true {
                host.tearDown()
                hosts[key] = nil
            } else {
                host.refresh()
            }
        }
    }

    // MARK: History drawer

    /// Rebuilds every History drawer on the next turn, once per burst.
    func scheduleHistoryRefresh() {
        guard isEnabled, !historyRefreshScheduled else { return }
        historyRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.historyRefreshScheduled = false
            MainActor.assumeIsolated { self.refreshHistory() }
        }
    }

    @MainActor
    private func refreshHistory() {
        guard isEnabled else { return }
        let history = TabHistory.shared
        history.pruneClosedTabs()
        // Titles and groups as the sidebars show them, across every window.
        var shown: [ObjectIdentifier: VerticalTabs.Tab] = [:]
        for host in hosts.values {
            for tab in host.tabs { shown[tab.id] = tab }
        }
        let colors = Dictionary(settings.groups.map { ($0.id, $0.color) }, uniquingKeysWith: { a, _ in a })
        let windows: [TerminalWindow?] = history.tabs.map {
            ($0 as? TerminalController)?.window as? TerminalWindow
        }
        // One pass over every split feeds the Inbox, Sent and History's replies.
        let tabs = attentionTabs()
        // Per window, the same in every sidebar: resolved once.
        let now = Date()
        func entry(_ window: TerminalWindow) -> VerticalTabs.HistoryEntry {
            let id = ObjectIdentifier(window)
            let tab = shown[id]
            let parsed = VerticalTabs.parseTitle(window.title)
            // Rename Tab's name names the tab here, whichever split has focus.
            let named = window.terminalController?.titleOverride.flatMap { $0.isEmpty ? nil : $0 }
            return VerticalTabs.HistoryEntry(
                id: id,
                title: named ?? tab?.title ?? (parsed.text.isEmpty ? window.title : parsed.text),
                isProvisionalTitle: named == nil
                    && (tab?.isProvisionalTitle ?? Self.isPlaceholderTitle(window, parsed: parsed)),
                groupColor: tab?.groupID.flatMap { colors[$0] },
                platform: tab?.platform ?? parsed.platform ?? .terminal,
                projectIcon: tab.flatMap { VerticalTabsProjectIconStore.shared.icon(forPath: $0.path) },
                folder: tab?.folder,
                age: tab.flatMap { VerticalTabs.Agent.ageText(summary: $0.agent, fallback: $0.lastActive, now: now) },
                status: tab?.agent?.display,
                edge: tab?.agentEdge,
                bell: tab?.bell ?? false)
        }
        // Replies go on History's entries alone: `entry` also feeds the
        // Inbox and Sent, which a new reply must not diff.
        let replies = VerticalTabs.historyReplies(tabs)
        let base: [VerticalTabs.HistoryEntry?] = windows.map { window in
            window.map { window in
                var base = entry(window)
                base.reply = replies[base.id]
                return base
            }
        }
        let inbox = inboxRows(tabs, now: now, entry: entry)
        let sent = sentRows(tabs, now: now, entry: entry)
        let open = Set(hosts.values.flatMap { $0.tabGroup?.windows.map(ObjectIdentifier.init) ?? [] })
        for host in hosts.values {
            let rows = inbox.map { row in
                var row = row
                row.entry.inOtherWindow = host.terminalWindow(row.id) == nil
                return row
            }
            host.store.setInbox(.init(rows: rows, needsYouCount: VerticalTabs.needsYouCount(rows.map(\.item))),
                                open: open)
            let sentState = VerticalTabs.SentState(rows: sent.map { row in
                var row = row
                row.entry.inOtherWindow = host.terminalWindow(row.id) == nil
                return row
            })
            if host.store.sent != sentState { host.store.sent = sentState }
        }
        for host in hosts.values {
            let entries: [VerticalTabs.HistoryEntry?] = zip(windows, base).map { window, entry in
                guard let window, var entry else { return nil }
                entry.inOtherWindow = window.tabGroup !== host.tabGroup
                return entry
            }
            let state = VerticalTabs.HistoryState(
                entries: entries, current: history.index,
                canGoBack: history.canGoBack, canGoForward: history.canGoForward,
                hasPendingVisit: history.hasPendingVisit)
            if host.store.history != state { host.store.history = state }
        }
    }

    // MARK: Inbox

    /// Hosts in a stable order: registration, never dictionary order.
    private var orderedHosts: [VerticalTabsGroupHost] {
        hosts.values.filter { $0.tabGroup != nil }.sorted { $0.serial < $1.serial }
    }

    /// The host whose window holds tab `id`.
    func owningHost(of id: ObjectIdentifier) -> VerticalTabsGroupHost? {
        orderedHosts.first { $0.terminalWindow(id) != nil }
    }

    /// One live pass over every window's splits (optimistic reads applied).
    func attentionTabs() -> [VerticalTabs.TabAttention] {
        let agents = displayedAgentSnapshot
        return orderedHosts.flatMap { $0.attention(agents: agents) }
    }

    /// The Inbox's rows, with History's row content and each reason's age.
    private func inboxRows(
        _ tabs: [VerticalTabs.TabAttention], now: Date, entry: (TerminalWindow) -> VerticalTabs.HistoryEntry
    ) -> [VerticalTabs.InboxRow] {
        let items = VerticalTabs.inboxItems(tabs)
        return items.compactMap { item in
            guard let window = owningHost(of: item.id)?.terminalWindow(item.id) else { return nil }
            var row = VerticalTabs.InboxRow(item: item, entry: entry(window).showing(item.reason))
            row.entry.age = VerticalTabs.inboxAge(item, now: now)
            return row
        }
    }

    /// Sent's rows: History's row content, marked by the prompting split.
    private func sentRows(
        _ tabs: [VerticalTabs.TabAttention], now: Date, entry: (TerminalWindow) -> VerticalTabs.HistoryEntry
    ) -> [VerticalTabs.SentRow] {
        VerticalTabs.sentItems(tabs).compactMap { item in
            guard let window = owningHost(of: item.id)?.terminalWindow(item.id) else { return nil }
            return VerticalTabs.SentRow(item: item, entry: entry(window), now: now)
        }
    }

    /// The split with focus where the user is looking: the key (else main)
    /// terminal window's first responder, else its controller's focused split.
    private var currentTarget: VerticalTabs.InboxTarget? {
        guard let window = (NSApp.keyWindow as? TerminalWindow) ?? mainTerminalWindow,
              let controller = window.terminalController else { return nil }
        let responder = window.firstResponder as? Ghostty.SurfaceView
        let surface = responder.flatMap { r in controller.surfaceTree.contains { $0 === r } ? r : nil }
            ?? controller.focusedSurface
        return .init(windowID: ObjectIdentifier(window), surfaceID: surface?.id)
    }

    /// `next_unread_tab`: the next needy split after the focused one, from
    /// a live pass (never the drawer's coalesced Inbox), stepping like
    /// previous/next so a tab glanced past keeps its unread mark. False
    /// when nothing needs you, or only the split already focused.
    @discardableResult
    func nextUnreadTab() -> Bool {
        guard isEnabled else { return false }
        let ring = VerticalTabs.unreadRing(attentionTabs())
        var current = currentTarget
        let now = Date()
        // A burst outruns the focus change: walk on from the jump in flight.
        if let jump = unreadJump, now.timeIntervalSince(jump.at) < Self.unreadJumpSettle, current != jump.target {
            current = jump.target
        }
        let previous = unreadRing
        unreadRing = ring
        guard let target = VerticalTabs.nextUnreadTarget(ring: ring, current: current, previous: previous),
              let host = owningHost(of: target.windowID),
              host.focusTab(target.windowID, surface: target.surfaceID, policy: .directional)
        else { return false }
        unreadJump = (target, now)
        return true
    }

    /// Mark as Read: acks every unread reply in tab `windowID` (or just
    /// split `surfaceID`) and clears its bells, without moving focus.
    func markTabRead(windowID: ObjectIdentifier, surfaceID: UUID? = nil) {
        guard let window = owningHost(of: windowID)?.terminalWindow(windowID)
                ?? terminalWindows.first(where: { ObjectIdentifier($0) == windowID }),
              let controller = window.terminalController else { return }
        let surfaces = controller.surfaceTree.filter { surfaceID == nil || $0.id == surfaceID }
        let sessions = agentSnapshot.isEmpty ? [] : surfaces.compactMap {
            agentSnapshot.session(for: VerticalTabsGroupHost.agentTerminal($0))
        }
        let now = Date()
        for reply in VerticalTabs.Agent.unreadReplies(sessions) {
            let token = VerticalTabs.Agent.ackToken(key: reply.key, replyId: reply.replyId)
            ackSent[token] = .init(count: (ackSent[token]?.count ?? 0) + 1, last: now)
            agentClient?.ackReply(key: reply.key, replyId: reply.replyId)
            optimisticReads[token] = now
        }
        MainActor.assumeIsolated { surfaces.forEach { $0.clearBell() } }
        scheduleOptimisticExpiry()
        refreshAll()
    }

    /// Whether Mark as Read has anything to do for tab `windowID` (or split `surfaceID`).
    func canMarkRead(windowID: ObjectIdentifier, surfaceID: UUID? = nil) -> Bool {
        attentionTabs().first { $0.windowID == windowID }?.splits.contains {
            (surfaceID == nil || $0.surfaceID == surfaceID) && ($0.isUnread || $0.bell)
        } ?? false
    }

    /// Live surface keys outside `host`'s window, and every key seen since
    /// launch (this window's included), for reconciling its groups.
    func groupKeyContext(for host: VerticalTabsGroupHost) -> VerticalTabs.GroupKeyContext {
        var context = VerticalTabs.GroupKeyContext()
        var live = Set<String>()
        for window in terminalWindows {
            let keys = window.terminalController.map { $0.surfaceTree.map(\.id.uuidString) } ?? []
            seenGroupKeys.formUnion(keys)
            live.formUnion(keys)
            let home = window.tabGroup.map(ObjectIdentifier.init) ?? ObjectIdentifier(window)
            guard window.tabGroup !== host.tabGroup || host.tabGroup == nil else { continue }
            for key in keys { context.elsewhere[key] = home }
        }
        context.seen = seenGroupKeys
        let now = Date()
        for key in liveGroupKeys.subtracting(live) { goneGroupKeys[key] = now }
        let grace = groupUndoGrace
        goneGroupKeys = goneGroupKeys.filter { !live.contains($0.key) && now.timeIntervalSince($0.value) < grace }
        liveGroupKeys = live
        context.recentlyGone = Set(goneGroupKeys.keys)
        return context
    }

    func tracker(for window: TerminalWindow) -> WindowTracker {
        let key = ObjectIdentifier(window)
        if let tracker = trackers[key] { return tracker }
        let tracker = WindowTracker(window: window) { [weak self, weak window] in
            guard let self, let group = window?.tabGroup else { return }
            self.hosts[ObjectIdentifier(group)]?.scheduleRefresh()
        }
        // Moving focus between splits changes which reply is being read, and
        // the row's folder and platform (a renamed tab's title doesn't change).
        // Split rows show which split is focused: refresh now, not after the
        // usual coalescing delay.
        tracker.focusObservation = window.observe(\.firstResponder, options: []) { [weak self, weak window] _, _ in
            // A reorder detaching and re-adding the window moves focus about.
            if let window, self?.isReordering(window) == true { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.evaluateAck()
                // Only split rows show focus; a single-split tab's row doesn't change.
                guard let window, window.terminalController?.surfaceTree.isSplit == true,
                      let group = window.tabGroup else { return }
                self.hosts[ObjectIdentifier(group)]?.refresh()
            }
        }
        trackers[key] = tracker
        return tracker
    }

    // MARK: agentd

    private func startAgentClient() {
        guard agentClient == nil else { return }
        let client = VerticalTabsAgentClient { [weak self] snapshot in
            self?.agentDidUpdate(snapshot)
        }
        agentClient = client
        sendTabGroups()
        client.start()
    }

    /// `host`'s grouped sessions (nil once it's gone), sent to `agentd` merged
    /// with every other window's whenever the merge changes.
    func reportTabGroups(_ groups: [String: VerticalTabs.Agent.TabGroup]?, from host: VerticalTabsGroupHost) {
        let key = ObjectIdentifier(host)
        guard tabGroupReports[key] != groups else { return }
        tabGroupReports[key] = groups
        sendTabGroups()
    }

    /// Every window's grouped sessions, merged, with each group's current name
    /// (a rename in one window refreshes only that window's report). The client
    /// skips an unchanged map.
    private func sendTabGroups() {
        guard let agentClient else { return }
        let names = Dictionary(settings.groups.map { ($0.id.uuidString, $0.name) }, uniquingKeysWith: { a, _ in a })
        agentClient.setTabGroups(VerticalTabs.Agent.mergeTabGroups(tabGroupReports.values, names: names))
    }

    /// Sends Rename to/Dismiss for a session's suggested title.
    func resolveTitle(key: String, action: VerticalTabs.Agent.TitleAction) {
        agentClient?.resolveTitle(key: key, action: action)
    }

    private func stopAgentClient() {
        agentClient?.stop()
        agentClient = nil
        agentTickTimer?.invalidate()
        agentTickTimer = nil
        ackTimer?.invalidate()
        ackTimer = nil
        optimisticReads = [:]
        optimisticExpiryTimer?.invalidate()
        optimisticExpiryTimer = nil
        agentDidUpdate(.init())
    }

    private func agentDidUpdate(_ snapshot: VerticalTabs.Agent.Snapshot) {
        guard snapshot != agentSnapshot else { return }
        agentSnapshot = snapshot
        // A new connection may need a reply acknowledged again.
        if snapshot.isEmpty { ackSent = [:] }
        // Confirmed (or superseded) reads need no overlay.
        optimisticReads = optimisticReads.filter { snapshot.isUnread(token: $0.key) }
        scheduleOptimisticExpiry()
        refreshAll()
        evaluateAck()
    }

    /// Refreshes once `delay` passes, unless an earlier refresh is already due.
    /// Each refresh asks again, so ticks run only while a turn is visible.
    func scheduleAgentTick(after delay: TimeInterval) {
        let due = Date().addingTimeInterval(delay)
        if let timer = agentTickTimer, timer.isValid, timer.fireDate <= due { return }
        agentTickTimer?.invalidate()
        let timer = Timer(fire: due, interval: 0, repeats: false) { [weak self] _ in
            self?.agentTickTimer = nil
            self?.refreshAll()
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        agentTickTimer = timer
    }

    /// The split with keyboard focus in the key window's selected tab, while
    /// the app is active: the window's actual first responder (never the
    /// sidebar filter or a Find field), not the controller's cached
    /// `focusedSurface`, which can update after the KVO that calls us.
    private var visiblyFocusedSurface: Ghostty.SurfaceView? {
        guard NSApp.isActive, let window = NSApp.keyWindow as? TerminalWindow,
              window.isVisible, window.tabGroup.map({ $0.selectedWindow === window }) ?? true,
              let surface = window.firstResponder as? Ghostty.SurfaceView,
              surface.window === window,
              window.terminalController?.surfaceTree.contains(where: { $0 === surface }) ?? false
        else { return nil }
        return surface
    }

    private func evaluateAckLater(at date: Date) {
        let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in self?.evaluateAck() }
        RunLoop.main.add(timer, forMode: .common)
        ackTimer = timer
    }

    /// Acknowledges the unread reply in the visibly focused split: at once,
    /// or after the dwell (`vertical-tabs-recents-dwell`) when previous/next stepping landed there,
    /// so a step past a tab keeps its bar.
    /// Unfocused splits, background tabs and an inactive app never ack.
    func evaluateAck() {
        ackTimer?.invalidate()
        ackTimer = nil
        guard let client = agentClient else { return }
        let now = Date()
        var surface = visiblyFocusedSurface
        if let pick {
            let window = surface?.window.map(ObjectIdentifier.init)
            if pick.isSettled(surfaceID: surface?.id, now: now) {
                self.pick = nil
            } else if !pick.allowsAck(window: window, surfaceID: surface?.id, now: now) {
                // The picked window's old split still has focus: hold off.
                surface = nil
                evaluateAckLater(at: pick.since.addingTimeInterval(VerticalTabs.Agent.Pick.timeout))
            }
        }
        let id = surface?.id.uuidString
        if id != ackFocus?.surfaceID { ackFocus = id.map { .init(surfaceID: $0, since: now) } }
        // A directional arrival's dwell lasts one visit to its window: coming
        // back later (a click into the window) acks at once. The key window,
        // not the first responder, so the sidebar filter or a Find field
        // doesn't end the visit.
        let keyWindow = NSApp.isActive ? NSApp.keyWindow as? TerminalWindow : nil
        if keyWindow !== ackFocusWindow {
            if let left = ackFocusWindow { trackers[ObjectIdentifier(left)]?.enteredDirectionally = false }
            ackFocusWindow = keyWindow
        }
        guard let surface, !agentSnapshot.isEmpty else { return }
        let session = agentSnapshot.session(for: VerticalTabsGroupHost.agentTerminal(surface))
        let dwell = VerticalTabs.Agent.ackDwell(
            enteredDirectionally: (surface.window as? TerminalWindow).map(enteredDirectionally) ?? false,
            recentsDwell: recentsDwell)
        switch VerticalTabs.Agent.ackDecision(
            focus: ackFocus, session: session, now: now, dwell: dwell, sent: ackSent) {
        case .none:
            break
        case .wait(let until):
            evaluateAckLater(at: until)
        case .send(let key, let replyId):
            let token = VerticalTabs.Agent.ackToken(key: key, replyId: replyId)
            ackSent[token] = .init(count: (ackSent[token]?.count ?? 0) + 1, last: now)
            client.ackReply(key: key, replyId: replyId)
            // The bar clears now, not when agentd's delta arrives.
            if optimisticReads[token] == nil {
                optimisticReads[token] = now
                refreshAll()
                scheduleOptimisticExpiry()
            }
            // Still unread later (a failed save)? Check again then.
            evaluateAckLater(at: now.addingTimeInterval(VerticalTabs.Agent.ackRetryAfter))
        }
    }

    /// An unconfirmed read shows unread again once it expires: redraw then,
    /// at the earliest remaining expiry (each fire re-arms for the next).
    private func scheduleOptimisticExpiry() {
        optimisticExpiryTimer?.invalidate()
        optimisticExpiryTimer = nil
        let now = Date()
        optimisticReads = optimisticReads.filter { now.timeIntervalSince($0.value) < Self.optimisticReadTTL + 60 }
        guard let due = optimisticReads.values
            .map({ $0.addingTimeInterval(Self.optimisticReadTTL) })
            .filter({ $0 > now }).min() else { return }
        let timer = Timer(fire: due, interval: 0, repeats: false) { [weak self] _ in
            self?.refreshAll()
            self?.scheduleOptimisticExpiry()
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        optimisticExpiryTimer = timer
    }

    /// Whether previous/next stepping landed on this tab (or is landing on it
    /// now), so its reply waits out the dwell.
    private func enteredDirectionally(_ window: TerminalWindow) -> Bool {
        if let group = window.tabGroup, hosts[ObjectIdentifier(group)]?.directionalTarget == ObjectIdentifier(window) {
            return true
        }
        return trackers[ObjectIdentifier(window)]?.enteredDirectionally ?? false
    }

    // MARK: Width

    /// Live width while dragging the divider: only the visible window resizes.
    func setLiveWidth(_ width: CGFloat, in window: NSWindow?) {
        (window as? TerminalWindow)?.terminalViewContainerForVerticalTabs?.leadingInset = settings.clampWidth(width)
    }

    /// Commits a width: persists it and applies it to every terminal window.
    func commitWidth(_ width: CGFloat, in window: NSWindow?) {
        let preferred = settings.clampWidth(width)
        if let window = window as? TerminalWindow, let container = window.terminalViewContainerForVerticalTabs,
           container.sidebarWidth(for: preferred) == container.sidebarWidth(for: settings.width) {
            // Restore the preferred inset after a drag that stayed against the window's cap.
            container.leadingInset = settings.width
            return
        }
        settings.setWidth(preferred)
        applyWidth()
    }

    private func applyWidth() {
        for window in terminalWindows {
            window.terminalViewContainerForVerticalTabs?.leadingInset = leadingInset(for: window)
        }
        refreshAll()
        layOutBackgroundTabs()
    }

    // MARK: Menu

    private static let menuTag = 0x7674_6162 // "vtab"

    private func installMenuItems() {
        guard let viewMenu = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "View" })?.submenu,
              !viewMenu.items.contains(where: { $0.tag == Self.menuTag }) else { return }

        func item(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = self
            item.tag = Self.menuTag
            return item
        }

        let separator = NSMenuItem.separator()
        separator.tag = Self.menuTag
        viewMenu.addItem(separator)
        viewMenu.addItem(item("Show Vertical Tabs", #selector(toggleVerticalTabs(_:)), "s", [.control, .command]))
        viewMenu.addItem(item("Pin Tab", #selector(togglePinTab(_:)), "p", [.option, .command]))
    }

    private var mainTerminalWindow: TerminalWindow? {
        (NSApp.mainWindow ?? NSApp.keyWindow) as? TerminalWindow
    }

    @objc func toggleVerticalTabs(_ sender: Any?) {
        toggle()
    }

    @objc func togglePinTab(_ sender: Any?) {
        guard isEnabled, let window = mainTerminalWindow, let tabGroup = window.tabGroup else { return }
        host(for: tabGroup).togglePin(ObjectIdentifier(window))
    }
}

extension VerticalTabsManager: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleVerticalTabs(_:)):
            item.title = isEnabled ? "Hide Vertical Tabs" : "Show Vertical Tabs"
            return true

        case #selector(togglePinTab(_:)):
            guard isEnabled, let window = mainTerminalWindow, let tabGroup = window.tabGroup else {
                item.title = "Pin Tab"
                return false
            }
            let pinned = host(for: tabGroup).isPinned(ObjectIdentifier(window))
            item.title = pinned ? "Unpin Tab" : "Pin Tab"
            return true

        default:
            return true
        }
    }
}

// MARK: - Window tracking

/// Per-window bookkeeping: focus and activity times plus cheap observers that
/// schedule a (throttled) sidebar refresh.
final class WindowTracker {
    /// When another tab in the group was selected over this one, after this
    /// one dwelled; see `shownActive`.
    var lastLeft: Date?
    /// When this tab was last selected; see `VerticalTabsManager.recentsDwell`.
    var lastEntered: Date?
    /// Whether previous/next stepping made that selection; see `Agent.ackDwell`.
    var enteredDirectionally = false
    /// Latest real title change and bell ring, tracked separately.
    var lastActive: Date?
    var lastBell: Date?
    /// The first time any switch left this tab, even a walk past it.
    var firstLeft: Date?
    /// An untouched background tab can age even before its first visit.
    private var firstSeenInBackground: Date?
    /// Separate from unread acknowledgement, which can reset before departure.
    private var explicitlyPicked = false
    /// Drives the idle age: activity, else when this tab was last left.
    var terminalActivity: Date? { [lastActive, lastBell].compactMap { $0 }.max() }
    var shownActive: Date? { terminalActivity ?? lastLeft ?? firstLeft }
    /// A deliberate pick or sustained visit counts even when leaving with Next Tab.
    private var lastVisitDeparture: Date?

    func idleSince(paneActivity: [Date?] = []) -> Date? {
        // The window title follows split focus, so it cannot tell which pane
        // was active. Use it only if there are no panes to track.
        let windowTitleActivity = paneActivity.isEmpty ? lastActive : nil
        return (paneActivity + [windowTitleActivity, lastBell, lastVisitDeparture])
            .compactMap { $0 }.max() ?? firstSeenInBackground ?? firstLeft
    }

    func noteExplicitPick() {
        explicitlyPicked = true
    }

    func recordArrival(at date: Date, directional: Bool) {
        lastEntered = date
        enteredDirectionally = directional
        if directional { explicitlyPicked = false }
    }

    func noteUnvisitedBackground(at date: Date) {
        if firstSeenInBackground == nil, firstLeft == nil, lastEntered == nil {
            firstSeenInBackground = date
        }
    }

    func recordDeparture(at date: Date, dwell: TimeInterval, directional: Bool) {
        let dwelled = lastEntered.map { date.timeIntervalSince($0) >= dwell } ?? true
        if dwelled || explicitlyPicked { lastVisitDeparture = date }
        explicitlyPicked = false
        if dwelled, !directional { lastLeft = date }
        // A quiet tab only stepped past still gets an initial age.
        if firstLeft == nil { firstLeft = date }
    }

    /// The pin key this tab matched on the last refresh.
    var claimedPinKey: String?
    /// The Open placement key this tab matched on the last refresh.
    var claimedPlacementKey: String?
    /// The tab group (card) this tab was in on the last refresh.
    var claimedGroupID: UUID?
    /// The agent platform seen last, kept across ambiguous spinner frames.
    var lastPlatform: VerticalTabs.Platform?
    /// The last working directory a refresh saw (or the one a project's `+`
    /// opened the tab in), for while no split reports one (a new shell
    /// before OSC 7, ssh): the row keeps its project instead of flickering
    /// into Other.
    var lastPwd: String?
    /// Watches split focus for acknowledging agent replies.
    var focusObservation: NSKeyValueObservation?
    /// Watches the split tree; see `VerticalTabsManager.watchSplits`.
    weak var watchedController: BaseTerminalController?
    var treeCancellable: AnyCancellable?
    var treeShape: TreeShape?

    /// What a split tree change can change in the rows, short of a resize.
    struct TreeShape: Equatable {
        let leaves: [UUID]
        let zoomed: [UUID]

        init(_ tree: SplitTree<Ghostty.SurfaceView>) {
            leaves = tree.map(\.id)
            zoomed = tree.zoomed?.leaves().map(\.id) ?? []
        }
    }

    private var titleObservation: NSKeyValueObservation?
    private var bellCancellable: AnyCancellable?
    private var ringCancellable: AnyCancellable?

    /// A plain layer-backed view filling the sidebar inset. Inactive tabs show it
    /// in place of the live sidebar, so a tab switch never flashes the window
    /// background before the sidebar moves in.
    private var backdrop: NSView?

    func syncBackdrop(in window: TerminalWindow, color: NSColor?) {
        guard let container = window.terminalViewContainerForVerticalTabs else { return }
        let view: NSView
        if let backdrop, backdrop.superview === container {
            view = backdrop
        } else {
            backdrop?.removeFromSuperview()
            view = NSView()
            view.wantsLayer = true
            view.translatesAutoresizingMaskIntoConstraints = false
            // Bottom-most, so neither the terminal nor the live sidebar is covered.
            container.addSubview(view, positioned: .below, relativeTo: nil)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: container.sidebarLayoutGuide.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: container.sidebarLayoutGuide.trailingAnchor),
                view.topAnchor.constraint(equalTo: container.topAnchor),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            backdrop = view
        }
        let cgColor = (color ?? window.backgroundColor)?.cgColor
        if view.layer?.backgroundColor != cgColor { view.layer?.backgroundColor = cgColor }
    }

    func removeBackdrop() {
        backdrop?.removeFromSuperview()
        backdrop = nil
    }

    convenience init(window: TerminalWindow, onChange: @escaping () -> Void) {
        // Each ring, not the badge: the badge stays set across repeat rings.
        let rings = NotificationCenter.default.publisher(for: .ghosttyBellDidRing)
            .filter { [weak window] in
                // The split tree, not `surface.window`: a split hidden by zoom
                // is detached from the window but still rings.
                guard let surface = $0.object as? Ghostty.SurfaceView,
                      let tree = window?.terminalController?.surfaceTree else { return false }
                return tree.contains { $0 === surface }
            }
            .map { _ in () }
            .eraseToAnyPublisher()
        self.init(
            window: window,
            bell: window.terminalController?.$bell.eraseToAnyPublisher(),
            rings: rings,
            onChange: onChange)
    }

    /// - Parameters:
    ///   - bell: The tab's bell badge; changes only refresh the sidebar.
    ///   - rings: One event per bell ring in this tab; each is activity.
    init(
        window: NSWindow,
        bell: AnyPublisher<Bool, Never>?,
        rings: AnyPublisher<Void, Never>?,
        onChange: @escaping () -> Void
    ) {
        titleObservation = window.observe(\.title, options: [.old, .new]) { [weak self] window, change in
            // KVO fires on every assignment, even an unchanged one.
            guard change.oldValue != change.newValue else { return }
            let controller = (window as? TerminalWindow)?.terminalController
            let isPlaceholder = controller?.titleOverride == nil && controller?.focusedSurface?.isPlaceholderTitle == true
            // Spinner frames change the raw title often; record activity and let
            // the throttled refresh decide whether anything visible changed.
            if VerticalTabs.titleChangeIsActivity(
                from: change.oldValue, to: change.newValue, isPlaceholder: isPlaceholder
            ) {
                self?.lastActive = Date()
            }
            onChange()
        }
        bellCancellable = bell?
            .removeDuplicates()
            .dropFirst()
            .sink { _ in onChange() }
        // Focusing the tab clears the badge; only a ring is activity.
        ringCancellable = rings?.sink { [weak self] in
            self?.lastBell = Date()
            onChange()
        }
    }
}

// MARK: - Container access

extension TerminalWindow {
    var terminalViewContainerForVerticalTabs: TerminalViewContainer? {
        contentView as? TerminalViewContainer
    }
}
