import AppKit
import Combine

/// Split rows (`vertical-tabs-show-splits`): every split of a tab is its own
/// sidebar row. Tabs stay the unit of order, pins, groups and `Cmd+1…9`;
/// rows are panes. Pure logic, unit tested; `VerticalTabsGroupHost` feeds it.
extension VerticalTabs {
    /// A sidebar row's identity. Panes are their surface, so a row survives
    /// focus changes, reorders and Move Split to New Tab.
    enum RowID: Hashable {
        case surface(UUID)
        /// A tab drawn as one row: `vertical-tabs-show-splits` off, or a
        /// tab whose split tree is briefly empty.
        case tab(ObjectIdentifier)
    }

    /// Another split of the same tab, for the split icon's click and menu.
    struct SplitPartner: Equatable {
        let surfaceID: UUID
        let title: String
        let rect: CGRect
        let isFocused: Bool
    }

    /// A split row's icon: a map of the tab's splits with this one filled.
    struct SplitBadge: Equatable {
        /// This split, in the unit square, top-left origin.
        var rect: CGRect
        /// Every split of the tab (this one included), for the dividers.
        var allRects: [CGRect]
        /// Shown on screen now: the focused split or a visible partner.
        var isLit: Bool
        var isZoomed: Bool
        /// Another split of the tab is zoomed over this one.
        var isHiddenByZoom: Bool
        /// The tab's other splits, in tree order.
        var partners: [SplitPartner]

        var zoomedPartner: SplitPartner? {
            isHiddenByZoom && partners.count == 1 ? partners.first : nil
        }

        var tooltip: String {
            if partners.count == 1, let partner = partners.first {
                if isHiddenByZoom { return "Hidden by zoomed split · Click to unzoom & focus" }
                return "Split with \(partner.title) · Click to focus"
            }
            let names = partners.map(\.title).prefix(3).joined(separator: ", ")
            let more = partners.count > 3 ? ", …" : ""
            return "Split with \(names)\(more) · Click to switch"
        }
    }

    /// One row's worth of a tab: a split, or the whole tab.
    struct Pane: Equatable, Identifiable {
        let id: RowID
        let tabID: ObjectIdentifier
        /// Nil for a whole-tab row: selecting it keeps the tab's focused split.
        var surfaceID: UUID?
        var title: String
        var isProvisionalTitle = false
        var titleSuggestion: Agent.TitleSuggestion?
        var folder: String?
        var path: String?
        var platform: Platform = .terminal
        var bell = false
        /// The split the tab focuses, selected or not.
        var isFocusedInTab = true
        /// The row is selected: the selected tab's focused split.
        var isFocusedPane = false
        /// Another split on screen in the selected tab.
        var isVisiblePartner = false
        /// The first split in tree order: it carries the tab's `Cmd+N`.
        var isPrimaryPane = true
        var lastActive: Date?
        var agent: Agent.Summary?
        var agentEdge: Agent.EdgeMark?
        var agentHasDraft = false
        /// Nil for a tab with one split (or drawn as one row).
        var split: SplitBadge?

        /// The whole tab as one row, from its tab-level snapshot.
        init(wholeTab tab: Tab, id: RowID? = nil, surfaceID: UUID? = nil) {
            self.id = id ?? .tab(tab.id)
            tabID = tab.id
            self.surfaceID = surfaceID
            title = tab.title
            isProvisionalTitle = tab.isProvisionalTitle
            titleSuggestion = tab.titleSuggestion
            folder = tab.folder
            path = tab.path
            platform = tab.platform
            bell = tab.bell
            isFocusedPane = tab.isSelected
            lastActive = tab.lastActive
            agent = tab.agent
            agentEdge = tab.agentEdge
            agentHasDraft = tab.agentHasDraft
        }

        init(id: RowID, tabID: ObjectIdentifier, surfaceID: UUID?, title: String) {
            self.id = id
            self.tabID = tabID
            self.surfaceID = surfaceID
            self.title = title
        }
    }

    // MARK: Focus

    /// How one split of a tab shows.
    struct PaneFocus: Equatable {
        var isFocusedInTab = false
        var isFocusedPane = false
        var isVisiblePartner = false
        var isZoomed = false
        var isHiddenByZoom = false
        var isPrimaryPane = false

