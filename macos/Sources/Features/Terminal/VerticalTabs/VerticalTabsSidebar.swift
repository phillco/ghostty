import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The vertical tab sidebar: Pinned / Open sections, the History
/// drawer docked below them, and a draggable divider on its trailing edge.
struct VerticalTabsSidebar: View {
    @ObservedObject var store: VerticalTabsStore
    @ObservedObject var settings: VerticalTabsSettings
    @State private var dragStartWidth: CGFloat?
    @State private var hoveringDivider = false

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                header
                list
                if settings.config.showHistory, settings.config.historyLimit > 0 {
                    VerticalTabsHistoryDrawer(store: store, settings: settings, sidebarSize: geometry.size)
                }
            }
            .overlay(alignment: .trailing) { divider(width: geometry.size.width) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The terminal-colored backdrop behind this view comes from WindowTracker.
        .background(Color.primary.opacity(0.04))
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            // Only a tab or group can pin; a project header can't.
            if store.isDragging, store.pinned.isEmpty, store.draggingProjectID == nil {
                pinDropChip
            }

            Button { store.host?.newTab() } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless)
            .help("New Tab")

            VerticalTabsSidebarActions(store: store, settings: settings)
                .frame(width: 20, height: 20)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    // MARK: List

    /// A plain stack rather than `List`: `NSTableView` animates selection and
    /// redraws its highlight when the sidebar moves between tab windows.
    private var list: some View {
        ScrollViewReader { proxy in
            stack
                // Keyboard selection can land offscreen; follow it.
                .onChange(of: selectedID) { id in
                    if let id { proxy.scrollTo(id) }
                }
        }
    }

    /// The selected row as drawn: under Group by Project, in its project.
    private var selectedID: VerticalTabs.RowID? {
        store.allRows.first(where: \.isSelected)?.id
    }

    private var stack: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                if !store.pinned.isEmpty {
                    dropHeader(pinned: true) { Text("Pinned") }
                    section(store.pinned)
                    dropHeader(pinned: false) { Text("Tabs") }
                }

                if store.groupsByProject {
                    ForEach(store.projects) { project in
                        VerticalTabsProjectSection(
                            info: project, store: store, metrics: metrics, secondarySize: settings.secondaryFontSize
                        ) { row in
                            AnyView(draggableRow(row, first: false, last: false))
                        }
                    }
                } else {
                    section(store.open)
                }
            }
            .padding(.horizontal, VerticalTabsMetrics.sidebarGutter)
            .padding(.bottom, 6)
        }
        // Row and section changes land in one frame, never animated.
        .transaction { $0.animation = nil }
    }

    private func sectionHeader<Label: View>(@ViewBuilder _ label: () -> Label) -> some View {
        label()
            .font(.system(size: max(10, settings.secondaryFontSize), weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, metrics.rowPadding)
            .padding(.top, metrics.headerTop)
            .padding(.bottom, metrics.headerBottom)
    }

    /// A section header that takes drops: the end of Pinned, the start of Open.
    private func dropHeader<Label: View>(pinned: Bool, @ViewBuilder _ label: () -> Label) -> some View {
        let active = store.drop?.mark == .section(pinned: pinned)
        return sectionHeader {
            HStack {
                label()
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .overlay(alignment: .bottom) {
            if active {
                Capsule().fill(Color.accentColor).frame(height: 2).allowsHitTesting(false)
            }
        }
        .modifier(VerticalTabsDropTarget(target: .section(pinned: pinned), store: store))
    }

    private var pinDropChip: some View {
        let active = store.drop?.mark == .section(pinned: true)
        return Label("Pin", systemImage: "pin.fill")
            .font(.system(size: min(12, max(9, settings.secondaryFontSize - 1)), weight: .semibold))
            .foregroundStyle(active ? Color.white : Color.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(active ? Color.accentColor : Color.primary.opacity(0.1)))
            .fixedSize()
            .modifier(VerticalTabsDropTarget(target: .section(pinned: true), store: store))
            .help("Drop to pin")
    }

    private var metrics: VerticalTabsMetrics {
        VerticalTabsMetrics(
            fontSize: settings.fontSize, secondarySize: settings.secondaryFontSize,
            verticalPadding: settings.config.rowPadding, rowGapOverride: settings.config.rowGap)
    }

    private var rowStyle: VerticalTabRowStyle {
        VerticalTabRowStyle(
            rowStyle: settings.config.rowStyle,
            metrics: metrics,
            pillMaxChars: settings.config.pillMaxChars,
            pillMaxWidth: settings.width * 0.4,
            showFolders: settings.config.showFolders,
            showIdleTime: settings.config.showIdleTime,
            showShortcuts: settings.config.showShortcuts,
            leadingTop: settings.config.leadingTop,
            leadingBottom: settings.config.leadingBottom,
            trailingTop: settings.config.trailingTop,
            trailingBottom: settings.config.trailingBottom,
            showJobs: settings.config.showJobs,
            activityIndicator: settings.config.activityIndicator,
            unreadStyle: settings.config.unreadStyle,
            readTitleOpacity: settings.config.readTitleOpacity,
            largeProjectIcons: settings.config.largeProjectIcons
                && settings.width >= VerticalTabsMetrics.largeProjectIconMinWidth)
    }

    /// A draggable section: loose rows and group cards, in order.
    private func section(_ rows: [VerticalTabRow]) -> some View {
        ForEach(VerticalTabsSidebarItem.items(rows, groups: store.groups)) { item in
            switch item {
            case .tab(let row):
                draggableRow(row, first: false, last: false)
            case let .group(info, members):
                VerticalTabsGroupCard(
                    info: info, rows: members, store: store, metrics: metrics,
                    secondarySize: settings.secondaryFontSize, gap: settings.config.groupGap,
                    intensity: settings.config.groupIntensity, inactiveIntensity: settings.config.groupInactiveIntensity
                ) { row, first, last in
                    AnyView(draggableRow(row, first: first, last: last, inCard: true))
                }
            }
        }
    }

    private func draggableRow(_ row: VerticalTabRow, first: Bool, last: Bool, inCard: Bool = false) -> some View {
        self.row(row, inCard: inCard)
            .id(row.id)
            .onDrag {
                // Rows move their whole tab.
                store.draggingID = row.tabID
                store.draggingRowID = row.id
                store.draggingGroupID = nil
                store.draggingProjectID = nil
                store.beginDrag()
                return NSItemProvider(object: store.newDragPayload() as NSString)
            }
            .modifier(VerticalTabsDropTarget(
                target: .row(row.id, tab: row.tabID, group: row.groupID, first: first, last: last), store: store))
    }

    /// `inCard`: drawn inside its group's card.
    private func row(_ row: VerticalTabRow, inCard: Bool = false) -> some View {
        VerticalTabRowView(row: row, store: store, style: rowStyle, inCard: inCard)
            .contextMenu {
                if row.isSplit {
                    Button("Move Split to New Tab") { store.host?.moveSplitToNewTab(row.id) }
                    Divider()
                }
                Button(row.isPinned ? "Unpin Tab" : "Pin Tab") { store.host?.togglePin(row.tabID) }
                Button(row.isSplit ? "Rename Split…" : "Rename Tab…") { store.renamingID = row.id }
                if let suggestion = row.titleSuggestion {
                    Button("Rename to \u{201C}\(suggestion.title)\u{201D}") {
                        store.host?.resolveTitle(suggestion, action: .accept)
                    }
                    Button("Dismiss Title Suggestion") { store.host?.resolveTitle(suggestion, action: .dismiss) }
                }
                Divider()
                groupItems(for: row)
                Divider()
                Button("Copy Title") { store.host?.copyTitle(row.id) }
                Button("Copy ID") { store.host?.copyID(row.id) }
                Divider()
                if let split = row.split {
                    Button("Close Split") { store.host?.closeSplit(row.id) }
                    Button("Close Tab (\(split.partners.count + 1) Splits)") { store.host?.closeTab(row.tabID) }
                } else {
                    Button("Close Tab") { store.host?.close(row.id) }
                }
                Button("Close Other Tabs") { store.host?.closeOthers(row.tabID) }
            }
    }

    @ViewBuilder
    private func groupItems(for row: VerticalTabRow) -> some View {
        // Group by Project draws Open's tabs by project, not by group.
        if store.groupsByProject, !row.isPinned {
            EmptyView()
        } else {
            manualGroupItems(for: row)
        }
    }

    @ViewBuilder
    private func manualGroupItems(for row: VerticalTabRow) -> some View {
        if row.groupID == nil {
            Button("New Group") { store.host?.newGroup(with: row.tabID) }
        }
        let others = store.groupOrder.filter { $0 != row.groupID }.compactMap { store.groups[$0] }
        if !others.isEmpty {
            Menu("Add to Group") {
                ForEach(others) { group in
                    Button {
                        store.host?.addToGroup(row.tabID, group: group.id)
                    } label: {
                        Label {
                            Text(group.name.isEmpty ? "Unnamed Group" : group.name)
                        } icon: {
                            Image(nsImage: VerticalTabsGroupStyle.swatch(group.color))
                        }
                    }
                }
            }
        }
        if row.groupID != nil {
            Button("Remove from Group") { store.host?.removeFromGroup(row.tabID) }
        }
    }

    // MARK: Divider

    private func divider(width: CGFloat) -> some View {
        ZStack(alignment: .trailing) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(width: 1)
            Color.clear
                .frame(width: 6)
                .contentShape(Rectangle())
                .onHover { inside in
                    guard inside != hoveringDivider else { return }
                    hoveringDivider = inside
                    if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
                .onDisappear {
                    if hoveringDivider {
                        hoveringDivider = false
                        NSCursor.pop()
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            let start = dragStartWidth ?? width
                            dragStartWidth = start
                            VerticalTabsManager.shared.setLiveWidth(
                                start + value.translation.width,
                                in: store.host?.tabGroup?.selectedWindow)
                        }
                        .onEnded { value in
                            let start = dragStartWidth ?? width
                            dragStartWidth = nil
                            VerticalTabsManager.shared.commitWidth(
                                start + value.translation.width, in: store.host?.tabGroup?.selectedWindow)
                        }
                )
        }
        .frame(maxHeight: .infinity)
    }
}

/// The sidebar's `⋯` menu, built at click time from the effective config
/// (and current idle counts). View options write Ghostty's config file; see
/// `VerticalTabsConfigWriter`.
private struct VerticalTabsSidebarActions: NSViewRepresentable {
    let store: VerticalTabsStore
    let settings: VerticalTabsSettings

    func makeNSView(context: Context) -> MenuButton {
        let button = MenuButton(frame: .zero)
        button.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.toolTip = "Sidebar Actions"
        button.setAccessibilityLabel("Sidebar Actions")
        button.target = button
        button.action = #selector(MenuButton.showActions)
        return button
    }

    func updateNSView(_ button: MenuButton, context: Context) {
        button.store = store
        button.settings = settings
    }

    final class MenuButton: NSButton {
        private struct IdleSelection {
            let interval: TimeInterval
            let ids: Set<ObjectIdentifier>
        }

        /// One config line a menu item writes, and how to tell it took.
        private struct Change {
            let key: String
            let value: String
            let took: (VerticalTabsSettings.ConfigValues) -> Bool
        }

        weak var store: VerticalTabsStore?
        weak var settings: VerticalTabsSettings?

        /// Text sizes offered; `Default` writes 0.
        static let textSizes: [CGFloat] = [12, 13, 14, 15, 16, 18]

        @objc func showActions() {
            guard let settings else { return }
            let config = settings.config
            let menu = NSMenu()
            menu.autoenablesItems = false

            addToggle("Group by Project", to: menu, key: "vertical-tabs-group-by-project",
                      on: config.groupByProject, \.groupByProject)
            let large = addToggle("Large Project Icons", to: menu, key: "vertical-tabs-large-project-icons",
                                  on: config.largeProjectIcons, \.largeProjectIcons)
            if config.rowStyle == .compact {
                large.isEnabled = false
                large.toolTip = "Two-line rows only"
                if #available(macOS 14.4, *) { large.subtitle = "Two-line rows only" }
            }
            menu.addItem(.separator())

            let view = menu.addItem(withTitle: "View Options", action: nil, keyEquivalent: "")
            view.submenu = viewOptions(config, settings: settings)
            menu.addItem(.separator())

            let close = menu.addItem(withTitle: "Close Idle Tabs", action: nil, keyEquivalent: "")
            let idleMenu = NSMenu()
            idleMenu.autoenablesItems = false
            close.submenu = idleMenu
            let now = Date()
            for preset in config.closeIdlePresets {
                let ids = store?.host?.idleTabIDs(olderThan: preset.interval, now: now) ?? []
                let item = idleMenu.addItem(
                    withTitle: "\(preset.label) (\(ids.count))",
                    action: #selector(closeIdleTabs(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = IdleSelection(interval: preset.interval, ids: Set(ids))
                item.isEnabled = !ids.isEmpty
            }

            let open = menu.addItem(withTitle: "Open Config…", action: #selector(openConfig), keyEquivalent: "")
            open.target = self

            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY : bounds.minY), in: self)
        }

        private func viewOptions(_ config: VerticalTabsSettings.ConfigValues, settings: VerticalTabsSettings) -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            header("Row Style", in: menu)
            for style in VerticalTabsSettings.RowStyle.allCases {
                addChoice(style == .twoLine ? "Two-Line" : "Compact", to: menu,
                          change: .init(key: "vertical-tabs-row-style", value: style.rawValue) { $0.rowStyle == style },
                          on: config.rowStyle == style)
            }

            menu.addItem(.separator())
            header("Text Size", in: menu)
            addChoice("Default", to: menu,
                      change: .init(key: "vertical-tabs-font-size", value: "0") { $0.fontSize == nil },
                      on: config.fontSize == nil)
            var sizes = Self.textSizes
            if let custom = config.fontSize, !sizes.contains(custom) { sizes = (sizes + [custom]).sorted() }
            for size in sizes {
                let points = Self.points(size)
                addChoice("\(points) pt", to: menu,
                          change: .init(key: "vertical-tabs-font-size", value: points) { $0.fontSize == size },
                          on: config.fontSize == size)
            }

            menu.addItem(.separator())
            header("New Tab Position", in: menu)
            let checked = config.newTabPosition.menuChoice(window: config.windowNewTabPosition)
            for (title, position) in VerticalTabsSettings.NewTabPosition.menuChoices {
                let item = addChoice(
                    title, to: menu, change: Self.newTabPositionChange(position), on: checked == position)
                // Inherited: picking it again mustn't pin it, or a later
                // window-new-tab-position change would stop applying.
                if config.newTabPosition == .inherit, checked == position {
                    item.action = nil
                    item.toolTip = "From window-new-tab-position"
                    if #available(macOS 14.4, *) { item.subtitle = "From window-new-tab-position" }
                }
            }
            menu.addItem(.separator())
            header("Closing Tabs", in: menu)
            addChoice("Focus History on Close", to: menu, change: Self.closeFocusChange(
                config.closeFocus == .history ? .adjacent : .history), on: config.closeFocus == .history)

            menu.addItem(.separator())
            addToggle("Project Labels", to: menu, key: "vertical-tabs-show-folders", on: config.showFolders, \.showFolders)
            addToggle("Idle Time", to: menu, key: "vertical-tabs-show-idle-time", on: config.showIdleTime, \.showIdleTime)
            addToggle("Shortcuts", to: menu, key: "vertical-tabs-show-shortcuts", on: config.showShortcuts, \.showShortcuts)
            addToggle("Jobs", to: menu, key: "vertical-tabs-show-jobs", on: config.showJobs, \.showJobs)
            addToggle("Show Splits", to: menu, key: "vertical-tabs-show-splits", on: config.showSplits, \.showSplits)
            let history = addToggle(
                "History Drawer", to: menu, key: "vertical-tabs-show-history", on: config.showHistory, \.showHistory)
            if config.historyLimit == 0 {
                history.isEnabled = false
                history.toolTip = "vertical-tabs-history-limit is 0"
            }
            return menu
        }

        private static func newTabPositionChange(_ position: VerticalTabsSettings.NewTabPosition) -> Change {
            .init(key: "vertical-tabs-new-tab-position", value: position.rawValue) { $0.newTabPosition == position }
        }

        private static func closeFocusChange(_ focus: VerticalTabsSettings.CloseFocus) -> Change {
            .init(key: "tab-close-focus", value: focus.rawValue) { $0.closeFocus == focus }
        }

        /// `13`, or `13.5` for a fractional size.
        static func points(_ size: CGFloat) -> String {
            size.rounded() == size ? String(Int(size)) : String(format: "%g", Double(size))
        }

        private func header(_ title: String, in menu: NSMenu) {
            if #available(macOS 14, *) {
                menu.addItem(.sectionHeader(title: title))
            } else {
                let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
                item.isEnabled = false
            }
        }

        @discardableResult
        private func addToggle(
            _ title: String, to menu: NSMenu, key: String, on: Bool,
            _ path: KeyPath<VerticalTabsSettings.ConfigValues, Bool>
        ) -> NSMenuItem {
            let value = !on
            return addChoice(title, to: menu, change: .init(key: key, value: value ? "true" : "false") {
                $0[keyPath: path] == value
            }, on: on)
        }

        @discardableResult
        private func addChoice(_ title: String, to menu: NSMenu, change: Change, on: Bool) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: #selector(applyChange(_:)), keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
            item.representedObject = change
            return item
        }

        @objc private func applyChange(_ item: NSMenuItem) {
            guard let change = item.representedObject as? Change else { return }
            // After menu tracking ends: the reload redraws every sidebar.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    VerticalTabsConfigWriter.apply(change.key, change.value, took: change.took)
                }
            }
        }

        @objc private func openConfig() {
            DispatchQueue.main.async {
                (NSApp.delegate as? AppDelegate)?.ghostty.openConfig()
            }
        }

        @objc private func closeIdleTabs(_ item: NSMenuItem) {
            guard let selection = item.representedObject as? IdleSelection else { return }
            store?.host?.closeIdleTabs(olderThan: selection.interval, offered: selection.ids)
        }
    }
}

