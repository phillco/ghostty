import AppKit
import GhosttyKit
import SwiftUI

/// One row as the sidebar draws it.
struct VerticalTabRow: Identifiable, Equatable {
    let id: ObjectIdentifier
    let title: String
    /// A provisional `agentd` auto-title: drawn in italics.
    var isProvisionalTitle = false
    /// The rename `agentd` suggests, for the context menu.
    var titleSuggestion: VerticalTabs.Agent.TitleSuggestion?
    let platform: VerticalTabs.Platform
    let folder: String?
    /// The working directory, `~`-abbreviated, for the tooltip.
    var path: String?
    /// From `project-icons.toml` or a same-named app; resolved during refresh.
    var projectIcon: VerticalTabs.ProjectIcon?
    let bell: Bool
    let age: String?
    let shortcut: Int?
    var isSelected: Bool
    let isPinned: Bool
    /// `agentd` status; nil for plain shells or without the daemon.
    var status: VerticalTabs.Agent.Display?
    var awaitingKind: String = ""
    /// The failed turn's one-line summary while `status` is `.error`.
    var errorDetail: String = ""
    /// Any split is working or awaiting, even under an `.error` status.
    var hasActiveSplit = false
    /// The unread/activity bar, independent of `status`.
    var edge: VerticalTabs.Agent.EdgeMark?
    var badge = VerticalTabs.Agent.Badge()
    /// Note and child job lines for the tooltip.
    var details: [String] = []
    /// The tab group (card) this row is in.
    var groupID: UUID?
    /// Under a Group by Project header: that project's name, so line 2
    /// doesn't repeat it, and the row draws no project icon of its own.
    var projectLabel: String?

    var inProjectGroup: Bool { projectLabel != nil }
}

/// A Group by Project header and its rows.
struct VerticalTabProjectInfo: Identifiable, Equatable {
    /// `ProjectIdentity.id`; empty for Other.
    let id: String
    var label: String
    var icon: VerticalTabs.ProjectIcon?
    /// The project folder, `~`-abbreviated, for the tooltip.
    var path: String?
    var isCollapsed: Bool
    var rows: [VerticalTabRow]
}

/// A tab group as the sidebar draws it.
struct VerticalTabGroupInfo: Identifiable, Equatable {
    let id: UUID
    var name: String
    var color: VerticalTabs.GroupColor
    var isCollapsed: Bool
    var isPinned: Bool
    /// Tabs in this window.
    var count: Int
}

/// What the sidebar view renders and the actions it can take.
final class VerticalTabsStore: ObservableObject {
    @Published var pinned: [VerticalTabRow] = []
    @Published var open: [VerticalTabRow] = []
    /// The History drawer: `TabHistory` as this sidebar shows it.
    @Published var history = VerticalTabs.HistoryState()
    @Published var isHistoryPeeking = false
    @Published var renamingID: ObjectIdentifier?
    /// Groups by ID, for the cards; rows say which they're in.
    @Published var groups: [UUID: VerticalTabGroupInfo] = [:]
    @Published var renamingGroupID: UUID?
    /// Group by Project's headers, in order; empty while it's off.
    @Published var projects: [VerticalTabProjectInfo] = []
    @Published var groupsByProject = false
    /// Each Open row's project, while grouping by project.
    var projectOf: [ObjectIdentifier: String] = [:]
    /// The row (or group) being dragged, and where it would land. A
    /// cancelled drag leaves them set; `dragPayload` proves a drop is that drag.
    var draggingID: ObjectIdentifier?
    var draggingGroupID: UUID?
    /// A project header being dragged to reorder projects.
    var draggingProjectID: String?
    var dragPayload: String?
    @Published var drop: DropIndicator?
    /// A drag is under way: with Pinned empty, the toolbar offers a Pin drop chip.
    @Published private(set) var isDragging = false
    private var dragEndTimer: Timer?

    /// Marks a drag started. The drag session swallows mouse events, and a
    /// cancelled drag reports nothing, so the end is noticed by polling.
    func beginDrag() {
        if !isDragging { isDragging = true }
        dragEndTimer?.invalidate()
        let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] timer in
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            timer.invalidate()
            self?.endDrag()
        }
        RunLoop.main.add(timer, forMode: .common)
        dragEndTimer = timer
    }

    func endDrag() {
        dragEndTimer?.invalidate()
        dragEndTimer = nil
        if isDragging { isDragging = false }
        if drop != nil { drop = nil }
    }
    /// The drop target that set `drop`, so leaving another target doesn't clear it.
    var dropOwner: VerticalTabsDrop.Target?

    /// A fresh token for a new drag.
    func newDragPayload() -> String {
        let payload = VerticalTabsDrop.marker + UUID().uuidString
        dragPayload = payload
        return payload
    }

    /// Groups in sidebar order.
    var groupOrder: [UUID] {
        var seen = Set<UUID>()
        return (pinned + open).compactMap(\.groupID).filter { seen.insert($0).inserted }
    }

    /// What the sidebar draws for the drop under the pointer.
    struct DropIndicator: Equatable {
        enum Mark: Equatable {
            /// An insertion line before or after a row.
            case line(ObjectIdentifier, after: Bool)
            /// The row outlined: dropping makes a group of the two tabs.
            case makeGroup(ObjectIdentifier)
            /// A line just outside a group's card.
            case groupEdge(UUID, after: Bool)
            /// Only the card brightens (a drop onto its header or pill).
            case none
            /// A section header: the drop lands at its end of Pinned or start of Open.
            case section(pinned: Bool)
            /// A line before or after a project's header and rows.
            case projectEdge(String, after: Bool)
            /// A project header lights: the tab goes to the top of its project.
            case project(String)
        }

        var mark: Mark
        /// The card the drop lands in, drawn brighter.
        var group: UUID?
    }

    weak var host: VerticalTabsGroupHost?

    func dismissHistoryPeek() -> Bool {
        guard isHistoryPeeking else { return false }
        isHistoryPeeking = false
        return true
    }

    /// A group's rows in order.
    func rows(in group: UUID) -> [VerticalTabRow] {
        (pinned + open).filter { $0.groupID == group }
    }

    /// Moves the selection highlight now, before the window switch catches up.
    func markSelected(_ id: ObjectIdentifier) {
        func mark(_ rows: [VerticalTabRow]) -> [VerticalTabRow] {
            rows.map { row in
                var row = row
                row.isSelected = row.id == id
                return row
            }
        }
        let (p, o) = (mark(pinned), mark(open))
        if p != pinned { pinned = p }
        if o != open { open = o }
    }
}

/// Owns the single live sidebar for one `NSWindowTabGroup`.
final class VerticalTabsGroupHost {
    private(set) weak var tabGroup: NSWindowTabGroup?
    private unowned let manager: VerticalTabsManager

    let store = VerticalTabsStore()
    private let hostingView: NSView
    private var windowsObservation: NSKeyValueObservation?
    private var refreshScheduled = false
    /// Set while we reorder the tab group, so the windows KVO doesn't re-enter.
    private var isReordering = false

