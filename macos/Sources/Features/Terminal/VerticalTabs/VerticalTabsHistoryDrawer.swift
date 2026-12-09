import AppKit
import SwiftUI

/// The drawer docked under the tab list: History (`TabHistory` newest
/// first, with Back/Forward), Inbox (tabs that need you, finished, or
/// still working; see `VerticalTabsInbox.swift`) or Sent (agent tabs by
/// your last message; see `VerticalTabsSent.swift`), switched in its
/// header. Folds down to the header bar.
struct VerticalTabsHistoryDrawer: View {
    @ObservedObject var store: VerticalTabsStore
    @ObservedObject var settings: VerticalTabsSettings
    let sidebarSize: CGSize
    @Environment(\.colorScheme) private var colorScheme
    @State private var dragStartHeight: CGFloat?
    @State private var dragHeight: CGFloat?

    private var history: VerticalTabs.HistoryState { store.history }
    private var metrics: Metrics {
        Metrics(sidebarFontSize: settings.fontSize, override: settings.config.historyFontSize)
    }
    private var isOpen: Bool { settings.historyPinned || store.isHistoryPeeking }
    private var mode: VerticalTabsSettings.DrawerMode { settings.drawerMode }
    /// Rows the list sizes for: an Inbox held under the pointer keeps its height.
    private var rowCount: Int {
        switch mode {
        case .history: history.rows.count
        case .inbox: max(1, store.inboxFreeze?.rowCount ?? store.inbox.rows.count)
        case .sent: max(1, store.sent.rows.count)
        }
    }
    /// A list to show, and to resize: an empty Inbox or Sent shows one muted line, never a handle.
    private var hasList: Bool {
        switch mode {
        case .history: !history.rows.isEmpty
        case .inbox, .sent: true
        }
    }
    private var isResizable: Bool {
        switch mode {
        case .history: !history.rows.isEmpty
        case .inbox: !(store.inbox.rows.isEmpty && store.inboxFreeze == nil)
        case .sent: !store.sent.rows.isEmpty
        }
    }
    /// Back/Forward and `current/count` belong to History alone.
    private var hasHistoryControls: Bool {
        switch mode {
        case .history: true
        case .inbox, .sent: false
        }
    }
    private var viewport: Viewport {
        .init(
            metrics: metrics, headerHeight: headerMetrics.height, sidebarHeight: sidebarSize.height, rows: rowCount,
            defaultRows: settings.config.historyLimit, defaultShare: settings.config.historyMaxHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if isOpen, hasList {
                switch mode {
                case .history: list
                case .inbox: inboxList
                case .sent: sentList
                }
            }
        }
        .background(Color.black.opacity(colorScheme == .dark ? 0.14 : 0.035))
        .background { if store.isHistoryPeeking { HistoryPeekMonitor(dismiss: dismissPeek) } }
        .overlay(alignment: .top) {
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
        }
        .overlay(alignment: .top) {
            if isOpen, isResizable {
                HistoryResizeHandle(resize: resize, reset: { settings.setHistoryHeight(nil) })
                    .frame(height: 6)
                    .offset(y: -2)
                    .onDisappear {
                        dragStartHeight = nil
                        dragHeight = nil
                    }
            }
        }
        .background { if store.inboxFreeze != nil { InboxFreezeMonitor(store: store) } }
        .onChange(of: settings.historyPinned) { _ in dismissPeek() }
        // A visit closes a History peek; the Inbox and Sent stay for triage.
        .onChange(of: history.currentID) { _ in
            switch mode {
            case .history: dismissPeek()
            case .inbox, .sent: break
            }
        }
        .onChange(of: settings.drawerMode) { _ in store.thawInbox() }
        .onChange(of: isOpen) { open in if !open { store.thawInbox() } }
        // Not a thaw: a tab switch moving the sidebar between windows
        // disappears it too, and a held Inbox must outlive that.
        .onDisappear(perform: dismissPeek)
        // Rows come and go in one frame, like the tab list.
        .transaction { $0.animation = nil }
    }

    // MARK: Header

    /// The header's own sizes: following the rows' font within bounds, so
    /// it reads with large rows and the switcher still fits a narrow sidebar.
    private var headerMetrics: HeaderMetrics { HeaderMetrics(rowFontSize: metrics.fontSize) }

    private var needsYouBadge: String? {
        #if DEBUG
        // E2E screenshots of a full Inbox's badge without a hundred tabs.
        let forced = UserDefaults.ghostty.integer(forKey: "VerticalTabsDebugNeedsYouCount")
        if forced > 0 { return VerticalTabs.inboxBadge(forced) }
        #endif
        return VerticalTabs.inboxBadge(store.inbox.needsYouCount)
    }

    private var headerTier: HeaderTier {
        HeaderTier.fitting(
            width: HeaderMetrics.budget(sidebarWidth: sidebarSize.width),
            metrics: headerMetrics, mode: mode, badge: needsYouBadge,
            position: hasHistoryControls ? history.position.map { "\($0.current)/\($0.count)" } : nil,
            steps: hasHistoryControls)
    }