// MARK: - Row

/// Sidebar spacing in proportion to the text, like CSS `em`s, so every text
/// size gets the same rhythm.
struct VerticalTabsMetrics: Equatable {
    let fontSize: CGFloat
    let secondarySize: CGFloat
    var verticalPadding: CGFloat?
    var rowGapOverride: CGFloat?

    /// Between the sidebar's edges and its rows; the unread bar lives here.
    static let sidebarGutter: CGFloat = 6

    var minRowHeight: CGFloat { (fontSize * 1.9).rounded() }
    /// Space between rows. Each row pads half of it, so the gap (and the drop
    /// indicator drawn in it) stays inside a row's drop target.
    var rowGap: CGFloat { rowGapOverride ?? max(2, (fontSize * 0.18).rounded()) }
    var compactMinHeight: CGFloat? { verticalPadding == nil ? minRowHeight : nil }
    var compactVerticalPadding: CGFloat { verticalPadding ?? 0 }
    var rowPadding: CGFloat { (fontSize * 0.55).rounded() }
    var itemSpacing: CGFloat { (fontSize * 0.42).rounded() }
    var spacerMin: CGFloat { max(3, (fontSize * 0.28).rounded()) }
    var cornerRadius: CGFloat { (fontSize * 0.48).rounded() }
    /// About three characters and an ellipsis.
    var titleMinWidth: CGFloat { (fontSize * 2.5).rounded() }
    var pillHorizontalPadding: CGFloat { (secondarySize * 0.48).rounded() }
    var pillVerticalPadding: CGFloat { max(1, (secondarySize * 0.14).rounded()) }