    /// The latest snapshot, in tab group order.
    private(set) var tabs: [VerticalTabs.Tab] = []
    private(set) var sections = VerticalTabs.Sections()
    private var windowsByID: [ObjectIdentifier: TerminalWindow] = [:]
    /// The tab selected last, so the next selection can stamp when it was left.
    weak var lastSelectedWindow: TerminalWindow?
    /// The tab a previous/next step is switching to: its reply acks only after
    /// the dwell. Cleared once any tab becomes main.
    var directionalTarget: ObjectIdentifier?
    /// A tab clicked in the sidebar that AppKit hasn't selected yet. Refreshes
    /// in between keep showing it selected, so the highlight never bounces back.
    private var pendingSelection: ObjectIdentifier?
    /// Seconds until a visible active turn's elapsed age changes; nil for none.
    private(set) var nextAgentTick: TimeInterval?
    /// The order and grouping as of the last refresh.
    private(set) var arrangement = VerticalTabs.Arrangement(pinned: [], unpinned: [])
    /// The selection a collapsed group last expanded for: a newly selected
    /// tab (Cmd+N, AppleScript) inside a collapsed group expands it.
    private var expandedForSelection: ObjectIdentifier?
    /// That selection's project then: a `cd` into a collapsed project expands it too.
    private var expandedForProject: String?
    /// Catches a quick repeat click on a group's `+` (see `newTab(inGroup:)`).
    private var repeatClickMonitor: Any?
    /// Group by Project's sections as of the last refresh; empty while off.
    private(set) var projection = VerticalTabs.ProjectProjection()
    /// Each Open tab's project as of the last refresh.
    private var projectIDs: [ObjectIdentifier: String] = [:]

    private var groupsByProject: Bool { manager.settings.config.groupByProject }

    init(tabGroup: NSWindowTabGroup, manager: VerticalTabsManager) {
        self.tabGroup = tabGroup
        self.manager = manager
        lastSelectedWindow = tabGroup.selectedWindow as? TerminalWindow
        // A new sidebar (vertical tabs turned on, a restore) isn't a pick:
        // a collapsed group keeps hiding a tab selected before it existed.
        expandedForSelection = tabGroup.selectedWindow.map(ObjectIdentifier.init)
        // Selected since before we tracked it: the first switch away still counts.
        if let selected = lastSelectedWindow { manager.tracker(for: selected).lastEntered = .distantPast }
        let view = NSHostingView(rootView: VerticalTabsSidebar(
            store: store,
            settings: manager.settings
        ))
        view.sizingOptions = []
        view.translatesAutoresizingMaskIntoConstraints = false
        hostingView = view
        store.host = self

        windowsObservation = tabGroup.observe(\.windows, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    func tearDown() {
        manager.reportTabGroups(nil, from: self)
        windowsObservation?.invalidate()
        windowsObservation = nil
        endRepeatClicks()
        hostingView.removeFromSuperview()
    }

    // MARK: Placement

    /// Moves the sidebar into `window`'s container (the selected tab), laid out
    /// before the next frame so it never shows a stale or unsized sidebar.
    func attach(to window: TerminalWindow) {
        guard let container = window.terminalViewContainerForVerticalTabs else { return }
        guard hostingView.superview !== container else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        hostingView.removeFromSuperview()
        container.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: container.sidebarLayoutGuide.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: container.sidebarLayoutGuide.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        container.layoutSubtreeIfNeeded()
    }

    /// Whether `responder` is in the sidebar (a field editor sits inside its field).
    func contains(_ responder: NSResponder?) -> Bool {
        (responder as? NSView)?.isDescendant(of: hostingView) ?? false
    }

    // MARK: Refresh

    /// Coalesces bursts of title/bell changes into one refresh.
    func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            self?.refreshScheduled = false
            self?.refresh()
        }
    }