        var isLit: Bool { isFocusedPane || isVisiblePartner }
    }

    /// Each of a tab's `count` splits, in tree order. `zoomed` holds the
    /// zoomed splits' indices (nil when nothing is zoomed).
    static func paneFocus(count: Int, focused: Int?, zoomed: Set<Int>?, tabSelected: Bool) -> [PaneFocus] {
        (0..<count).map { index in
            let isFocused = index == focused
            let hidden = zoomed.map { !$0.contains(index) } ?? false
            return PaneFocus(
                isFocusedInTab: isFocused,
                isFocusedPane: tabSelected && isFocused,
                isVisiblePartner: tabSelected && !isFocused && !hidden,
                isZoomed: zoomed?.contains(index) ?? false,
                isHiddenByZoom: hidden,
                isPrimaryPane: index == 0)
        }
    }

    /// Each split's icon, in tree order; nil for fewer than two splits.
    static func splitBadges(
        ids: [UUID], titles: [String], rects: [CGRect], focus: [PaneFocus]
    ) -> [SplitBadge]? {
        guard ids.count > 1, titles.count == ids.count, rects.count == ids.count, focus.count == ids.count
        else { return nil }
        return ids.indices.map { index in
            SplitBadge(
                rect: rects[index], allRects: rects, isLit: focus[index].isLit,
                isZoomed: focus[index].isZoomed, isHiddenByZoom: focus[index].isHiddenByZoom,
                partners: ids.indices.filter { $0 != index }.map {
                    SplitPartner(
                        surfaceID: ids[$0], title: titles[$0], rect: rects[$0], isFocused: focus[$0].isFocusedInTab)
                })
        }
    }

    // MARK: Geometry

    /// Steps of 1/32: a divider drag changes a row only when its icon would.
    static func quantized(_ rect: CGRect) -> CGRect {
        func q(_ v: CGFloat) -> CGFloat { min(1, max(0, (v * 32).rounded() / 32)) }
        let minX = q(rect.minX), minY = q(rect.minY)
        return CGRect(x: minX, y: minY, width: q(rect.maxX) - minX, height: q(rect.maxY) - minY)
    }

    /// Each leaf's bounds in the unit square (top-left origin), in tree order.
    static func splitRects<View>(_ tree: SplitTree<View>) -> [CGRect] {
        guard let root = tree.root else { return [] }
        var bounds: [ObjectIdentifier: CGRect] = [:]
        for slot in root.spatial(within: CGSize(width: 1, height: 1)).slots {
            if case .leaf(let view) = slot.node { bounds[ObjectIdentifier(view)] = slot.bounds }
        }
        return root.leaves().map { quantized(bounds[ObjectIdentifier($0)] ?? CGRect(x: 0, y: 0, width: 1, height: 1)) }
    }

    /// Where a split sits, in words (`Left`, `Top Right`, `Middle`), so
    /// same-titled splits tell apart in a menu.
    static func positionName(_ rect: CGRect) -> String {
        func axis(_ mid: CGFloat, _ low: String, _ high: String) -> String? {
            mid < 0.34 ? low : mid > 0.66 ? high : nil
        }
        let words = [axis(rect.midY, "Top", "Bottom"), axis(rect.midX, "Left", "Right")].compactMap { $0 }
        return words.isEmpty ? "Middle" : words.joined(separator: " ")
    }

    // MARK: Rows

    /// Drops a pane already shown by an earlier tab (a surface briefly in
    /// two trees mid-promotion or undo); first wins. A tab left with no
    /// pane shows as one row.
    static func dedupingPanes(_ tabs: [Tab]) -> [Tab] {
        var seen = Set<RowID>()
        return tabs.map { tab in
            var tab = tab
            tab.panes = tab.panes.filter { seen.insert($0.id).inserted }
            if tab.panes.isEmpty, seen.insert(.tab(tab.id)).inserted {
                tab.panes = [Pane(wholeTab: tab)]
            }
            return tab
        }
    }