    private var header: some View {
        let tier = headerTier
        let metrics = headerMetrics
        return HStack(spacing: HeaderTier.spacing) {
            DrawerModeSwitcher(
                mode: mode, badge: needsYouBadge,
                metrics: metrics, style: tier.switcher, select: selectMode)
            if tier.showsPosition, let position = history.position {
                Text("\(position.current)/\(position.count)")
                    .font(.system(size: metrics.fontSize - 0.5).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
            if settings.historyPinned {
                Spacer(minLength: 0)
            } else {
                Button { store.isHistoryPeeking.toggle() } label: {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(store.isHistoryPeeking ? "Hide Drawer" : peekHelp)
            }
            if tier.showsSteps {
                headerButton("chevron.left", enabled: history.canGoBack, help: "Back (⌘[ or Mouse Back)") {
                    dismissPeek()
                    store.host?.historyBack()
                }
                headerButton("chevron.right", enabled: history.canGoForward, help: "Forward (⌘] or Mouse Forward)") {
                    dismissPeek()
                    store.host?.historyForward()
                }
            }
            DrawerActionsButton(pointSize: metrics.fontSize - 1) {
                store.drawerTooltip.dismiss()
                return VerticalTabsHistoryMenu.headerMenu(settings.config)
            }
            .frame(width: metrics.buttonWidth, height: metrics.buttonHeight)
            headerButton(
                settings.historyPinned ? "pin.fill" : "pin",
                help: settings.historyPinned ? "Auto-Hide History in All Windows" : "Pin History in All Windows",
                rotation: settings.historyPinned ? 0 : 45
            ) {
                dismissPeek()
                settings.historyPinned.toggle()
            }
        }
        .lineLimit(1)
        .foregroundStyle(.secondary)
        .padding(.leading, HeaderMetrics.leadingInset)
        .padding(.trailing, HeaderMetrics.trailingInset)
        .frame(height: metrics.height)
        .overlay {
            VerticalTabsContextMenuCatcher { VerticalTabsHistoryMenu.headerMenu(settings.config) }
        }
    }

    private var peekHelp: String {
        switch mode {
        case .history: "Peek at History"
        case .inbox: "Peek at Inbox"
        case .sent: "Peek at Sent"
        }
    }

    /// A segment click: the other mode switches (and peeks, if unpinned);
    /// the active one folds or peeks like the header bar.
    private func selectMode(_ mode: VerticalTabsSettings.DrawerMode) {
        guard mode != settings.drawerMode else {
            if !settings.historyPinned { store.isHistoryPeeking.toggle() }
            return
        }
        store.thawInbox()
        store.drawerTooltip.dismiss()
        settings.drawerMode = mode
        if !settings.historyPinned { store.isHistoryPeeking = true }
    }

    private func headerButton(
        _ symbol: String, enabled: Bool = true, help: String, rotation: Double = 0, action: @escaping () -> Void
    ) -> some View {
        let metrics = headerMetrics
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: metrics.fontSize - 1, weight: .semibold))
                .rotationEffect(.degrees(rotation))
                .frame(width: metrics.buttonWidth, height: metrics.buttonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(help)
    }

    private func dismissPeek() {
        _ = store.dismissHistoryPeek()
    }

    private func resize(by delta: CGFloat, finished: Bool) {
        let viewport = self.viewport
        let preferred = settings.historyHeight
        let start = dragStartHeight ?? viewport.height(preferred: preferred)
        let proposed = start + delta
        if finished {
            if let height = viewport.changedHeight(proposed, replacing: preferred) {
                settings.setHistoryHeight(height)
            }
            dragHeight = nil
            dragStartHeight = nil
        } else {
            dragStartHeight = start
            dragHeight = proposed
        }
    }

    // MARK: List

    private var list: some View {
        let height = viewport.height(preferred: dragHeight ?? settings.historyHeight)
        let display = settings.config.historyDisplay
        let columns = history.columns(display)
        let layout = RowLayout(metrics: metrics, columns: columns, display: display, width: sidebarSize.width)
        let cards = history.rows.map { $0.tooltip(hasPendingVisit: history.hasPendingVisit) }
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(Array(history.rows.enumerated()), id: \.element.id) { index, row in
                        HistoryRowView(
                            row: row, layout: layout, mode: .history(hasPendingVisit: history.hasPendingVisit),
                            preview: row.entry.reply?.preview, hasCard: cards[index] != nil
                        ) {
                            dismissPeek()
                            store.host?.jumpHistory(to: row.id)
                        }
                        .id(row.id)
                        .contextMenu { DrawerRowMenu(store: store, id: row.id, entry: row.entry) }
                    }
                }
                .padding(.horizontal, VerticalTabsMetrics.sidebarGutter)
                .padding(.bottom, metrics.listBottomPadding)
                .background(DrawerTooltipTracker(
                    tooltip: store.drawerTooltip, rows: cards, rowHeight: metrics.rowHeight))
            }
            .frame(height: height, alignment: .top)
            .onAppear { scrollToCurrent(proxy, anchor: .center) }
            // Both: a promotion moves the current tab's row; a visit puts a new tab in row 0.
            .onChange(of: history.currentRow) { _ in scrollToCurrent(proxy, anchor: nil) }
            .onChange(of: history.currentID) { _ in scrollToCurrent(proxy, anchor: nil) }
            // A shorter window shrinks the rows' viewport under the current one.
            .onChange(of: height) { _ in scrollToCurrent(proxy, anchor: nil) }
        }
    }

    private func scrollToCurrent(_ proxy: ScrollViewProxy, anchor: UnitPoint?) {
        guard let id = history.currentID else { return }
        proxy.scrollTo(id, anchor: anchor)
    }

    private var inboxList: some View {
        let height = viewport.height(preferred: dragHeight ?? settings.historyHeight)
        let display = settings.config.historyDisplay.forInbox
        let freeze = store.inboxFreeze
        let columns = freeze?.columns ?? store.inbox.columns(display)
        let layout = RowLayout(
            metrics: metrics, columns: columns, display: display, width: sidebarSize.width, tier: freeze?.tier)
        let rows = store.displayedInbox
        // Index-aligned with the rows, a frozen slot's included.
        let cards = rows.map(\.tooltip)
        return ScrollView(.vertical) {
            VStack(spacing: 0) {
                if rows.isEmpty {
                    Text("No agent sessions")
                        .font(.system(size: metrics.fontSize))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, minHeight: metrics.rowHeight, alignment: .leading)
                        .padding(.leading, metrics.rowPadding + metrics.markerWidth + metrics.spacing)
                }
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    HistoryRowView(
                        row: .init(entry: row.entry, entryIndex: index, role: .back), layout: layout,
                        mode: .inbox(row.item), preview: row.preview, hasCard: cards[index] != nil
                    ) {
                        openInbox(row)
                    }
                    .overlay(alignment: .top) {
                        // On the row's edge, taking no height: short lists never scroll for it.
                        if VerticalTabs.inboxDivider(above: index, in: rows) {
                            Rectangle().fill(Color(nsColor: .separatorColor).opacity(0.6))
                                .frame(height: 0.5)
                                .padding(.horizontal, metrics.rowPadding)
                        }
                    }
                    .contextMenu { DrawerRowMenu(store: store, id: row.id, entry: row.entry) }
                }
            }
            .padding(.horizontal, VerticalTabsMetrics.sidebarGutter)
            .padding(.bottom, metrics.listBottomPadding)
            .background(DrawerTooltipTracker(
                tooltip: store.drawerTooltip, rows: cards, rowHeight: metrics.rowHeight))
        }
        .frame(height: height, alignment: .top)
        .background(InboxListAnchor(store: store))
        .onHover { inside in
            if inside {
                store.freezeInbox(columns: columns, tier: layout.tier)
            } else {
                store.pointerLeftInbox()
            }
        }
    }

    /// An Inbox row's click: its tab, at the split that needs you, acked
    /// at once. The rows hold still under the pointer meanwhile.
    private func openInbox(_ row: VerticalTabs.InboxRow) {
        let manager = VerticalTabsManager.shared
        guard let owner = manager.owningHost(of: row.id) else { return }
        // Before the focus change: a held Inbox reattached under the
        // pointer must not pop the card straight back up on this row.
        store.drawerTooltip.dismiss(suppressing: row.id)
        if !settings.historyPinned { dismissPeek() }
        owner.focusTab(row.id, surface: row.item.surfaceID, policy: .explicit)
    }

    private var sentList: some View {
        let height = viewport.height(preferred: dragHeight ?? settings.historyHeight)
        let display = settings.config.historyDisplay.forSent
        let sent = store.sent
        let layout = RowLayout(
            metrics: metrics, columns: sent.columns(display), display: display, width: sidebarSize.width)
        let cards = sent.rows.map(\.tooltip)
        return ScrollView(.vertical) {
            VStack(spacing: 0) {
                if sent.rows.isEmpty {
                    Text("No sent prompts")
                        .font(.system(size: metrics.fontSize))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, minHeight: metrics.rowHeight, alignment: .leading)
                        .padding(.leading, metrics.rowPadding + metrics.markerWidth + metrics.spacing)
                }
                ForEach(Array(sent.rows.enumerated()), id: \.element.id) { index, row in
                    HistoryRowView(
                        row: .init(entry: row.entry, entryIndex: index, role: .back), layout: layout,
                        mode: .sent, preview: row.preview, hasCard: cards[index] != nil
                    ) {
                        openSent(row)
                    }
                    .contextMenu { DrawerRowMenu(store: store, id: row.id, entry: row.entry) }
                }
            }
            .padding(.horizontal, VerticalTabsMetrics.sidebarGutter)
            .padding(.bottom, metrics.listBottomPadding)
            // One tracker for the list: rows are a fixed height, so the
            // pointer's row is its offset over the row height.
            .background(DrawerTooltipTracker(
                tooltip: store.drawerTooltip, rows: cards, rowHeight: metrics.rowHeight))
        }
        .frame(height: height, alignment: .top)
    }

    /// A Sent row's click: its tab, at the split you last wrote to.
    private func openSent(_ row: VerticalTabs.SentRow) {
        store.drawerTooltip.dismiss(suppressing: row.id)
        guard let owner = VerticalTabsManager.shared.owningHost(of: row.id) else { return }
        if !settings.historyPinned { dismissPeek() }
        owner.focusTab(row.id, surface: row.item.surfaceID, policy: .explicit)
    }

    struct Viewport {
        let metrics: Metrics
        /// The drawer header's rendered height (`HeaderMetrics.height`).
        let headerHeight: CGFloat
        let sidebarHeight: CGFloat
        let rows: Int
        let defaultRows: Int
        let defaultShare: CGFloat

        func height(preferred: CGFloat?) -> CGFloat {
            // Leave about 100 points for tabs, plus room for the sidebar toolbar.
            let available = sidebarHeight - 130 - headerHeight
            let visible = preferred == nil ? min(rows, defaultRows) : rows
            guard visible > 0 else { return 0 }
            let content = CGFloat(visible) * metrics.rowHeight + metrics.listBottomPadding
            let requested = preferred ?? (sidebarHeight * defaultShare - headerHeight)
            let cap = min(requested, available)
            return min(content, max(metrics.rowHeight, cap))
        }

        func changedHeight(_ proposed: CGFloat, replacing preferred: CGFloat?) -> CGFloat? {
            let candidate = height(preferred: proposed)
            return candidate == height(preferred: preferred) ? nil : candidate
        }
    }

    /// Sizes in proportion to the History font.
    struct Metrics: Equatable {
        let fontSize: CGFloat

        init(sidebarFontSize: CGFloat, override: CGFloat? = nil) {
            fontSize = override ?? min(11, max(10, (sidebarFontSize * 0.7 * 2).rounded() / 2))
        }

        var rowHeight: CGFloat { (fontSize * 1.8).rounded() }
        var markerWidth: CGFloat { (fontSize * 0.9).rounded() }
        var dotSize: CGFloat { max(5, (fontSize * 0.55).rounded()) }
        var rowPadding: CGFloat { (fontSize * 0.5).rounded() }
        var listBottomPadding: CGFloat { (fontSize * 0.4).rounded() }
        var spacing: CGFloat { (fontSize * 0.45).rounded() }
        var groupBarWidth: CGFloat { 2.5 }
        var groupBarHeight: CGFloat { (fontSize * 0.85).rounded() }
        var glyphWidth: CGFloat { (fontSize * 1.1).rounded() }
        var projectIconSize: CGFloat { (fontSize * 1.1).rounded() }
        var otherWindowWidth: CGFloat { fontSize }
        /// The title never squeezes below this before folders, then ages, give way.
        var titleFloor: CGFloat { (fontSize * 7).rounded() }
        var folderMaxWidth: CGFloat { (fontSize * 7).rounded() }
        /// `now`, `12m`, `23h`, `365d` in the age font.
        var ageWidth: CGFloat { (fontSize * 2.2).rounded() }
    }

    /// One layout for every row: shared columns and one width tier, so titles
    /// and ages line up down the drawer.
    struct RowLayout: Equatable {
        let metrics: Metrics
        let columns: VerticalTabs.HistoryColumns
        let display: VerticalTabs.HistoryDisplay
        let tier: VerticalTabs.HistoryWidthTier

        init(metrics: Metrics, columns: VerticalTabs.HistoryColumns, display: VerticalTabs.HistoryDisplay,
             width: CGFloat, tier frozen: VerticalTabs.HistoryWidthTier? = nil) {
            self.metrics = metrics
            self.columns = columns
            self.display = display
            let spacing = metrics.spacing
            var fixed = 2 * (VerticalTabsMetrics.sidebarGutter + metrics.rowPadding) + metrics.markerWidth
            if columns.groupBar { fixed += metrics.groupBarWidth + spacing }
            if columns.status { fixed += metrics.dotSize + spacing }
            if columns.platform { fixed += metrics.glyphWidth + spacing }
            if columns.projectIcon { fixed += metrics.projectIconSize + spacing }
            if columns.otherWindow { fixed += metrics.otherWindowWidth + spacing }
            tier = frozen ?? .fitting(
                width: width, fixed: fixed, titleFloor: metrics.titleFloor,
                folder: columns.folder ? metrics.folderMaxWidth + spacing : 0,
                age: columns.age ? metrics.ageWidth + spacing : 0)
        }

        var showsFolder: Bool { columns.folder && tier >= .full }
        var showsAge: Bool { columns.age && tier >= .age }
    }

    /// The header's sizes: its font follows the rows' (`Metrics.fontSize`)
    /// between `minFontSize` and `maxFontSize`; everything else follows it.
    struct HeaderMetrics: Equatable {
        let fontSize: CGFloat

        static let minFontSize: CGFloat = 11.5
        static let maxFontSize: CGFloat = 14
        /// Between the header's edge and its first and last control.
        static let leadingInset: CGFloat = VerticalTabsMetrics.sidebarGutter + 5
        static let trailingInset: CGFloat = VerticalTabsMetrics.sidebarGutter + 5

        init(rowFontSize: CGFloat) {
            fontSize = min(Self.maxFontSize, max(Self.minFontSize, (rowFontSize * 0.9 * 2).rounded() / 2))
        }

        /// The room for the header's controls in a sidebar `sidebarWidth` wide.
        static func budget(sidebarWidth: CGFloat) -> CGFloat { sidebarWidth - leadingInset - trailingInset }

        var height: CGFloat { max(30, (fontSize * 2.65).rounded()) }
        /// The switcher's capsule around its segments.
        var capsulePadding: CGFloat { 2 }
        var segmentVerticalPadding: CGFloat { max(2.5, (fontSize * 0.24).rounded()) }
        /// Back, Forward, `⋯` and pin: the sidebar's own `⋯` is 20 wide.
        var buttonWidth: CGFloat { min(22, max(20, (fontSize * 1.6).rounded())) }
        var buttonHeight: CGFloat { height - 8 }
    }

    /// What the header fits: `⋯` and the pin always, and the mode switcher
    /// in the widest style that fits beside them; then Back and Forward;
    /// then `current/count`.
    struct HeaderTier: Equatable {
        var switcher: DrawerModeSwitcher.Style = .full
        var showsSteps: Bool
        var showsPosition: Bool

        static let spacing: CGFloat = 2

        /// `⋯` and the pin, each after its gap.
        static func fixedWidth(_ metrics: HeaderMetrics) -> CGFloat { 2 * (metrics.buttonWidth + spacing) }

        static func fitting(
            width: CGFloat, metrics: HeaderMetrics, mode: VerticalTabsSettings.DrawerMode = .history,
            badge: String?, position: String?, steps: Bool
        ) -> Self {
            // Switcher, the (empty) bar between, `⋯`, pin; each extra takes its gap.
            let button = metrics.buttonWidth + spacing
            let fixed = fixedWidth(metrics)
            func switcher(_ style: DrawerModeSwitcher.Style) -> CGFloat {
                DrawerModeSwitcher.width(metrics: metrics, badge: badge, mode: mode, style: style)
            }
            // Back and Forward outrank roomy padding, not the active label:
            // a tighter switcher keeps them while it still names the mode.
            if steps, let style = DrawerModeSwitcher.Style.allCases.first(where: {
                $0 <= .activeLabel && switcher($0) + fixed + 2 * button <= width
            }) {
                let used = switcher(style) + fixed + 2 * button
                var tier = HeaderTier(switcher: style, showsSteps: true, showsPosition: false)
                if let position {
                    let text = DrawerModeSwitcher.textWidth(position, size: metrics.fontSize - 0.5, weight: .regular)
                    if used + text + spacing <= width { tier.showsPosition = true }
                }
                return tier
            }
            // Steps that didn't fit even beside the active label: never widen
            // the switcher back past it, so narrowing only ever tightens.
            let floor: DrawerModeSwitcher.Style = steps ? .activeLabel : .full
            let style = DrawerModeSwitcher.Style.allCases.first {
                $0 >= floor && switcher($0) + fixed <= width
            } ?? .iconsDot
            let used = switcher(style) + fixed
            var tier = HeaderTier(switcher: style, showsSteps: false, showsPosition: false)
            if let position, !steps {
                let text = DrawerModeSwitcher.textWidth(position, size: metrics.fontSize - 0.5, weight: .regular)
                if used + text + spacing <= width { tier.showsPosition = true }
            }
            return tier
        }
    }
}

