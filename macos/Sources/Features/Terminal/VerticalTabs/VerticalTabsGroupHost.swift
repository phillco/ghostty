import AppKit
import GhosttyKit
import SwiftUI

/// One row as the sidebar draws it.
struct VerticalTabRow: Identifiable, Equatable {
    let id: VerticalTabs.RowID
    /// The tab (window) this row belongs to: order, pins and groups are its.
    let tabID: ObjectIdentifier
    /// The split this row is; nil for a whole-tab row.
    var surfaceID: UUID?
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
    /// Another split on screen in the selected tab: a dashed outline.
    var isVisiblePartner = false
    /// The tab's first split, or its only row.
    var isPrimaryPane = true
    /// The split icon; nil unless the tab has several rows.
    var split: VerticalTabs.SplitBadge?
    let isPinned: Bool
    /// `agentd` status; nil for plain shells or without the daemon.
    var status: VerticalTabs.Agent.Display?
    var awaitingKind: String = ""
    /// The failed turn's one-line summary while `status` is `.error`.
    var errorDetail: String = ""
    /// Any split is busy (working, awaiting, waiting, background work), even under an `.error` status.
    var hasActiveSplit = false
    /// The unread/activity bar, independent of `status`.
    var edge: VerticalTabs.Agent.EdgeMark?
    var badge = VerticalTabs.Agent.Badge()
    /// Note and child job lines for the tooltip.
    var details: [String] = []
    /// The tab group (card) this row is in.
    var groupID: UUID?
    /// Under a Group by Project header: that project's name, so line 2
    /// doesn't repeat it, and the row draws no project icon of its own
    /// (an adopted row from another project still does).
    var projectLabel: String?

    var inProjectGroup: Bool { projectLabel != nil }
    /// Closing it closes just this split.
    var isSplit: Bool { split != nil }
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
    /// Tabs with a row here (a split tab counts once).
    var tabCount = 0
    /// Its icon is generated or missing, so the header offers Regenerate Icon.
    var canRegenerateIcon = false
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

/// One item in Open under Group by Project: a project section, a manual
/// group's card, or a standalone tab's rows.
enum VerticalTabOpenItem: Identifiable, Equatable {
    case project(VerticalTabProjectInfo)
    case group(UUID, rows: [VerticalTabRow])
    /// Its `tab:` key, and its rows (several for a split tab).
    case tab(String, rows: [VerticalTabRow])

    var id: String {
        switch self {
        case .project(let info): return info.id
        case .group(let id, _): return VerticalTabs.openSectionKey(group: id)
        case .tab(let key, _): return key
        }
    }

    var rows: [VerticalTabRow] {
        switch self {
        case .project(let info): return info.rows
        case .group(_, let rows), .tab(_, let rows): return rows
        }
    }

    /// A project section showing its rows.
    var isExpandedProject: Bool {
        if case .project(let info) = self { return !info.isCollapsed }
        return false
    }

    func with(rows transform: ([VerticalTabRow]) -> [VerticalTabRow]) -> Self {
        switch self {
        case .project(var info):
            info.rows = transform(info.rows)
            return .project(info)
        case let .group(id, rows): return .group(id, rows: transform(rows))
        case let .tab(key, rows): return .tab(key, rows: transform(rows))
        }
    }
}

/// What the sidebar view renders and the actions it can take.
final class VerticalTabsStore: ObservableObject {
    @Published var pinned: [VerticalTabRow] = []
    /// Open's rows in sidebar order (each project's and group's, in turn,
    /// under Group by Project).
    @Published var open: [VerticalTabRow] = []
    /// The History drawer: `TabHistory` as this sidebar shows it.
    @Published var history = VerticalTabs.HistoryState()
    @Published var isHistoryPeeking = false
    /// The Inbox as it is now (every window's tabs, as this sidebar labels them).
    @Published private(set) var inbox = VerticalTabs.InboxState()
    /// Held while the pointer is over the Inbox; see `InboxFreeze`. Here,
    /// not in the drawer's `@State`: a tab switch in this window moves the
    /// sidebar between windows, which ends a SwiftUI hover.
    @Published private(set) var inboxFreeze: VerticalTabs.InboxFreeze?
    /// Each row as last seen, for a frozen slot whose tab stopped qualifying.
    private var inboxLast: [ObjectIdentifier: VerticalTabs.InboxRow] = [:]
    /// Every open tab, for dropping closed ones from frozen slots.
    private var openTabIDs = Set<ObjectIdentifier>()
    /// The Inbox list, for checking where the pointer really is.
    weak var inboxListView: NSView?
    /// A menu opened over a held Inbox: its row's context menu, say. The
    /// hover that ends meanwhile never thaws; the menu's end checks again.
    var isInboxMenuOpen = false
    /// Sent: open agent tabs by your last message to them (every window's tabs).
    @Published var sent = VerticalTabs.SentState()
    /// The drawer lists' hover card: one panel for this sidebar, reused row to row and list to list.
    let drawerTooltip = VerticalTabsHoverTooltip()
    @Published var renamingID: VerticalTabs.RowID?
    /// Groups by ID, for the cards; rows say which they're in.
    @Published var groups: [UUID: VerticalTabGroupInfo] = [:]
    @Published var renamingGroupID: UUID?
    /// Group by Project's Open: project sections and group cards, in
    /// order; empty while it's off.
    @Published var openItems: [VerticalTabOpenItem] = []
    @Published var groupsByProject = false

    /// The drag in flight. Its own object: only drop overlays observe it.
    let drag = VerticalTabsDragState()

    // Lookups for drops, rebuilt each refresh (never published).

    /// Each loose Open row's project section (after placements), while
    /// grouping by project.
    var projectOf: [VerticalTabs.RowID: String] = [:]
    /// Every row's detected project (pinned, grouped and placed rows too),
    /// while grouping by project.
    var detectedProjectOfRow: [VerticalTabs.RowID: String] = [:]
    /// Each standalone tab's `tab:` key in Open's order.
    var standaloneKeyOfTab: [ObjectIdentifier: String] = [:]
    /// A placed tab's way back to its detected projects: the menu item's title.
    @Published var returnTitles: [ObjectIdentifier: String] = [:]
    /// Each row's place in its tab's run of split rows (index, count).
    var splitRunIndex: [VerticalTabs.RowID: (index: Int, count: Int)] = [:]
    var projectInfo: [String: VerticalTabProjectInfo] = [:]
    /// Each group's tabs, in order (a split tab once).
    var groupTabIDs: [UUID: [ObjectIdentifier]] = [:]
    var groupOfTab: [ObjectIdentifier: UUID] = [:]
    var pinnedTabIDs: Set<ObjectIdentifier> = []
    var pinnedGroupIDs: Set<UUID> = []
    /// The first and last row of each row's run of its tab's splits, in the
    /// list it's drawn in: drop lines go around a split tab's whole run.
    var splitRunBounds: [VerticalTabs.RowID: (first: VerticalTabs.RowID, last: VerticalTabs.RowID)] = [:]

    /// What the sidebar draws for the drop under the pointer.
    struct DropIndicator: Equatable {
        enum Mark: Equatable {
            /// An insertion line before or after a row.
            case line(VerticalTabs.RowID, after: Bool)
            /// The row outlined: dropping makes a group of the two tabs.
            case makeGroup(VerticalTabs.RowID)
            /// A line just outside a group's card.
            case groupEdge(UUID, after: Bool)
            /// Only the card brightens (a drop onto its pill).
            case none
            /// A section header: the drop lands at its end of Pinned or start of Open.
            case section(pinned: Bool)
            /// A line before or after a project's header and rows.
            case projectEdge(String, after: Bool)
            /// A project header lights: the tab goes to the top of that project.
            case project(String)
            /// Below Open's last item.
            case tail
        }

        var mark: Mark
        /// The card the drop lands in, drawn brighter.
        var group: UUID?
    }

    weak var host: VerticalTabsGroupHost?

    /// The Inbox rows to draw: live, or laid into the frozen slots.
    var displayedInbox: [VerticalTabs.InboxRow] {
        guard let inboxFreeze else { return inbox.rows }
        return inboxFreeze.apply(live: inbox.rows, last: inboxLast, open: openTabIDs).items
    }

    func setInbox(_ state: VerticalTabs.InboxState, open: Set<ObjectIdentifier>) {
        openTabIDs = open
        for row in state.rows { inboxLast[row.id] = row }
        inboxLast = inboxLast.filter { open.contains($0.key) }
        if let freeze = inboxFreeze {
            // Appended rows keep the slot they were first given.
            let next = freeze.apply(live: state.rows, last: inboxLast, open: open).freeze
            if next != freeze { inboxFreeze = next }
        } else {
            let live = Set(state.rows.map(\.id))
            inboxLast = inboxLast.filter { live.contains($0.key) }
        }
        if state != inbox { inbox = state }
    }

    /// Holds the Inbox's rows and layout where they are drawn now.
    func freezeInbox(columns: VerticalTabs.HistoryColumns, tier: VerticalTabs.HistoryWidthTier?) {
        guard inboxFreeze == nil else { return }
        inboxFreeze = .init(items: inbox.rows, columns: columns, tier: tier)
    }

    func thawInbox() {
        guard inboxFreeze != nil else { return }
        inboxFreeze = nil
        isInboxMenuOpen = false
        let live = Set(inbox.rows.map(\.id))
        inboxLast = inboxLast.filter { live.contains($0.key) }
    }

    /// A hover ended: thaws on the next turn, unless the pointer is still
    /// over the list (a tab switch reattaching the sidebar ends hovers too).
    func pointerLeftInbox() {
        DispatchQueue.main.async { [weak self] in
            guard let self, inboxFreeze != nil, !isInboxMenuOpen else { return }
            if let view = inboxListView, let window = view.window {
                let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
                if frame.contains(NSEvent.mouseLocation) { return }
            }
            thawInbox()
        }
    }

    /// Each row's accessibility identifier, back to the row; rebuilt each refresh.
    private(set) var rowsByAccessibilityIdentifier: [String: VerticalTabs.RowID] = [:]

    static func accessibilityIdentifier(of id: VerticalTabs.RowID) -> String {
        "vertical-tab-row:\(id)"
    }

    /// The row whose accessibility element is (or contains) `element`.
    func row(atAccessibilityElement element: Any?) -> VerticalTabs.RowID? {
        var current = element as? NSObject
        for _ in 0..<16 {
            guard let node = current else { return nil }
            if let identifier = Self.accessibility(node, "accessibilityIdentifier") as? String,
               let id = rowsByAccessibilityIdentifier[identifier] {
                return id
            }
            current = Self.accessibility(node, "accessibilityParent") as? NSObject
        }
        return nil
    }

    /// An accessibility getter by selector: SwiftUI's hit-test results answer
    /// NSAccessibility's methods without Swift seeing them as conforming.
    private static func accessibility(_ node: NSObject, _ getter: String) -> Any? {
        let selector = NSSelectorFromString(getter)
        guard node.responds(to: selector) else { return nil }
        return node.perform(selector)?.takeUnretainedValue()
    }

    func dismissHistoryPeek() -> Bool {
        guard isHistoryPeeking else { return false }
        isHistoryPeeking = false
        return true
    }

    /// Groups in sidebar order.
    var groupOrder: [UUID] {
        var seen = Set<UUID>()
        return (pinned + open).compactMap(\.groupID).filter { seen.insert($0).inserted }
    }

