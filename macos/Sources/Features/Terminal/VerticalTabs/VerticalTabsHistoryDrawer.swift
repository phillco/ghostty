import AppKit
import SwiftUI

/// The History drawer docked under the tab list: `TabHistory` newest first,
/// with Back/Forward in its header. Folds down to the header bar.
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
    private var viewport: Viewport {
        .init(
            metrics: metrics, sidebarHeight: sidebarSize.height, rows: history.rows.count,
            defaultRows: settings.config.historyLimit, defaultShare: settings.config.historyMaxHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if isOpen, !history.rows.isEmpty {
                list
            }
        }
        .background(Color.black.opacity(colorScheme == .dark ? 0.14 : 0.035))
        .background { if store.isHistoryPeeking { HistoryPeekMonitor(dismiss: dismissPeek) } }
        .overlay(alignment: .top) {
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
        }
        .overlay(alignment: .top) {
            if isOpen, !history.rows.isEmpty {
                HistoryResizeHandle(resize: resize, reset: { settings.setHistoryHeight(nil) })
                    .frame(height: 6)
                    .offset(y: -2)
                    .onDisappear {
                        dragStartHeight = nil
                        dragHeight = nil
                    }
            }
        }
        .onChange(of: settings.historyPinned) { _ in dismissPeek() }
        .onChange(of: history.currentID) { _ in dismissPeek() }
        .onDisappear(perform: dismissPeek)
        // Rows come and go in one frame, like the tab list.
        .transaction { $0.animation = nil }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 4) {
            if settings.historyPinned {
                headerLabel
            } else {
                Button { store.isHistoryPeeking.toggle() } label: { headerLabel }
                    .buttonStyle(.plain)
                    .help(store.isHistoryPeeking ? "Hide History" : "Peek at History")
            }

            headerButton("chevron.left", enabled: history.canGoBack, help: "Back (⌘[ or Mouse Back)") {
                dismissPeek()
                store.host?.historyBack()
            }
            headerButton("chevron.right", enabled: history.canGoForward, help: "Forward (⌘] or Mouse Forward)") {
                dismissPeek()
                store.host?.historyForward()
            }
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
        .padding(.leading, VerticalTabsMetrics.sidebarGutter + metrics.rowPadding)
        .padding(.trailing, VerticalTabsMetrics.sidebarGutter + 2)
        .frame(height: metrics.headerHeight)
        .overlay {
            VerticalTabsContextMenuCatcher { VerticalTabsHistoryMenu.headerMenu(settings.config) }
        }
    }

    private var headerLabel: some View {
        HStack(spacing: metrics.spacing) {
            Text("History")
                .font(.system(size: metrics.fontSize + 0.5, weight: .semibold))
            if let position = history.position {
                Text("\(position.current)/\(position.count)")
                    .font(.system(size: metrics.fontSize - 0.5).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private func headerButton(
        _ symbol: String, enabled: Bool = true, help: String, rotation: Double = 0, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: metrics.fontSize - 1, weight: .semibold))
                .rotationEffect(.degrees(rotation))
                .frame(
                    width: min(metrics.stepButtonWidth, sidebarSize.width / 6),
                    height: metrics.headerHeight - metrics.spacing)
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
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(history.rows) { row in
                        HistoryRowView(
                            row: row, layout: layout, hasPendingVisit: history.hasPendingVisit
                        ) {
                            dismissPeek()
                            store.host?.jumpHistory(to: row.id)
                        }
                        .id(row.id)
                    }
                }
                .padding(.horizontal, VerticalTabsMetrics.sidebarGutter)
                .padding(.bottom, metrics.listBottomPadding)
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

    struct Viewport {
        let metrics: Metrics
        let sidebarHeight: CGFloat
        let rows: Int
        let defaultRows: Int
        let defaultShare: CGFloat

        func height(preferred: CGFloat?) -> CGFloat {
            // Leave about 100 points for tabs, plus room for the sidebar toolbar.
            let available = sidebarHeight - 130 - metrics.headerHeight
            let visible = preferred == nil ? min(rows, defaultRows) : rows
            guard visible > 0 else { return 0 }
            let content = CGFloat(visible) * metrics.rowHeight + metrics.listBottomPadding
            let requested = preferred ?? (sidebarHeight * defaultShare - metrics.headerHeight)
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
        var headerHeight: CGFloat { (fontSize * 2.3).rounded() }
        var markerWidth: CGFloat { (fontSize * 0.9).rounded() }
        var dotSize: CGFloat { max(5, (fontSize * 0.55).rounded()) }
        var rowPadding: CGFloat { (fontSize * 0.5).rounded() }
        var stepButtonWidth: CGFloat { (fontSize * 1.8).rounded() }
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
             width: CGFloat) {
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
            tier = .fitting(
                width: width, fixed: fixed, titleFloor: metrics.titleFloor,
                folder: columns.folder ? metrics.folderMaxWidth + spacing : 0,
                age: columns.age ? metrics.ageWidth + spacing : 0)
        }

        var showsFolder: Bool { columns.folder && tier >= .full }
        var showsAge: Bool { columns.age && tier >= .age }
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
    let row: VerticalTabs.HistoryRow
    let layout: VerticalTabsHistoryDrawer.RowLayout
    /// The current row is the tab glanced away from: clicking it goes back.
    let hasPendingVisit: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    private var metrics: VerticalTabsHistoryDrawer.Metrics { layout.metrics }
    private var columns: VerticalTabs.HistoryColumns { layout.columns }
    private var entry: VerticalTabs.HistoryEntry { row.entry }
    private var isCurrent: Bool { row.role == .current }
    private var isClickable: Bool { !isCurrent || hasPendingVisit }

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
            Text(entry.title)
                .font(.system(size: metrics.fontSize, weight: isCurrent ? .semibold : .regular))
                .italic(entry.isProvisionalTitle)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if layout.showsFolder, let folder = entry.folder {
                HistoryFolderLabel(folder: folder, metrics: metrics)
            }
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
        .help(tooltip)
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
        switch row.role {
        case .forward: return 0.5
        case .current: return 1
        case .back: return 0.78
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

    private var tooltip: String {
        var lines = [entry.title]
        if let folder = entry.folder { lines.append(folder) }
        if let status = entry.status, let text = Self.statusText(status) { lines.append(text) }
        if let edge = VerticalTabsAgentBadges.edgeText(entry.edge) { lines.append(edge) }
        if entry.bell { lines.append("Bell") }
        if let age = entry.age { lines.append("Idle \(age)") }
        if entry.inOtherWindow { lines.append("In another window") }
        if isCurrent, hasPendingVisit { lines.append("Click to return; the focused tab isn't in history yet") }
        return lines.joined(separator: "\n")
    }

    private static func statusText(_ status: VerticalTabs.Agent.Display) -> String? {
        switch status {
        case .awaiting: return "Awaiting you"
        case .working: return "Working"
        case .error: return "Error"
        case .waiting: return "Waiting"
        case .unread, .idle: return nil
        }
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