/// `History | Inbox 3 | Sent`: the drawer's modes, the Inbox counting tabs
/// that need you. Narrow sidebars tighten it, then trade labels for symbols.
struct DrawerModeSwitcher: View {
    /// Widest first; `HeaderTier` takes the first that fits.
    enum Style: Int, CaseIterable, Comparable {
        /// Every label, roomy.
        case full
        /// Every label, tighter padding.
        case tight
        /// The active mode's label; symbols for the others.
        case activeLabel
        /// Symbols only, with the Inbox count.
        case icons
        /// Symbols only; the count shrinks to a dot (its number in help and accessibility).
        case iconsDot

        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    let mode: VerticalTabsSettings.DrawerMode
    let badge: String?
    let metrics: VerticalTabsHistoryDrawer.HeaderMetrics
    var style: Style = .full
    let select: (VerticalTabsSettings.DrawerMode) -> Void

    static let titles: [(VerticalTabsSettings.DrawerMode, String)] = [
        (.history, "History"), (.inbox, "Inbox"), (.sent, "Sent"),
    ]

    static func symbol(_ mode: VerticalTabsSettings.DrawerMode) -> String {
        switch mode {
        case .history: "clock.arrow.circlepath"
        case .inbox: "tray"
        case .sent: "paperplane"
        }
    }