    /// Every row in sidebar order.
    var allRows: [VerticalTabRow] { pinned + open }

    /// The first section header (Pinned, else the first project) carries
    /// the sidebar's `+` and `⋯`. A plain list keeps a bar of its own, and
    /// so does Open led by a group card, whose own `+` and `⋯` would sit
    /// beside them, or by a standalone tab, which has no header.
    var controlsInFirstHeader: Bool {
        if !pinned.isEmpty { return true }
        guard groupsByProject, case .project? = openItems.first else { return false }
        return true
    }

    /// Rebuilds the drop lookups from the rows just published.
    func indexRows() {
        var groupTabs: [UUID: [ObjectIdentifier]] = [:]
        var groupOf: [ObjectIdentifier: UUID] = [:]
        var pinnedGroups = Set<UUID>()
        for row in pinned + open {
            guard let group = row.groupID else { continue }
            if groupTabs[group]?.last != row.tabID { groupTabs[group, default: []].append(row.tabID) }
            groupOf[row.tabID] = group
            if row.isPinned { pinnedGroups.insert(group) }
        }
        groupTabIDs = groupTabs
        groupOfTab = groupOf
        pinnedGroupIDs = pinnedGroups
        pinnedTabIDs = Set(pinned.map(\.tabID))
        projectInfo = Dictionary(
            openItems.compactMap { if case .project(let info) = $0 { (info.id, info) } else { nil } },
            uniquingKeysWith: { a, _ in a })
        // The lists rows are drawn in: a split tab's run never spans two.
        let lists = groupsByProject ? [pinned] + openItems.map(\.rows) : [pinned, open]
        var bounds: [VerticalTabs.RowID: (first: VerticalTabs.RowID, last: VerticalTabs.RowID)] = [:]
        var runIndex: [VerticalTabs.RowID: (index: Int, count: Int)] = [:]
        for list in lists {
            var start = 0
            while start < list.count {
                var end = start
                while end + 1 < list.count, list[end + 1].tabID == list[start].tabID { end += 1 }
                for index in start...end {
                    bounds[list[index].id] = (list[start].id, list[end].id)
                    runIndex[list[index].id] = (index - start, end - start + 1)
                }
                start = end + 1
            }
        }
        splitRunBounds = bounds
        splitRunIndex = runIndex
        rowsByAccessibilityIdentifier = Dictionary(
            (pinned + open).map { (Self.accessibilityIdentifier(of: $0.id), $0.id) }, uniquingKeysWith: { a, _ in a })
    }

    /// Moves the selection highlight now, before the window switch catches up:
    /// `id` selected, the rest of its tab's splits on screen beside it.
    func markSelected(_ id: VerticalTabs.RowID) {
        guard let target = allRows.first(where: { $0.id == id }) else { return }
        // Reaching a split hidden by zoom unzooms (or zooms it instead).
        let revealsAll = target.split?.isHiddenByZoom ?? false
        func mark(_ rows: [VerticalTabRow]) -> [VerticalTabRow] {
            rows.map { row in
                var row = row
                row.isSelected = row.id == id
                row.isVisiblePartner = row.tabID == target.tabID && row.id != id
                    && (revealsAll || !(row.split?.isHiddenByZoom ?? false))
                row.split?.isLit = row.isSelected || row.isVisiblePartner
                return row
            }
        }
        let (p, o) = (mark(pinned), mark(open))
        if p != pinned { pinned = p }
        if o != open { open = o }
        let marked = openItems.map { $0.with(rows: mark) }
        if marked != openItems { openItems = marked }
    }
}

/// The sidebar as hosted: the one live sidebar moves between its group's
/// windows on every tab switch, and the window it leaves is key while the
/// one it enters isn't yet. Left to follow the window, the active state
/// flips twice per switch and re-renders every row; the sidebar draws the
/// same either way, so it's pinned.
struct VerticalTabsSidebarRoot: View {
    let store: VerticalTabsStore
    let settings: VerticalTabsSettings

    var body: some View {
        if #available(macOS 15.0, *) {
            sidebar.environment(\.controlActiveState, .key).environment(\.appearsActive, true)
        } else {
            sidebar.environment(\.controlActiveState, .key)
        }
    }

    private var sidebar: VerticalTabsSidebar { VerticalTabsSidebar(store: store, settings: settings) }
}

/// Owns the single live sidebar for one `NSWindowTabGroup`.
final class VerticalTabsGroupHost {
    private(set) weak var tabGroup: NSWindowTabGroup?
    private unowned let manager: VerticalTabsManager
    /// Registration order: windows rank by it wherever ties need a stable
    /// cross-window order (the Inbox, `next_unread_tab`).
    let serial: Int
    private static var nextSerial = 0

    let store = VerticalTabsStore()
    private let hostingView: NSView
    private var windowsObservation: NSKeyValueObservation?
    private var refreshScheduled = false
    /// A refresh for a windows change is queued; any refresh before it runs
    /// covers it (adding a tab also makes it main, which refreshes at once).
    private var pendingWindowsRefresh = false
    /// Each split's `agentd` session, resolved once per refresh.
    private var sessionCache: [UUID: VerticalTabs.Agent.Session?] = [:]
    /// Set while we reorder the tab group: its windows' KVO, main/key and
    /// focus notifications are moves, not changes or picks, and are ignored.
    private(set) var isReordering = false
    /// The native order the sidebar wants, applied once AppKit is done
    /// selecting (see `VerticalTabs.DeferredReorder`). Until then the
    /// sidebar already shows it.
    private let deferredReorder = VerticalTabs.DeferredReorder<ObjectIdentifier>()
    /// Set while the deferred pass runs: only then may a refresh move windows.
    private var reorderingNow = false

    /// The latest snapshot, in tab group order.
    private(set) var tabs: [VerticalTabs.Tab] = []
    private(set) var sections = VerticalTabs.Sections()
    private var windowsByID: [ObjectIdentifier: TerminalWindow] = [:]
    /// The tab selected last, so the next selection can stamp when it was left.
    weak var lastSelectedWindow: TerminalWindow?
    /// The tab a previous/next step is switching to: its reply acks only after
    /// the dwell. Cleared once any tab becomes main.
    var directionalTarget: ObjectIdentifier?
    /// A row clicked in the sidebar that AppKit hasn't focused yet: its tab,
    /// and its split (nil for a whole-tab row). Refreshes in between keep
    /// showing it selected, so the highlight never bounces back. Held until
    /// that split has keyboard focus, or `pendingTimeout` passes.
    private var pendingSelection: (tabID: ObjectIdentifier, surfaceID: UUID?, since: Date)?
    private static let pendingTimeout: TimeInterval = 0.5
    /// A held (or quickly tapped) previous/next: only the highlight moves,
    /// and the window switch waits for the tab it settles on. Refreshes
    /// meanwhile keep showing its target selected.
    private(set) var scrub = VerticalTabs.Scrub()
    /// Commits a scrub that went quiet (no release `commit`, a tap run's end).
    private var scrubTimer: Timer?
    /// What each row is, as of the last refresh.
    private var paneRefs: [VerticalTabs.RowID: (tabID: ObjectIdentifier, surfaceID: UUID?, isPrimary: Bool)] = [:]
    /// Seconds until a visible active turn's elapsed age changes; nil for none.
    private(set) var nextAgentTick: TimeInterval?
    /// The order and grouping as of the last refresh.
    private(set) var arrangement = VerticalTabs.Arrangement(pinned: [], unpinned: [])
    /// The selection a collapsed group last expanded for: a newly selected
    /// tab (Cmd+N, AppleScript) inside a collapsed group expands it.
    private var expandedForSelection: ObjectIdentifier?
    /// That selection's project then: a `cd` into a collapsed project expands it too.
    private var expandedForProject: String?
    /// And its group then: moving it into a collapsed group expands that.
    private var expandedForGroup: UUID?
    private var groupSeeded = false
    /// Catches a quick repeat click on a group's `+` (see `newTab(inGroup:)`).
    private var repeatClickMonitor: Any?
    /// Middle-click closes the row under the pointer: one monitor for the
    /// whole sidebar, not an AppKit view per row (each of which the sidebar
    /// would carry along on every tab switch).
    private var middleClickMonitor: Any?
    /// The row a middle button went down on; its release closes it.
    private var middleClickRow: VerticalTabs.RowID?
    /// Group by Project's sections as of the last refresh; empty while off.
    private(set) var projection = VerticalTabs.ProjectProjection()
    /// Each loose Open row's project section as of the last refresh
    /// (after placements; standalone tabs have none).
    private var projectOfRow: [VerticalTabs.RowID: String] = [:]
    /// Every row's detected project, placements aside.
    private var detectedProjectOfRow: [VerticalTabs.RowID: String] = [:]
    /// Labels of the detected projects, for Return to….
    private var detectedLabels: [String: String] = [:]
    /// Each Open tab's focused split's project: what selecting it expands.
    private var focusedProjectOfTab: [ObjectIdentifier: String] = [:]
    /// Every project an Open tab has a row in.
    private var projectsOfTab: [ObjectIdentifier: Set<String>] = [:]

    private var groupsByProject: Bool { manager.settings.config.groupByProject }
    private var showSplits: Bool { manager.settings.config.showSplits }