    /// - Parameter enforceOrder: restore the pinned-first native order if it
    ///   drifted. The follow-up refresh after a reorder passes false so a reorder
    ///   AppKit refuses can't recurse.
    func refresh(enforceOrder: Bool = true) {
        guard let tabGroup else { return }
        let windows = tabGroup.windows.compactMap { $0 as? TerminalWindow }
        let selectedWindow = tabGroup.selectedWindow
        if let pending = pendingSelection, !windows.contains(where: { ObjectIdentifier($0) == pending }) {
            pendingSelection = nil
        }
        let selectedID = pendingSelection ?? selectedWindow.map(ObjectIdentifier.init)

        windowsByID = Dictionary(uniqueKeysWithValues: windows.map { (ObjectIdentifier($0), $0) })
        // Acked replies already show as read.
        let agents = manager.displayedAgentSnapshot
        // Every matched split's session, for `setTabGroups`.
        var sessionKeys: [ObjectIdentifier: [String]] = [:]
        tabs = windows.map { window in
            let tracker = manager.tracker(for: window)
            tracker.syncBackdrop(in: window, color: window.preferredBackgroundColor)
            let controller = window.terminalController
            let parsed = VerticalTabs.parseTitle(window.title)
            let platform = VerticalTabs.resolvePlatform(parsed.platform, last: tracker.lastPlatform)
            tracker.lastPlatform = platform.last
            let surfaces = controller.map { Array($0.surfaceTree) } ?? []
            // Before the shell reports one (or under ssh), the directory the
            // tab was opened in, then the last one seen: the row keeps its project.
            let focused = controller?.focusedSurface
            let reported = (focused?.pwd ?? surfaces.first(where: { $0.pwd != nil })?.pwd)
                .flatMap { $0.isEmpty ? nil : $0 }
            if let reported { tracker.lastPwd = reported }
            let pwd = reported ?? tracker.lastPwd
                ?? focused?.initialWorkingDirectory ?? surfaces.first?.initialWorkingDirectory
            var agent: VerticalTabs.Agent.Summary?
            var agentEdge: VerticalTabs.Agent.EdgeMark?
            var agentLastActive: Date?
            // The title is the focused split's, so its platform comes from that
            // split's session too, not whichever split's status ranks highest.
            var focusedProvider: String?
            // Focused split first, so its session names the tab.
            var titleSession: VerticalTabs.Agent.Session?
            if !agents.isEmpty, let controller {
                focusedProvider = controller.focusedSurface
                    .flatMap { agents.session(for: Self.agentTerminal($0)) }?.provider
                let sessions = Self.orderedSurfaces(controller).compactMap {
                    agents.session(for: Self.agentTerminal($0))
                }
                sessionKeys[ObjectIdentifier(window)] = sessions.map(\.key)
                agent = VerticalTabs.Agent.summary(of: sessions)
                agentEdge = VerticalTabs.Agent.EdgeMark(sessions)
                agentLastActive = VerticalTabs.Agent.date(ms: sessions.compactMap(\.lastActivityMs).max())
                titleSession = sessions.first
            }
            let tabTitle = VerticalTabs.Agent.tabTitle(
                terminalTitle: parsed.text.isEmpty ? window.title : parsed.text,
                hasCustomTitle: Self.hasCustomTitle(controller),
                session: titleSession)
            return VerticalTabs.Tab(
                id: ObjectIdentifier(window),
                surfaceIDs: surfaces.map(\.id.uuidString),
                title: tabTitle.text,
                isProvisionalTitle: tabTitle.isProvisional,
                titleSuggestion: tabTitle.suggestion,
                folder: VerticalTabs.folderName(forPath: pwd),
                path: pwd,
                platform: VerticalTabs.platform(platform.shown, provider: focusedProvider),
                bell: controller?.bell ?? false,
                isSelected: ObjectIdentifier(window) == selectedID,
                lastActive: tracker.shownActive,
                idleSince: [tracker.idleSince, agentLastActive].compactMap { $0 }.max(),
                claimedPinKey: tracker.claimedPinKey,
                agent: agent,
                agentEdge: agentEdge,
                groupID: tracker.claimedGroupID
            )
        }

        updatePinKeys()

        let pins = manager.settings.pins.keys
        let pinnedOrder = VerticalTabs.sections(tabs: tabs, pins: pins).pinned.map(\.id)
        arrangement = syncGroups(pinned: pinnedOrder)
        if enforceOrder, !isReordering,
           arrangement.pinned != pinnedOrder || arrangement.native != tabs.map(\.id) {
            applyPins(arrangement)
            reorderTabGroup(to: arrangement.native)
            refresh(enforceOrder: false)
            return
        }
        let settings = manager.settings
        let byProject = groupsByProject
        let icons = VerticalTabsProjectIconStore.shared
        sections = VerticalTabs.sections(tabs: tabs, pins: pins)
        let identities = byProject
            ? Dictionary(sections.open.map { ($0.id, icons.identity(forPath: $0.path)) }, uniquingKeysWith: { a, _ in a })
            : [:]
        projectIDs = identities.mapValues(\.id)
        expandForNewSelection(selectedID)
        let groupRecords = Dictionary(settings.groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let collapsedGroupTabs = Set(arrangement.groupOf.filter { groupRecords[$0.value]?.isCollapsed ?? false }.keys)
        if byProject {
            // Never hide this window's own selection: another window may
            // have collapsed its project.
            var collapsed = settings.collapsedProjects
            if let selectedID, let project = projectIDs[selectedID] { collapsed.remove(project) }
            projection = VerticalTabs.projectSections(
                open: sections.open, identities: identities, order: settings.projectOrder,
                collapsed: collapsed)
            sections.open = projection.visualOpen
            // Open's manual groups aren't drawn, so they hide nothing.
            let pinnedIDs = Set(sections.pinned.map(\.id))
            sections.hidden = collapsedGroupTabs.filter(pinnedIDs.contains).union(projection.hidden)
        } else {
            projection = .init()
            sections.hidden = collapsedGroupTabs
        }
        let now = Date()
        var nextTick: TimeInterval?
        func rows(_ list: [VerticalTabs.Tab], pinned: Bool) -> [VerticalTabRow] {
            let inProject = byProject && !pinned
            return list.map { tab in
                if let since = tab.agent?.turnSince {
                    let tick = VerticalTabs.Agent.nextElapsedTick(since: since, now: now)
                    nextTick = min(nextTick ?? tick, tick)
                }
                return VerticalTabRow(
                    id: tab.id,
                    title: tab.title,
                    isProvisionalTitle: tab.isProvisionalTitle,
                    titleSuggestion: tab.titleSuggestion,
                    platform: tab.platform,
                    folder: tab.folder,
                    path: VerticalTabs.abbreviatedPath(tab.path),
                    projectIcon: inProject ? nil : icons.icon(forPath: tab.path),
                    bell: tab.bell,
                    age: VerticalTabs.Agent.ageText(
                        summary: tab.agent, fallback: tab.lastActive, now: now),
                    shortcut: sections.shortcutNumber(for: tab.id),
                    isSelected: tab.isSelected,
                    isPinned: pinned,
                    status: tab.agent?.display,
                    awaitingKind: tab.agent?.awaitingKind ?? "",
                    errorDetail: tab.agent?.errorDetail ?? "",
                    hasActiveSplit: tab.agent?.hasActiveSplit ?? false,
                    edge: tab.agentEdge,
                    badge: tab.agent?.badge ?? .init(),
                    details: tab.agent?.details ?? [],
                    // Under a project header: no group card, no project icon.
                    groupID: inProject ? nil : arrangement.groupOf[tab.id],
                    projectLabel: inProject ? identities[tab.id]?.label : nil
                )
            }
        }
        let pinnedRows = rows(sections.pinned, pinned: true)
        let openRows = rows(sections.open, pinned: false)
        if store.pinned != pinnedRows { store.pinned = pinnedRows }
        if store.open != openRows { store.open = openRows }
        let rowsByID = Dictionary(openRows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let projects = projection.sections.map { section in
            VerticalTabProjectInfo(
                id: section.id, label: section.label, icon: section.icon,
                path: VerticalTabs.abbreviatedPath(section.id.isEmpty ? nil : section.id),
                isCollapsed: section.isCollapsed, rows: section.tabs.compactMap { rowsByID[$0.id] })
        }
        if store.groupsByProject != byProject { store.groupsByProject = byProject }
        if store.projects != projects { store.projects = projects }
        store.projectOf = projectIDs
        var infos: [UUID: VerticalTabGroupInfo] = [:]
        for id in arrangement.groupIDs {
            guard let record = groupRecords[id] else { continue }
            let members = arrangement.members(of: id)
            // Group by Project draws only Pinned's groups.
            if byProject, !(members.first.map(arrangement.isPinned) ?? false) { continue }
            infos[id] = .init(
                id: id, name: record.name, color: record.color, isCollapsed: record.isCollapsed,
                isPinned: members.first.map(arrangement.isPinned) ?? false, count: members.count)
        }
        if store.groups != infos { store.groups = infos }
        var tabGroups: [String: VerticalTabs.Agent.TabGroup] = [:]
        for (tab, group) in arrangement.groupOf {
            guard let record = groupRecords[group] else { continue }
            for key in sessionKeys[tab] ?? [] {
                tabGroups[key] = .init(id: group.uuidString, name: record.name)
            }
        }
        manager.reportTabGroups(tabGroups, from: self)
        if let renaming = store.renamingGroupID, infos[renaming] == nil { store.renamingGroupID = nil }
        nextAgentTick = nextTick
        if let nextTick { manager.scheduleAgentTick(after: nextTick) }
        // Titles and groups shown in every sidebar's History drawer may have changed.
        manager.scheduleHistoryRefresh()

        // Rows first: the sidebar's first frame in a newly selected tab is current.
        if pendingSelection == nil, let selected = selectedWindow as? TerminalWindow,
           hostingView.window !== selected {
            attach(to: selected)
        }
    }

    /// Keeps pins attached to their tab: records which key each tab matched and
    /// re-keys a pin whose surface left the tab (closed split, split moved to a
    /// new tab) to a surface the tab still has.
    private func updatePinKeys() {
        var pins = manager.settings.pins
        for tab in tabs {
            guard let claimed = tab.claimedPinKey, pins.keys.contains(claimed),
                  !tab.surfaceIDs.contains(claimed), let replacement = tab.pinKey else { continue }
            pins.rekey(old: claimed, new: replacement)
        }
        if pins != manager.settings.pins { manager.settings.pins = pins }

        let matches = VerticalTabs.pinMatches(tabs: tabs, pins: pins.keys)
        let matched = Dictionary(matches.map { ($0.tab, $0.key) }, uniquingKeysWith: { a, _ in a })
        for index in tabs.indices {
            let key = matched[tabs[index].id]
            tabs[index].claimedPinKey = key
            if let window = windowsByID[tabs[index].id] {
                manager.tracker(for: window).claimedPinKey = key
            }
        }
        manager.settings.markSeen(matches.map(\.key))
    }

    // MARK: Groups

    /// Resolves each tab's group, restores the group invariants and brings
    /// the records in line, returning the arrangement to show.
    private func syncGroups(pinned: [ObjectIdentifier]) -> VerticalTabs.Arrangement {
        let context = manager.groupKeyContext(for: self)
        let groups = manager.settings.groups
        let groupOf = VerticalTabs.groupMembership(tabs: tabs, groups: groups)
        let pinnedSet = Set(pinned)
        var result = VerticalTabs.Arrangement(
            pinned: pinned, unpinned: tabs.map(\.id).filter { !pinnedSet.contains($0) }, groupOf: groupOf
        ).normalized(previous: arrangement, gatherUnpinned: !groupsByProject)
        result.groupOf = saveGroups(result, context: context).groupOf
        return result
    }

    /// Writes the records `arrangement` implies and each tab's claim.
    @discardableResult
    private func saveGroups(
        _ arrangement: VerticalTabs.Arrangement, context: VerticalTabs.GroupKeyContext? = nil,
        renaming: Set<UUID> = [], prepare: ((inout [VerticalTabs.Group]) -> Void)? = nil
    ) -> (groups: [VerticalTabs.Group], groupOf: [ObjectIdentifier: UUID]) {
        var groups = manager.settings.groups
        prepare?(&groups)
        let reconciled = VerticalTabs.reconcileGroups(
            groups, arrangement: arrangement, tabs: tabs, names: groupNames(),
            context: context ?? manager.groupKeyContext(for: self), renaming: renaming)
        // Quitting may close windows first: their groups must survive it.
        if !manager.isTerminating, manager.settings.groups != reconciled.groups {
            manager.settings.groups = reconciled.groups
        }
        for index in tabs.indices {
            let group = reconciled.groupOf[tabs[index].id]
            tabs[index].groupID = group
            if let window = windowsByID[tabs[index].id] { manager.tracker(for: window).claimedGroupID = group }
        }
        return reconciled
    }

    /// What an auto-named group is named after: each tab's project, else folder.
    private func groupNames() -> [ObjectIdentifier: String] {
        let icons = VerticalTabsProjectIconStore.shared
        var names: [ObjectIdentifier: String] = [:]
        for tab in tabs {
            if let name = icons.icon(forPath: tab.path)?.project ?? tab.folder { names[tab.id] = name }
        }
        return names
    }

    /// Expands the collapsed group a newly selected tab is in, so the
    /// selection is always visible.
    private func expandForNewSelection(_ selected: ObjectIdentifier?) {
        // A reorder moves windows through the group, briefly making them
        // main; those aren't selections.
        // Also when the selected tab's shell moved it into a collapsed project.
        guard !isReordering, let selected,
              selected != expandedForSelection || projectIDs[selected] != expandedForProject else { return }
        expandedForSelection = selected
        expandedForProject = projectIDs[selected]
        if expandProject(of: selected) { return }
        guard let group = shownGroup(of: selected) else { return }
        updateGroup(group, refresh: false) { $0.isCollapsed = false }
    }

    /// The group drawn around `id`: Group by Project draws only Pinned's.
    private func shownGroup(of id: ObjectIdentifier) -> UUID? {
        guard let group = arrangement.groupOf[id] else { return nil }
        return groupsByProject && !arrangement.isPinned(id) ? nil : group
    }

    /// Expands the collapsed project holding Open tab `id`, for every window
    /// (they share the state). Returns whether `id` is under a project.
    @discardableResult
    private func expandProject(of id: ObjectIdentifier) -> Bool {
        guard groupsByProject, let project = projectIDs[id] else { return false }
        let settings = manager.settings
        if settings.collapsedProjects.contains(project) {
            settings.collapsedProjects.remove(project)
            // Other windows show the same projects.
            let manager = manager
            DispatchQueue.main.async { manager.refreshAll() }
        }
        return true
    }

    private func updateGroup(_ id: UUID, refresh again: Bool = true, _ change: (inout VerticalTabs.Group) -> Void) {
        var groups = manager.settings.groups
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        change(&groups[index])
        guard groups != manager.settings.groups else { return }
        manager.settings.groups = groups
        if again { refresh() }
    }

    /// Makes `arrangement` real: pins, group records, claims and tab order.
    private func commit(
        _ arrangement: VerticalTabs.Arrangement?, renaming: Set<UUID> = [],
        prepare: ((inout [VerticalTabs.Group]) -> Void)? = nil
    ) {
        guard var arrangement else { return }
        var renaming = renaming
        if groupsByProject {
            keepProjectOrder()
            arrangement = parkingGroups(from: self.arrangement, to: arrangement)
            // Open's groups are hidden: a pin parking a tab from one (or
            // returning it) only moves membership for a while, so they keep
            // their name. Pinned's visible groups still rename.
            renaming.subtract(Set(self.arrangement.groupOf.values).union(arrangement.groupOf.values)
                .filter { group in !arrangement.members(of: group).contains(where: arrangement.isPinned) })
        }
        applyPins(arrangement)
        saveGroups(arrangement, renaming: renaming, prepare: prepare)
        reorderTabGroup(to: arrangement.native)
        refresh()
    }

    /// Pins the headers' current order before tabs move, so a move within
    /// a project never reshuffles projects that follow tab order.
    private func keepProjectOrder() {
        let settings = manager.settings
        let order = VerticalTabs.explicitProjectOrder(
            settings.projectOrder, visible: projection.sections.map(\.id))
        if order != settings.projectOrder { settings.projectOrder = order }
    }

    /// Open tabs' manual groups pinned away under Group by Project, to
    /// rejoin when unpinned: their cards aren't drawn, so the user never
    /// chose to leave them.
    private var parkedGroups: [ObjectIdentifier: UUID] = [:]
    /// Their records, in case pinning the last member dissolved one.
    private var parkedRecords: [UUID: VerticalTabs.Group] = [:]

    private func parkingGroups(
        from old: VerticalTabs.Arrangement, to new: VerticalTabs.Arrangement
    ) -> VerticalTabs.Arrangement {
        var result = new
        let settings = manager.settings
        for id in new.pinned where old.unpinned.contains(id) && new.groupOf[id] == nil {
            guard let group = old.groupOf[id] else { continue }
            parkedGroups[id] = group
            if let record = settings.groups.first(where: { $0.id == group }) { parkedRecords[group] = record }
        }
        for id in new.unpinned where old.isPinned(id) && new.groupOf[id] == nil {
            guard let group = parkedGroups.removeValue(forKey: id) else { continue }
            // Its group may have no tabs left in Open: bring the record back.
            if !settings.groups.contains(where: { $0.id == group }), var record = parkedRecords[group] {
                record.members = []
                settings.groups.append(record)
            }
            result.groupOf[id] = group
        }
        let live = Set(parkedGroups.values)
        parkedRecords = parkedRecords.filter { live.contains($0.key) }
        return result
    }

    private func applyPins(_ arrangement: VerticalTabs.Arrangement) {
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var pins = manager.settings.pins
        pins.setVisible(arrangement.pinned.compactMap { byID[$0] }, among: tabs)
        if pins != manager.settings.pins { manager.settings.pins = pins }
    }

    /// Groups touched by a change from `old` to `new`: auto names follow them.
    private func changedGroups(_ old: VerticalTabs.Arrangement, _ new: VerticalTabs.Arrangement?) -> Set<UUID> {
        guard let new else { return [] }
        let ids = Set(old.groupOf.values).union(new.groupOf.values)
        return ids.filter { Set(old.members(of: $0)) != Set(new.members(of: $0)) }
    }

    /// What a drag dropped where.
    enum Drop: Equatable {
        case tab(ObjectIdentifier, onto: ObjectIdentifier, zone: VerticalTabs.DropZone)
        case group(UUID, onto: ObjectIdentifier, after: Bool)
        /// Onto a section header: the end of Pinned or the start of Open.
        case tabToSection(ObjectIdentifier, pinned: Bool)
        case groupToSection(UUID, pinned: Bool)
        /// Group by Project: next to an Open tab of its own project (a pinned
        /// tab unpins into its project), keeping every group membership.
        case reorder(ObjectIdentifier, onto: ObjectIdentifier, after: Bool)
        /// A project header before or after another project.
        case project(String, onto: String, after: Bool)
    }

    func perform(_ drop: Drop) {
        refresh()
        if case let .project(dragged, target, after) = drop {
            moveProject(dragged, to: target, after: after)
            return
        }
        let old = arrangement
        let new: VerticalTabs.Arrangement?
        switch drop {
        case let .tab(id, target, zone):
            if groupsByProject, old.unpinned.contains(target) {
                new = canReorder(id, nextTo: target) ? old.reordering(id, to: target, after: zone == .after) : nil
            } else {
                new = old.movingTab(id, to: target, zone: zone)
            }
        case let .reorder(id, target, after):
            new = canReorder(id, nextTo: target) ? old.reordering(id, to: target, after: after) : nil
        case let .group(group, target, after): new = old.movingGroup(group, to: target, after: after)
        case let .tabToSection(id, pinned):
            // Open's top under Group by Project is just its project's: an Open tab stays.
            new = groupsByProject && !pinned && !old.isPinned(id) ? nil : old.movingTab(id, intoSection: pinned)
        case let .groupToSection(group, pinned): new = old.settingGroup(group, pinned: pinned)
        case .project: new = nil
        }
        commit(new, renaming: changedGroups(old, new))
    }

    /// Under Group by Project a tab only moves within its own project, or
    /// in from Pinned (filed under its project).
    private func canReorder(_ id: ObjectIdentifier, nextTo target: ObjectIdentifier) -> Bool {
        guard arrangement.unpinned.contains(target) else { return false }
        return arrangement.isPinned(id) || (projectIDs[id] != nil && projectIDs[id] == projectIDs[target])
    }

    // MARK: Projects

    func projectOf(_ id: ObjectIdentifier) -> String? { projectIDs[id] }

    private func moveProject(_ dragged: String, to target: String, after: Bool) {
        let settings = manager.settings
        guard let order = VerticalTabs.movingProject(
            dragged, to: target, after: after, order: settings.projectOrder,
            visible: projection.sections.map(\.id)) else { return }
        settings.projectOrder = order
        manager.refreshAll()
    }

    /// Collapsing the project holding the selected tab first selects the
    /// nearest tab still visible, if any.
    func setProjectCollapsed(_ project: String, _ collapsed: Bool) {
        refresh()
        let settings = manager.settings
        // What this window shows: it keeps its selection's project open even
        // when another window collapsed it.
        let shown = projection.sections.first { $0.id == project }?.isCollapsed
            ?? settings.collapsedProjects.contains(project)
        guard shown != collapsed else { return }
        if collapsed, let selected = tabs.first(where: \.isSelected), projectIDs[selected.id] == project,
           let section = projection.sections.first(where: { $0.id == project }) {
            let hidden = sections.hidden.union(section.tabs.map(\.id))
            if let nearest = VerticalTabs.nearestVisible(to: selected.id, in: sections.visual, hidden: hidden) {
                select(nearest.id)
            }
        }
        if collapsed { settings.collapsedProjects.insert(project) } else { settings.collapsedProjects.remove(project) }
        manager.refreshAll()
    }

    /// `move_tab` under Group by Project: steps a tab within its own
    /// project, or within Pinned, stopping at its ends. Returns false to
    /// leave the move to AppKit (off).
    func moveTab(_ id: ObjectIdentifier, by amount: Int) -> Bool {
        guard groupsByProject else { return false }
        refresh()
        if arrangement.isPinned(id) {
            if let (target, after) = VerticalTabs.moveTarget(id, by: amount, in: sections.pinned.map(\.id)) {
                var new = arrangement
                new.pinned.removeAll { $0 == id }
                if let index = new.pinned.firstIndex(of: target) {
                    new.pinned.insert(id, at: after ? index + 1 : index)
                    commit(new.normalized(previous: arrangement, gatherUnpinned: false))
                }
            }
            return true
        }
        guard arrangement.unpinned.contains(id),
              let section = projection.sections.first(where: { $0.tabs.contains { $0.id == id } }) else { return false }
        if let (target, after) = VerticalTabs.moveTarget(id, by: amount, in: section.tabs.map(\.id)) {
            commit(arrangement.reordering(id, to: target, after: after))
        }
        return true
    }

    /// Where a project's `+` opens: the directory its tabs share (see
    /// `VerticalTabs.groupWorkingDirectory`), else the project folder.
    func newTabDirectory(inProject project: String) -> String? {
        guard !project.isEmpty else { return nil }
        let members = projection.sections.first { $0.id == project }?.tabs ?? []
        let selected = tabGroup?.selectedWindow.map(ObjectIdentifier.init)
        return VerticalTabs.groupWorkingDirectory(
            pwds: members.map(\.path), selected: selected.flatMap { id in members.firstIndex { $0.id == id } })
            ?? (VerticalTabs.isDirectory(project) ? project : nil)
    }

    /// A project header's `+`: a selected tab after the project's last, in
    /// its directory. See `newTab(inGroup:)` for the timing and repeat clicks.
    func newTab(inProject project: String, repeatClicks: Bool = false) {
        DispatchQueue.main.async { [weak self] in self?.makeTab(inProject: project) }
        if repeatClicks, let event = NSApp.currentEvent, let spot = Self.screenLocation(of: event) {
            catchRepeatClicks(at: spot) { [weak self] in self?.makeTab(inProject: project) }
        }
    }

    private func makeTab(inProject project: String) {
        refresh()
        let anchorID = projection.sections.first { $0.id == project }?.tabs.last?.id
            ?? tabGroup?.selectedWindow.map(ObjectIdentifier.init)
        guard let anchorID, let anchor = windowsByID[anchorID], let parent = anchor.terminalController else { return }
        var config = parent.focusedSurface?.surface.map {
            Ghostty.SurfaceConfiguration(from: ghostty_surface_inherited_config($0, GHOSTTY_SURFACE_CONTEXT_TAB))
        } ?? Ghostty.SurfaceConfiguration()
        config.context = GHOSTTY_SURFACE_CONTEXT_TAB
        let directory = newTabDirectory(inProject: project)
        if let directory { config.workingDirectory = directory }
        // Filed under the project from its first frame: its directory stands
        // in until the shell reports one, and a collapsed project opens.
        guard let controller = TerminalController.newTab(
            parent.ghostty, from: anchor, withBaseConfig: config, registerUndo: false, ordered: .above,
            requireTab: true, onTabCreated: { [weak self] controller in
                guard let self, let window = controller.window as? TerminalWindow else { return }
                if let directory { manager.tracker(for: window).lastPwd = directory }
                manager.settings.collapsedProjects.remove(project)
            }) else { return }
        registerNewTabUndo(controller, undoManager: parent.undoManager, name: "New Tab in Project") { [weak self] in
            self?.makeTab(inProject: project)
        }
        manager.refreshAll()
    }

    func groupID(of id: ObjectIdentifier) -> UUID? { arrangement.groupOf[id] }

    /// A tab picked outright (Cmd+N, even the one already selected) is shown.
    func expandGroup(of id: ObjectIdentifier) {
        if expandProject(of: id) {
            refresh()
            return
        }
        guard let group = shownGroup(of: id) else { return }
        updateGroup(group) { $0.isCollapsed = false }
    }

    /// `New Group` on a tab: a group of just this tab, to park others in.
    func newGroup(with id: ObjectIdentifier) {
        refresh()
        guard arrangement.contains(id), arrangement.groupOf[id] == nil else { return }
        let group = UUID()
        var new = arrangement
        new.groupOf[id] = group
        commit(new, renaming: [group])
    }

    func addToGroup(_ id: ObjectIdentifier, group: UUID) {
        refresh()
        guard let last = arrangement.members(of: group).last else { return }
        let old = arrangement
        let new = last == id ? nil : old.movingTab(id, to: last, zone: .after)
        commit(new, renaming: changedGroups(old, new))
    }

    func removeFromGroup(_ id: ObjectIdentifier) {
        refresh()
        let old = arrangement
        let new = old.removingFromGroup(id)
        commit(new, renaming: changedGroups(old, new))
    }

    func ungroup(_ group: UUID) {
        // Its tabs pinned away under Group by Project don't rejoin it later.
        parkedGroups = parkedGroups.filter { $0.value != group }
        parkedRecords[group] = nil
        refresh()
        commit(arrangement.ungrouping(group))
    }

    func setGroupPinned(_ group: UUID, _ pinned: Bool) {
        refresh()
        commit(arrangement.settingGroup(group, pinned: pinned))
    }

    func setGroupColor(_ group: UUID, _ color: VerticalTabs.GroupColor) {
        updateGroup(group) { $0.color = color }
    }

    /// A rename (even to nothing) is the user's: the name stops following the tabs.
    func renameGroup(_ group: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != groupName(group) else { return }
        updateGroup(group) {
            $0.name = trimmed
            $0.nameIsAuto = false
        }
    }

    func groupName(_ group: UUID) -> String {
        manager.settings.groups.first { $0.id == group }?.name ?? ""
    }

    /// Collapsing the group holding the selected tab first selects the
    /// nearest tab still visible, if any.
    func setGroupCollapsed(_ group: UUID, _ collapsed: Bool) {
        refresh()
        if collapsed, let selected = tabs.first(where: \.isSelected), arrangement.groupOf[selected.id] == group {
            let hidden = sections.hidden.union(arrangement.members(of: group))
            if let nearest = VerticalTabs.nearestVisible(to: selected.id, in: sections.visual, hidden: hidden) {
                select(nearest.id)
            }
        }
        updateGroup(group) { $0.isCollapsed = collapsed }
    }

    /// Closes every tab in the group, confirming first like Ghostty's own
    /// close commands when a process is running, and for several tabs.
    func closeGroup(_ group: UUID) {
        let controllers = arrangement.members(of: group).compactMap { windowsByID[$0]?.terminalController }
        guard let first = controllers.first else { return }
        let busy = controllers.contains { $0.surfaceTree.contains(where: { $0.needsConfirmQuit }) }
        let closeAll = {
            first.undoManager?.beginUndoGrouping()
            for controller in controllers { controller.closeTabImmediately(registerRedo: false) }
            first.undoManager?.setActionName("Close Group")
            first.undoManager?.endUndoGrouping()
        }
        guard busy || controllers.count > 1 else {
            DispatchQueue.main.async { closeAll() }
            return
        }
        let anchor = (tabGroup?.selectedWindow as? TerminalWindow)?.terminalController ?? first
        anchor.confirmClose(
            messageText: "Close Group?",
            informativeText: busy
                ? "At least one tab in the group still has a running process. If you close the group the process will be killed."
                : "All \(controllers.count) tabs in the group will close."
        ) { closeAll() }
    }

    func window(for shortcut: VerticalTabs.Shortcut) -> NSWindow? {
        guard let tab = sections.tab(for: shortcut) else { return nil }
        return windowsByID[tab.id]
    }

    func isPinned(_ id: ObjectIdentifier) -> Bool {
        sections.pinned.contains { $0.id == id }
    }

    // MARK: Actions

    // MARK: History drawer

    /// A History drawer row (its tab's window): like that many Back or Forward presses.
    func jumpHistory(to window: ObjectIdentifier) {
        // After the click, like `select`, so the sidebar isn't reparented mid-event.
        // The entry is found then, by tab: a prune or promotion may have moved it.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let history = TabHistory.shared
                guard let index = history.tabs.firstIndex(where: {
                    ($0 as? TerminalController)?.window.map(ObjectIdentifier.init) == window
                }) else { return }
                history.jump(to: index)
            }
        }
    }