    static func help(_ mode: VerticalTabsSettings.DrawerMode) -> String {
        switch mode {
        case .history: "Tab History"
        case .inbox: "Inbox: tabs that need you, finished, or working"
        case .sent: "Sent: agent tabs by your last message"
        }
    }

    static func textWidth(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width)
    }

    /// A segment's side padding: roomy, then tighter, then compact for symbols only.
    static func padding(_ metrics: VerticalTabsHistoryDrawer.HeaderMetrics, _ style: Style) -> CGFloat {
        switch style {
        case .full: (metrics.fontSize * 0.6).rounded()
        case .tight, .activeLabel: (metrics.fontSize * 0.35).rounded()
        case .icons, .iconsDot: (metrics.fontSize * 0.25).rounded()
        }
    }
    static func iconWidth(_ metrics: VerticalTabsHistoryDrawer.HeaderMetrics, _ style: Style) -> CGFloat {
        switch style {
        case .full, .tight, .activeLabel: (metrics.fontSize * 1.3).rounded()
        case .icons, .iconsDot: (metrics.fontSize * 1.15).rounded()
        }
    }
    private static let badgeGap: CGFloat = 3
    private static let badgePadding: CGFloat = 3
    private static func dotSize(_ metrics: VerticalTabsHistoryDrawer.HeaderMetrics) -> CGFloat {
        max(5, (metrics.fontSize * 0.5).rounded())
    }