    // Two-line rows.

    /// The leading column both lines share when either slot is enabled.
    var railWidth: CGFloat {
        // The shell mark has two monospaced characters at secondarySize - 1.
        max((fontSize * 1.08).rounded(), ((secondarySize - 1) * 1.24).rounded(.up))
    }
    var railSpacing: CGFloat { max(3, (fontSize * 0.38).rounded()) }
    var twoLineVerticalPadding: CGFloat { verticalPadding ?? max(2, (fontSize * 0.38).rounded()) }
    var lineSpacing: CGFloat { max(1, (fontSize * 0.15).rounded()) }
    /// `2/3`, `⚙2`, `⌘1`.
    var chipSize: CGFloat { max(9, secondarySize - 1) }
    var projectIconSize: CGFloat { min(railWidth, (secondarySize + 2).rounded()) }
    /// A large project icon spans both lines without making the row taller.
    var largeProjectIconSize: CGFloat { min(30, (fontSize + secondarySize).rounded()) }
    /// Narrower sidebars keep the rail, so titles stay readable.
    static let largeProjectIconMinWidth: CGFloat = 185
    /// Below this the title gives up the top trailing slot (about seven characters).
    var titleFloor: CGFloat { (fontSize * 7).rounded() }
    /// Line 2's note keeps this much before the folder and progress make room.
    var noteFloor: CGFloat { (secondarySize * 6).rounded() }
    /// The most a line-2 folder label takes.
    var folderMaxWidth: CGFloat { (secondarySize * 7).rounded() }
    /// A section header's own padding; with the neighboring rows' half gaps the
    /// header sits ~0.55em below the previous section and ~0.2em above its rows.
    var headerTop: CGFloat { max(2, (fontSize * 0.55).rounded() - rowGap / 2) }
    var headerBottom: CGFloat { max(1, (fontSize * 0.2).rounded() - rowGap / 2) }
}

/// A row's backgrounds: the selected tab's raised pill, the hover tint, and
/// an unread reply's blue wash, tuned per appearance.
enum VerticalTabsRowHighlight {
    static let hoverFill = 0.05

    /// The selected pill's neutral lift, as white's opacity: over any group
    /// tint, still clearly above hover. A light sidebar gets a near-white
    /// surface, since darkening it would read as sunken.
    static func selectedFill(dark: Bool) -> Double { dark ? 0.15 : 0.72 }
    /// Its 1pt rim, as the primary color's opacity: just enough to edge the
    /// pill on a tinted card.
    static func selectedRim(dark: Bool) -> Double { dark ? 0.22 : 0.14 }
    /// A split on screen beside the selected one: a faint fill and dashed rim.
    static func partnerFill(dark: Bool) -> Double { dark ? 0.035 : 0.025 }
    static func partnerRim(dark: Bool) -> Double { dark ? 0.24 : 0.2 }
    /// The unread wash's blue, leading edge to trailing edge.
    static func unreadWash(dark: Bool) -> (leading: Double, trailing: Double) {
        dark ? (0.14, 0.025) : (0.12, 0.02)
    }
}

/// Resolves the two-line rail against what this tab can show.
struct VerticalTabsLeadingLayout {
    enum Mark: Equatable {
        case platform, project, status, bell, none
    }

    let showsRail: Bool
    let top: Mark
    let bottom: Mark
    let showsInlineStatus: Bool
    /// A project icon (rail or avatar) names the project, so the folder goes quiet.
    let showsProject: Bool

    var showsBell: Bool { top == .bell || bottom == .bell }

    static func showsCompactGlyph(
        top: VerticalTabsSettings.LeadingSlot, bottom: VerticalTabsSettings.LeadingSlot
    ) -> Bool {
        top == .platform || bottom == .platform || top == .status || bottom == .status
    }

    /// - Parameter largeProjectIcon: a two-line avatar takes the rail's
    ///   place; status and bell move inline so they never vanish.
    init(
        top: VerticalTabsSettings.LeadingSlot, bottom: VerticalTabsSettings.LeadingSlot,
        hasProject: Bool, hasStatus: Bool, hasBell: Bool, largeProjectIcon: Bool = false
    ) {
        if largeProjectIcon {
            showsRail = false
            self.top = .none
            self.bottom = .none
            showsInlineStatus = hasStatus
            showsProject = hasProject
            return
        }
        showsRail = top != .none || bottom != .none
        let status: Mark = hasStatus ? .status : (hasBell ? .bell : .none)

        func mark(_ slot: VerticalTabsSettings.LeadingSlot, showsStatus: Bool) -> Mark {
            switch slot {
            case .platform: return .platform
            case .project: return hasProject ? .project : (showsStatus ? status : .none)
            case .status: return showsStatus ? status : .none
            case .none: return .none
            }
        }

        // An explicitly assigned status wins over a project fallback. Otherwise
        // the top slot gets first pick, including when both ask for status.
        let topMark = showsRail ? mark(top, showsStatus: top == .status || bottom != .status) : .none
        let statusInTop = topMark == .status || topMark == .bell
        let bottomMark = showsRail ? mark(bottom, showsStatus: !statusInTop) : .none
        self.top = topMark
        self.bottom = bottomMark
        showsInlineStatus = hasStatus && topMark != .status && bottomMark != .status
        showsProject = topMark == .project || bottomMark == .project
    }
}

/// How rows draw, from the config.
private struct VerticalTabRowStyle: Equatable {
    let rowStyle: VerticalTabsSettings.RowStyle
    let metrics: VerticalTabsMetrics
    var fontSize: CGFloat { metrics.fontSize }
    var secondarySize: CGFloat { metrics.secondarySize }
    let pillMaxChars: Int
    /// Keeps most of the row for the title at any font size or cap.
    let pillMaxWidth: CGFloat
    let showFolders: Bool
    let showIdleTime: Bool
    let showShortcuts: Bool
    let leadingTop: VerticalTabsSettings.LeadingSlot
    let leadingBottom: VerticalTabsSettings.LeadingSlot
    let trailingTop: VerticalTabsSettings.TrailingSlot
    let trailingBottom: VerticalTabsSettings.TrailingSlot
    let showJobs: Bool
    /// `vertical-tabs-activity-indicator`: draw the dim activity bar.
    let activityIndicator: Bool
    let unreadStyle: VerticalTabsSettings.UnreadStyle
    let readTitleOpacity: Double
    /// `vertical-tabs-large-project-icons`, and the sidebar is wide enough.
    let largeProjectIcons: Bool
}