    func historyBack() {
        DispatchQueue.main.async { _ = MainActor.assumeIsolated { TabHistory.shared.back() } }
    }

    func historyForward() {
        DispatchQueue.main.async { _ = MainActor.assumeIsolated { TabHistory.shared.forward() } }
    }

    func select(_ id: ObjectIdentifier) {
        guard let window = windowsByID[id] else { return }
        // An explicit pick expands its project or group, even when the tab
        // was already selected; first, so its row is drawn when the
        // selection scrolls to it.
        if expandProject(of: id) {
            refresh()
        } else if let group = shownGroup(of: id) {
            updateGroup(group, refresh: false) { $0.isCollapsed = false }
        }
        // Highlight now; switch after the current SwiftUI event so the sidebar
        // isn't reparented mid-event, then hand keyboard focus to the terminal.
        store.markSelected(id)
        pendingSelection = id
        // A click reads the tab: its reply acks at once, with no dwell.
        if let terminal = window as? TerminalWindow { manager.markExplicitSelection(terminal) }
        DispatchQueue.main.async { [weak self] in
            self?.pendingSelection = nil
            window.makeKeyAndOrderFront(nil)
            if let surface = window.terminalController?.focusedSurface {
                window.makeFirstResponder(surface)
            }
            // Also covers a switch AppKit refused or that posted no notification.
            self?.refresh()
            // Clicking the tab already selected changes no focus to trigger it.
            self?.manager.evaluateAck()
        }
    }

