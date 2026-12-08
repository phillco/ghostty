import AppKit
import SwiftUI

/// When the drawer's hover tooltip shows, as a pure state machine: a first
/// hover waits `delay`; once one is up (or just hid), moving to another row
/// swaps it at once.
struct DrawerHoverTooltip<ID: Hashable>: Equatable {
    enum Phase: Equatable {
        case idle
        case pending(ID, since: Date)
        case shown(ID)
        /// Just hidden by the pointer leaving: a row hovered before `until` shows at once.
        case cooling(until: Date)
    }

    enum Command: Equatable {
        case nothing
        /// Arm (or re-arm) the timer; call `fire` when it runs.
        case schedule(TimeInterval)
        case show(ID)
        case hide
    }

    static var delay: TimeInterval { 0.2 }
    static var warmWindow: TimeInterval { 0.2 }

    private(set) var phase: Phase = .idle
    /// A row clicked (or right-clicked) stays quiet until the pointer leaves it.
    private(set) var suppressed: ID?

    var shownID: ID? {
        if case .shown(let id) = phase { return id }
        return nil
    }

    var pendingID: ID? {
        if case .pending(let id, _) = phase { return id }
        return nil
    }

    /// The pointer is over row `id` (nil: no row).
    mutating func hover(_ id: ID?, now: Date) -> Command {
        if id != suppressed { suppressed = nil }
        guard let id, id != suppressed else { return leave(now: now) }
        switch phase {
        case .shown(let shown):
            if shown == id { return .nothing }
            phase = .shown(id)
            return .show(id)
        case .cooling(let until) where now < until:
            phase = .shown(id)
            return .show(id)
        case .pending(let pending, _) where pending == id:
            return .nothing
        default:
            phase = .pending(id, since: now)
            return .schedule(Self.delay)
        }
    }

    /// The timer ran: show the pending row if it has waited long enough.
    mutating func fire(now: Date) -> Command {
        guard case .pending(let id, let since) = phase else { return .nothing }
        let left = Self.delay - now.timeIntervalSince(since)
        if left > 0.005 { return .schedule(left) }
        phase = .shown(id)
        return .show(id)
    }

    /// A click, scroll, mode switch or focus change: hide now, cold (the
    /// next hover waits again). `suppressing` keeps that row quiet until
    /// left; a later dismiss never lifts an earlier row's quiet.
    mutating func dismiss(suppressing id: ID? = nil) -> Command {
        let wasShown = shownID != nil
        phase = .idle
        if let id { suppressed = id }
        return wasShown ? .hide : .nothing
    }

    private mutating func leave(now: Date) -> Command {
        switch phase {
        case .shown:
            phase = .cooling(until: now.addingTimeInterval(Self.warmWindow))
            return .hide
        case .pending:
            phase = .idle
            return .nothing
        case .idle, .cooling:
            return .nothing
        }
    }
}