    /// Where a drop line goes next to `target`: a split tab's rows take
    /// lines only around the whole run, never between its own rows.
    static func dropLine(
        rows: [(id: RowID, tabID: ObjectIdentifier)], target: RowID, after: Bool
    ) -> (id: RowID, after: Bool) {
        guard let index = rows.firstIndex(where: { $0.id == target }) else { return (target, after) }
        let tab = rows[index].tabID
        var bound = index
        if after {
            while bound + 1 < rows.count, rows[bound + 1].tabID == tab { bound += 1 }
        } else {
            while bound > 0, rows[bound - 1].tabID == tab { bound -= 1 }
        }
        return (rows[bound].id, after)
    }

    /// `ids` without repeats, in first-appearance order.
    static func uniqued<ID: Hashable>(_ ids: [ID]) -> [ID] {
        var seen = Set<ID>()
        return ids.filter { seen.insert($0).inserted }
    }

    // MARK: Titles

    /// The title a split's rename starts from: its own override, else (the
    /// tab's first split) Rename Tab's.
    static func paneOverride(surface: String?, tab: String?, isPrimaryPane: Bool) -> String? {
        if let surface, !surface.isEmpty { return surface }
        if isPrimaryPane, let tab, !tab.isEmpty { return tab }
        return nil
    }
}

extension VerticalTabs.Tab {
    /// The rows this tab draws: its panes, else the whole tab as one.
    var shownPanes: [VerticalTabs.Pane] { panes.isEmpty ? [.init(wholeTab: self)] : panes }

    /// The focused split's row, else the first.
    var focusedRowID: VerticalTabs.RowID {
        (shownPanes.first(where: \.isFocusedInTab) ?? shownPanes[0]).id
    }
}

extension VerticalTabs.Agent {
    /// A split picked in the sidebar: until it has focus, its window's
    /// previously focused split mustn't ack (the window can become key
    /// with the old split still first responder).
    struct Pick: Equatable {
        let window: ObjectIdentifier
        let surfaceID: UUID
        let since: Date

        static let timeout: TimeInterval = 1

        /// Whether the visibly focused split may ack now.
        func allowsAck(window focusedWindow: ObjectIdentifier?, surfaceID focused: UUID?, now: Date) -> Bool {
            guard now.timeIntervalSince(since) < Self.timeout, focusedWindow == window else { return true }
            return focused == surfaceID
        }

        /// Done once the pick has focus, or timed out.
        func isSettled(surfaceID focused: UUID?, now: Date) -> Bool {
            focused == surfaceID || now.timeIntervalSince(since) >= Self.timeout
        }
    }
}

/// One split's own activity and history, kept across tabs (Move Split to New
/// Tab), so its age, platform and directory follow it.
final class VerticalTabsSurfaceTrack {
    weak var surface: Ghostty.SurfaceView?
    /// The title last seen, to tell a real change from a reassignment.
    private(set) var lastTitle: String
    var lastPlatform: VerticalTabs.Platform?
    var lastPwd: String?
    /// Latest real title change and bell ring, tracked separately.
    var lastActive: Date?
    var lastBell: Date?
    var terminalActivity: Date? { [lastActive, lastBell].compactMap { $0 }.max() }
    var titleCancellable: AnyCancellable?
    /// The split's PTY name: fixed for its life, so read once it exists.
    private var knownTTYName: String?

    init(surface: Ghostty.SurfaceView?, title: String) {
        self.surface = surface
        lastTitle = title
    }

    /// Records a new title; returns whether it counted as activity. The
    /// first title a new split gets (from nothing) doesn't count.
    @discardableResult
    func noteTitle(_ title: String, isPlaceholder: Bool = false, now: Date = Date()) -> Bool {
        defer { lastTitle = title }
        guard VerticalTabs.titleChangeIsActivity(from: lastTitle, to: title, isPlaceholder: isPlaceholder)
        else { return false }
        lastActive = now
        return true
    }

    /// Agent activity supersedes terminal title churn, but a bell always counts.
    func idleSince(agentLastActive: Date?) -> Date? {
        [agentLastActive ?? lastActive, lastBell].compactMap { $0 }.max()
    }

    /// The split's PTY device name, cached once known.
    func ttyName(of surface: Ghostty.SurfaceView) -> String? {
        if let knownTTYName { return knownTTYName }
        knownTTYName = MainActor.assumeIsolated { surface.surfaceModel?.ttyName }
        return knownTTYName
    }
}