    /// A grouped tab leaves its group to change sections; a group's only
    /// tab takes the group along.
    func togglePin(_ id: ObjectIdentifier) {
        refresh()
        let old = arrangement
        let new = old.togglingPin(id, gatherUnpinned: !groupsByProject)
        commit(new, renaming: changedGroups(old, new))
    }

    func close(_ id: ObjectIdentifier) {
        guard let controller = windowsByID[id]?.terminalController else { return }
        DispatchQueue.main.async { controller.closeTab(nil) }
    }

    func idleTabIDs(olderThan interval: TimeInterval, now: Date = Date()) -> [ObjectIdentifier] {
        guard let selected = tabGroup?.selectedWindow else { return [] }
        return sections.idleTabIDs(olderThan: interval, now: now, selectedID: ObjectIdentifier(selected))
    }

    func closeIdleTabs(olderThan interval: TimeInterval, offered: Set<ObjectIdentifier>) {
        // AppKit must finish menu tracking before any windows disappear.
        Task { @MainActor [weak self] in
            guard let self,
                  let anchor = (self.tabGroup?.selectedWindow as? TerminalWindow)?.terminalController else { return }
            let controllers = self.idleControllers(olderThan: interval, offered: offered)
            guard !controllers.isEmpty else { return }

            guard controllers.contains(where: { $0.surfaceTree.contains(where: { $0.needsConfirmQuit }) }) else {
                self.closeIdleControllers(controllers, from: anchor)
                return
            }

            let response = await anchor.confirmCloseAsync(
                messageText: "Close Idle Tabs?",
                informativeText: "At least one of these tabs still has a running process. Closing the tab will kill it.")
            guard response == .alertFirstButtonReturn else { return }
            // A tab can become selected, pinned, or active while the sheet is open.
            self.closeIdleControllers(self.idleControllers(olderThan: interval, offered: offered), from: anchor)
        }
    }