private struct VerticalTabRowView: View {
    let row: VerticalTabRow
    @ObservedObject var store: VerticalTabsStore
    let style: VerticalTabRowStyle
    /// In a group card: the unread bar reaches past the card's border.
    var inCard = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false
    @State private var renameText = ""
    @FocusState private var renameFocused: Bool

    /// Under a project header named the same, the folder would repeat it.
    private var folder: String? { style.showFolders && row.folder != row.projectLabel ? row.folder : nil }
    /// A two-line avatar instead of the rail; never under a project header.
    private var usesLargeProjectIcon: Bool {
        style.largeProjectIcons && style.rowStyle == .twoLine && !row.inProjectGroup
            && (style.leadingTop == .project || style.leadingBottom == .project)
    }
    private var age: String? { style.showIdleTime ? row.age : nil }
    private var shortcutNumber: Int? { style.showShortcuts ? row.shortcut : nil }
    private var showsCompactGlyph: Bool {
        VerticalTabsLeadingLayout.showsCompactGlyph(
            top: style.leadingTop, bottom: style.leadingBottom)
    }
    private var leadingLayout: VerticalTabsLeadingLayout {
        .init(top: style.leadingTop, bottom: style.leadingBottom,
              hasProject: row.projectIcon != nil, hasStatus: row.status != nil, hasBell: row.bell,
              largeProjectIcon: usesLargeProjectIcon)
    }
    private var trailingTop: VerticalTabsSettings.TrailingSlot {
        style.trailingTop.visible(hasShortcut: shortcutNumber != nil, hasAge: age != nil)
    }
    private var trailingBottom: VerticalTabsSettings.TrailingSlot {
        style.trailingBottom.visible(hasShortcut: shortcutNumber != nil, hasAge: age != nil)
    }

