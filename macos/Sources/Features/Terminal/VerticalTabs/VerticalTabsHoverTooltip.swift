import AppKit
import SwiftUI

/// When the drawer's hover card shows, as a pure state machine: at once
/// over a row with a card, never while the list scrolls or a menu is open,
/// and never again over a clicked row until the pointer leaves it.
struct DrawerHoverTooltip<ID: Hashable>: Equatable {
    enum Command: Equatable {
        case nothing
        case show(ID)
        case hide
    }

    /// No entry delay: the card is up on the first event over a row.
    static var delay: TimeInterval { 0 }
    /// How long a list waits after its last scroll before the card returns.
    static var scrollSettle: TimeInterval { 0.15 }

    private(set) var shownID: ID?
    /// A row clicked (or right-clicked) stays quiet until the pointer leaves it.
    private(set) var suppressed: ID?
    /// The list scrolled within `scrollSettle`: rows are moving under the pointer.
    private(set) var isScrolling = false
    /// A menu is open: it owns the pointer, and the card would cover it.
    private(set) var isMenuTracking = false

    /// The pointer is over row `id` (nil: no row with a card).
    mutating func hover(_ id: ID?) -> Command {
        if id != suppressed { suppressed = nil }
        guard let id, id != suppressed, !isScrolling, !isMenuTracking else { return hide() }
        if shownID == id { return .nothing }
        shownID = id
        return .show(id)
    }

    /// A click, mode switch or focus change: hide now. `suppressing` keeps
    /// that row quiet until left; a later dismiss never lifts an earlier
    /// row's quiet.
    mutating func dismiss(suppressing id: ID? = nil) -> Command {
        if let id { suppressed = id }
        return hide()
    }

    /// A scroll: hide, and stay hidden until `settled`.
    mutating func scrolled() -> Command {
        isScrolling = true
        return hide()
    }

    /// The list held still for `scrollSettle`; hover the row now under the pointer.
    mutating func settled() { isScrolling = false }

    /// A menu began (true) or ended tracking; after one ends, hover again.
    mutating func menuTracking(_ tracking: Bool) -> Command {
        isMenuTracking = tracking
        return tracking ? hide() : .nothing
    }