extension DrawerHoverTooltip {
    /// The card's screen frame: beside the sidebar (never over the rows
    /// being scrubbed), its top at the row's; on the sidebar's left when
    /// the right runs off the screen; inside `visible` less `margin`.
    static func frame(size: CGSize, row: CGRect, sidebar: CGRect, visible: CGRect,
                      gap: CGFloat = 6, margin: CGFloat = 8) -> CGRect {
        let bounds = visible.insetBy(dx: margin, dy: margin)
        let width = min(size.width, bounds.width)
        let height = min(size.height, bounds.height)
        var x = sidebar.maxX + gap
        if x + width > bounds.maxX { x = sidebar.minX - gap - width }
        x = min(max(x, bounds.minX), bounds.maxX - width)
        // Screen coordinates grow upward: the card's top is the row's top.
        var y = row.maxY - height
        y = min(max(y, bounds.minY), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// The Sent list's hover card: one reusable non-activating panel per
/// sidebar, a child of its window only while it shows, so it never takes
/// focus from the terminal or outlives the tab it was shown over.
final class VerticalTabsHoverTooltip {
    /// What a row's card shows, and where the row is.
    struct Target {
        let row: VerticalTabs.SentRow
        /// Screen rects: the hovered row and the sidebar column.
        let rowRect: CGRect
        let sidebarRect: CGRect
        weak var window: NSWindow?
    }

    static let maxWidth: CGFloat = 340

    private var machine = DrawerHoverTooltip<ObjectIdentifier>()
    private var timer: DispatchWorkItem?
    private var panel: NSPanel?
    private var hosting: NSHostingView<SentTooltipCard>?
    /// The latest target for each row the machine knows of.
    private var target: Target?
    /// Re-reads the row under the pointer when the timer fires.
    var resolve: (() -> Target?)?

    var isShown: Bool { machine.shownID != nil }
    var isActive: Bool { machine.shownID != nil || machine.pendingID != nil }

    @MainActor
    func hover(_ target: Target?) {
        let id = target?.row.id
        if let target { self.target = target }
        let command = machine.hover(id, now: Date())
        run(command)
        // Same row still up: its content may have changed (age, status).
        if command == .nothing, let target, machine.shownID == target.row.id { present(target) }
    }

    @MainActor
    func dismiss(suppressing id: ObjectIdentifier? = nil) {
        run(machine.dismiss(suppressing: id))
    }

    @MainActor
    private func run(_ command: DrawerHoverTooltip<ObjectIdentifier>.Command) {
        if machine.pendingID == nil {
            timer?.cancel()
            timer = nil
        }
        switch command {
        case .nothing:
            break
        case .schedule(let delay):
            timer?.cancel()
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.fire() } }
            timer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        case .show(let id):
            if let target, target.row.id == id { present(target) } else { run(machine.dismiss()) }
        case .hide:
            hidePanel()
        }
    }

    @MainActor
    private func fire() {
        timer = nil
        // The pointer must still be over the same row of the same window.
        let now = resolve?()
        guard let pending = machine.pendingID, now?.row.id == pending else {
            hover(now)
            return
        }
        target = now
        run(machine.fire(now: Date()))
    }

    @MainActor
    private func present(_ target: Target) {
        guard let window = target.window, window.isVisible, window.isKeyWindow, NSApp.isActive,
              let screen = window.screen ?? NSScreen.main else {
            run(machine.dismiss())
            return
        }
        let visible = screen.visibleFrame
        let width = SentTooltipCard.width(for: target.row, max: min(Self.maxWidth, visible.width - 16))
        let card = SentTooltipCard(row: target.row, width: width)
        let panel = self.panel ?? makePanel()
        if let hosting {
            hosting.rootView = card
        } else {
            let view = NSHostingView(rootView: card)
            hosting = view
            panel.contentView?.addSubview(view)
        }
        guard let hosting else { return }
        let size = hosting.fittingSize
        let frame = DrawerHoverTooltip<ObjectIdentifier>.frame(
            size: size, row: target.rowRect, sidebar: target.sidebarRect, visible: visible)
        hosting.frame = CGRect(origin: .zero, size: frame.size)
        panel.appearance = window.effectiveAppearance
        panel.setFrame(frame, display: true)
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    @MainActor
    private func hidePanel() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    @MainActor
    private func makePanel() -> NSPanel {
        let panel = TooltipPanel(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 40),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 8
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.5
        effect.layer?.borderColor = NSColor.separatorColor.cgColor
        effect.autoresizingMask = [.width, .height]
        panel.contentView = effect
        self.panel = panel
        return panel
    }

    /// Never key or main: the terminal keeps the keyboard.
    private final class TooltipPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}

/// A Sent row's card: the tab, when you wrote, and what you wrote.
struct SentTooltipCard: View {
    let row: VerticalTabs.SentRow
    let width: CGFloat

    static let fontSize: CGFloat = 12
    static let padding: CGFloat = 10
    static let lineLimit = 16

    /// As wide as the prompt's longest line needs, up to `max`.
    static func width(for row: VerticalTabs.SentRow, max limit: CGFloat) -> CGFloat {
        let body = NSFont.systemFont(ofSize: fontSize)
        let lines = (row.item.text ?? "").split(whereSeparator: \.isNewline)
        let longest = lines.map { ($0 as NSString).size(withAttributes: [.font: body]).width }.max() ?? 0
        let header = (row.entry.title as NSString).size(
            withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]).width
            + (youText(row) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width + 12
        let natural = ceil(max(longest, header, 160)) + 2 * padding + 2
        return min(natural, limit)
    }

    static func youText(_ row: VerticalTabs.SentRow) -> String {
        guard let age = row.entry.age else { return "You" }
        return age == "now" ? "You · just now" : "You · \(age) ago"
    }

    /// Prompt text as the card wraps it: trimmed, runs of blank lines folded to one.
    static func body(_ text: String?) -> String? {
        guard let text else { return nil }
        var lines: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let blank = line.allSatisfy(\.isWhitespace)
            if blank, lines.last.map({ $0.allSatisfy(\.isWhitespace) }) ?? true { continue }
            lines.append(line)
        }
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    private var meta: String? {
        var parts: [String] = []
        if let folder = row.entry.folder { parts.append(folder) }
        switch row.entry.status {
        case .awaiting?: parts.append("Awaiting you")
        case .working?: parts.append("Working")
        case .error?: parts.append("Error")
        case .waiting?: parts.append("Waiting")
        case .unread?: parts.append("Unread reply")
        case .idle?, nil: if row.entry.edge == .unread { parts.append("Unread reply") }
        }
        if row.entry.inOtherWindow { parts.append("In another window") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.entry.title)
                    .font(.system(size: Self.fontSize, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Text(Self.youText(row))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
            if let meta {
                Text(meta)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let text = Self.body(row.item.text) {
                Text(text)
                    .font(.system(size: Self.fontSize))
                    .foregroundStyle(.primary)
                    .lineLimit(Self.lineLimit)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 1)
            } else {
                Text("Prompt text not indexed yet")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(Self.padding)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The Sent list's one pointer tracker, behind its rows: the row under the
/// pointer is its offset over the (fixed) row height. Re-resolves on
/// scroll and on every rows refresh, so a list moving under a still
/// pointer never shows the wrong session.
struct SentTooltipTracker: NSViewRepresentable {
    let tooltip: VerticalTabsHoverTooltip
    let rows: [VerticalTabs.SentRow]
    let rowHeight: CGFloat

    func makeNSView(context: Context) -> TrackerView { TrackerView() }

    func updateNSView(_ view: TrackerView, context: Context) {
        view.tooltip = tooltip
        view.rowHeight = rowHeight
        if view.rows != rows {
            view.rows = rows
            view.refresh()
        }
    }

    static func dismantleNSView(_ view: TrackerView, coordinator: ()) {
        MainActor.assumeIsolated { view.tooltip?.dismiss() }
    }

    final class TrackerView: NSView {
        var tooltip: VerticalTabsHoverTooltip? {
            didSet { tooltip?.resolve = { [weak self] in MainActor.assumeIsolated { self?.targetUnderPointer() } } }
        }
        var rows: [VerticalTabs.SentRow] = []
        var rowHeight: CGFloat = 20
        private var trackingArea: NSTrackingArea?
        private var observers: [NSObjectProtocol] = []
        private var monitor: Any?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) { refresh() }
        override func mouseMoved(with event: NSEvent) { refresh() }
        override func mouseExited(with event: NSEvent) { tooltip?.hover(nil) }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            // A tab switch reparents the sidebar: never leave the card on the old window.
            tooltip?.dismiss()
            stopObserving()
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            let center = NotificationCenter.default
            let hide: (Notification) -> Void = { [weak self] _ in
                MainActor.assumeIsolated { self?.tooltip?.dismiss() }
            }
            observers.append(center.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main, using: hide))
            observers.append(center.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main, using: hide))
            observers.append(center.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: hide))
            if let clip = enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                observers.append(center.addObserver(
                    forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.scrolled() }
                })
            }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                guard let self, let tooltip = self.tooltip, tooltip.isActive else { return event }
                // A click on a row quiets it until the pointer leaves it.
                let row = event.window === self.window ? self.targetUnderPointer()?.row.id : nil
                tooltip.dismiss(suppressing: row)
                return event
            }
        }