    private func idleControllers(olderThan interval: TimeInterval, offered: Set<ObjectIdentifier>) -> [TerminalController] {
        refresh(enforceOrder: false)
        return idleTabIDs(olderThan: interval).compactMap { id in
            offered.contains(id) ? windowsByID[id]?.terminalController : nil
        }
    }

    private func closeIdleControllers(_ controllers: [TerminalController], from anchor: TerminalController) {
        guard !controllers.isEmpty else { return }
        let undoManager = anchor.undoManager
        undoManager?.beginUndoGrouping()
        for controller in controllers { controller.closeTabImmediately(registerRedo: false) }
        undoManager?.setActionName("Close Idle Tabs")
        undoManager?.endUndoGrouping()
    }

    func closeOthers(_ id: ObjectIdentifier) {
        guard let controller = windowsByID[id]?.terminalController else { return }
        DispatchQueue.main.async { controller.closeOtherTabs(nil) }
    }

    func newTab() {
        guard let controller = (tabGroup?.selectedWindow as? TerminalWindow)?.terminalController else { return }
        DispatchQueue.main.async { controller.newTab(nil) }
    }

    /// Where `newTab(inGroup:)` would open: see `VerticalTabs.groupWorkingDirectory`.
    func newTabDirectory(inGroup group: UUID) -> String? {
        let members = arrangement.members(of: group)
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let selected = tabGroup?.selectedWindow.map(ObjectIdentifier.init)
        return VerticalTabs.groupWorkingDirectory(
            pwds: members.map { byID[$0]?.path }, selected: selected.flatMap(members.firstIndex(of:)))
    }