    private mutating func hide() -> Command {
        guard shownID != nil else { return .nothing }
        shownID = nil
        return .hide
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

// MARK: - Card content

/// What a drawer row's hover card shows: whose message, when, and its text.
struct DrawerTooltipContent: Equatable {
    /// The tab's title.
    var title: String
    /// Who wrote `body`: `You`, or the agent (`Claude`, `Codex`, `AGY`, `Agent`).
    var speaker: String
    /// When `body` was sent; the card ages it when it shows.
    var date: Date?
    /// Muted context under the title: why the row is listed, where the tab is.
    var meta: String?
    /// The message, as sent.
    var body: String

    /// `You · 2m ago`, `Claude · just now`, or the speaker alone without a date.
    func byline(now: Date) -> String {
        guard let age = VerticalTabs.ageText(since: date, now: now) else { return speaker }
        return age == "now" ? "\(speaker) · just now" : "\(speaker) · \(age) ago"
    }

    /// `text` as the card wraps it: trimmed, runs of blank lines folded to one; nil if blank.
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

    static func speaker(_ platform: VerticalTabs.Platform) -> String {
        switch platform {
        case .claude: "Claude"
        case .codex: "Codex"
        case .agy: "AGY"
        case .terminal: "Agent"
        }
    }
}

/// One row's card in a drawer list; nil in the list for a row without one,
/// so the list stays index-aligned with its rows.
struct DrawerTooltipRow: Equatable {
    let id: ObjectIdentifier
    var content: DrawerTooltipContent
}

extension VerticalTabs.HistoryEntry {
    /// A loud status, for the card's context line.
    var statusText: String? {
        switch status {
        case .awaiting?: "Awaiting you"
        case .working?: "Working"
        case .error?: "Error"
        case .waiting?: "Waiting"
        case .unread?, .idle?, nil: nil
        }
    }

    /// The card's context line: `lead` first, then the folder, status and window.
    func tooltipMeta(lead: [String] = [], status: Bool = true) -> String? {
        var parts = lead
        if let folder { parts.append(folder) }
        if status {
            if let text = statusText { parts.append(text) }
            if edge == .unread || self.status == .unread { parts.append("Unread reply") }
        }
        if inOtherWindow { parts.append("In another window") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension VerticalTabs.SentRow {
    /// Your prompt; nil until `agentd` indexes its text.
    var tooltip: DrawerTooltipRow? {
        guard let body = DrawerTooltipContent.body(item.text) else { return nil }
        return .init(id: id, content: .init(
            title: entry.title, speaker: "You", date: item.sentDate, meta: entry.tooltipMeta(), body: body))
    }
}

extension VerticalTabs.InboxRow {
    /// The clicked split's last prompt, under why the tab is listed; nil
    /// for a bell or a split without one.
    var tooltip: DrawerTooltipRow? {
        guard let body = DrawerTooltipContent.body(item.promptText) else { return nil }
        let reason = entry.age.map { VerticalTabs.inboxReasonText(item.reason, age: $0) }
        return .init(id: id, content: .init(
            title: entry.title, speaker: "You", date: item.sentDate,
            meta: entry.tooltipMeta(lead: reason.map { [$0] } ?? [], status: false), body: body))
    }
}

extension VerticalTabs.HistoryRow {
    /// The agent's last message; nil for a tab without one (a plain shell).
    func tooltip(hasPendingVisit: Bool) -> DrawerTooltipRow? {
        guard let reply = entry.reply, let body = DrawerTooltipContent.body(reply.text) else { return nil }
        var meta = entry.tooltipMeta()
        if role == .current, hasPendingVisit {
            let hint = "Click to return; the focused tab isn't in history yet"
            meta = meta.map { "\($0)\n\(hint)" } ?? hint
        }
        return .init(id: id, content: .init(
            title: entry.title, speaker: DrawerTooltipContent.speaker(reply.platform), date: reply.date,
            meta: meta, body: body))
    }
}

// MARK: - Panel

/// The drawer's hover card: one reusable non-activating panel per sidebar,
/// shared by its lists (one is mounted at a time), a child of its window
/// only while it shows, so it never takes focus from the terminal or
/// outlives the tab it was shown over.
final class VerticalTabsHoverTooltip {
    /// What a row's card shows, and where the row is.
    struct Target {
        let id: ObjectIdentifier
        let content: DrawerTooltipContent
        /// Screen rects: the hovered row and the sidebar column.
        let rowRect: CGRect
        let sidebarRect: CGRect
        weak var window: NSWindow?
    }

    static let maxWidth: CGFloat = 340

    private var machine = DrawerHoverTooltip<ObjectIdentifier>()
    private var panel: NSPanel?
    private var hosting: NSHostingView<DrawerTooltipCard>?
    private var target: Target?
    private var settle: DispatchWorkItem?
    /// Menus tracking now; submenus may or may not pair their own notifications.
    private var menus = Set<ObjectIdentifier>()
    private var observers: [NSObjectProtocol] = []
    /// The mounted list whose pointer the card follows. Only it may clear
    /// the card on teardown: an outgoing list unmounting after the next
    /// mode's list mounted must not hide that list's card.
    weak var owner: DrawerTooltipTracker.TrackerView?

    var isShown: Bool { machine.shownID != nil }

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.menuBegan(note.object as AnyObject?) }
        })
        observers.append(center.addObserver(
            forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.menuEnded(note.object as AnyObject?) }
        })
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    @MainActor
    func hover(_ target: Target?) {
        if let target { self.target = target }
        let command = machine.hover(target?.id)
        run(command)
        // Same row still up: its content may have changed (age, status).
        if command == .nothing, let target, machine.shownID == target.id { present(target) }
    }

    @MainActor
    func dismiss(suppressing id: ObjectIdentifier? = nil) {
        run(machine.dismiss(suppressing: id))
    }

    /// The list scrolled: hidden until it has held still for `scrollSettle`.
    @MainActor
    func scrolled() {
        run(machine.scrolled())
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.settle = nil
                self.machine.settled()
                self.recheck()
            }
        }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + DrawerHoverTooltip<ObjectIdentifier>.scrollSettle,
                                      execute: work)
    }

    /// A pointer event reached a list, so no menu is tracking: forget any
    /// whose end never arrived.
    @MainActor
    func pointerMoved() {
        guard !menus.isEmpty else { return }
        menus = []
        run(machine.menuTracking(false))
    }

    /// Hover whatever row is under the pointer now.
    @MainActor
    func recheck() {
        hover(owner?.targetUnderPointer())
    }

    @MainActor
    private func menuBegan(_ menu: AnyObject?) {
        menus.insert(menu.map(ObjectIdentifier.init) ?? ObjectIdentifier(self))
        run(machine.menuTracking(true))
    }

    @MainActor
    private func menuEnded(_ menu: AnyObject?) {
        menus.remove(menu.map(ObjectIdentifier.init) ?? ObjectIdentifier(self))
        guard menus.isEmpty, machine.isMenuTracking else { return }
        run(machine.menuTracking(false))
        // After the menu's own teardown: its window still covers the row now.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.recheck() } }
    }

    @MainActor
    private func run(_ command: DrawerHoverTooltip<ObjectIdentifier>.Command) {
        switch command {
        case .nothing:
            break
        case .show(let id):
            if let target, target.id == id { present(target) } else { run(machine.dismiss()) }
        case .hide:
            hidePanel()
        }
    }

    @MainActor
    private func present(_ target: Target) {
        guard let window = target.window, window.isVisible, window.isKeyWindow, NSApp.isActive,
              let screen = window.screen ?? NSScreen.main else {
            run(machine.dismiss())
            return
        }
        let visible = screen.visibleFrame
        let now = Date()
        let width = DrawerTooltipCard.width(
            for: target.content, now: now, max: min(Self.maxWidth, visible.width - 16))
        let card = DrawerTooltipCard(content: target.content, byline: target.content.byline(now: now), width: width)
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

/// A drawer row's card: the tab, who wrote and when, and what they wrote.
struct DrawerTooltipCard: View {
    let content: DrawerTooltipContent
    let byline: String
    let width: CGFloat

    static let fontSize: CGFloat = 12
    static let padding: CGFloat = 10
    static let lineLimit = 16

    /// As wide as the body's longest line needs, up to `max`.
    static func width(for content: DrawerTooltipContent, now: Date, max limit: CGFloat) -> CGFloat {
        let body = NSFont.systemFont(ofSize: fontSize)
        let lines = content.body.split(whereSeparator: \.isNewline)
        let longest = lines.map { ($0 as NSString).size(withAttributes: [.font: body]).width }.max() ?? 0
        let header = (content.title as NSString).size(
            withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]).width
            + (content.byline(now: now) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
            + 12
        let natural = ceil(max(longest, header, 160)) + 2 * padding + 2
        return min(natural, limit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(content.title)
                    .font(.system(size: Self.fontSize, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Text(byline)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
            if let meta = content.meta {
                Text(meta)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(content.body)
                .font(.system(size: Self.fontSize))
                .foregroundStyle(.primary)
                .lineLimit(Self.lineLimit)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 1)
        }
        .padding(Self.padding)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Tracker

/// A drawer list's one pointer tracker, behind its rows: the row under the
/// pointer is its offset over the (fixed) row height. `rows` is aligned
/// with the list's rows, nil where a row has no card. Re-resolves on every
/// rows refresh, so a list moving under a still pointer never shows the
/// wrong session; a scroll hides the card until the list settles.
struct DrawerTooltipTracker: NSViewRepresentable {
    let tooltip: VerticalTabsHoverTooltip
    let rows: [DrawerTooltipRow?]
    let rowHeight: CGFloat

    func makeNSView(context: Context) -> TrackerView { TrackerView() }

    func updateNSView(_ view: TrackerView, context: Context) {
        view.tooltip = tooltip
        tooltip.owner = view
        view.rowHeight = rowHeight
        if view.rows != rows {
            view.rows = rows
            view.refresh()
        }
    }

    static func dismantleNSView(_ view: TrackerView, coordinator: ()) {
        MainActor.assumeIsolated { view.resign() }
    }

    final class TrackerView: NSView {
        var tooltip: VerticalTabsHoverTooltip?
        var rows: [DrawerTooltipRow?] = []
        var rowHeight: CGFloat = 20
        private var trackingArea: NSTrackingArea?
        private var observers: [NSObjectProtocol] = []
        private var monitor: Any?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var isOwner: Bool { tooltip?.owner === self }

        /// Unmounted: clears the card only if this list still owns it.
        func resign() {
            guard let tooltip, isOwner else { return }
            tooltip.dismiss()
            tooltip.owner = nil
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) { pointerMoved() }
        override func mouseMoved(with event: NSEvent) { pointerMoved() }
        override func mouseExited(with event: NSEvent) {
            guard isOwner else { return }
            tooltip?.hover(nil)
        }

        private func pointerMoved() {
            guard let tooltip else { return }
            tooltip.owner = self
            tooltip.pointerMoved()
            refresh()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            // A tab switch reparents the sidebar: never leave the card on the old window.
            if isOwner { tooltip?.dismiss() }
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
                    MainActor.assumeIsolated {
                        guard let self, self.isOwner else { return }
                        self.tooltip?.scrolled()
                    }
                })
            }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                guard let self, let tooltip = self.tooltip, self.isOwner else { return event }
                // A click on a row quiets it until the pointer leaves it.
                let row = event.window === self.window ? self.rowUnderPointer()?.id : nil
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

        /// Hover whatever row is under the pointer now.
        func refresh() {
            guard let tooltip, isOwner else { return }
            tooltip.hover(targetUnderPointer())
        }

        /// The row under the pointer, if the pointer is over this list's
        /// visible part in its own window, and that window is where you are
        /// (a refresh behind another app or window never shows the card).
        private func rowUnderPointer() -> (id: ObjectIdentifier, index: Int, rect: CGRect)? {
            guard let window, window.isVisible, window.isKeyWindow, NSApp.isActive, rowHeight > 0 else { return nil }
            let mouse = NSEvent.mouseLocation
            guard NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0) == window.windowNumber
            else { return nil }
            let point = convert(window.convertPoint(fromScreen: mouse), from: nil)
            let visible = visibleRect
            guard visible.contains(point) else { return nil }
            let index = Int(floor(point.y / rowHeight))
            guard rows.indices.contains(index), let row = rows[index] else { return nil }
            let rect = CGRect(x: visible.minX, y: CGFloat(index) * rowHeight, width: visible.width, height: rowHeight)
                .intersection(visible)
            return (row.id, index, rect)
        }

        /// The card under the pointer; nil over a row without one, whose
        /// native `.help` shows instead.
        func targetUnderPointer() -> VerticalTabsHoverTooltip.Target? {
            guard let window, let hit = rowUnderPointer(), let row = rows[hit.index] else { return nil }
            return .init(
                id: row.id, content: row.content,
                rowRect: window.convertToScreen(convert(hit.rect, to: nil)),
                sidebarRect: window.convertToScreen(convert(visibleRect, to: nil)),
                window: window)
        }
    }
}