    static func showsLabel(_ item: VerticalTabsSettings.DrawerMode, mode: VerticalTabsSettings.DrawerMode,
                           style: Style) -> Bool {
        switch style {
        case .full, .tight: true
        case .activeLabel: item == mode
        case .icons, .iconsDot: false
        }
    }

    /// The switcher's width in `style` with `mode` active and `badge`, for the header's tiers.
    static func width(
        metrics: VerticalTabsHistoryDrawer.HeaderMetrics, badge: String?,
        mode: VerticalTabsSettings.DrawerMode = .history, style: Style = .full
    ) -> CGFloat {
        let size = metrics.fontSize
        var total: CGFloat = 2 * metrics.capsulePadding
        for (item, title) in titles {
            total += 2 * padding(metrics, style)
            total += showsLabel(item, mode: mode, style: style)
                ? textWidth(title, size: size, weight: .semibold) : iconWidth(metrics, style)
            if item == .inbox, let badge {
                total += badgeGap + (style == .iconsDot
                    ? dotSize(metrics)
                    : textWidth(badge, size: size - 1.5, weight: .semibold) + 2 * badgePadding)
            }
        }
        return total
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.titles, id: \.0) { pair in
                let item = pair.0
                Button { select(item) } label: { segment(item, pair.1) }
                    .buttonStyle(.plain)
                    .help(item == .inbox && style == .iconsDot && badge != nil
                        ? "\(Self.help(item)) (\(badge ?? "") need you)" : Self.help(item))
                    .accessibilityLabel(pair.1)
                    .accessibilityAddTraits(item == mode ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(metrics.capsulePadding)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .fixedSize()
    }

    private func segment(_ item: VerticalTabsSettings.DrawerMode, _ title: String) -> some View {
        let active = item == mode
        return HStack(spacing: Self.badgeGap) {
            if Self.showsLabel(item, mode: mode, style: style) {
                Text(title)
                    .font(.system(size: metrics.fontSize, weight: .semibold))
            } else {
                Image(systemName: Self.symbol(item))
                    .font(.system(size: metrics.fontSize - 0.5, weight: .semibold))
                    .frame(width: Self.iconWidth(metrics, style))
            }
            if item == .inbox, let badge {
                if style == .iconsDot {
                    Circle().fill(Color(nsColor: .systemBlue))
                        .frame(width: Self.dotSize(metrics), height: Self.dotSize(metrics))
                        .accessibilityLabel("\(badge) need you")
                } else {
                    Text(badge)
                        .font(.system(size: metrics.fontSize - 1.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, Self.badgePadding)
                        .background(Capsule().fill(Color(nsColor: .systemBlue)))
                        .accessibilityLabel("\(badge) need you")
                }
            }
        }
        .foregroundStyle(active ? Color.primary : Color.secondary)
        .padding(.horizontal, Self.padding(metrics, style))
        .padding(.vertical, metrics.segmentVerticalPadding)
        .background { if active { Capsule().fill(Color.primary.opacity(0.12)) } }
        .contentShape(Capsule())
    }
}

/// The Inbox list's view, so a hover's end can check where the pointer really is.
private struct InboxListAnchor: NSViewRepresentable {
    let store: VerticalTabsStore

    func makeNSView(context: Context) -> NSView { PassthroughView() }

    func updateNSView(_ view: NSView, context: Context) { store.inboxListView = view }

    final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The header's `⋯`: the drawer's options menu (`VerticalTabsHistoryMenu.headerMenu`),
/// popped under the button. AppKit, like the sidebar's own `⋯`, so the
/// menu anchors to the control and the click never moves focus.
private struct DrawerActionsButton: NSViewRepresentable {
    let pointSize: CGFloat
    /// Builds the menu at click time, from the config then.
    let menu: () -> NSMenu

    static let help = "Drawer Options"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton()
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.focusRingType = .none
        button.refusesFirstResponder = true
        button.toolTip = Self.help
        button.setAccessibilityLabel(Self.help)
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.target = context.coordinator
        button.action = #selector(Coordinator.click(_:))
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.menu = menu
        if context.coordinator.pointSize != pointSize {
            context.coordinator.pointSize = pointSize
            button.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: Self.help)?
                .withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold))
        }
        button.contentTintColor = .secondaryLabelColor
    }

    final class Coordinator: NSObject {
        var menu: (() -> NSMenu)?
        var pointSize: CGFloat = 0

        @MainActor @objc func click(_ sender: NSButton) {
            guard let menu = menu?() else { return }
            // The drawer sits at the sidebar's foot: open upward when the
            // menu wouldn't fit below (it would scroll, cut off).
            let height = menu.size.height
            let screenRect = sender.window?.convertToScreen(sender.convert(sender.bounds, to: nil))
            let floor = sender.window?.screen?.visibleFrame.minY ?? 0
            let up = screenRect.map { $0.minY - 4 - height < floor } ?? false
            // `at` is the menu's top-left corner, in the button's coordinates.
            let gap: CGFloat = 4
            let y: CGFloat = switch (up, sender.isFlipped) {
            case (false, true): sender.bounds.maxY + gap
            case (false, false): sender.bounds.minY - gap
            case (true, true): sender.bounds.minY - gap - height
            case (true, false): sender.bounds.maxY + gap + height
            }
            menu.popUp(positioning: nil, at: NSPoint(x: sender.bounds.minX, y: y), in: sender)
        }
    }
}