        private func stopObserving() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { stopObserving() }

        /// A scroll hides the card; the row now under the pointer waits its own delay.
        private func scrolled() {
            guard let tooltip, tooltip.isActive else { return }
            tooltip.dismiss()
            refresh()
        }

        /// Hover whatever row is under the pointer now.
        func refresh() {
            guard let tooltip else { return }
            tooltip.hover(targetUnderPointer())
        }

        /// The row under the pointer, if the pointer is over this list's
        /// visible part in its own window, and that window is where you are
        /// (a refresh behind another app or window never arms the card).
        func targetUnderPointer() -> VerticalTabsHoverTooltip.Target? {
            guard let window, window.isVisible, window.isKeyWindow, NSApp.isActive, rowHeight > 0 else { return nil }
            let mouse = NSEvent.mouseLocation
            guard NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0) == window.windowNumber
            else { return nil }
            let point = convert(window.convertPoint(fromScreen: mouse), from: nil)
            let visible = visibleRect
            guard visible.contains(point) else { return nil }
            let index = Int(floor(point.y / rowHeight))
            guard rows.indices.contains(index) else { return nil }
            let rowRect = CGRect(x: visible.minX, y: CGFloat(index) * rowHeight, width: visible.width, height: rowHeight)
                .intersection(visible)
            return .init(
                row: rows[index],
                rowRect: window.convertToScreen(convert(rowRect, to: nil)),
                sidebarRect: window.convertToScreen(convert(visible, to: nil)),
                window: window)
        }
    }
}