    /// The group's `+`: a tab at the end of the group, selected, in the
    /// directory its tabs share (not the selected tab's, which
    /// `tab-inherit-working-directory` would pick).
    ///
    /// After the current SwiftUI event, like `select`: the new tab's
    /// selection reparents the sidebar.
    ///
    /// - Parameter repeatClicks: from the button: a quick second click
    ///   (under ~250 ms) lands while the new tab's window takes over, and
    ///   never reaches the button. Until the double-click interval passes,
    ///   another click at the same spot makes another tab here instead.
    func newTab(inGroup group: UUID, repeatClicks: Bool = false) {
        DispatchQueue.main.async { [weak self] in self?.makeTab(inGroup: group) }
        if repeatClicks, let event = NSApp.currentEvent, let spot = Self.screenLocation(of: event) {
            catchRepeatClicks(at: spot) { [weak self] in self?.makeTab(inGroup: group) }
        }
    }

    /// Where a mouse click was, on screen; nil for anything else (an
    /// accessibility press, a key).
    private static func screenLocation(of event: NSEvent) -> NSPoint? {
        guard [.leftMouseDown, .leftMouseUp].contains(event.type) else { return nil }
        guard let window = event.window else { return event.locationInWindow }
        return window.convertPoint(toScreen: event.locationInWindow)
    }