/// Thaws a held Inbox once its tab group stops being where the user is
/// (another app, another window). A tab switch within the group is a
/// resign too, and keeps it.
private struct InboxFreezeMonitor: NSViewRepresentable {
    let store: VerticalTabsStore

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) { view.store = store }

    final class MonitorView: NSView {
        weak var store: VerticalTabsStore?
        private var observers: [NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard observers.isEmpty else { return }
            let center = NotificationCenter.default
            for name in [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    DispatchQueue.main.async { self?.check() }
                })
            }
            // A row's menu holds the Inbox; once it closes, thaw only if the
            // pointer ended up off the list.
            observers.append(center.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.store?.isInboxMenuOpen = true }
            })
            observers.append(center.addObserver(
                forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let store = self?.store, store.isInboxMenuOpen else { return }
                    store.isInboxMenuOpen = false
                    store.pointerLeftInbox()
                }
            })
        }

        private func check() {
            guard let store else { return }
            let group = store.host?.tabGroup
            if !NSApp.isActive || group == nil || NSApp.keyWindow?.tabGroup !== group { store.thawInbox() }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

/// A drawer row's menu: Mark as Read and the tab's own actions, sent to the
/// sidebar of the window holding it.
private struct DrawerRowMenu: View {
    let store: VerticalTabsStore
    let id: ObjectIdentifier
    let entry: VerticalTabs.HistoryEntry

    var body: some View {
        let manager = VerticalTabsManager.shared
        let owner = manager.owningHost(of: id)
        if entry.needsRead {
            Button("Mark as Read") { manager.markTabRead(windowID: id) }
            Divider()
        }
        if let owner {
            Button(owner.isPinned(id) ? "Unpin Tab" : "Pin Tab") { owner.togglePin(id) }
            if owner === store.host {
                Button("Rename Tab…") { owner.beginRename(tab: id) }
            }
            Divider()
            groupItems(owner)
            Divider()
            Button("Copy Title") { owner.copyText(entry.title) }
            Button("Copy ID") { owner.copyID(tab: id, surface: nil) }
            Divider()
            Button("Close Tab") { owner.closeTab(id) }
        }
    }

    @ViewBuilder
    private func groupItems(_ owner: VerticalTabsGroupHost) -> some View {
        let group = owner.groupID(of: id)
        if group == nil {
            Button("New Group") { owner.newGroup(with: id) }
        }
        let others = owner.store.groupOrder.filter { $0 != group }.compactMap { owner.store.groups[$0] }
        if !others.isEmpty {
            Menu("Add to Group") {
                ForEach(others) { other in
                    Button {
                        owner.addToGroup(id, group: other.id)
                    } label: {
                        Label {
                            Text(other.name.isEmpty ? "Unnamed Group" : other.name)
                        } icon: {
                            Image(nsImage: VerticalTabsGroupStyle.swatch(other.color))
                        }
                    }
                }
            }
        }
        if group != nil {
            Button("Remove from Group") { owner.removeFromGroup(id) }
        }
    }
}

/// Use window coordinates because the divider moves under the pointer as it drags.
private struct HistoryResizeHandle: NSViewRepresentable {
    var resize: (CGFloat, Bool) -> Void
    var reset: () -> Void

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.toolTip = "Drag to resize History. Double-click to restore the default."
        return view
    }

    func updateNSView(_ view: HandleView, context: Context) {
        view.resize = resize
        view.reset = reset
    }

    final class HandleView: NSView {
        var resize: ((CGFloat, Bool) -> Void)?
        var reset: (() -> Void)?
        private var startY: CGFloat?
        private var dragged = false

        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }

        override func mouseDown(with event: NSEvent) {
            dragged = false
            if event.clickCount == 2 {
                startY = nil
                reset?()
            } else {
                startY = event.locationInWindow.y
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startY else { return }
            dragged = true
            resize?(event.locationInWindow.y - startY, false)
        }

        override func mouseUp(with event: NSEvent) {
            defer { startY = nil }
            guard dragged, let startY else { return }
            resize?(event.locationInWindow.y - startY, true)
        }
    }
}

/// Observe outside clicks without taking focus from the terminal or consuming the click.
struct HistoryPeekMonitor: NSViewRepresentable {
    let dismiss: () -> Void

    static func isPlainEscape(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.keyCode == 53
            && event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
    }

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) { view.dismiss = dismiss }

    final class MonitorView: NSView {
        var dismiss: (() -> Void)?
        private var monitor: Any?
        private var keyObserver: NSObjectProtocol?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            if let keyObserver {
                NotificationCenter.default.removeObserver(keyObserver)
                self.keyObserver = nil
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            keyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss?() }
            }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                guard let self, let window = self.window else { return event }
                // The separator's hit area extends two points above the drawer.
                let point = self.convert(event.locationInWindow, from: nil)
                if event.window !== window || !self.bounds.insetBy(dx: 0, dy: -2).contains(point) {
                    self.dismiss?()
                }
                return event
            }
        }
    }
}

private struct HistoryRowView: View {
    /// Which list draws the row.
    enum Mode {
        /// `hasPendingVisit`: the current row is the tab glanced away from, and clicking it goes back.
        case history(hasPendingVisit: Bool)
        /// Every row clickable, a working one dimmed.
        case inbox(VerticalTabs.InboxItem)
        /// Every row clickable.
        case sent
    }

    let row: VerticalTabs.HistoryRow
    let layout: VerticalTabsHistoryDrawer.RowLayout
    let mode: Mode
    /// One line after the title: Sent's and the Inbox's prompt, History's reply.
    var preview: String?
    /// The list's hover card covers this row (`DrawerTooltipRow`): no native tooltip.
    var hasCard = false
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    private var metrics: VerticalTabsHistoryDrawer.Metrics { layout.metrics }
    private var columns: VerticalTabs.HistoryColumns { layout.columns }
    private var entry: VerticalTabs.HistoryEntry { row.entry }
    private var hasPendingVisit: Bool {
        if case .history(let pending) = mode { return pending }
        return false
    }
    private var isCurrent: Bool {
        if case .history = mode { return row.role == .current }
        return false
    }
    private var isClickable: Bool {
        switch mode {
        case .history(let pending): !isCurrent || pending
        case .inbox, .sent: true
        }
    }