    var body: some View {
        Group {
            switch style.rowStyle {
            case .compact: compact.padding(.vertical, style.metrics.compactVerticalPadding)
            case .twoLine: twoLine
            }
        }
        .padding(.horizontal, style.metrics.rowPadding)
        .frame(
            maxWidth: .infinity, minHeight: style.rowStyle == .compact ? style.metrics.compactMinHeight : nil,
            alignment: .leading)
        // Compact rows keep status in the leading padding, like Mail's unread
        // dot, so titles stay aligned and narrow rows lose nothing to it.
        // Two-line rows put it in the rail or on line 2.
        .overlay(alignment: .leading) { if style.rowStyle == .compact { statusDot } }
        // Unread/activity: a bar in the gutter left of the row, independent of the dot.
        .overlay(alignment: .leading) { edgeBar }
        .background { highlight }
        .overlay(alignment: dropAfter ? .bottom : .top) { dropIndicator }
        .overlay { makeGroupOutline }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            guard store.renamingID != row.id else { return }
            store.host?.select(row.id)
        }
        // One button per row for VoiceOver and Full Keyboard Access (List gave us this).
        .accessibilityElement(children: store.renamingID == row.id ? .contain : .combine)
        .accessibilityAddTraits(row.isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.host?.select(row.id) }
        .accessibilityAction(named: row.isSplit ? "Close Split" : "Close Tab") { store.host?.close(row.id) }
        .overlay(MiddleClickCatcher { store.host?.close(row.id) })
        .help(tooltip)
        // The gap between rows belongs to their drag and drop targets (outside
        // hover, clicks and middle-click close), so dropping on the indicator
        // line never lands outside a row.
        .padding(.vertical, style.metrics.rowGap / 2)
        .contentShape(Rectangle())
    }

    /// Everything a narrow row may hide.
    private var tooltip: String {
        let main = row.folder.map { "\(row.title) — \($0)" } ?? row.title
        var lines = [age.map { "\(main) · \($0)" } ?? main]
        if let path = row.path {
            let project = row.projectIcon.map { " (\($0.project))" } ?? ""
            lines.append(path + project)
        }
        if let status = VerticalTabsAgentBadges.statusText(row) { lines.append(status) }
        if let edge = VerticalTabsAgentBadges.edgeText(shownEdge) { lines.append(edge) }
        return (lines + row.details).joined(separator: "\n")
    }

    private var hasBadge: Bool { !row.badge.isEmpty }

    /// Selected: a raised neutral pill with a soft rim. Otherwise an unread
    /// reply's blue wash, under the hover tint.
    @ViewBuilder
    private var highlight: some View {
        let shape = RoundedRectangle(cornerRadius: style.metrics.cornerRadius, style: .continuous)
        let dark = colorScheme == .dark
        if row.isSelected {
            shape.fill(Color.white.opacity(VerticalTabsRowHighlight.selectedFill(dark: dark)))
                .overlay(shape.strokeBorder(
                    Color.primary.opacity(VerticalTabsRowHighlight.selectedRim(dark: dark)), lineWidth: 1))
        } else {
            // Layered, so a visible partner keeps its unread wash and hover tint.
            ZStack {
                if shownEdge == .unread, style.unreadStyle.showsWash {
                    let wash = VerticalTabsRowHighlight.unreadWash(dark: dark)
                    let blue = Color(nsColor: .systemBlue)
                    shape.fill(LinearGradient(
                        colors: [blue.opacity(wash.leading), blue.opacity(wash.trailing)],
                        startPoint: .leading, endPoint: .trailing))
                }
                if row.isVisiblePartner {
                    shape.fill(Color.primary.opacity(VerticalTabsRowHighlight.partnerFill(dark: dark)))
                    shape.strokeBorder(
                        Color.primary.opacity(VerticalTabsRowHighlight.partnerRim(dark: dark)),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                shape.fill(Color.primary.opacity(hovering ? VerticalTabsRowHighlight.hoverFill : 0))
            }
        }
    }

    private var dropAfter: Bool {
        if case .line(_, let after) = store.drop?.mark { return after }
        return false
    }

    @ViewBuilder
    private var makeGroupOutline: some View {
        if store.drop?.mark == .makeGroup(row.id) {
            RoundedRectangle(cornerRadius: style.metrics.cornerRadius, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 1.5)
                .background(
                    RoundedRectangle(cornerRadius: style.metrics.cornerRadius, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12)))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var dropIndicator: some View {
        if case .line(row.id, _) = store.drop?.mark {
            Capsule()
                .fill(Color.accentColor)
                .frame(height: 2)
                // Into the row's half of the gap, inside its own drop target.
                .offset(y: (dropAfter ? 1 : -1) * style.metrics.rowGap / 2)
                .allowsHitTesting(false)
        }
    }

    /// Drops the pill, then the age, before the title shrinks below
    /// `titleMinWidth` (the tooltip keeps both), and the icon last, so a row
    /// fits even the narrowest sidebar at the largest text size.
    @ViewBuilder
    private var compact: some View {
        if store.renamingID == row.id {
            // One editor (a hover can't swap branches and reset the draft),
            // with the row to itself; Return and Esc finish it.
            HStack(spacing: style.metrics.itemSpacing) {
                if showsCompactGlyph { glyph }
                title(minWidth: 0).layoutPriority(1)
            }
        } else {
            fittingCompact
        }
    }

    private var fittingCompact: some View {
        // A readable start of the title (`titleMinWidth`) outranks every
        // accessory, the icon included; only the last fallback lets it shrink.
        // The folder pill goes first, then the badge's text, the badge, the
        // age. The status mark is tiny and stays.
        let keep = style.metrics.titleMinWidth
        return ViewThatFits(in: .horizontal) {
            if folder != nil { compactRow(pill: true, age: true, badge: .full, titleMin: keep, measured: keep) }
            if hasBadge {
                compactRow(pill: false, age: true, badge: .full, titleMin: keep, measured: keep)
                compactRow(pill: false, age: true, badge: .glyph, titleMin: keep, measured: keep)
            }
            compactRow(pill: false, age: true, titleMin: keep, measured: keep)
            compactRow(pill: false, age: false, titleMin: 0, measured: keep)
            if showsCompactGlyph { compactRow(pill: false, age: false, titleMin: 0, measured: 0, icon: false) }
        }
    }

    /// - Parameters:
    ///   - titleMin: the title never gets less.
    ///   - measured: the title width `ViewThatFits` checks for, so a long
    ///     title doesn't rule out a fallback that fits it truncated.
    private func compactRow(
        pill: Bool, age showAge: Bool, badge: VerticalTabsAgentBadges.Detail = .none,
        titleMin: CGFloat, measured: CGFloat, icon: Bool = true
    ) -> some View {
        HStack(spacing: style.metrics.itemSpacing) {
            if icon, showsCompactGlyph { glyph }
            title(minWidth: titleMin, measuredWidth: measured)
            Spacer(minLength: style.metrics.spacerMin)
            if hasBadge, badge != .none {
                VerticalTabsAgentBadges.BadgeView(badge: row.badge, detail: badge, metrics: style.metrics)
            }
            if row.bell { bell }
            if pill, let folder { FolderPill(folder: folder, style: style) }
            if let split = row.split {
                // Hover overlays `[◫] [×]` instead of reflowing the row.
                splitButton(split).opacity(hovering ? 0 : 1).allowsHitTesting(!hovering)
                restingTrailing(age: showAge).opacity(hovering ? 0 : 1)
            } else {
                trailing(age: showAge)
            }
        }
        .modifier(HoverControls(active: hovering && row.split != nil, fadeWidth: closeWidth,
                                width: hoverControlsWidth) { hoverControls })
    }

    // MARK: Two-line

    /// Both lines share a rail (or a large avatar) so the title and line 2's text align.
    private var twoLine: some View {
        HStack(alignment: .center, spacing: style.metrics.railSpacing) {
            if usesLargeProjectIcon {
                VerticalTabsLargeProjectIcon(
                    row: row, size: style.metrics.largeProjectIconSize,
                    showsPlatform: style.leadingTop == .platform || style.leadingBottom == .platform)
            }
            VStack(alignment: .leading, spacing: style.metrics.lineSpacing) {
                lineOne
                lineTwo
            }
        }
        .padding(.vertical, style.metrics.twoLineVerticalPadding)
    }

    /// Either slot can be empty while the rail remains aligned across rows.
    @ViewBuilder
    private func rail(_ slot: VerticalTabsLeadingLayout.Mark) -> some View {
        if leadingLayout.showsRail {
            ZStack {
                Text(" ").hidden()
                switch slot {
                case .platform: platformMark
                case .project:
                    if let icon = row.projectIcon {
                        VerticalTabsProjectIconView(icon: icon, metrics: style.metrics)
                    }
                case .status:
                    if let status = row.status { statusMark(status) }
                case .bell: bell
                case .none: EmptyView()
                }
            }
            .frame(width: style.metrics.railWidth)
        }
    }

    @ViewBuilder
    private var lineOne: some View {
        if store.renamingID == row.id {
            // One editor: a `ViewThatFits` would hold two and reset the draft.
            HStack(spacing: style.metrics.railSpacing) {
                rail(leadingLayout.top)
                title(minWidth: 0).layoutPriority(1)
            }
        } else if trailingTop == .none {
            lineOneRow(trailing: .none, measured: 0)
        } else {
            // The resting slot goes once the title would drop under `titleFloor`.
            ViewThatFits(in: .horizontal) {
                lineOneRow(trailing: trailingTop, measured: style.metrics.titleFloor)
                lineOneRow(trailing: .none, measured: 0)
            }
        }
    }

    private func lineOneRow(trailing: VerticalTabsSettings.TrailingSlot, measured: CGFloat) -> some View {
        // With a visible trailing slot, the close button swaps in place.
        // Otherwise it overlays the title's faded end.
        let reserved = trailing != .none
        let overlayClose = hovering && !reserved
        return HStack(spacing: style.metrics.railSpacing) {
            rail(leadingLayout.top)
            title(minWidth: 0, measuredWidth: measured)
            Spacer(minLength: style.metrics.spacerMin)
            // The split icon keeps its place; hovering never reflows the title.
            if let split = row.split {
                splitButton(split).opacity(overlayClose ? 0 : 1).allowsHitTesting(!overlayClose)
            }
            if reserved {
                ZStack(alignment: .trailing) {
                    trailingMark(trailing).opacity(hovering ? 0 : 1)
                    closeButton.opacity(hovering ? 1 : 0).allowsHitTesting(hovering)
                }
            }
        }
        .modifier(HoverControls(active: overlayClose, fadeWidth: closeWidth, width: hoverControlsWidth) {
            hoverControls
        })
    }

    /// What hovering overlays at a row's trailing end: `[◫] [×]`, or `[×]`.
    private var hoverControls: some View {
        HStack(spacing: Self.splitGap) {
            if let split = row.split { splitButton(split) }
            closeButton
        }
    }

    private static let splitGap: CGFloat = 4
    private var hoverControlsWidth: CGFloat {
        closeWidth + (row.split == nil ? 0 : VerticalTabsSplitButton.width + Self.splitGap)
    }

    private func splitButton(_ split: VerticalTabs.SplitBadge) -> some View {
        VerticalTabsSplitButton(badge: split) { anchor in store.host?.jumpSplit(from: row.id, anchor: anchor) }
    }

    /// The platform glyph in a two-line rail.
    private var platformMark: some View {
        Group {
            switch row.platform {
            case .agy: Text("✦").foregroundStyle(Color(hue: 0.58, saturation: 0.55, brightness: 0.95))
            case .claude: Text("✳").foregroundStyle(Color(hue: 0.05, saturation: 0.6, brightness: 0.95))
            case .codex: codexMark
            case .terminal:
                Text(">_")
                    .font(.system(size: style.secondarySize - 1, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.secondary.opacity(0.75))
            }
        }
        .font(.system(size: style.secondarySize, weight: .medium))
        .lineLimit(1)
        .fixedSize()
    }

    private var codexMark: some View {
        Image(systemName: "circle.hexagongrid.fill").foregroundStyle(Color.teal.opacity(0.75))
    }

    private var lineTwo: some View {
        HStack(spacing: style.metrics.railSpacing) {
            rail(leadingLayout.bottom)
            ZStack(alignment: .leading) {
                if !leadingLayout.showsRail {
                    Text(" ").hidden() // Keep line 2's height even when empty.
                }
                if let status = row.status {
                    agentLineTwo(status)
                } else {
                    shellLineTwo
                }
            }
        }
        .font(.system(size: style.secondarySize))
        .lineLimit(1)
    }

    private func statusMark(_ status: VerticalTabs.Agent.Display) -> some View {
        VerticalTabsAgentBadges.LineStatusMark(
            status: status, awaitingKind: row.awaitingKind, badge: row.badge, metrics: style.metrics)
    }

    /// `[folder or ~]  …  [bell] [trailing slot]`. A project icon in the rail already
    /// names the project, so the folder goes quiet.
    private var shellLineTwo: some View {
        HStack(spacing: style.metrics.itemSpacing) {
            if let folder {
                if leadingLayout.showsProject {
                    Text(folder).foregroundStyle(.secondary).truncationMode(.middle)
                } else {
                    folderLabel(folder)
                }
            }
            Spacer(minLength: style.metrics.spacerMin)
            if row.bell, !leadingLayout.showsBell { bell }
            trailingMark(trailingBottom)
        }
    }

    /// What line 2 of an agent row may hide, most expendable first.
    private struct LineTwoParts {
        var folder = true
        var progress = true
        var word = true
        var trailing = true
    }

    /// Drops the folder (on rows with a note or request), then the progress,
    /// then the `Working`/`Idle` word, so the note keeps `noteFloor`; the
    /// last fallback lets everything shrink. The jobs pill stays when enabled.
    private func agentLineTwo(_ status: VerticalTabs.Agent.Display) -> some View {
        let primary = primaryText(status)
        let hasFolder = folder != nil && !leadingLayout.showsProject
        let hasProgress = progress(status) != nil
        return ViewThatFits(in: .horizontal) {
            agentLine(status, primary: primary, parts: .init(), measured: style.metrics.noteFloor)
            if hasFolder, primary != nil {
                agentLine(status, primary: primary, parts: .init(folder: false), measured: style.metrics.noteFloor)
            }
            if hasProgress {
                agentLine(status, primary: primary, parts: .init(folder: primary == nil, progress: false),
                          measured: style.metrics.noteFloor)
            }
            if primary == nil {
                agentLine(status, primary: nil, parts: .init(progress: false, word: false), measured: 0)
            }
            agentLine(status, primary: primary, parts: .init(folder: false, progress: false, word: primary != nil),
                      measured: 0)
            agentLine(status, primary: primary, parts: .init(folder: false, progress: false, word: primary != nil,
                                                             trailing: false), measured: 0)
        }
    }

    /// The awaiting request or the failure, else the note, else nil (line 2
    /// then says `Working` or `Idle`).
    private func primaryText(_ status: VerticalTabs.Agent.Display) -> Text? {
        if status == .error {
            let lead = Text("Error").fontWeight(.medium).foregroundColor(VerticalTabsAgentBadges.error)
            guard let detail = VerticalTabsAgentBadges.errorLine(errorDetail: row.errorDetail, badge: row.badge).detail
            else { return lead }
            return lead + Text(" · ").foregroundColor(Color.secondary) + Text(detail).foregroundColor(noteColor)
        }
        let detail = status == .awaiting
            ? VerticalTabsAgentBadges.awaitingDetail(kind: row.awaitingKind, noteText: row.badge.primaryNoteText)
            : row.badge.noteText
        if status == .awaiting {
            let lead = Text("Waiting").fontWeight(.medium).foregroundColor(VerticalTabsAgentBadges.amber)
            guard let detail else { return lead }
            return lead + Text(" · ").foregroundColor(Color.secondary) + Text(detail).foregroundColor(noteColor)
        }
        return detail.map { Text($0).foregroundColor(noteColor) }
    }

    /// An awaiting or error row's chip belongs to the detail it shows.
    private func progress(_ status: VerticalTabs.Agent.Display) -> String? {
        switch status {
        case .awaiting: return row.badge.primaryProgress
        case .error: return VerticalTabsAgentBadges.errorLine(errorDetail: row.errorDetail, badge: row.badge).progress
        case .working, .unread, .idle: return row.badge.progress
        }
    }

    private var noteColor: Color {
        switch row.badge.noteState {
        case "done", "waiting": return Color.secondary
        default: return Color.primary.opacity(0.82)
        }
    }

    private func agentLine(
        _ status: VerticalTabs.Agent.Display, primary: Text?, parts: LineTwoParts, measured: CGFloat
    ) -> some View {
        let layout = leadingLayout
        let folder = parts.folder && !layout.showsProject ? self.folder : nil
        let progress = parts.progress ? progress(status) : nil
        let trailing = parts.trailing ? trailingBottom : .none
        let showJobs = style.showJobs && row.badge.jobs > 0
        let spacing = style.metrics.itemSpacing
        let hasLeading = layout.showsInlineStatus || primary != nil || parts.word || progress != nil || folder != nil
        return HStack(spacing: 0) {
            HStack(spacing: spacing) {
                if layout.showsInlineStatus { statusMark(status) }
                if let primary {
                    primary
                        .truncationMode(.tail)
                        .frame(minWidth: 0, idealWidth: measured, alignment: .leading)
                        .layoutPriority(2)
                } else if parts.word {
                    Text(status.isActive ? "Working" : "Idle")
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                if let progress {
                    VerticalTabsAgentBadges.ProgressChip(text: progress, metrics: style.metrics)
                }
                if let folder {
                    if primary != nil || parts.word {
                        Text("·").foregroundStyle(.tertiary)
                    }
                    VerticalTabsWidthLimit(max: style.metrics.folderMaxWidth) { folderLabel(folder) }
                        .layoutPriority(1)
                }
            }
            // Let a short note leave room for right-alignment and a long one fill
            // up to the single gap. The inner ideal widths still rank the fallbacks.
            .frame(maxWidth: .infinity, alignment: .leading)

            if row.bell || showJobs || trailing != .none {
                HStack(spacing: spacing) {
                    if row.bell { bell }
                    if showJobs {
                        VerticalTabsAgentBadges.JobsPill(
                            count: row.badge.jobs, blocked: row.badge.hasBlockedJob, metrics: style.metrics)
                    }
                    trailingMark(trailing)
                }
                .fixedSize(horizontal: true, vertical: false)
                .padding(.leading, hasLeading ? spacing : 0)
            }
        }
    }

    @ViewBuilder
    private func trailingMark(_ slot: VerticalTabsSettings.TrailingSlot) -> some View {
        switch slot {
        case .shortcut: shortcut
        case .age:
            if let age { lineAge(age, active: row.status?.isActive ?? false) }
        case .none: EmptyView()
        }
    }

    /// Plain tinted text, no pill: line 2 has chips enough.
    private func folderLabel(_ folder: String) -> some View {
        let hue = VerticalTabs.hue(for: folder)
        return Text(folder)
            .fontWeight(.medium)
            .foregroundStyle(Color(hue: hue, saturation: 0.42, brightness: 0.92).opacity(0.85))
            .truncationMode(.middle)
    }

    /// A running turn's elapsed time reads louder than an idle age.
    private func lineAge(_ age: String, active: Bool) -> some View {
        Text(age)
            .font(.system(size: style.secondarySize - 0.5))
            .monospacedDigit()
            .foregroundStyle(active ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
            .fixedSize()
    }

    private var closeWidth: CGFloat { max(16, style.secondarySize + 5) }

    @ViewBuilder
    /// - Parameter measuredWidth: the ideal width `ViewThatFits` measures; nil for the text's own.
    private func title(minWidth: CGFloat, measuredWidth: CGFloat? = nil) -> some View {
        if store.renamingID == row.id {
            TextField("Tab title", text: $renameText)
                .textFieldStyle(.plain)
                .font(.system(size: style.fontSize))
                .focused($renameFocused)
                .onAppear {
                    renameText = store.host?.renameText(for: row.id) ?? row.title
                    renameFocused = true
                }
                .onSubmit { finishRename(commit: true) }
                .onExitCommand { finishRename(commit: false) }
                .onChange(of: renameFocused) { focused in
                    if !focused, store.renamingID == row.id { finishRename(commit: true) }
                }
        } else {
            Text(row.title)
                .font(.system(size: style.fontSize, weight: titleWeight))
                .italic(row.isProvisionalTitle)
                .foregroundStyle(Color.primary.opacity(titleOpacity))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: minWidth, idealWidth: measuredWidth, alignment: .leading)
        }
    }

    /// Two-line rows bold an unread title too, and dim a read one slightly.
    private var titleWeight: Font.Weight {
        switch style.rowStyle {
        case .compact: return row.isSelected ? .semibold : .regular
        case .twoLine: return row.isSelected || row.edge == .unread ? .semibold : .medium
        }
    }

    private var titleOpacity: Double {
        style.rowStyle == .twoLine && !row.isSelected && row.edge != .unread
            ? style.readTitleOpacity : 1
    }

    private func finishRename(commit: Bool) {
        if commit { store.host?.rename(row.id, to: renameText) }
        store.renamingID = nil
        store.host?.focusTerminal()
    }

    private var glyph: some View {
        Group {
            switch VerticalTabsAgentBadges.CompactGlyph(row.status) {
            case .awaiting:
                // Needs you: the amber mark outranks the platform (the tooltip keeps it).
                VerticalTabsAgentBadges.AwaitingMark(awaitingKind: row.awaitingKind)
            case .error:
                VerticalTabsAgentBadges.ErrorMark()
            case .platform:
                platformGlyph
            }
        }
        .font(.system(size: style.secondarySize))
        .frame(width: style.fontSize + 1)
    }

    @ViewBuilder
    private var platformGlyph: some View {
            switch row.platform {
            case .agy: Text("✦").foregroundStyle(Color(hue: 0.58, saturation: 0.55, brightness: 0.95))
            case .claude: Text("✳").foregroundStyle(Color(hue: 0.05, saturation: 0.6, brightness: 0.95))
            case .codex: codexMark
            case .terminal: Image(systemName: "terminal").foregroundStyle(.secondary)
            }
    }

    private var shownEdge: VerticalTabs.Agent.EdgeMark? {
        VerticalTabs.Agent.EdgeMark.shown(row.edge, activityIndicator: style.activityIndicator)
    }

    @ViewBuilder
    private var edgeBar: some View {
        if let edge = shownEdge, edge != .unread || style.unreadStyle.showsBar {
            VerticalTabsAgentBadges.EdgeBar(
                edge: edge, metrics: style.metrics,
                inset: style.rowStyle == .twoLine ? style.metrics.twoLineVerticalPadding : nil,
                inCard: inCard)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var statusDot: some View {
        if let status = row.status, VerticalTabsAgentBadges.showsStatusDot(status) {
            VerticalTabsAgentBadges.StatusDot(status: status, metrics: style.metrics)
                .frame(width: style.metrics.rowPadding)
                .allowsHitTesting(false)
        }
    }

    private var bell: some View {
        Image(systemName: "bell.fill")
            .font(.system(size: style.secondarySize - 1))
            .foregroundStyle(.orange)
    }

    private func ageText(_ age: String) -> some View {
        Text(age)
            .font(.system(size: style.secondarySize))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .fixedSize()
    }

    @ViewBuilder
    private func trailing(age showAge: Bool) -> some View {
        if hovering {
            closeButton
        } else {
            restingTrailing(age: showAge)
        }
    }

    @ViewBuilder
    private func restingTrailing(age showAge: Bool) -> some View {
        if showAge, let age { ageText(age) }
        shortcut
    }

    @ViewBuilder
    private var shortcut: some View {
        if let n = shortcutNumber {
            Text("⌘\(n)")
                .font(.system(size: style.rowStyle == .twoLine ? style.metrics.chipSize : style.secondarySize))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .fixedSize()
        }
    }

    private var closeButton: some View {
        Button { store.host?.close(row.id) } label: {
            Image(systemName: "xmark")
                .font(.system(size: style.secondarySize - 1, weight: .semibold))
                .frame(width: closeWidth, height: max(14, style.secondarySize + 3))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(row.isSplit ? "Close Split" : "Close Tab")
        .accessibilityLabel(row.isSplit ? "Close Split" : "Close Tab")
    }
}

/// Overlays a row's hover controls at its trailing end, fading the content
/// under them, so hovering never reflows the row.
private struct HoverControls<Controls: View>: ViewModifier {
    let active: Bool
    /// The fade's width, ahead of the controls.
    let fadeWidth: CGFloat
    /// The controls' width.
    let width: CGFloat
    @ViewBuilder let controls: () -> Controls

    func body(content: Content) -> some View {
        content
            .mask(alignment: .trailing) {
                if active {
                    HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: fadeWidth)
                        Color.clear.frame(width: max(0, width - fadeWidth * 0.4))
                    }
                } else {
                    Rectangle()
                }
            }
            .overlay(alignment: .trailing) { if active { controls() } }
    }
}

/// A two-line row's leading avatar: the project icon, else a tinted
/// monogram of the folder, else a terminal box; the platform rides its
/// corner.
struct VerticalTabsLargeProjectIcon: View {
    let row: VerticalTabRow
    let size: CGFloat
    /// `vertical-tabs-leading-*` asks for the platform.
    let showsPlatform: Bool

    @Environment(\.colorScheme) private var colorScheme

    /// One or two letters: word initials (`Clarc-observer` → `CO`,
    /// `PopLab` → `PL`), else the first letter; `~` stays.
    static func monogram(_ folder: String) -> String {
        if folder == "~" || folder == "/" { return folder }
        var initials: [Character] = []
        var previous: Character?
        for char in folder {
            defer { previous = char }
            guard char.isLetter || char.isNumber else { continue }
            let startsWord = previous == nil || !(previous!.isLetter || previous!.isNumber)
                || (previous!.isLowercase && char.isUppercase)
            if startsWord { initials.append(char) }
            if initials.count == 2 { break }
        }
        return String(initials).uppercased()
    }

    private var isTerminalBox: Bool { row.projectIcon == nil && row.folder == nil }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            avatar.frame(width: size, height: size)
            // A `>_` box already says terminal.
            if showsPlatform, !(isTerminalBox && row.platform == .terminal) {
                platformBadge.offset(x: 3, y: 3)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var avatar: some View {
        let shape = RoundedRectangle(cornerRadius: (size * 0.24).rounded(), style: .continuous)
        if let icon = row.projectIcon {
            VerticalTabsProjectIconView(icon: icon, size: size)
        } else if let folder = row.folder {
            let hue = VerticalTabs.hue(for: folder)
            shape.fill(Color(hue: hue, saturation: 0.5, brightness: colorScheme == .dark ? 0.55 : 0.7))
                .overlay(
                    Text(Self.monogram(folder))
                        .font(.system(size: (size * 0.42).rounded(), weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6))
        } else {
            shape.fill(Color.primary.opacity(0.08))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .overlay(
                    Text(">_")
                        .font(.system(size: (size * 0.36).rounded(), weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.secondary))
        }
    }

    private var badgeSize: CGFloat { max(12, (size * 0.5).rounded()) }

    private var platformBadge: some View {
        Group {
            switch row.platform {
            case .agy: Text("✦").foregroundStyle(Color(hue: 0.58, saturation: 0.55, brightness: 0.95))
            case .claude: Text("✳").foregroundStyle(Color(hue: 0.05, saturation: 0.6, brightness: 0.95))
            case .codex:
                Image(systemName: "circle.hexagongrid.fill").foregroundStyle(Color.teal.opacity(0.85))
            case .terminal:
                Text(">_")
                    .font(.system(size: badgeSize * 0.42, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.secondary)
            }
        }
        .font(.system(size: badgeSize * 0.62, weight: .semibold))
        .lineLimit(1)
        .fixedSize()
        .frame(width: badgeSize, height: badgeSize)
        // A ring of the sidebar's own surface separates it from the avatar.
        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
    }
}

/// A short folder name on a subtle, deterministic tint.
private struct FolderPill: View {
    let folder: String
    let style: VerticalTabRowStyle

    var body: some View {
        let hue = VerticalTabs.hue(for: folder)
        // Natural width up to `pillMaxWidth`, ahead of the title; past that it
        // truncates (the row's tooltip has the full folder).
        VerticalTabsWidthLimit(max: style.pillMaxWidth) {
            Text(VerticalTabs.pillText(folder, maxChars: style.pillMaxChars))
                .font(.system(size: style.secondarySize, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, style.metrics.pillHorizontalPadding)
                .padding(.vertical, style.metrics.pillVerticalPadding)
                .foregroundStyle(Color(hue: hue, saturation: 0.35, brightness: 0.95))
                .background(
                    Capsule().fill(Color(hue: hue, saturation: 0.5, brightness: 0.6).opacity(0.25))
                )
        }
        .fixedSize(horizontal: false, vertical: true)
        .layoutPriority(1)
    }
}

/// Sizes its one subview to its natural width, but never wider than `max`.
/// (`frame(maxWidth:)` would reserve the whole `max` once it gets priority.)
struct VerticalTabsWidthLimit: Layout {
    let max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(proposal.width ?? .infinity, max)
        return subviews.first?.sizeThatFits(.init(width: width, height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .init(bounds.size))
    }
}

/// Catches middle clicks over a row without blocking anything else: hit testing
/// only claims the point while a middle-button event is being dispatched.
private struct MiddleClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.action = action
    }

    final class CatcherView: NSView {
        var action: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Only the middle button; extra buttons (3, 4: back/forward) pass through.
            guard let event = NSApp.currentEvent, event.buttonNumber == 2 else { return nil }
            switch event.type {
            case .otherMouseDown, .otherMouseUp: return super.hitTest(point)
            default: return nil
            }
        }

        override func otherMouseDown(with event: NSEvent) {}

        override func otherMouseUp(with event: NSEvent) {
            guard event.buttonNumber == 2 else { return }
            action?()
        }
    }
}

/// Measures its view so a drop can tell which zone the pointer is in.
struct VerticalTabsDropTarget: ViewModifier {
    let target: VerticalTabsDrop.Target
    @ObservedObject var store: VerticalTabsStore
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { height = proxy.size.height }
                    .onChange(of: proxy.size.height) { height = $0 }
            })
            .onDrop(of: [.text], delegate: VerticalTabsDrop(target: target, height: height, store: store))
    }
}

/// Drag and drop for rows and groups. The dragged row's (or group's) ID
/// lives in the store; the pasteboard carries a per-drag token, so a
/// cancelled drag's stale ID can't turn a later text drop into a move.
struct VerticalTabsDrop: DropDelegate {
    static let marker = "ghostty-vertical-tab:"

    /// What's under the pointer.
    enum Target: Hashable {
        /// A row, and the tab it belongs to.
        case row(VerticalTabs.RowID, tab: ObjectIdentifier, group: UUID?, first: Bool, last: Bool)
        /// A named group's header.
        case header(UUID)
        /// A collapsed group.
        case pill(UUID)
        /// An expanded card's padding, outside its rows and header.
        case card(UUID)
        /// The gap just outside a group's card.
        case edge(UUID, after: Bool)
        /// A section header.
        case section(pinned: Bool)
        /// A Group by Project header.
        case project(String)
    }

    let target: Target
    let height: CGFloat
    let store: VerticalTabsStore

    typealias Resolved = (drop: VerticalTabsGroupHost.Drop, indicator: VerticalTabsStore.DropIndicator)

    func resolve(y: CGFloat) -> Resolved? {
        if let id = store.draggingID { return tabDrop(id, y: y) }
        if let group = store.draggingGroupID { return groupDrop(group, y: y) }
        if let project = store.draggingProjectID { return projectDrop(project, y: y) }
        return nil
    }

    private func isPinnedTab(_ id: ObjectIdentifier) -> Bool { store.pinned.contains { $0.tabID == id } }

    /// A line before or after `row`, moved to the ends of its tab's run of
    /// split rows: never between two splits of one tab.
    private func line(_ row: VerticalTabs.RowID, after: Bool) -> VerticalTabsStore.DropIndicator.Mark {
        let rows = store.neighbors(of: row).map { (id: $0.id, tabID: $0.tabID) }
        let placed = VerticalTabs.dropLine(rows: rows, target: row, after: after)
        return .line(placed.id, after: placed.after)
    }

    /// A group's tabs, in order (a split tab once).
    private func tabs(in group: UUID) -> [ObjectIdentifier] {
        VerticalTabs.uniqued(store.rows(in: group).map(\.tabID))
    }

    /// Group by Project: a tab lands next to an Open row of the project it
    /// was dragged from (or comes in from Pinned); never into another project.
    private func projectTabDrop(
        _ id: ObjectIdentifier, onto row: VerticalTabs.RowID, tab: ObjectIdentifier, project: String, y: CGFloat
    ) -> Resolved? {
        guard isPinnedTab(id) || store.draggingRowID.flatMap({ store.projectOf[$0] }) == project else { return nil }
        let after = fraction(y) >= 0.5
        return (.reorder(id, onto: tab, after: after, project: project), .init(mark: line(row, after: after)))
    }

    /// A dragged project header: before or after another project, by its
    /// header or rows. Pinned and the section headers don't take it.
    private func projectDrop(_ dragged: String, y: CGFloat) -> Resolved? {
        let lowerHalf = fraction(y) > 0.5
        switch target {
        case let .row(row, _, _, _, _):
            guard let project = store.projectOf[row], project != dragged,
                  let info = store.projects.first(where: { $0.id == project }) else { return nil }
            // A project's first row's top half still means "before it".
            let after = !(info.rows.first?.id == row && !lowerHalf)
            return (.project(dragged, onto: project, after: after), .init(mark: .projectEdge(project, after: after)))
        case .project(let project):
            guard project != dragged else { return nil }
            let info = store.projects.first { $0.id == project }
            // An expanded project's header only goes before it: after is below its rows.
            let after = lowerHalf && (info?.isCollapsed ?? true)
            return (.project(dragged, onto: project, after: after), .init(mark: .projectEdge(project, after: after)))
        default:
            return nil
        }
    }

    private var fraction: (CGFloat) -> CGFloat {
        { height > 0 ? $0 / height : 0.5 }
    }

    private func tabDrop(_ id: ObjectIdentifier, y: CGFloat) -> Resolved? {
        switch target {
        case let .row(row, tab, group, first, last):
            // A tab's own rows (any of its splits) take nothing.
            guard tab != id else { return nil }
            if store.groupsByProject, let project = store.projectOf[row] {
                return projectTabDrop(id, onto: row, tab: tab, project: project, y: y)
            }
            let zone = VerticalTabs.dropZone(
                y: y, height: height, grouped: group != nil, firstInGroup: first, lastInGroup: last)
            let mark: VerticalTabsStore.DropIndicator.Mark
            switch zone {
            case .before, .after: mark = line(row, after: zone == .after)
            case .makeGroup: mark = .makeGroup(row)
            case .beforeGroup, .afterGroup: mark = group.map { .groupEdge($0, after: zone == .afterGroup) } ?? .none
            }
            let into = zone == .before || zone == .after ? group : nil
            return (.tab(id, onto: tab, zone: zone), .init(mark: mark, group: into))

        case .header(let group):
            let tabs = tabs(in: group)
            guard let first = tabs.first(where: { $0 != id }) else { return nil }
            if fraction(y) < 0.35 {
                return (.tab(id, onto: first, zone: .beforeGroup), .init(mark: .groupEdge(group, after: false)))
            }
            guard tabs.first != id else { return nil }
            return (.tab(id, onto: first, zone: .before), .init(mark: .none, group: group))

        case .pill(let group):
            let tabs = tabs(in: group)
            guard let first = tabs.first(where: { $0 != id }), let last = tabs.last(where: { $0 != id }) else {
                return nil
            }
            let f = fraction(y)
            if f < 0.28 {
                return (.tab(id, onto: first, zone: .beforeGroup), .init(mark: .groupEdge(group, after: false)))
            }
            if f > 0.72 {
                return (.tab(id, onto: last, zone: .afterGroup), .init(mark: .groupEdge(group, after: true)))
            }
            guard !tabs.contains(id) else { return nil }
            return (.tab(id, onto: last, zone: .after), .init(mark: .none, group: group))

        case .card(let group):
            let tabs = tabs(in: group)
            guard !tabs.contains(id), let last = tabs.last else { return nil }
            return (.tab(id, onto: last, zone: .after), .init(mark: .none, group: group))

        case let .edge(group, after):
            let tabs = tabs(in: group).filter { $0 != id }
            guard let anchor = after ? tabs.last : tabs.first else { return nil }
            return (.tab(id, onto: anchor, zone: after ? .afterGroup : .beforeGroup),
                    .init(mark: .groupEdge(group, after: after)))

        case .section(let pinned):
            // Under Group by Project, an Open tab is already where Open puts it.
            if store.groupsByProject, !pinned, !isPinnedTab(id) { return nil }
            return (.tabToSection(id, pinned: pinned), .init(mark: .section(pinned: pinned)))

        case .project(let project):
            // To the top of the project it was dragged from; a pinned tab unpins into its own.
            guard let first = store.projects.first(where: { $0.id == project })?.rows.first?.tabID,
                  first != id,
                  isPinnedTab(id) || store.draggingRowID.flatMap({ store.projectOf[$0] }) == project
            else { return nil }
            return (.reorder(id, onto: first, after: false, project: project), .init(mark: .project(project)))
        }
    }

    private func groupDrop(_ dragged: UUID, y: CGFloat) -> Resolved? {
        let lowerHalf = fraction(y) > 0.5
        switch target {
        case let .row(row, tab, group, first, _):
            guard group != dragged else { return nil }
            if let group {
                // Groups don't nest: another group's rows place it before or after that whole group.
                let after = !(first && !lowerHalf)
                return (.group(dragged, onto: tab, after: after), .init(mark: .groupEdge(group, after: after)))
            }
            return (.group(dragged, onto: tab, after: lowerHalf), .init(mark: line(row, after: lowerHalf)))

        case .header(let group), .pill(let group), .card(let group):
            guard group != dragged, let first = tabs(in: group).first else { return nil }
            return (.group(dragged, onto: first, after: lowerHalf),
                    .init(mark: .groupEdge(group, after: lowerHalf)))

        case let .edge(group, after):
            guard group != dragged, let first = tabs(in: group).first else { return nil }
            return (.group(dragged, onto: first, after: after), .init(mark: .groupEdge(group, after: after)))

        case .section(let pinned):
            return (.groupToSection(dragged, pinned: pinned), .init(mark: .section(pinned: pinned)))

        case .project:
            return nil
        }
    }

    func validateDrop(info: DropInfo) -> Bool {
        store.draggingID != nil || store.draggingGroupID != nil || store.draggingProjectID != nil
    }

    func dropEntered(info: DropInfo) { show(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: show(info) ? .move : .forbidden)
    }

    @discardableResult
    private func show(_ info: DropInfo) -> Bool {
        let resolved = resolve(y: info.location.y)
        store.dropOwner = target
        let indicator = resolved?.indicator
        if store.drop != indicator { store.drop = indicator }
        return resolved != nil
    }

    func dropExited(info: DropInfo) {
        guard store.dropOwner == target else { return }
        store.dropOwner = nil
        if store.drop != nil { store.drop = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let resolved = resolve(y: info.location.y)
        let expected = store.dragPayload
        store.endDrag()
        store.dropOwner = nil
        store.draggingID = nil
        store.draggingRowID = nil
        store.draggingGroupID = nil
        store.draggingProjectID = nil
        store.dragPayload = nil
        guard let resolved, let expected,
              let provider = info.itemProviders(for: [.text]).first else { return false }
        let store = store
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard (object as? NSString) as String? == expected else { return }
            // Tabs may have closed or moved while the payload loaded; the
            // host refreshes first and drops a move that no longer applies.
            DispatchQueue.main.async { store.host?.perform(resolved.drop) }
        }
        return true
    }
}