    init(tabGroup: NSWindowTabGroup, manager: VerticalTabsManager) {
        self.tabGroup = tabGroup
        self.manager = manager
        Self.nextSerial += 1
        serial = Self.nextSerial
        lastSelectedWindow = tabGroup.selectedWindow as? TerminalWindow
        // A new sidebar (vertical tabs turned on, a restore) isn't a pick:
        // a collapsed group keeps hiding a tab selected before it existed.
        expandedForSelection = tabGroup.selectedWindow.map(ObjectIdentifier.init)
        // Selected since before we tracked it: the first switch away still counts.
        if let selected = lastSelectedWindow { manager.tracker(for: selected).lastEntered = .distantPast }
        let view = NSHostingView(rootView: VerticalTabsSidebarRoot(store: store, settings: manager.settings))
        view.sizingOptions = []
        view.translatesAutoresizingMaskIntoConstraints = false
        hostingView = view
        store.host = self
        deferredReorder.perform = { [weak self] in self?.performDeferredReorder() }

        middleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseUp]) {
            [weak self] event in
            self?.handleMiddleClick(event) ?? event
        }

        windowsObservation = tabGroup.observe(\.windows, options: []) { [weak self] _, _ in
            // Our own reorder refreshes once it's done.
            guard let self, !self.isReordering, !self.pendingWindowsRefresh else { return }
            self.pendingWindowsRefresh = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pendingWindowsRefresh else { return }
                self.refresh()
            }
        }
    }

    func tearDown() {
        deferredReorder.cancel()
        endScrubTimer()
        manager.reportTabGroups(nil, from: self)
        windowsObservation?.invalidate()
        windowsObservation = nil
        endRepeatClicks()
        if let monitor = middleClickMonitor { NSEvent.removeMonitor(monitor) }
        middleClickMonitor = nil
        hostingView.removeFromSuperview()
    }

    /// A middle click over a row closes it (its split, or the tab), on
    /// release, as long as it went down on that row. Other buttons (back/
    /// forward) and clicks outside the sidebar pass through.
    private func handleMiddleClick(_ event: NSEvent) -> NSEvent? {
        guard event.buttonNumber == 2 else { return event }
        switch event.type {
        case .otherMouseDown:
            middleClickRow = nil
            guard isOverSidebar(event), let window = event.window else { return event }
            // The row actually under the click (hover state can lag a pointer
            // that jumped), found the way VoiceOver would.
            let point = window.convertPoint(toScreen: event.locationInWindow)
            guard let row = store.row(atAccessibilityElement: hostingView.accessibilityHitTest(point)) else {
                return event
            }
            middleClickRow = row
            return nil
        case .otherMouseUp:
            guard let row = middleClickRow else { return event }
            middleClickRow = nil
            close(row)
            return nil
        default:
            return event
        }
    }

    /// Whether `event` is over this sidebar where it's shown.
    private func isOverSidebar(_ event: NSEvent) -> Bool {
        guard let window = hostingView.window, event.window === window else { return false }
        let point = hostingView.convert(event.locationInWindow, from: nil)
        return hostingView.bounds.contains(point)
    }

    // MARK: Placement

    /// Moves the sidebar into `window`'s container (the selected tab), laid out
    /// before the next frame so it never shows a stale or unsized sidebar.
    ///
    /// Its frame is set by hand from the container's sidebar guide (the same
    /// place its constraints put it) so it never animates in from the old
    /// window's spot. A window being ordered in is laid out by AppKit right
    /// away, so only a visible one is laid out here.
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
        let guide = container.sidebarLayoutGuide.frame
        if guide.width > 0 {
            let top = container.safeAreaInsets.top
            hostingView.frame = NSRect(
                x: guide.minX, y: container.isFlipped ? top : 0,
                width: guide.width, height: max(0, container.bounds.height - top))
        }
        if window.isVisible { container.layoutSubtreeIfNeeded() }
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
        pendingWindowsRefresh = false
        sessionCache = [:]
        guard let tabGroup else { return }
        let liveWindows = tabGroup.windows.compactMap { $0 as? TerminalWindow }
        let liveOrder = liveWindows.map(ObjectIdentifier.init)
        // In the order a pending reorder will leave them: the sidebar shows
        // it now, and everything below plans from it.
        let liveByID = Dictionary(liveWindows.map { (ObjectIdentifier($0), $0) }, uniquingKeysWith: { a, _ in a })
        let windows = deferredReorder.ordered(liveOrder).compactMap { liveByID[$0] }
        let selectedWindow = tabGroup.selectedWindow
        let observedAt = Date()
        settlePendingSelection(windows: windows)
        // A scrub target that closed moves to its nearest neighbor.
        if scrub.isActive {
            scrub.resolve(alive: Set(windows.map(ObjectIdentifier.init)), hidden: sections.hidden)
            if !scrub.isActive { endScrubTimer() }
        }
        let windowSelectedID = selectedWindow.map(ObjectIdentifier.init)
        let selectedID = scrub.target ?? pendingSelection?.tabID ?? windowSelectedID

        windowsByID = Dictionary(windows.map { (ObjectIdentifier($0), $0) }, uniquingKeysWith: { a, _ in a })
        // Acked replies already show as read.
        let agents = manager.displayedAgentSnapshot
        // Every matched split's session, for `setTabGroups`.
        var sessionKeys: [ObjectIdentifier: [String]] = [:]
        tabs = windows.map { window in
            let tracker = manager.tracker(for: window)
            if let selectedWindow, window !== selectedWindow {
                tracker.noteUnvisitedBackground(at: observedAt)
            }
            tracker.syncBackdrop(in: window, color: window.preferredBackgroundColor)
            let controller = window.terminalController
            if let controller { manager.watchSplits(of: controller, tracker: tracker) }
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
            var agentHasDraft = false
            var hasLiveWork = false
            // The title is the focused split's, so its platform comes from that
            // split's session too, not whichever split's status ranks highest.
            var focusedProvider: String?
            // Focused split first, so its session names the tab.
            var titleSession: VerticalTabs.Agent.Session?
            if !agents.isEmpty, let controller {
                focusedProvider = controller.focusedSurface
                    .flatMap { agentSession(of: $0, agents: agents) }?.provider
                let sessions = Self.orderedSurfaces(controller).compactMap {
                    agentSession(of: $0, agents: agents)
                }
                sessionKeys[ObjectIdentifier(window)] = sessions.map(\.key)
                agent = VerticalTabs.Agent.summary(of: sessions)
                hasLiveWork = VerticalTabs.Agent.hasLiveWork(sessions)
                agentEdge = VerticalTabs.Agent.EdgeMark(sessions)
                agentHasDraft = VerticalTabs.Agent.hasDraft(sessions)
                titleSession = sessions.first
            }
            // Even panes hidden by zoom or by the split-row setting count.
            let paneActivity = surfaces.map { surface in
                let session = agents.isEmpty ? nil : agentSession(of: surface, agents: agents)
                let agentLastActive = VerticalTabs.Agent.date(ms: session?.lastActivityMs)
                return manager.surfaceTrack(for: surface).idleSince(agentLastActive: agentLastActive)
            }
            // `window.title` is the focused split's title: so is its placeholder
            // flag. A fallback title (no parsed text) is never a placeholder.
            let tabTitle = VerticalTabs.Agent.tabTitle(
                terminalTitle: parsed.text.isEmpty ? window.title : parsed.text,
                hasCustomTitle: Self.hasCustomTitle(controller),
                session: titleSession,
                isTerminalPlaceholder: !parsed.text.isEmpty
                    && focused?.isPlaceholderTitle == true)
            var tab = VerticalTabs.Tab(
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
                idleSince: tracker.idleSince(paneActivity: paneActivity),
                claimedPinKey: tracker.claimedPinKey,
                claimedPlacementKey: tracker.claimedPlacementKey,
                agent: agent,
                hasLiveWork: hasLiveWork,
                agentEdge: agentEdge,
                agentHasDraft: agentHasDraft,
                groupID: tracker.claimedGroupID
            )
            if let controller {
                tab.panes = panes(of: tab, window: window, controller: controller, tracker: tracker, agents: agents)
            }
            // The focused split names a split tab (History, group names).
            if tab.panes.count > 1, let focusedPane = tab.panes.first(where: \.isFocusedInTab) {
                tab.title = focusedPane.title
                tab.isProvisionalTitle = focusedPane.isProvisionalTitle
            }
            return tab
        }
        tabs = VerticalTabs.dedupingPanes(tabs)
        var refs: [VerticalTabs.RowID: (tabID: ObjectIdentifier, surfaceID: UUID?, isPrimary: Bool)] = [:]
        for tab in tabs {
            for pane in tab.shownPanes { refs[pane.id] = (tab.id, pane.surfaceID, pane.isPrimaryPane) }
        }
        paneRefs = refs

        updatePinKeys()
        updatePlacementKeys()

        let pins = manager.settings.pins.keys
        let pinSections = VerticalTabs.sections(tabs: tabs, pins: pins)
        let pinnedOrder = pinSections.pinned.map(\.id)
        arrangement = syncGroups(pinned: pinnedOrder)
        if enforceOrder, !isReordering,
           arrangement.pinned != pinnedOrder || arrangement.native != liveOrder {
            applyPins(arrangement)
            // Never now from an ordinary refresh: it may be running inside
            // AppKit's selection of a window (GH #8). Only the deferred pass,
            // which recomputed this from the live tab group, moves windows.
            if reorderingNow {
                deferredReorder.cancel()
                reorderTabGroup(to: arrangement.native)
            } else {
                deferredReorder.request(arrangement.native)
            }
            refresh(enforceOrder: false)
            return
        }
        // The windows already stand as wanted: nothing left to move.
        if enforceOrder, deferredReorder.isPending, arrangement.native == liveOrder { deferredReorder.cancel() }
        let settings = manager.settings
        let byProject = groupsByProject
        let icons = VerticalTabsProjectIconStore.shared
        // Pins are as they were above: reuse that matching, with the tabs as
        // they are now (`syncGroups` updated their groups).
        if manager.settings.pins.keys == pins {
            let current = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            sections = .init(
                pinned: pinSections.pinned.compactMap { current[$0.id] },
                open: pinSections.open.compactMap { current[$0.id] })
        } else {
            sections = VerticalTabs.sections(tabs: tabs, pins: pins)
        }
        // Every row's project (a pinned or grouped one's too: a drag from it
        // knows its project), while grouping by project.
        let identities: [VerticalTabs.RowID: VerticalTabs.ProjectIdentity] = byProject
            ? Dictionary(
                tabs.flatMap(\.shownPanes).map { ($0.id, icons.identity(forPath: $0.path)) },
                uniquingKeysWith: { a, _ in a })
            : [:]
        detectedProjectOfRow = identities.mapValues(\.id)
        detectedLabels = Dictionary(identities.values.map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })
        let groupRecords = Dictionary(settings.groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let collapsedGroupTabs = Set(arrangement.groupOf.filter { groupRecords[$0.value]?.isCollapsed ?? false }.keys)
        let openGroups = arrangement.groupOf.filter { !arrangement.isPinned($0.key) }
        let placementKeys = Dictionary(
            tabs.compactMap { tab in tab.claimedPlacementKey.map { (tab.id, $0) } }, uniquingKeysWith: { a, _ in a })
        // One resolver places every loose Open row (Group by Project's
        // sections, collapsing, selection, Cmd+N, drops): this projection.
        func project(collapsed: Set<String>) -> VerticalTabs.ProjectProjection {
            VerticalTabs.openProjection(
                open: sections.open, rowIdentities: identities, groupOf: openGroups,
                placements: settings.openPlacements, placementKeys: placementKeys,
                savedIdentity: { VerticalTabs.savedProjectIdentity($0, icon: icons.icon(forPath: $0)) },
                order: settings.projectOrder, collapsed: collapsed)
        }
        let firstCollapsed = settings.collapsedProjects
        projection = byProject ? project(collapsed: firstCollapsed) : .init()
        projectOfRow = projection.projectOfRow
        focusedProjectOfTab = [:]
        projectsOfTab = [:]
        for tab in sections.open where projection.standaloneKeys[tab.id] == nil {
            let rows = tab.shownPanes.compactMap { projectOfRow[$0.id] }
            guard !rows.isEmpty else { continue }
            focusedProjectOfTab[tab.id] = projectOfRow[tab.focusedRowID]
            projectsOfTab[tab.id] = Set(rows)
        }
        expandForNewSelection(selectedID)
        if byProject {
            // Never hide this window's own selection: another window may
            // have collapsed its project.
            var collapsed = settings.collapsedProjects
            if let selectedID, let project = focusedProjectOfTab[selectedID] { collapsed.remove(project) }
            // Mid-scrub, the tab really selected keeps its project open too.
            if let windowSelectedID, let project = focusedProjectOfTab[windowSelectedID] {
                collapsed.remove(project)
            }
            if collapsed != firstCollapsed { projection = project(collapsed: collapsed) }
            sections.open = projection.visualOpen
        }
        sections.hidden = collapsedGroupTabs.union(projection.hidden)
        // After Group by Project reorders Open: the labels follow what Cmd+N selects.
        let shortcutNumbers = sections.shortcutNumbers()
        let now = Date()
        var nextTick: TimeInterval?
        func rows(_ list: [VerticalTabs.Tab], pinned: Bool) -> [VerticalTabRow] {
            list.flatMap { tab in
                let group = arrangement.groupOf[tab.id]
                return tab.shownPanes.map { pane in
                    if let tick = pane.agent?.nextTick(now: now) {
                        nextTick = min(nextTick ?? tick, tick)
                    }
                    let agentBadge = VerticalTabs.Agent.rowBadge(summary: pane.agent, hasDraft: pane.agentHasDraft)
                    return VerticalTabRow(
                        id: pane.id,
                        tabID: tab.id,
                        surfaceID: pane.surfaceID,
                        title: pane.title,
                        isProvisionalTitle: pane.isProvisionalTitle,
                        titleSuggestion: pane.titleSuggestion,
                        platform: pane.platform,
                        folder: pane.folder,
                        path: VerticalTabs.abbreviatedPath(pane.path),
                        projectIcon: icons.icon(forPath: pane.path),
                        bell: pane.bell,
                        age: VerticalTabs.Agent.ageText(
                            summary: pane.agent, fallback: pane.lastActive, now: now),
                        // One per tab, on its first split: Ghostty's goto_tab addresses tabs.
                        shortcut: pane.isPrimaryPane ? shortcutNumbers[pane.tabID] : nil,
                        isSelected: pane.isFocusedPane,
                        isVisiblePartner: pane.isVisiblePartner,
                        isPrimaryPane: pane.isPrimaryPane,
                        split: pane.split,
                        isPinned: pinned,
                        status: pane.agent?.display,
                        awaitingKind: pane.agent?.awaitingKind ?? "",
                        errorDetail: pane.agent?.errorDetail ?? "",
                        hasActiveSplit: pane.agent?.hasActiveSplit ?? false,
                        edge: pane.agentEdge,
                        badge: agentBadge.badge,
                        details: agentBadge.details,
                        groupID: group
                    )
                }
            }
        }
        let pinnedRows = rows(sections.pinned, pinned: true)
        let openRows: [VerticalTabRow]
        var openItems: [VerticalTabOpenItem] = []
        if byProject {
            // Each tab's rows, built once; items take them in their order.
            let byID = Dictionary(sections.open.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let built = Dictionary(
                rows(sections.open, pinned: false).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for item in projection.items {
                switch item {
                case .project(let section):
                    let rows = Self.projectRows(section.panes.compactMap { built[$0.id] }, in: section)
                    openItems.append(.project(VerticalTabProjectInfo(
                        id: section.id, label: section.label, icon: section.icon,
                        path: VerticalTabs.abbreviatedPath(section.id.isEmpty ? nil : section.id),
                        isCollapsed: section.isCollapsed, rows: rows,
                        tabCount: section.tabIDs.count,
                        canRegenerateIcon: icons.canRegenerateIcon(forProject: section.id))))
                case let .group(group, tabIDs):
                    let rows = tabIDs.compactMap { byID[$0] }.flatMap(\.shownPanes).compactMap { built[$0.id] }
                    openItems.append(.group(group, rows: rows))
                case let .tab(id, key):
                    // Top level, like a grouped row: its own (large) project icon.
                    openItems.append(.tab(key, rows: byID[id]?.shownPanes.compactMap { built[$0.id] } ?? []))
                }
            }
            openRows = openItems.flatMap(\.rows)
        } else {
            openRows = rows(sections.open, pinned: false)
        }
        if store.pinned != pinnedRows { store.pinned = pinnedRows }
        if store.open != openRows { store.open = openRows }
        if store.groupsByProject != byProject { store.groupsByProject = byProject }
        if store.openItems != openItems { store.openItems = openItems }
        store.projectOf = projectOfRow
        store.detectedProjectOfRow = detectedProjectOfRow
        store.standaloneKeyOfTab = projection.standaloneKeys
        let returns = byProject ? returnTitles() : [:]
        if store.returnTitles != returns { store.returnTitles = returns }
        if let renaming = store.renamingID, paneRefs[renaming] == nil { store.renamingID = nil }
        var infos: [UUID: VerticalTabGroupInfo] = [:]
        for id in arrangement.groupIDs {
            guard let record = groupRecords[id] else { continue }
            let members = arrangement.members(of: id)
            infos[id] = .init(
                id: id, name: record.name, color: record.color, isCollapsed: record.isCollapsed,
                isPinned: members.first.map(arrangement.isPinned) ?? false, count: members.count)
        }
        if store.groups != infos { store.groups = infos }
        store.indexRows()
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
        if let selected = selectedWindow as? TerminalWindow, hostingView.window !== selected,
           pendingSelection.map({ $0.tabID == ObjectIdentifier(selected) }) ?? true {
            attach(to: selected)
        }
    }

    /// Drops a pending pick once it's done (its split has keyboard focus, or
    /// its tab is selected for a whole-tab row), gone, or timed out.
    private func settlePendingSelection(windows: [TerminalWindow]) {
        guard let pending = pendingSelection else { return }
        guard let window = windows.first(where: { ObjectIdentifier($0) == pending.tabID }),
              Date().timeIntervalSince(pending.since) < Self.pendingTimeout else {
            pendingSelection = nil
            return
        }
        let selected = window.tabGroup?.selectedWindow === window
        if let surfaceID = pending.surfaceID {
            if selected, (window.firstResponder as? Ghostty.SurfaceView)?.id == surfaceID { pendingSelection = nil }
        } else if selected {
            pendingSelection = nil
        }
    }

    /// The split a tab shows as focused: a pending pick, then the window's
    /// first responder, then the controller's focused split, then the first.
    private func focusedSurface(
        of window: TerminalWindow, controller: BaseTerminalController, leaves: [Ghostty.SurfaceView]
    ) -> Ghostty.SurfaceView? {
        if let pending = pendingSelection, pending.tabID == ObjectIdentifier(window), let id = pending.surfaceID,
           let surface = leaves.first(where: { $0.id == id }) {
            return surface
        }
        if let responder = window.firstResponder as? Ghostty.SurfaceView, leaves.contains(where: { $0 === responder }) {
            return responder
        }
        if let focused = controller.focusedSurface, leaves.contains(where: { $0 === focused }) { return focused }
        return leaves.first
    }

    /// A tab's rows: one per split in tree order (stable as focus moves),
    /// or the whole tab as one row with `vertical-tabs-show-splits` off.
    private func panes(
        of tab: VerticalTabs.Tab, window: TerminalWindow, controller: BaseTerminalController,
        tracker: WindowTracker, agents: VerticalTabs.Agent.Snapshot
    ) -> [VerticalTabs.Pane] {
        let tree = controller.surfaceTree
        guard let root = tree.root else { return [] }
        guard showSplits else { return [.init(wholeTab: tab)] }
        let leaves = root.leaves()
        guard leaves.count > 1 else {
            // One split: the tab's own row, as that split. Its own activity
            // still counts (a split just moved here keeps its age).
            var pane = VerticalTabs.Pane(wholeTab: tab, id: .surface(leaves[0].id), surfaceID: leaves[0].id)
            let own = manager.surfaceTrack(for: leaves[0]).terminalActivity
            if let own, tracker.terminalActivity.map({ own > $0 }) ?? true {
                pane.lastActive = own
            }
            return [pane]
        }
        let focused = focusedSurface(of: window, controller: controller, leaves: leaves)
        let zoomed: Set<Int>? = tree.isZoomed ? tree.zoomed.map { node in
            let views = node.leaves()
            return Set(leaves.indices.filter { index in views.contains { $0 === leaves[index] } })
        } : nil
        let focus = VerticalTabs.paneFocus(
            count: leaves.count, focused: leaves.firstIndex { $0 === focused }, zoomed: zoomed,
            tabSelected: tab.isSelected)
        var panes = leaves.indices.map { index in
            splitPane(leaves[index], focus: focus[index], tab: tab, controller: controller, tracker: tracker,
                      agents: agents)
        }
        let badges = VerticalTabs.splitBadges(
            ids: leaves.map(\.id), titles: panes.map(\.title), rects: VerticalTabs.splitRects(tree), focus: focus)
        for index in panes.indices { panes[index].split = badges?[index] }
        return panes
    }

    /// One split's row: its own title, directory, platform, bell, age and
    /// `agentd` session (an unread reply marks only its own split).
    private func splitPane(
        _ surface: Ghostty.SurfaceView, focus: VerticalTabs.PaneFocus, tab: VerticalTabs.Tab,
        controller: BaseTerminalController, tracker: WindowTracker, agents: VerticalTabs.Agent.Snapshot
    ) -> VerticalTabs.Pane {
        let track = manager.surfaceTrack(for: surface)
        let parsed = VerticalTabs.parseTitle(surface.title)
        let platform = VerticalTabs.resolvePlatform(parsed.platform, last: track.lastPlatform)
        track.lastPlatform = platform.last
        let reported = surface.pwd.flatMap { $0.isEmpty ? nil : $0 }
        if let reported { track.lastPwd = reported }
        // Its own directory first: the window's last one may be a sibling's.
        let pwd = reported ?? track.lastPwd ?? surface.initialWorkingDirectory
            ?? (focus.isPrimaryPane ? tracker.lastPwd : nil)
        let folder = VerticalTabs.folderName(forPath: pwd)
        let session = agents.isEmpty ? nil : agentSession(of: surface, agents: agents)
        let override = VerticalTabs.paneOverride(
            surface: MainActor.assumeIsolated { surface.titleOverride }, tab: controller.titleOverride,
            isPrimaryPane: focus.isPrimaryPane)
        // A new split has no title for its first moments.
        let terminalTitle = override ?? (parsed.text.isEmpty ? folder ?? "Terminal" : parsed.text)
        let title = VerticalTabs.Agent.tabTitle(
            terminalTitle: terminalTitle, hasCustomTitle: override != nil, session: session,
            isTerminalPlaceholder: !parsed.text.isEmpty && surface.isPlaceholderTitle)
        let sessions = session.map { [$0] } ?? []
        let agentActive = VerticalTabs.Agent.date(ms: session?.lastActivityMs)
        var pane = VerticalTabs.Pane(
            id: .surface(surface.id), tabID: tab.id, surfaceID: surface.id, title: title.text)
        pane.isProvisionalTitle = title.isProvisional
        pane.titleSuggestion = title.suggestion
        pane.folder = folder
        pane.path = pwd
        pane.platform = VerticalTabs.platform(platform.shown, provider: session?.provider)
        pane.bell = surface.bell
        pane.isFocusedInTab = focus.isFocusedInTab
        pane.isFocusedPane = focus.isFocusedPane
        pane.isVisiblePartner = focus.isVisiblePartner
        pane.isPrimaryPane = focus.isPrimaryPane
        pane.lastActive = [track.terminalActivity ?? tracker.shownActive, agentActive].compactMap { $0 }.max()
        pane.agent = VerticalTabs.Agent.summary(of: sessions)
        pane.agentEdge = VerticalTabs.Agent.EdgeMark(sessions)
        pane.agentHasDraft = VerticalTabs.Agent.hasDraft(sessions)
        return pane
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

    /// Keeps Open placements on their tab, as `updatePinKeys` does pins: a
    /// placement whose split left the tab (closed, or moved to a new tab)
    /// moves to a split the tab still has, with its Open slot. Placements of
    /// tabs not here (another window's) are left to expire.
    private func updatePlacementKeys() {
        let settings = manager.settings
        for (old, new) in VerticalTabs.placementRekeys(tabs: tabs, placements: settings.openPlacements) {
            settings.rekeyPlacement(old: old, new: new)
        }
        let claims = VerticalTabs.placementClaims(tabs: tabs, placements: settings.openPlacements)
        for index in tabs.indices {
            let key = claims[tabs[index].id]
            tabs[index].claimedPlacementKey = key
            if let window = windowsByID[tabs[index].id] { manager.tracker(for: window).claimedPlacementKey = key }
        }
        if !claims.isEmpty { settings.markPlacementsSeen(Array(claims.values)) }
    }

    /// The key a placement for `id` is stored under: the one it holds, else
    /// its pin key.
    private func placementKey(of id: ObjectIdentifier) -> String? {
        guard let tab = tabs.first(where: { $0.id == id }) else { return nil }
        return tab.claimedPlacementKey ?? tab.pinKey
    }

    /// Return to…'s title for each placed tab (adopted or standalone): its
    /// detected project, or all of them for a split tab across several.
    private func returnTitles() -> [ObjectIdentifier: String] {
        var titles: [ObjectIdentifier: String] = [:]
        for tab in sections.open {
            guard let key = tab.claimedPlacementKey, let placement = manager.settings.openPlacements[key],
                  arrangement.groupOf[tab.id] == nil else { continue }
            titles[tab.id] = VerticalTabs.returnTitle(
                placement: placement, detected: tab.shownPanes.map { detectedProjectOfRow[$0.id] ?? "" },
                labels: detectedLabels)
        }
        return titles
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
        ).normalized(previous: arrangement)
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
        // The selection's group as the sidebar first saw it isn't a move.
        if !groupSeeded, let selected, selected == expandedForSelection {
            groupSeeded = true
            expandedForGroup = arrangement.groupOf[selected]
        }
        // And when a drop or command moved it into another (collapsed) group.
        guard !isReordering, let selected,
              selected != expandedForSelection || focusedProjectOfTab[selected] != expandedForProject
                || arrangement.groupOf[selected] != expandedForGroup else { return }
        expandedForSelection = selected
        expandedForProject = focusedProjectOfTab[selected]
        expandedForGroup = arrangement.groupOf[selected]
        if expandProject(of: selected) { return }
        guard let group = arrangement.groupOf[selected] else { return }
        updateGroup(group, refresh: false) { $0.isCollapsed = false }
    }

    /// Expands the collapsed project holding loose Open tab `id`'s focused
    /// split, for every window (they share the state). Returns whether `id`
    /// is under a project (a grouped tab is in its card instead).
    @discardableResult
    private func expandProject(of id: ObjectIdentifier) -> Bool {
        guard groupsByProject, let project = focusedProjectOfTab[id] else { return false }
        return expand(project: project)
    }

    @discardableResult
    private func expand(project: String) -> Bool {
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

    /// Open's placements and order after a change, applied with it.
    struct OpenEdit: Equatable {
        var placements: [String: VerticalTabs.OpenPlacement]
        var order: [String]
    }

    /// Makes `arrangement` real: pins, group records, claims and tab order,
    /// and `open`'s placements and Open order, in one step. A tab pinned or
    /// grouped leaves its placement (even with Group by Project off, so it
    /// can't jump later).
    private func commit(
        _ arrangement: VerticalTabs.Arrangement?, renaming: Set<UUID> = [],
        prepare: ((inout [VerticalTabs.Group]) -> Void)? = nil, open: OpenEdit? = nil
    ) {
        guard arrangement != nil || open != nil else { return }
        let settings = manager.settings
        let oldOrder = settings.projectOrder
        if let open {
            if open.placements != settings.openPlacements { settings.openPlacements = open.placements }
            // Groups this change makes count as live: their records are saved below.
            let groups = Set(settings.groups.map(\.id)).union(arrangement.map { Set($0.groupOf.values) } ?? [])
            let order = VerticalTabs.pruningOpenKeys(open.order, groups: groups, placements: settings.openPlacements)
            if order != settings.projectOrder { settings.projectOrder = order }
        } else if groupsByProject {
            keepOpenOrder()
        }
        if let arrangement {
            applyPins(arrangement)
            saveGroups(arrangement, renaming: renaming, prepare: prepare)
            // After the save: its pruning of Open's order must see new groups.
            clearPlacements(in: arrangement)
            // Deferred like every reorder; the refresh below already shows it.
            deferredReorder.request(arrangement.native)
        }
        refresh(enforceOrder: false)
        // Every window shares Open's order.
        if settings.projectOrder != oldOrder { manager.refreshAll() }
    }

    /// Drops the placements of tabs `arrangement` pins or groups.
    private func clearPlacements(in arrangement: VerticalTabs.Arrangement) {
        let settings = manager.settings
        var placements = settings.openPlacements
        for tab in tabs where arrangement.isPinned(tab.id) || arrangement.groupOf[tab.id] != nil {
            if let key = tab.claimedPlacementKey { placements[key] = nil }
        }
        if placements != settings.openPlacements { settings.openPlacements = placements }
    }

    /// Open's placements changed by `change`, with `placing` put at its
    /// destination, from this window's Open as it shows now. Tabs that stop
    /// being standalone leave Open's order. Nil when `placing`'s anchor is gone.
    private func openEdit(
        placing: (key: String, at: VerticalTabs.OpenDestination)? = nil,
        _ change: (inout [String: VerticalTabs.OpenPlacement]) -> Void = { _ in }
    ) -> OpenEdit? {
        let settings = manager.settings
        var placements = settings.openPlacements
        change(&placements)
        var order = settings.projectOrder
        var visible = projection.keys
        if let placing {
            guard let placed = VerticalTabs.placingOpenItem(
                placing.key, at: placing.at, order: order, visible: visible) else { return nil }
            order = placed
            visible = VerticalTabs.placingOpenItem(placing.key, at: placing.at, order: visible, visible: visible)
                ?? visible
        }
        func keeps(_ key: String) -> Bool {
            VerticalTabs.tabKey(fromOpenSectionKey: key).map { placements[$0] == .standalone } ?? true
        }
        order = VerticalTabs.explicitOpenOrder(order.filter(keeps), visible: visible.filter(keeps))
        return OpenEdit(placements: placements, order: order)
    }

    /// Lists Open's items in their current order before tabs move, so a
    /// move never reshuffles the projects that follow tab order.
    private func keepOpenOrder() {
        let settings = manager.settings
        let order = VerticalTabs.explicitOpenOrder(settings.projectOrder, visible: projection.keys)
        if order != settings.projectOrder { settings.projectOrder = order }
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
        /// Onto a section header: the end of Pinned or the start of Open
        /// (under Group by Project, back to the tab's project).
        case tabToSection(ObjectIdentifier, pinned: Bool)
        case groupToSection(UUID, pinned: Bool)
        /// Group by Project: an Open item (a project, or a `group:` key)
        /// before or after another, or to the top of Open (nil). Only
        /// Open's saved order changes.
        case openItem(String, onto: String?, after: Bool)
        /// Group by Project: a pinned group unpinned, then placed like `openItem`.
        case unpinGroup(UUID, onto: String?, after: Bool)
        /// Group by Project: the whole tab into `project`'s folder, before or
        /// after its tab `onto` (nil: the project's top), whatever projects
        /// its splits are in. Pinned or grouped, it leaves for there.
        case tabToProject(ObjectIdentifier, project: String, onto: ObjectIdentifier?, after: Bool)
        /// Group by Project: the tab as a standalone row of Open's own.
        case tabToOpen(ObjectIdentifier, at: VerticalTabs.OpenDestination)
    }

    func perform(_ drop: Drop) {
        // Catch up first: a tab may have opened, closed, moved or changed
        // project while the drag's token loaded. Every move below rechecks
        // its target against this refresh.
        refresh()
        let old = arrangement
        let new: VerticalTabs.Arrangement?
        var open: OpenEdit?
        switch drop {
        case let .tab(id, target, .makeGroup):
            let group = UUID()
            new = old.movingTab(id, to: target, zone: .makeGroup, newGroup: group)
            // From a standalone row, the group takes the row's slot.
            if new != nil, let key = projection.standaloneKeys[target] {
                open = openEdit(placing: (VerticalTabs.openSectionKey(group: group), .replacing(key)))
            }
        case let .tab(id, target, zone): new = old.movingTab(id, to: target, zone: zone)
        case let .group(group, target, after): new = old.movingGroup(group, to: target, after: after)
        case let .tabToSection(id, pinned): new = old.movingTab(id, intoSection: pinned)
        case let .groupToSection(group, pinned): new = old.settingGroup(group, pinned: pinned)
        case let .openItem(key, target, after):
            moveOpenItem(key, to: target, after: after)
            return
        case let .unpinGroup(group, target, after):
            guard groupsByProject else { return }
            new = old.settingGroup(group, pinned: false)
            let destination: VerticalTabs.OpenDestination = target.map { after ? .after($0) : .before($0) }
                ?? (after ? .tail : .top)
            guard new != nil, let edit = openEdit(placing: (VerticalTabs.openSectionKey(group: group), destination))
            else { return }
            open = edit
        case let .tabToProject(id, project, target, after):
            guard let (moved, edit) = adopting(id, into: project, onto: target, after: after) else { return }
            new = moved
            open = edit
        case let .tabToOpen(id, destination):
            guard let (moved, edit) = floating(id, to: destination) else { return }
            new = moved
            open = edit
        }
        commit(new, renaming: changedGroups(old, new), open: open)
    }

    /// Tab `id` adopted whole into `project`, before or after its tab
    /// `target` (nil: at the project's top). Rechecked against this
    /// refresh: a target that closed or changed project meanwhile cancels.
    private func adopting(
        _ id: ObjectIdentifier, into project: String, onto target: ObjectIdentifier?, after: Bool
    ) -> (VerticalTabs.Arrangement?, OpenEdit)? {
        guard groupsByProject, arrangement.contains(id), let key = placementKey(of: id),
              let tab = tabs.first(where: { $0.id == id }),
              let section = projection.sections.first(where: { $0.id == project }) else { return nil }
        let anchor: ObjectIdentifier?
        var after = after
        if let target {
            guard target != id, projectsOfTab[target]?.contains(project) ?? false,
                  arrangement.groupOf[target] == nil, !arrangement.isPinned(target) else { return nil }
            anchor = target
        } else {
            anchor = section.tabIDs.first { $0 != id }
            after = false
        }
        var new: VerticalTabs.Arrangement?
        if let anchor {
            new = arrangement.movingTab(id, to: anchor, zone: after ? .after : .before)
        } else if arrangement.isPinned(id) || arrangement.groupOf[id] != nil {
            new = arrangement.movingTab(id, intoSection: false)
        }
        // Where its splits all are anyway, it needs no override.
        let native = tab.shownPanes.allSatisfy { (detectedProjectOfRow[$0.id] ?? "") == project }
        guard let edit = openEdit({ $0[key] = native ? nil : .project(project) }) else { return nil }
        guard new != nil || edit.placements != manager.settings.openPlacements else { return nil }
        return (new, edit)
    }

    /// Tab `id` as a standalone row at `destination`, out of Pinned or its group.
    private func floating(
        _ id: ObjectIdentifier, to destination: VerticalTabs.OpenDestination
    ) -> (VerticalTabs.Arrangement?, OpenEdit)? {
        guard groupsByProject, arrangement.contains(id), let key = placementKey(of: id) else { return nil }
        let new = arrangement.isPinned(id) || arrangement.groupOf[id] != nil
            ? arrangement.movingTab(id, intoSection: false) : nil
        guard let edit = openEdit(placing: (VerticalTabs.openSectionKey(tab: key), destination), {
            $0[key] = .standalone
        }) else { return nil }
        let settings = manager.settings
        guard new != nil || edit.placements != settings.openPlacements || edit.order != settings.projectOrder
        else { return nil }
        return (new, edit)
    }

    // MARK: Placement actions

    /// Move Out of Project: the tab as a standalone row just above `project`.
    func moveOutOfProject(_ id: ObjectIdentifier, project: String) {
        refresh()
        perform(.tabToOpen(id, at: projection.keys.contains(project) ? .before(project) : .top))
    }

    /// Return to…: drops the tab's placement, back to its detected projects.
    func returnToDetectedProjects(_ id: ObjectIdentifier) {
        refresh()
        guard let key = tabs.first(where: { $0.id == id })?.claimedPlacementKey,
              let edit = openEdit({ $0[key] = nil }) else { return }
        commit(nil, open: edit)
    }

    // MARK: Projects

    func projectOf(_ id: VerticalTabs.RowID) -> String? { projectOfRow[id] }

    /// Rows under a project header: the project's name, so line 2 doesn't
    /// repeat it (an adopted row's own folder still shows), and no project
    /// icon but an adopted row's own.
    static func projectRows(_ rows: [VerticalTabRow], in section: VerticalTabs.ProjectSection) -> [VerticalTabRow] {
        rows.map { row in
            var row = row
            row.projectLabel = section.label
            row.groupID = nil
            if !section.guests.contains(row.id) { row.projectIcon = nil }
            return row
        }
    }

    /// Moves a project or Open group in Open's shared order (every window's).
    private func moveOpenItem(_ dragged: String, to target: String?, after: Bool) {
        let settings = manager.settings
        guard groupsByProject, let order = VerticalTabs.movingOpenItem(
            dragged, to: target, after: after, order: settings.projectOrder, visible: projection.keys) else { return }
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
        if collapsed, let selected = tabs.first(where: \.isSelected), focusedProjectOfTab[selected.id] == project {
            let collapsedNow = Set(projection.sections.filter(\.isCollapsed).map(\.id)).union([project])
            if let sibling = selected.shownPanes.first(where: {
                $0.id != selected.focusedRowID && !collapsedNow.contains(projectOfRow[$0.id] ?? "")
            }) {
                // Another split of the tab stays in view: focus it instead.
                select(sibling.id)
            } else {
                let hidden = sections.hidden.union(
                    sections.open.filter { projectsOfTab[$0.id]?.isSubset(of: collapsedNow) ?? false }.map(\.id))
                if let nearest = VerticalTabs.nearestVisible(to: selected.id, in: sections.visual, hidden: hidden) {
                    // At a split that stays in view, not one being collapsed.
                    let visible = nearest.shownPanes.filter {
                        projectOfRow[$0.id].map { !collapsedNow.contains($0) } ?? true
                    }
                    let row = visible.first { $0.id == nearest.focusedRowID } ?? visible.first
                    if let row { select(row.id) } else { selectTab(nearest.id) }
                }
            }
        }
        if collapsed { settings.collapsedProjects.insert(project) } else { settings.collapsedProjects.remove(project) }
        manager.refreshAll()
    }

    /// `move_tab` under Group by Project: steps a tab within its group's
    /// card, its own project, or Pinned, stopping at their ends (never
    /// falling through to AppKit's move across them); a standalone tab
    /// steps past Open's items. Returns false to leave the move to AppKit (off).
    func moveTab(_ id: ObjectIdentifier, by amount: Int) -> Bool {
        guard groupsByProject else { return false }
        refresh()
        guard arrangement.contains(id) else { return true }
        if let key = projection.standaloneKeys[id] {
            if let (target, after) = VerticalTabs.openMoveTarget(key, by: amount, in: projection.keys) {
                moveOpenItem(key, to: target, after: after)
            }
            return true
        }
        if arrangement.groupOf[id] != nil || !arrangement.isPinned(id) {
            // A grouped tab within its card; a loose one within its focused
            // split's project (a split tab's rows count once).
            let peers = arrangement.groupOf[id].map(arrangement.members(of:))
                ?? focusedProjectOfTab[id].flatMap { project in
                    projection.sections.first { $0.id == project }?.tabIDs
                } ?? []
            if let (target, after) = VerticalTabs.moveTarget(id, by: amount, in: peers) {
                commit(arrangement.movingTab(id, to: target, zone: after ? .after : .before))
            }
            return true
        }
        if let (target, after) = VerticalTabs.moveTarget(id, by: amount, in: sections.pinned.map(\.id)) {
            var new = arrangement
            new.pinned.removeAll { $0 == id }
            if let index = new.pinned.firstIndex(of: target) {
                new.pinned.insert(id, at: after ? index + 1 : index)
                commit(new.normalized(previous: arrangement))
            }
        }
        return true
    }

    /// Where a project's `+` opens: the directory its own tabs share (see
    /// `VerticalTabs.groupWorkingDirectory`; tabs adopted from elsewhere
    /// don't count), else the project folder.
    func newTabDirectory(inProject project: String) -> String? {
        guard !project.isEmpty else { return nil }
        let members = projection.sections.first { $0.id == project }?.nativePanes ?? []
        let selected = tabGroup?.selectedWindow.map(ObjectIdentifier.init)
        return VerticalTabs.groupWorkingDirectory(
            pwds: members.map(\.path),
            selected: selected.flatMap { id in
                members.firstIndex { $0.tabID == id && $0.isFocusedInTab } ?? members.firstIndex { $0.tabID == id }
            })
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
        let anchorID = projection.sections.first { $0.id == project }?.panes.last?.tabID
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
                if let directory {
                    manager.tracker(for: window).lastPwd = directory
                    controller.surfaceTree.root?.leaves().forEach { self.manager.surfaceTrack(for: $0).lastPwd = directory }
                }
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
        guard let group = arrangement.groupOf[id] else { return }
        updateGroup(group) { $0.isCollapsed = false }
    }

    /// `New Group` on a tab: a group of just this tab, to park others in.
    /// A standalone tab's group takes its slot in Open.
    func newGroup(with id: ObjectIdentifier) {
        refresh()
        guard arrangement.contains(id), arrangement.groupOf[id] == nil else { return }
        let group = UUID()
        var new = arrangement
        new.groupOf[id] = group
        let open = projection.standaloneKeys[id].flatMap {
            openEdit(placing: (VerticalTabs.openSectionKey(group: group), .replacing($0)))
        }
        commit(new, renaming: [group], open: open)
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
                selectTab(nearest.id)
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
            TerminalController.closeTabsImmediately(controllers)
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

    func window(_ id: ObjectIdentifier) -> TerminalWindow? { windowsByID[id] }

    /// Whether the last refresh still describes the tab group: no windows
    /// change pending, every window known, the same one selected. Previous/
    /// next then step without refreshing first (a refresh rebuilds every row).
    private var isCurrent: Bool {
        guard let tabGroup, !pendingWindowsRefresh, !tabs.isEmpty,
              tabGroup.windows.count == windowsByID.count,
              tabGroup.windows.allSatisfy({ windowsByID[ObjectIdentifier($0)] === $0 }) else { return false }
        let selected = tabGroup.selectedWindow.map(ObjectIdentifier.init)
        return scrub.isActive || pendingSelection != nil || tabs.first(where: \.isSelected)?.id == selected
    }

    /// Refreshes unless the last refresh is still current.
    func refreshIfStale() {
        if !isCurrent { refresh() }
    }

    // MARK: Scrub

    /// One previous/next step: a switch to make now, or (scrubbing) the
    /// highlight moved, with a commit armed for when it goes quiet.
    func step(
        _ shortcut: VerticalTabs.Shortcut, kind: VerticalTabs.StepKind, at input: TimeInterval
    ) -> VerticalTabs.Scrub.Step? {
        refreshIfStale()
        var step = scrub.step(shortcut, kind: kind, at: input, in: sections)
        if case .switchNow(let id)? = step, windowsByID[id] == nil {
            // Stale after all: step again from a fresh refresh.
            refresh()
            step = scrub.step(shortcut, kind: kind, at: input, in: sections)
        }
        if case .highlight(let id, let settle)? = step {
            showScrub(id)
            armScrubTimer(settle)
        }
        return step
    }

    /// Highlights a scrub target's focused split (its `.surface` row when
    /// splits show), as a refresh would once it's selected.
    private func showScrub(_ id: ObjectIdentifier) {
        guard let tab = sections.visual.first(where: { $0.id == id }) else { return }
        store.markSelected(tab.focusedRowID)
    }

    private func armScrubTimer(_ settle: TimeInterval) {
        scrubTimer?.invalidate()
        let timer = Timer(timeInterval: settle, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.scrubTimer = nil
            self.manager.commitScrub(self)
        }
        RunLoop.main.add(timer, forMode: .common)
        scrubTimer = timer
    }

    private func endScrubTimer() {
        scrubTimer?.invalidate()
        scrubTimer = nil
    }

    /// Ends a scrub: the window to switch to, or nil when there's none
    /// (no scrub, or it settled back on the selected tab, which the
    /// highlight then shows again).
    func finishScrub() -> TerminalWindow? {
        endScrubTimer()
        guard scrub.isActive else { return nil }
        // A target that closed since the last refresh moves to a neighbor first.
        if let id = scrub.target, windowsByID[id].map({ $0.tabGroup !== tabGroup }) ?? true { refresh() }
        guard let id = scrub.finish(), let window = windowsByID[id], window.tabGroup === tabGroup,
              tabGroup?.selectedWindow !== window else {
            refresh()
            return nil
        }
        return window
    }

    /// Drops a scrub where it is: the highlight goes back to the selected tab.
    func cancelScrub() {
        endScrubTimer()
        guard scrub.isActive else { return }
        scrub.cancel()
        refresh()
    }

    /// A previous/next step's switch finished (or a commit's).
    func stepEnded() {
        scrub.stepEnded(at: ProcessInfo.processInfo.systemUptime)
    }

    func isPinned(_ id: ObjectIdentifier) -> Bool {
        sections.pinned.contains { $0.id == id }
    }

    // MARK: Actions

    // MARK: History drawer

    /// A History drawer row (its tab's window): like that many Back or Forward presses.
    func jumpHistory(to window: ObjectIdentifier) {
        manager.cancelScrub()
        // After the click, like `select`, so the sidebar isn't reparented mid-event.
        // The entry is found then, by tab: a prune or promotion may have moved it.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                let history = TabHistory.shared
                let entries = history.tabs
                guard let index = entries.firstIndex(where: {
                    ($0 as? TerminalController)?.window.map(ObjectIdentifier.init) == window
                }) else { return }
                // A row click is deliberate, but History keeps its own focus
                // and unread handling. Back and Forward don't mark a pick.
                if let target = (entries[index] as? TerminalController)?.window as? TerminalWindow {
                    self?.manager.tracker(for: target).noteExplicitPick()
                }
                history.jump(to: index)
            }
        }
    }

    func historyBack() {
        manager.cancelScrub()
        DispatchQueue.main.async { _ = MainActor.assumeIsolated { TabHistory.shared.back() } }
    }

    func historyForward() {
        manager.cancelScrub()
        DispatchQueue.main.async { _ = MainActor.assumeIsolated { TabHistory.shared.forward() } }
    }

    /// Selects a tab at its focused split.
    func selectTab(_ id: ObjectIdentifier) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        select(tab.focusedRowID)
    }

    /// A row picked outright: its tab is selected and its split focused,
    /// unzooming (or, under `split-preserve-zoom = navigation`, zooming it)
    /// if another split is zoomed over it.
    func select(_ id: VerticalTabs.RowID) {
        guard let ref = paneRefs[id] else { return }
        focusTab(ref.tabID, surface: ref.surfaceID, policy: .explicit, row: id)
    }

    /// How a jump to a tab acknowledges what it lands on.
    enum FocusPolicy {
        /// A click or Cmd+N: the split's reply acks at once.
        case explicit
        /// `next_unread_tab` stepping: acks only after the dwell, so a tab
        /// glanced past keeps its unread mark.
        case directional
    }

    /// Selects tab `id` with split `surfaceID` focused (nil: its focused
    /// split), whatever `vertical-tabs-show-splits` draws: expands a
    /// collapsed group or project holding it and unzooms (or zooms) over a
    /// hidden split. A split closed by the time the jump runs cancels it
    /// rather than landing on another. Returns false if the tab or split is gone.
    @discardableResult
    func focusTab(
        _ id: ObjectIdentifier, surface surfaceID: UUID?, policy: FocusPolicy, row: VerticalTabs.RowID? = nil
    ) -> Bool {
        // A jump replaces a scrub in flight.
        manager.cancelScrub()
        guard let window = windowsByID[id] ?? terminalWindow(id) else { return false }
        var target: Ghostty.SurfaceView?
        if let surfaceID {
            guard let surface = window.terminalController?.surfaceTree.first(where: { $0.id == surfaceID })
            else { return false }
            target = surface
        }
        // The row drawn for that split (or the tab, with splits folded away).
        let rowID = row ?? paneRefs.first { $0.value.tabID == id && $0.value.surfaceID == surfaceID }?.key
            ?? tabs.first { $0.id == id }?.focusedRowID
        // An explicit pick expands its project or group, even when the tab
        // was already selected; first, so its row is drawn when the
        // selection scrolls to it.
        if groupsByProject, let project = rowID.flatMap({ projectOfRow[$0] }) ?? focusedProjectOfTab[id] {
            expand(project: project)
            refresh()
        } else if let group = arrangement.groupOf[id] {
            updateGroup(group, refresh: false) { $0.isCollapsed = false }
        }
        // Highlight now; switch after the current SwiftUI event so the sidebar
        // isn't reparented mid-event, then hand keyboard focus to the split.
        if let rowID { store.markSelected(rowID) }
        pendingSelection = (id, surfaceID, Date())
        switch policy {
        case .explicit:
            // A click reads the split: its reply acks at once, with no dwell,
            // but never the split that had focus before this one takes it.
            manager.markExplicitSelection(window, surface: target)
        case .directional:
            // Marked before the switch: `windowDidBecomeMain` may run inside it.
            directionalTarget = id
            manager.markDirectionalSelection(window, surface: target)
        }
        let generation = manager.beginFocusJump()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Resolved again now: a split closed meanwhile cancels the jump.
            if let surfaceID, window.terminalController?.surfaceTree.contains(where: { $0.id == surfaceID }) != true {
                pendingSelection = nil
                return
            }
            Self.focus(window: window, surface: target, generation: generation, manager: manager)
            if policy == .directional {
                // A refused switch (or one notifying later) must not mark a later one.
                DispatchQueue.main.async { [weak self] in
                    if self?.directionalTarget == id { self?.directionalTarget = nil }
                }
            }
            // Also covers a switch AppKit refused or that posted no notification.
            refresh()
            // Picking the tab already selected changes no focus to trigger it.
            manager.evaluateAck()
        }
        return true
    }

    /// Selects `window` with `surface` (or its focused split) as first responder.
    private static func focus(
        window: TerminalWindow, surface: Ghostty.SurfaceView?, generation: Int, manager: VerticalTabsManager
    ) {
        guard let controller = window.terminalController else {
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard let surface, controller.surfaceTree.contains(where: { $0 === surface }) else {
            window.makeKeyAndOrderFront(nil)
            if let focused = controller.focusedSurface { window.makeFirstResponder(focused) }
            return
        }
        controller.focusSplit(surface)
        if surface.window === window {
            // First responder first: the window's arrival then reads this split.
            window.makeFirstResponder(surface)
            window.makeKeyAndOrderFront(nil)
        } else {
            // Just unzoomed: it joins the window once SwiftUI lays it out.
            window.makeFirstResponder(nil)
            window.makeKeyAndOrderFront(nil)
            focusOnceAttached(surface, in: window, generation: generation, manager: manager, delay: 0.02)
        }
    }

    /// Focuses a split once it's back in `window`, backing off up to ~0.6s;
    /// a newer jump (`generation` stale) cancels it.
    private static func focusOnceAttached(
        _ surface: Ghostty.SurfaceView, in window: TerminalWindow, generation: Int,
        manager: VerticalTabsManager, delay: TimeInterval
    ) {
        guard delay < 0.6, manager.isCurrentFocusJump(generation) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak surface, weak window] in
            guard let surface, let window, manager.isCurrentFocusJump(generation) else { return }
            guard surface.window === window else {
                focusOnceAttached(surface, in: window, generation: generation, manager: manager, delay: delay * 2)
                return
            }
            window.makeFirstResponder(surface)
        }
    }

    /// A split icon's click: the one other split, or a menu of them.
    /// Clicking a split hidden by a zoomed partner unzooms the tab.
    func jumpSplit(from id: VerticalTabs.RowID, anchor: NSView?) {
        guard let row = store.allRows.first(where: { $0.id == id }) ?? store.open.first(where: { $0.id == id }),
              let split = row.split else { return }
        if split.partners.count == 1, let partner = split.partners.first {
            if split.isHiddenByZoom, let controller = windowsByID[row.tabID]?.terminalController {
                DispatchQueue.main.async { controller.unzoomSplits() }
            }
            select(.surface(partner.surfaceID))
            return
        }
        VerticalTabsSplitMenu.show(badge: split, from: anchor) { [weak self] surfaceID in
            self?.select(.surface(surfaceID))
        }
    }

    /// A grouped tab leaves its group to change sections; a group's only
    /// tab takes the group along.
    func togglePin(_ id: ObjectIdentifier) {
        refresh()
        let old = arrangement
        let new = old.togglingPin(id)
        commit(new, renaming: changedGroups(old, new))
    }

    /// A row's close: just its split when the tab has several, else the tab.
    func close(_ id: VerticalTabs.RowID) {
        guard let ref = paneRefs[id], let controller = windowsByID[ref.tabID]?.terminalController else { return }
        guard let surfaceID = ref.surfaceID, controller.surfaceTree.isSplit else {
            DispatchQueue.main.async { controller.closeTab(nil) }
            return
        }
        closeSplit(surfaceID, in: controller)
    }

    /// Closes one split, confirming a running process like Ghostty's own
    /// close. A stale request (the split moved, or is now the tab's last) does nothing.
    func closeSplit(_ id: VerticalTabs.RowID) {
        guard let ref = paneRefs[id], let surfaceID = ref.surfaceID,
              let controller = windowsByID[ref.tabID]?.terminalController else { return }
        closeSplit(surfaceID, in: controller)
    }

    private func closeSplit(_ surfaceID: UUID, in controller: BaseTerminalController) {
        DispatchQueue.main.async {
            guard controller.surfaceTree.isSplit,
                  let surface = controller.surfaceTree.first(where: { $0.id == surfaceID }) else { return }
            controller.closeSurface(surface, withConfirmation: surface.needsConfirmQuit)
        }
    }

    func closeTab(_ id: ObjectIdentifier) {
        manager.cancelScrub()
        guard let controller = windowsByID[id]?.terminalController else { return }
        DispatchQueue.main.async { controller.closeTab(nil) }
    }

    /// Move Split to New Tab, from a split row.
    func moveSplitToNewTab(_ id: VerticalTabs.RowID) {
        guard let ref = paneRefs[id], let surfaceID = ref.surfaceID,
              let controller = windowsByID[ref.tabID]?.terminalController else { return }
        DispatchQueue.main.async {
            guard let surface = controller.surfaceTree.first(where: { $0.id == surfaceID }),
                  controller.canMoveSplitToNewTab(surface) else { return }
            controller.promoteSurfaceToNewTab(surface)
        }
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
        guard let selected = tabGroup?.selectedWindow else { return [] }
        return sections.idleTabIDs(
            offered: offered, olderThan: interval, now: Date(), selectedID: ObjectIdentifier(selected)
        ).compactMap { windowsByID[$0]?.terminalController }
    }

    private func closeIdleControllers(_ controllers: [TerminalController], from anchor: TerminalController) {
        guard !controllers.isEmpty else { return }
        let undoManager = anchor.undoManager
        undoManager?.beginUndoGrouping()
        TerminalController.closeTabsImmediately(controllers)
        undoManager?.setActionName("Close Idle Tabs")
        undoManager?.endUndoGrouping()
    }

    func closeOthers(_ id: ObjectIdentifier) {
        guard let controller = windowsByID[id]?.terminalController else { return }
        DispatchQueue.main.async { controller.closeOtherTabs(nil) }
    }

    func newTab() {
        manager.cancelScrub()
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

    /// Where a new tab from grouped tab `parent` (Cmd+T, a split moved to a
    /// new tab) attaches: see `Arrangement.inheritedGroup`. Nil for a loose
    /// parent.
    func inheritedGroup(
        forNewTabFrom parent: NSWindow, atEnd: Bool
    ) -> (placement: VerticalTabs.InheritedGroup, anchor: TerminalWindow)? {
        guard let placement = arrangement.inheritedGroup(forNewTabFrom: ObjectIdentifier(parent), atEnd: atEnd),
              let anchor = windowsByID[placement.anchor] else { return nil }
        return (placement, anchor)
    }

    /// Files new tab `window`, attached after `placement.anchor`, in its
    /// group (pinned just after the anchor's pin, in a pinned group) and
    /// opens the group. Before its first selection: the refresh that brings
    /// must see it in place, or it would show loose and reorder.
    func claimInheritedGroup(
        _ placement: VerticalTabs.InheritedGroup, for window: TerminalWindow, parent: TerminalWindow
    ) {
        manager.tracker(for: window).claimedGroupID = placement.group
        if placement.isPinned, let key = Self.pinKey(of: window) {
            let parentTracker = manager.tracker(for: parent)
            // A split promoted out of the parent may have been its pin key:
            // the parent's pin moves to a split it keeps first.
            let stale = parentTracker.claimedPinKey.flatMap { old in
                Self.pinKey(of: parent).map { (old: old, new: $0) }
            }
            let anchorKey = windowsByID[placement.anchor].flatMap { manager.tracker(for: $0).claimedPinKey }
            var pins = manager.settings.pins
            pins.insert(key, after: anchorKey, rekeying: stale)
            if let stale, stale.old == key { parentTracker.claimedPinKey = stale.new }
            manager.tracker(for: window).claimedPinKey = key
            if pins != manager.settings.pins { manager.settings.pins = pins }
        }
        updateGroup(placement.group, refresh: false) { $0.isCollapsed = false }
    }

    /// A window's pin key, as `VerticalTabs.Tab.pinKey`: its first split's.
    private static func pinKey(of window: TerminalWindow) -> String? {
        window.terminalController.flatMap { Array($0.surfaceTree).first }?.id.uuidString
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

    func copyTitle(_ id: VerticalTabs.RowID) {
        guard let title = tabs.lazy.flatMap(\.shownPanes).first(where: { $0.id == id })?.title else { return }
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
    /// A split's session, matched once per refresh: by surface ID, then
    /// (only if agentd reported any) its foreground PID and cached TTY.
    private func agentSession(
        of surface: Ghostty.SurfaceView, agents: VerticalTabs.Agent.Snapshot
    ) -> VerticalTabs.Agent.Session? {
        if let cached = sessionCache[surface.id] { return cached }
        let session = matchSession(surface, agents: agents)
        sessionCache[surface.id] = .some(session)
        return session
    }

    /// `agentSession` uncached: for passes outside a refresh, whose snapshot
    /// (optimistic reads applied now) may differ from the refresh's.
    private func matchSession(
        _ surface: Ghostty.SurfaceView, agents: VerticalTabs.Agent.Snapshot
    ) -> VerticalTabs.Agent.Session? {
        let track = manager.surfaceTrack(for: surface)
        return agents.session(
            surfaceID: surface.id.uuidString,
            foregroundPID: {
                MainActor.assumeIsolated { surface.surfaceModel?.foregroundPID.flatMap { Int32(exactly: $0) } }
            },
            tty: { track.ttyName(of: surface) })
    }

    // MARK: Inbox

    /// Tabs in sidebar order (Pinned, then Open as drawn), as of the last refresh.
    var sidebarTabOrder: [ObjectIdentifier] {
        var seen = Set<ObjectIdentifier>()
        return (sections.pinned + sections.open).map(\.id).filter { seen.insert($0).inserted }
    }

    /// This window's live tabs, if it holds `id`.
    func terminalWindow(_ id: ObjectIdentifier) -> TerminalWindow? {
        tabGroup?.windows.first { ObjectIdentifier($0) == id } as? TerminalWindow
    }

    /// Every tab's splits as they are now: each split's own session (from
    /// `agents`, matched afresh) and bell, whatever `vertical-tabs-show-splits`
    /// draws. Tabs not yet refreshed follow in tab group order.
    func attention(agents: VerticalTabs.Agent.Snapshot) -> [VerticalTabs.TabAttention] {
        guard let tabGroup else { return [] }
        let order = Dictionary(
            sidebarTabOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let windows = tabGroup.windows.compactMap { $0 as? TerminalWindow }
        return windows.enumerated().compactMap { index, window in
            guard let controller = window.terminalController else { return nil }
            let id = ObjectIdentifier(window)
            let splits = controller.surfaceTree.map { surface in
                // Read-only: a pass over every window makes no tracks. A bell's
                // own time first, so a belled row ages from its ring.
                let track = manager.existingSurfaceTrack(surface.id)
                return VerticalTabs.SplitAttention(
                    surfaceID: surface.id,
                    session: agents.isEmpty ? nil : matchSession(surface, agents: agents),
                    bell: surface.bell,
                    lastActive: surface.bell ? track?.lastBell ?? track?.terminalActivity : track?.terminalActivity)
            }
            return VerticalTabs.TabAttention(
                windowID: id, hostOrder: serial, tabOrder: order[id] ?? 100_000 + index, splits: splits,
                lastActive: manager.tracker(for: window).shownActive)
        }
    }

    static func agentTerminal(_ surface: Ghostty.SurfaceView) -> VerticalTabs.Agent.Snapshot.Terminal {
        MainActor.assumeIsolated {
            let pid = surface.surfaceModel?.foregroundPID.flatMap { Int32(exactly: $0) }
            return .init(
                surfaceID: surface.id.uuidString,
                pids: pid.map { [$0] } ?? [],
                tty: surface.surfaceModel?.ttyName)
        }
    }

    /// `<sessionId> (<peerId>)` for the agent session in this row (from
    /// `agentd` when it knows one), else its surface's UUID. A split row
    /// looks only at its own split; a whole-tab row at every split, focused first.
    @MainActor
    func copyID(_ id: VerticalTabs.RowID) {
        guard let ref = paneRefs[id] else { return }
        copyID(tab: ref.tabID, surface: ref.surfaceID)
    }

    /// `copyID` for tab `tabID`, at split `surfaceID` or every split.
    @MainActor
    func copyID(tab tabID: ObjectIdentifier, surface surfaceID: UUID?) {
        guard let controller = (windowsByID[tabID] ?? terminalWindow(tabID))?.terminalController else { return }
        let all = Self.orderedSurfaces(controller)
        let own = surfaceID.flatMap { surfaceID in all.first { $0.id == surfaceID } }
        let surfaces = own.map { [$0] } ?? all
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

    /// The sidebar row for tab `id` at split `surfaceID`, else the tab's focused row.
    func rowID(tab id: ObjectIdentifier, surface surfaceID: UUID?) -> VerticalTabs.RowID? {
        if let surfaceID, let hit = paneRefs.first(where: { $0.value.tabID == id && $0.value.surfaceID == surfaceID }) {
            return hit.key
        }
        return tabs.first { $0.id == id }?.focusedRowID
    }

    /// Rename Tab… from elsewhere (the drawer): always the tab's own name,
    /// never a split's, and never a focus change (that would read its reply).
    /// A whole-tab row edits inline; a tab drawn as split rows (whose inline
    /// edit renames that split) gets a Change Tab Title sheet on the window
    /// showing the drawer.
    func beginRename(tab id: ObjectIdentifier) {
        if paneRefs[.tab(id)] != nil {
            expandGroup(of: id)
            store.renamingID = .tab(id)
            return
        }
        guard let target = windowsByID[id] ?? terminalWindow(id), let controller = target.terminalController,
              let shown = hostingView.window ?? tabGroup?.selectedWindow else { return }
        let alert = NSAlert()
        alert.messageText = "Change Tab Title"
        alert.informativeText = "Leave blank to restore the default."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 250, height: 24))
        field.stringValue = controller.titleOverride ?? tabs.first { $0.id == id }?.title ?? target.title
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        // After the menu closes, so the sheet isn't begun mid-tracking.
        DispatchQueue.main.async { [weak self, weak controller] in
            alert.beginSheetModal(for: shown) { response in
                guard response == .alertFirstButtonReturn, let controller else { return }
                let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                controller.titleOverride = title.isEmpty ? nil : title
                self?.manager.refreshAll()
            }
        }
    }

    func copyText(_ string: String) { copyToPasteboard(string) }

    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    /// The row's split, if it's still in its tab.
    private func surface(of id: VerticalTabs.RowID) -> (BaseTerminalController, Ghostty.SurfaceView?)? {
        guard let ref = paneRefs[id], let controller = windowsByID[ref.tabID]?.terminalController else { return nil }
        let surface = ref.surfaceID.flatMap { surfaceID in controller.surfaceTree.first { $0.id == surfaceID } }
        return (controller, surface)
    }

    /// A split's name (Rename Split, or Rename Tab's on the tab's first
    /// split), else a whole-tab row's Rename Tab, else the shown title.
    func renameText(for id: VerticalTabs.RowID) -> String {
        let shown = tabs.lazy.flatMap(\.shownPanes).first { $0.id == id }?.title ?? ""
        guard let (controller, surface) = surface(of: id) else { return shown }
        guard let surface else { return controller.titleOverride ?? shown }
        let override = VerticalTabs.paneOverride(
            surface: MainActor.assumeIsolated { surface.titleOverride }, tab: controller.titleOverride,
            isPrimaryPane: paneRefs[id]?.isPrimary ?? false)
        return override ?? shown
    }

    /// Renames the row's split (its own title, which follows it to another
    /// tab), taking over from Rename Tab; a whole-tab row renames the tab.
    func rename(_ id: VerticalTabs.RowID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let (controller, surface) = surface(of: id) else { return }
        if let surface {
            MainActor.assumeIsolated { surface.titleOverride = trimmed.isEmpty ? nil : trimmed }
            controller.titleOverride = nil
        } else {
            controller.titleOverride = trimmed.isEmpty ? nil : trimmed
        }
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

    /// The deferred reorder's pass, on a main-queue turn of its own: a full
    /// refresh from the tab group as it is now (tabs opened, closed or
    /// regrouped since, pins, the selection) works out the order afresh and
    /// moves the windows there. Gone groups, a reorder already underway, or
    /// an order already met move nothing.
    private func performDeferredReorder() {
        guard tabGroup != nil, !isReordering else {
            deferredReorder.cancel()
            return
        }
        reorderingNow = true
        defer { reorderingNow = false }
        refresh()
        // Whatever the refresh decided, this request is settled; a later
        // change requests again.
        deferredReorder.cancel()
    }

    /// Puts the tab group in `order` with the fewest window moves (see
    /// `VerticalTabs.minimalMoves`), keeping the selected tab still when it
    /// can. Window notifications for this group are ignored meanwhile: the
    /// caller refreshes once afterwards. Only `performDeferredReorder` gets
    /// here: never call it from a selection, main/key or new-tab callback.
    private func reorderTabGroup(to order: [ObjectIdentifier]) {
        guard let tabGroup else { return }
        let current = tabGroup.windows.map(ObjectIdentifier.init)
        guard order.count == current.count, current != order,
              order.allSatisfy({ windowsByID[$0] != nil }) else { return }
        let selected = tabGroup.selectedWindow
        let moves = VerticalTabs.minimalMoves(
            from: current, to: order, preferStationary: selected.map(ObjectIdentifier.init))
        guard !moves.isEmpty else { return }
        let wasKey = selected?.isKeyWindow ?? false
        isReordering = true
        defer { isReordering = false }

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        for move in moves {
            guard let window = windowsByID[move.element], let anchor = windowsByID[move.anchor],
                  anchor.tabGroup === tabGroup else { break }
            tabGroup.removeWindow(window)
            // `.above` puts it after the anchor, `.below` before.
            if !anchor.addTabbedWindowSafely(window, ordered: move.after ? .above : .below) {
                // Never leave it out of the group: back at the end, then the
                // refresh reads whatever order resulted.
                if let last = tabGroup.windows.last, last !== window {
                    _ = last.addTabbedWindowSafely(window, ordered: .above)
                }
                break
            }
        }
        if let selected, tabGroup.selectedWindow !== selected {
            tabGroup.selectedWindow = selected
        }
        if let selected, wasKey, !selected.isKeyWindow { selected.makeKeyAndOrderFront(nil) }
        NSAnimationContext.endGrouping()
        // The new order must be what a relaunch restores, even if nothing
        // else about these windows changes before quitting.
        for window in tabGroup.windows { window.invalidateRestorableState() }

        (selected?.windowController as? TerminalController)?.relabelTabs()
    }
}