    var body: some View {
        HStack(spacing: metrics.spacing) {
            marker
                .frame(width: metrics.markerWidth)
            if columns.groupBar {
                column(metrics.groupBarWidth) { groupBar }
            }
            if columns.status {
                column(metrics.dotSize) { statusMark }
            }
            if columns.platform {
                HistoryPlatformGlyph(platform: entry.platform, fontSize: metrics.fontSize)
                    .frame(width: metrics.glyphWidth)
                    .opacity(row.role == .forward ? 0.6 : 1)
            }
            if columns.projectIcon {
                column(metrics.projectIconSize) {
                    if let icon = entry.projectIcon {
                        VerticalTabsProjectIconView(icon: icon, size: metrics.projectIconSize)
                    }
                }
            }
            titleAndPreview
                .layoutPriority(1)
            Spacer(minLength: 0)
            if columns.otherWindow {
                column(metrics.otherWindowWidth) {
                    if entry.inOtherWindow {
                        Image(systemName: "macwindow")
                            .font(.system(size: metrics.fontSize - 2))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            if layout.showsAge {
                Text(entry.age ?? "")
                    .font(.system(size: metrics.fontSize - 1).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: metrics.ageWidth, alignment: .trailing)
            }
        }
        .foregroundStyle(Color.primary.opacity(textOpacity))
        .padding(.horizontal, metrics.rowPadding)
        .frame(maxWidth: .infinity, minHeight: metrics.rowHeight, maxHeight: metrics.rowHeight, alignment: .leading)
        .background { highlight }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if isClickable { action() } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if isClickable { action() } }
        .modifier(OptionalHelp(text: hasCard ? nil : tooltip))
    }

    private var title: some View {
        Text(entry.title)
            .font(.system(size: metrics.fontSize, weight: isCurrent ? .semibold : .regular))
            .italic(entry.isProvisionalTitle)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    /// The title, its preview in what room is left, then the folder, which
    /// the layout sizes first so a long preview never squeezes it out.
    private var titleAndPreview: some View {
        PreviewTitleLayout(gap: metrics.spacing, minPrefix: (metrics.fontSize * 3).rounded()) {
            title
            if let preview {
                Text(preview)
                    .font(.system(size: metrics.fontSize - 0.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutValue(key: PreviewTitleLayout.RoleKey.self, value: .preview)
            }
            if layout.showsFolder, let folder = entry.folder {
                HistoryFolderLabel(folder: folder, metrics: metrics)
                    .layoutValue(key: PreviewTitleLayout.RoleKey.self, value: .trailing)
            }
        }
        .clipped()
    }

    /// A fixed-width column that keeps its width when this row leaves it empty
    /// (a bare `EmptyView` would collapse and shift the title).
    private func column(_ width: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        ZStack {
            Color.clear
            content()
        }
        .frame(width: width, height: metrics.rowHeight)
    }

    @ViewBuilder
    private var marker: some View {
        switch row.role {
        case .current:
            // Faded while you're glancing at another tab not yet recorded.
            Text("▸")
                .font(.system(size: metrics.fontSize + 1.5, weight: .bold))
                .opacity(hasPendingVisit ? 0.4 : 1)
        case .forward:
            Image(systemName: "arrow.up")
                .font(.system(size: metrics.fontSize - 3, weight: .semibold))
        case .back:
            Color.clear.frame(width: 1, height: 1)
        }
    }

    /// A thin bar, not a dot, so it never reads as the round status mark.
    @ViewBuilder
    private var groupBar: some View {
        if layout.display.showGroupDot, let color = entry.groupColor {
            Capsule()
                .fill(VerticalTabsGroupStyle.color(color).opacity(row.role == .forward ? 0.6 : 1))
                .frame(width: metrics.groupBarWidth, height: metrics.groupBarHeight)
        }
    }

    @ViewBuilder
    private var statusMark: some View {
        let size = metrics.dotSize
        switch entry.statusIndicator(layout.display) {
        case .status(let status)?:
            Circle()
                .fill(VerticalTabsAgentBadges.StatusDot.color(status))
                .frame(width: status == .working ? (size * 0.8).rounded() : size,
                       height: status == .working ? (size * 0.8).rounded() : size)
                .accessibilityLabel(VerticalTabsAgentBadges.StatusDot.label(status))
        case .unread?:
            Circle()
                .fill(Color(nsColor: .systemBlue))
                .frame(width: size, height: size)
                .accessibilityLabel("Unread")
        case .bell?:
            Image(systemName: "bell.fill")
                .font(.system(size: (metrics.fontSize * 0.75).rounded()))
                .foregroundStyle(VerticalTabsAgentBadges.amber)
                .fixedSize()
                .accessibilityLabel("Bell")
        case .activity?:
            Circle()
                .fill(Color(nsColor: .systemBlue).opacity(VerticalTabsAgentBadges.EdgeBar.opacity(.activity)))
                .frame(width: (size * 0.8).rounded(), height: (size * 0.8).rounded())
                .accessibilityLabel("New activity")
        case nil:
            EmptyView()
        }
    }

    private var textOpacity: Double {
        switch mode {
        case .inbox(let inbox): return inbox.bucket == .working ? 0.45 : 0.92
        case .sent: return 0.92
        case .history:
            switch row.role {
            case .forward: return 0.5
            case .current: return 1
            case .back: return 0.78
            }
        }
    }

    @ViewBuilder
    private var highlight: some View {
        let shape = RoundedRectangle(cornerRadius: (metrics.fontSize * 0.45).rounded(), style: .continuous)
        let dark = colorScheme == .dark
        ZStack {
            if entry.showsUnreadWash(layout.display) {
                let wash = VerticalTabsRowHighlight.unreadWash(dark: dark)
                let blue = Color(nsColor: .systemBlue)
                shape.fill(LinearGradient(
                    colors: [blue.opacity(wash.leading), blue.opacity(wash.trailing)],
                    startPoint: .leading, endPoint: .trailing))
            }
            if isCurrent {
                // Dimmer while glancing elsewhere: this tab isn't the focused one.
                let scale = hasPendingVisit ? 0.5 : 1
                shape.fill(Color.white.opacity(
                    VerticalTabsRowHighlight.selectedFill(dark: dark) * (dark ? 0.8 : 0.9) * scale))
                    .overlay(shape.strokeBorder(
                        Color.primary.opacity(VerticalTabsRowHighlight.selectedRim(dark: dark) * 0.8 * scale),
                        lineWidth: 1))
            }
            if isClickable {
                shape.fill(Color.primary.opacity(hovering ? VerticalTabsRowHighlight.hoverFill * 1.4 : 0))
            }
        }
    }

    /// The native tooltip, for a row without a hover card.
    private var tooltip: String? {
        var lines = [entry.title]
        if let folder = entry.folder { lines.append(folder) }
        if let text = entry.statusText { lines.append(text) }
        if let edge = VerticalTabsAgentBadges.edgeText(entry.edge) { lines.append(edge) }
        if entry.bell { lines.append("Bell") }
        switch mode {
        case .inbox(let inbox):
            if let age = entry.age { lines.append(VerticalTabs.inboxReasonText(inbox.reason, age: age)) }
        case .history:
            if let age = entry.age { lines.append("Idle \(age)") }
        case .sent:
            if let age = entry.age { lines.append(age == "now" ? "Sent just now" : "Sent \(age) ago") }
        }
        if entry.inOtherWindow { lines.append("In another window") }
        if isCurrent, hasPendingVisit { lines.append("Click to return; the focused tab isn't in history yet") }
        return lines.joined(separator: "\n")
    }

}

/// `.help`, only when there is one: an empty one still arms AppKit's tooltip.
private struct OptionalHelp: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}

/// A drawer row's title, then its preview (Sent's and the Inbox's prompt,
/// History's reply) in whatever room is left, then a trailing label (the
/// folder). The label is sized first, so the preview never starves it;
/// the title takes its own width (truncating only past the row); the
/// preview draws only when it fits whole or shows a real prefix, never a
/// lone `…`. Subviews are told apart by `RoleKey` (the title is the default).
struct PreviewTitleLayout: Layout {
    let gap: CGFloat
    let minPrefix: CGFloat

    enum Role { case title, preview, trailing }

    struct RoleKey: LayoutValueKey {
        static let defaultValue = Role.title
    }

    /// Each part's drawn width in `available`; a nil preview is left out.
    struct Widths: Equatable {
        var title: CGFloat
        var preview: CGFloat?
        var trailing: CGFloat?
    }

    static func widths(available: CGFloat, title: CGFloat, preview: CGFloat?, trailing: CGFloat?,
                       gap: CGFloat, minPrefix: CGFloat) -> Widths {
        let label = trailing.map { min($0, max(0, available)) }
        let rest = max(0, available - (label.map { $0 + gap } ?? 0))
        let titleWidth = min(title, rest)
        let previewWidth = preview.flatMap {
            VerticalTabs.sentPreviewWidth(available: rest, title: titleWidth, gap: gap, preview: $0, minPrefix: minPrefix)
        }
        return .init(title: titleWidth, preview: previewWidth, trailing: label)
    }

    private func parts(_ subviews: Subviews) -> (title: LayoutSubview?, preview: LayoutSubview?, trailing: LayoutSubview?) {
        var parts: (title: LayoutSubview?, preview: LayoutSubview?, trailing: LayoutSubview?) = (nil, nil, nil)
        for subview in subviews {
            switch subview[RoleKey.self] {
            case .title: parts.title = subview
            case .preview: parts.preview = subview
            case .trailing: parts.trailing = subview
            }
        }
        return parts
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let parts = parts(subviews)
        let sizes = [parts.title, parts.preview, parts.trailing].map { $0?.sizeThatFits(.unspecified) }
        let present = sizes.compactMap { $0 }
        guard !present.isEmpty else { return .zero }
        let ideal = present.map(\.width).reduce(0, +) + gap * CGFloat(present.count - 1)
        return CGSize(width: proposal.width.map { min($0, ideal) } ?? ideal,
                      height: present.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let parts = parts(subviews)
        let widths = Self.widths(
            available: bounds.width, title: parts.title?.sizeThatFits(.unspecified).width ?? 0,
            preview: parts.preview?.sizeThatFits(.unspecified).width,
            trailing: parts.trailing?.sizeThatFits(.unspecified).width, gap: gap, minPrefix: minPrefix)
        var x = bounds.minX
        func place(_ subview: LayoutSubview?, _ width: CGFloat?) {
            guard let subview else { return }
            guard let width else {
                // Out of the clipped bounds: SwiftUI draws every placed subview.
                subview.place(at: CGPoint(x: bounds.maxX + 10_000, y: bounds.midY), anchor: .leading, proposal: .zero)
                return
            }
            if x > bounds.minX { x += gap }
            subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: width, height: bounds.height))
            x += width
        }
        place(parts.title, widths.title)
        place(parts.preview, widths.preview)
        place(parts.trailing, widths.trailing)
    }
}

/// The agent that titled a tab, as the sidebar's rail draws it.
private struct HistoryPlatformGlyph: View {
    let platform: VerticalTabs.Platform
    let fontSize: CGFloat

    var body: some View {
        Group {
            switch platform {
            case .agy: Text("✦").foregroundStyle(Color(hue: 0.58, saturation: 0.55, brightness: 0.95))
            case .claude: Text("✳").foregroundStyle(Color(hue: 0.05, saturation: 0.6, brightness: 0.95))
            case .codex:
                VerticalTabsCodexMark(size: (fontSize * 0.9).rounded(), opacity: 0.80)
            case .terminal:
                Text(">_")
                    .font(.system(size: (fontSize * 0.75).rounded(), weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.secondary.opacity(0.75))
            }
        }
        .font(.system(size: (fontSize * 0.9).rounded(), weight: .medium))
        .lineLimit(1)
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// A compact, muted project label after the title.
private struct HistoryFolderLabel: View {
    let folder: String
    let metrics: VerticalTabsHistoryDrawer.Metrics

    var body: some View {
        VerticalTabsWidthLimit(max: metrics.folderMaxWidth) {
            Text(folder)
                .font(.system(size: metrics.fontSize - 1.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, (metrics.fontSize * 0.4).rounded())
                .padding(.vertical, 1)
                .foregroundStyle(.secondary)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
