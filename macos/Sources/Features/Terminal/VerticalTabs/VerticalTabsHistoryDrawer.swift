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
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(history.rows) { row in
                        HistoryRowView(row: row, metrics: metrics) {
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
    let metrics: VerticalTabsHistoryDrawer.Metrics
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    private var isCurrent: Bool { row.role == .current }

    var body: some View {
        HStack(spacing: metrics.spacing) {
            marker
                .frame(width: metrics.markerWidth)
            Circle()
                .fill(dotColor)
                .frame(width: metrics.dotSize, height: metrics.dotSize)
            Text(row.entry.title)
                .font(.system(size: metrics.fontSize, weight: isCurrent ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if row.entry.inOtherWindow {
                Image(systemName: "macwindow")
                    .font(.system(size: metrics.fontSize - 2))
                    .foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(Color.primary.opacity(textOpacity))
        .padding(.horizontal, metrics.rowPadding)
        .frame(maxWidth: .infinity, minHeight: metrics.rowHeight, maxHeight: metrics.rowHeight, alignment: .leading)
        .background { highlight }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if !isCurrent { action() } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if !isCurrent { action() } }
        .help(tooltip)
    }

    @ViewBuilder
    private var marker: some View {
        switch row.role {
        case .current:
            Text("▸")
                .font(.system(size: metrics.fontSize + 1.5, weight: .bold))
        case .forward:
            Image(systemName: "arrow.up")
                .font(.system(size: metrics.fontSize - 3, weight: .semibold))
        case .back:
            Color.clear.frame(width: 1, height: 1)
        }
    }

    private var textOpacity: Double {
        switch row.role {
        case .forward: return 0.5
        case .current: return 1
        case .back: return 0.78
        }
    }

    private var dotColor: Color {
        guard let color = row.entry.groupColor else { return Color.primary.opacity(0.22) }
        return VerticalTabsGroupStyle.color(color).opacity(row.role == .forward ? 0.6 : 1)
    }

    @ViewBuilder
    private var highlight: some View {
        let shape = RoundedRectangle(cornerRadius: (metrics.fontSize * 0.45).rounded(), style: .continuous)
        let dark = colorScheme == .dark
        if isCurrent {
            shape.fill(Color.white.opacity(VerticalTabsRowHighlight.selectedFill(dark: dark) * (dark ? 0.8 : 0.9)))
                .overlay(shape.strokeBorder(
                    Color.primary.opacity(VerticalTabsRowHighlight.selectedRim(dark: dark) * 0.8), lineWidth: 1))
        } else {
            shape.fill(Color.primary.opacity(hovering ? VerticalTabsRowHighlight.hoverFill * 1.4 : 0))
        }
    }

    private var tooltip: String {
        var lines = [row.entry.title]
        if row.entry.inOtherWindow { lines.append("In another window") }
        return lines.joined(separator: "\n")
    }
}