    private func catchRepeatClicks(at spot: NSPoint, make: @escaping () -> Void) {
        endRepeatClicks()
        repeatClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, event.clickCount >= 2, let here = Self.screenLocation(of: event),
                  abs(here.x - spot.x) <= 4, abs(here.y - spot.y) <= 4 else { return event }
            // Now, inside this click's own event, so each tab is its own
            // undo step; SwiftUI never sees the consumed click.
            make()
            catchRepeatClicks(at: spot, make: make)
            return nil
        }
        let monitor = repeatClickMonitor
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval) { [weak self] in
            guard let self, let monitor, repeatClickMonitor.map({ $0 as AnyObject === monitor as AnyObject }) ?? false
            else { return }
            endRepeatClicks()
        }
    }

    private func endRepeatClicks() {
        if let monitor = repeatClickMonitor { NSEvent.removeMonitor(monitor) }
        repeatClickMonitor = nil
    }

    private func makeTab(inGroup group: UUID) {
        refresh()
        guard let last = arrangement.members(of: group).last,
              let anchor = windowsByID[last], let parent = anchor.terminalController else { return }
        // The anchor's inherited settings (font size), as Cmd+T would give it.
        // An explicit directory beats the one libghostty would inherit.
        var config = parent.focusedSurface?.surface.map {
            Ghostty.SurfaceConfiguration(from: ghostty_surface_inherited_config($0, GHOSTTY_SURFACE_CONTEXT_TAB))
        } ?? Ghostty.SurfaceConfiguration()
        config.context = GHOSTTY_SURFACE_CONTEXT_TAB
        if let directory = newTabDirectory(inGroup: group) { config.workingDirectory = directory }
        // Just after the group's last tab, whatever `window-new-tab-position`
        // says; never a standalone window. Claimed and expanded once
        // attached, before it's selected: that selection refreshes the
        // sidebar, which mustn't see it loose. Our own undo: the stock one
        // redoes as a loose tab at the default spot.
        guard let controller = TerminalController.newTab(
            parent.ghostty, from: anchor, withBaseConfig: config, registerUndo: false, ordered: .above,
            requireTab: true, onTabCreated: { [weak self] controller in
                guard let self, let window = controller.window as? TerminalWindow else { return }
                manager.tracker(for: window).claimedGroupID = group
                updateGroup(group, refresh: false) { $0.isCollapsed = false }
            }),
            let window = controller.window as? TerminalWindow else { return }
        registerNewTabUndo(controller, undoManager: parent.undoManager, name: "New Tab in Group") { [weak self] in
            self?.makeTab(inGroup: group)
        }
        refresh()
        // Normalizing could still have placed it elsewhere: put it last.
        let id = ObjectIdentifier(window)
        if arrangement.groupOf[id] != group || arrangement.members(of: group).last != id {
            addToGroup(id, group: group)
        }
    }

    /// Undo closes the tab, as Cmd+T's does; redo makes a new one where it
    /// was (`remake`: in the group or project).
    private func registerNewTabUndo(
        _ controller: TerminalController, undoManager: ExpiringUndoManager?, name: String,
        remake: @escaping () -> Void
    ) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: controller, expiresAfter: controller.undoExpiration) { target in
            // Deferred, like the stock undo (https://github.com/ghostty-org/ghostty/pull/9512).
            DispatchQueue.main.async {
                undoManager.disableUndoRegistration { target.closeTab(nil) }
            }
            // Registered while undoing, so it's the redo. Its new tab
            // registers the next undo the same way.
            undoManager.registerUndo(withTarget: target.ghostty, expiresAfter: target.undoExpiration) { _ in
                // Now, so its undo registers as this redo's inverse.
                remake()
            }
        }
        undoManager.setActionName(name)
    }

    func resolveTitle(_ suggestion: VerticalTabs.Agent.TitleSuggestion, action: VerticalTabs.Agent.TitleAction) {
        manager.resolveTitle(key: suggestion.sessionKey, action: action)
    }

    func copyTitle(_ id: ObjectIdentifier) {
        guard let title = tabs.first(where: { $0.id == id })?.title else { return }
        copyToPasteboard(title)
    }

    /// A tab's splits, focused first, then the rest of the tree in order.
    static func orderedSurfaces(_ controller: BaseTerminalController) -> [Ghostty.SurfaceView] {
        let focused = controller.focusedSurface
        return [focused].compactMap { $0 } + controller.surfaceTree.filter { $0 !== focused }
    }

    /// Whether the tab was named in Ghostty: Rename Tab (the controller's
    /// override) or Change Terminal Title (the focused split's).
    static func hasCustomTitle(_ controller: BaseTerminalController?) -> Bool {
        guard let controller else { return false }
        if !(controller.titleOverride ?? "").isEmpty { return true }
        return MainActor.assumeIsolated { !(controller.focusedSurface?.titleOverride ?? "").isEmpty }
    }

    /// What `agentd` matching needs from a split. Main thread only, like
    /// every sidebar refresh.
    static func agentTerminal(_ surface: Ghostty.SurfaceView) -> VerticalTabs.Agent.Snapshot.Terminal {
        MainActor.assumeIsolated {
            let pid = surface.surfaceModel?.foregroundPID.flatMap { Int32(exactly: $0) }
            return .init(
                surfaceID: surface.id.uuidString,
                pids: pid.map { [$0] } ?? [],
                tty: surface.surfaceModel?.ttyName)
        }
    }

    /// `<sessionId> (<peerId>)` for the agent session in this tab (from
    /// `agentd` when it knows one), else the focused surface's UUID.
    @MainActor
    func copyID(_ id: ObjectIdentifier) {
        guard let controller = windowsByID[id]?.terminalController else { return }
        let surfaces = Self.orderedSurfaces(controller)
        let agents = manager.agentSnapshot
        // Split by split, so the focused split's own session (from either
        // source) beats a sibling's.
        if !agents.isEmpty {
            // One read of the session files for every split.
            let candidates = VerticalTabsAgentLookup.candidates()
            for surface in surfaces {
                if let session = agents.session(for: Self.agentTerminal(surface)),
                   !session.nativeId.isEmpty, !session.peerName.isEmpty {
                    return copyToPasteboard("\(session.nativeId) (\(session.peerName))")
                }
                let terminal = VerticalTabsAgentLookup.Terminal(
                    ttyName: surface.surfaceModel?.ttyName, foregroundPID: surface.surfaceModel?.foregroundPID)
                if let session = VerticalTabsAgentLookup.session(for: [terminal], candidates: candidates) {
                    return copyToPasteboard(session.copyText)
                }
            }
            if let surface = surfaces.first { copyToPasteboard(surface.id.uuidString) }
            return
        }
        let terminals = surfaces.map {
            VerticalTabsAgentLookup.Terminal(
                ttyName: $0.surfaceModel?.ttyName, foregroundPID: $0.surfaceModel?.foregroundPID)
        }
        if let session = VerticalTabsAgentLookup.session(for: terminals) {
            copyToPasteboard(session.copyText)
        } else if let surface = surfaces.first {
            copyToPasteboard(surface.id.uuidString)
        }
    }

    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    func renameText(for id: ObjectIdentifier) -> String {
        guard let window = windowsByID[id] else { return "" }
        return window.terminalController?.titleOverride ?? tabs.first { $0.id == id }?.title ?? window.title
    }

    func rename(_ id: ObjectIdentifier, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        windowsByID[id]?.terminalController?.titleOverride = trimmed.isEmpty ? nil : trimmed
        scheduleRefresh()
    }

    func focusTerminal() {
        guard let window = tabGroup?.selectedWindow as? TerminalWindow,
              let surface = window.terminalController?.focusedSurface else { return }
        DispatchQueue.main.async {
            window.makeFirstResponder(surface)
        }
    }

    // MARK: Tab group order

    private func reorderTabGroup(to order: [ObjectIdentifier]) {
        guard let tabGroup else { return }
        let desired = order.compactMap { windowsByID[$0] }
        guard desired.count == tabGroup.windows.count,
              tabGroup.windows.map(ObjectIdentifier.init) != order else { return }
        let selected = tabGroup.selectedWindow
        let wasKey = selected?.isKeyWindow ?? false
        isReordering = true
        defer { isReordering = false }

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        // Chain each window directly after its predecessor; once every link holds,
        // the whole group is in `desired` order.
        for (index, window) in desired.enumerated() where index > 0 {
            let current = tabGroup.windows
            let previous = desired[index - 1]
            if let at = current.firstIndex(of: window), let before = current.firstIndex(of: previous),
               at == before + 1 { continue }
            tabGroup.removeWindow(window)
            previous.addTabbedWindowSafely(window, ordered: .above)
        }
        if let selected {
            tabGroup.selectedWindow = selected
            if wasKey { selected.makeKeyAndOrderFront(nil) }
        }
        NSAnimationContext.endGrouping()

        (selected?.windowController as? TerminalController)?.relabelTabs()
    }
}
