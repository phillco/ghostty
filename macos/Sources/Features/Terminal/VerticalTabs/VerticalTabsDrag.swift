import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A sidebar drag in flight: what's dragged and where it would land.
///
/// Kept apart from `VerticalTabsStore` so a drag's frequent updates redraw
/// only the small drop overlays that observe it, never the rows, cards and
/// headers around them.
final class VerticalTabsDragState: ObservableObject {
    /// A drag is under way: with Pinned empty, the list offers a Pin drop chip.
    @Published private(set) var isDragging = false
    /// What the sidebar draws for the drop under the pointer.
    @Published var drop: VerticalTabsStore.DropIndicator?
    /// The drop target that set `drop`, so leaving another target doesn't clear it.
    var dropOwner: VerticalTabsDrop.Target?

    /// The tab being dragged, and the row it was dragged by (a split's
    /// project under Group by Project).
    private(set) var draggingID: ObjectIdentifier?
    private(set) var draggingRowID: VerticalTabs.RowID?
    private(set) var draggingGroupID: UUID?
    /// A project header being dragged to reorder Open.
    private(set) var draggingProjectID: String?
    /// The drag's token, which its pasteboard item carries: a drop proves
    /// it's this drag and not a stale one.
    private(set) var token: UUID?
    /// A drop was accepted and is loading its token: its highlight stays up,
    /// and the end-of-drag poll leaves it be.
    private(set) var isDropping = false
    private var endTimer: Timer?

    /// How long after the button comes up a drop's callback may still arrive.
    private static let dropGrace: TimeInterval = 0.35

    var isActive: Bool { draggingID != nil || draggingGroupID != nil || draggingProjectID != nil }

    func dragTab(_ id: ObjectIdentifier, row: VerticalTabs.RowID) -> NSItemProvider {
        reset()
        draggingID = id
        draggingRowID = row
        return begin()
    }

    func dragGroup(_ id: UUID) -> NSItemProvider {
        reset()
        draggingGroupID = id
        return begin()
    }

    func dragProject(_ id: String) -> NSItemProvider {
        reset()
        draggingProjectID = id
        return begin()
    }

    private func reset() {
        draggingID = nil
        draggingRowID = nil
        draggingGroupID = nil
        draggingProjectID = nil
        isDropping = false
        dropOwner = nil
    }

    /// A fresh token on an item only this process can read: a drop onto a
    /// terminal (or another app) gets nothing to paste, and outside drags
    /// never match our drop targets.
    private func begin() -> NSItemProvider {
        let token = UUID()
        self.token = token
        if !isDragging { isDragging = true }
        watchForEnd()
        let provider = NSItemProvider()
        let data = Data(token.uuidString.utf8)
        provider.registerDataRepresentation(
            forTypeIdentifier: VerticalTabsDrop.type.identifier, visibility: .ownProcess
        ) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    /// The drag session swallows mouse events, and a cancelled drag reports
    /// nothing, so the end is noticed by polling the button. A drop's
    /// callback can come just after the button does: the cleanup waits a
    /// moment, and a drop being performed calls it off.
    private func watchForEnd() {
        endTimer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            timer.invalidate()
            guard let token = self?.token else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.dropGrace) { [weak self] in
                guard let self, self.token == token, !self.isDropping else { return }
                self.endDrag()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        endTimer = timer
    }

    /// A drop was accepted: keep its highlight until it's done.
    func holdForDrop() {
        isDropping = true
        endTimer?.invalidate()
        endTimer = nil
    }

    func endDrag() {
        endTimer?.invalidate()
        endTimer = nil
        reset()
        token = nil
        if isDragging { isDragging = false }
        if drop != nil { drop = nil }
    }

    /// Clears the drop `target` showed, unless another target took over by
    /// the next turn: crossing from one target to the next never flashes
    /// an empty frame.
    func targetExited(_ target: VerticalTabsDrop.Target) {
        guard dropOwner == target else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.dropOwner == target, !self.isDropping else { return }
            self.dropOwner = nil
            if self.drop != nil { self.drop = nil }
        }
    }
}

/// Measures its view so a drop can tell which zone the pointer is in.
struct VerticalTabsDropTarget: ViewModifier {
    let target: VerticalTabsDrop.Target
    let store: VerticalTabsStore
    /// A project header's outer gap above it: see `VerticalTabsDrop.edgeGap`.
    var edgeGap: CGFloat = 0
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { height = proxy.size.height }
                    .onChange(of: proxy.size.height) { height = $0 }
            })
            .onDrop(of: [VerticalTabsDrop.type], delegate: VerticalTabsDrop(
                target: target, height: height, edgeGap: edgeGap, store: store))
    }
}

/// Where the parts of a group card sit, in its own coordinate space.
struct VerticalTabsCardFrames: PreferenceKey {
    enum Part: Hashable {
        /// The card's whole drop area, its half gaps included.
        case whole
        case header
        case row(VerticalTabs.RowID)
    }

    static let defaultValue: [Part: CGRect] = [:]
    static func reduce(value: inout [Part: CGRect], nextValue: () -> [Part: CGRect]) {
        value.merge(nextValue()) { $1 }
    }

    /// Reports `part`'s frame in the card's space `space`.
    struct Reporter: ViewModifier {
        let part: Part
        let space: AnyHashable

        func body(content: Content) -> some View {
            content.background(GeometryReader { proxy in
                Color.clear.preference(key: VerticalTabsCardFrames.self,
                                       value: [part: proxy.frame(in: .named(space))])
            })
        }
    }
}

/// Drag and drop for rows, group cards and project headers. The dragged
/// tab's (or group's, or project's) ID lives in `VerticalTabsDragState`;
/// the pasteboard carries the drag's token.
struct VerticalTabsDrop: DropDelegate {
    /// Exported in Info.plist; visible to this process only.
    static let type = UTType(exportedAs: "io.phillip.ghostty-phil.vertical-tab-drag")

    /// What's under the pointer.
    enum Target: Hashable {
        /// A loose row (outside a card), and the tab it belongs to.
        case row(VerticalTabs.RowID, tab: ObjectIdentifier)
        /// A group card or pill with the half gaps around it: one target,
        /// zoned by `card` (see `VerticalTabs.cardZone`).
        case card(UUID)
        /// A section header (Pinned, Tabs), the Pin chip, or the sidebar's
        /// bar over Open.
        case section(pinned: Bool)
        /// A Group by Project header, with the gap above it.
        case project(String)
        /// Group by Project: the space below Open's last item.
        case tail
    }

    let target: Target
    var height: CGFloat = 0
    /// For `.project`: the header's own gap above its divider, which drops
    /// before the project rather than into it.
    var edgeGap: CGFloat = 0
    /// For `.card`: its measured layout, and its rows in order.
    var card = VerticalTabs.CardLayout()
    var cardRows: [VerticalTabRow] = []
    let store: VerticalTabsStore

    private var drag: VerticalTabsDragState { store.drag }

    /// A drop and what it shows. A nil `drop` lands where it started: the
    /// drag reads as allowed, and nothing moves.
    struct Resolved {
        var drop: VerticalTabsGroupHost.Drop?
        var indicator: VerticalTabsStore.DropIndicator

        init(_ drop: VerticalTabsGroupHost.Drop?, _ mark: VerticalTabsStore.DropIndicator.Mark, group: UUID? = nil) {
            self.drop = drop
            indicator = .init(mark: mark, group: group)
        }
    }

    func resolve(y: CGFloat) -> Resolved? {
        if let id = drag.draggingID { return tabDrop(id, y: y) }
        if let group = drag.draggingGroupID { return groupDrop(group, y: y) }
        if let project = drag.draggingProjectID { return projectDrop(project, y: y) }
        return nil
    }

    // MARK: Lookups

    private var byProject: Bool { store.groupsByProject }
    private func isPinnedGroup(_ id: UUID) -> Bool { store.pinnedGroupIDs.contains(id) }
    private func fraction(_ y: CGFloat) -> CGFloat { height > 0 ? y / height : 0.5 }

    /// How far down its tab's run of split rows the pointer is, on loose
    /// row `row`: a split tab's rows are one span (rows taken as equal).
    private func spanFraction(_ row: VerticalTabs.RowID, y: CGFloat) -> Double {
        let own = min(max(Double(fraction(y)), 0), 1)
        guard let run = store.splitRunIndex[row], run.count > 1 else { return own }
        return (Double(run.index) + own) / Double(run.count)
    }

    /// Before or after `key` in Open.
    private func openDestination(_ key: String, after: Bool) -> VerticalTabs.OpenDestination {
        after ? .after(key) : .before(key)
    }
    /// A line before or after `row`, moved to the ends of its tab's run of
    /// split rows: never between two splits of one tab.
    private func line(_ row: VerticalTabs.RowID, after: Bool) -> VerticalTabsStore.DropIndicator.Mark {
        let bounds = store.splitRunBounds[row]
        return .line((after ? bounds?.last : bounds?.first) ?? row, after: after)
    }

    /// Before or after project `project` when dropped on its row `row` or
    /// header: its first row's top half, or a header (whose rows follow),
    /// mean before; a collapsed header's bottom half, after.
    private func projectSide(_ project: String, row: VerticalTabs.RowID?, y: CGFloat) -> Bool {
        let lowerHalf = fraction(y) > 0.5
        guard let row else { return lowerHalf && (store.projectInfo[project]?.isCollapsed ?? true) }
        return !(store.projectInfo[project]?.rows.first?.id == row && !lowerHalf)
    }

    /// A dragged group placed next to Open item `key` under Group by
    /// Project: only Open's order changes, unpinning a pinned group first.
    private func openGroupDrop(_ dragged: UUID, onto key: String?, after: Bool) -> VerticalTabsGroupHost.Drop {
        isPinnedGroup(dragged)
            ? .unpinGroup(dragged, onto: key, after: after)
            : .openItem(VerticalTabs.openSectionKey(group: dragged), onto: key, after: after)
    }

    // MARK: Tabs

    private func tabDrop(_ id: ObjectIdentifier, y: CGFloat) -> Resolved? {
        switch target {
        case let .row(row, tab):
            // A tab's own rows (any of its splits) take nothing.
            guard tab != id else { return nil }
            if byProject, let project = store.projectOf[row] {
                // Any project's row: its edges place the whole tab there
                // (adopting it from another project), its middle groups.
                let zone = VerticalTabs.dropZone(y: spanFraction(row, y: y), height: 1, grouped: false)
                if zone == .makeGroup { return Resolved(.tab(id, onto: tab, zone: .makeGroup), .makeGroup(row)) }
                return Resolved(.tabToProject(id, project: project, onto: tab, after: zone == .after),
                                line(row, after: zone == .after))
            }
            if byProject, let key = store.standaloneKeyOfTab[tab] {
                // A standalone row: standalone beside it, or a group in its slot.
                let zone = VerticalTabs.dropZone(y: spanFraction(row, y: y), height: 1, grouped: false)
                if zone == .makeGroup { return Resolved(.tab(id, onto: tab, zone: .makeGroup), .makeGroup(row)) }
                return Resolved(.tabToOpen(id, at: openDestination(key, after: zone == .after)),
                                line(row, after: zone == .after))
            }
            let zone = VerticalTabs.dropZone(y: y, height: height, grouped: false)
            let mark: VerticalTabsStore.DropIndicator.Mark = zone == .makeGroup
                ? .makeGroup(row) : line(row, after: zone == .after)
            return Resolved(.tab(id, onto: tab, zone: zone), mark)

        case .card(let group):
            return cardTabDrop(id, group: group, y: y)

        case .section(let pinned):
            // Under Group by Project, Open's top floats the tab as a row of its own.
            if byProject, !pinned { return Resolved(.tabToOpen(id, at: .top), .section(pinned: false)) }
            return Resolved(.tabToSection(id, pinned: pinned), .section(pinned: pinned))

        case .project(let project):
            switch VerticalTabs.projectHeaderZone(
                y: y, height: height, gap: edgeGap, collapsed: store.projectInfo[project]?.isCollapsed ?? true) {
            case .before:
                return Resolved(.tabToOpen(id, at: .before(project)), .projectEdge(project, after: false))
            case .after:
                return Resolved(.tabToOpen(id, at: .after(project)), .projectEdge(project, after: true))
            case .header:
                // To the top of this project, whatever projects its splits are in.
                let rows = store.open.filter { $0.tabID == id }
                let there = !rows.isEmpty && rows.allSatisfy { store.projectOf[$0.id] == project }
                if there, store.projectInfo[project]?.rows.first?.tabID == id {
                    return Resolved(nil, .project(project))
                }
                return Resolved(.tabToProject(id, project: project, onto: nil, after: false), .project(project))
            }

        case .tail:
            guard byProject else { return nil }
            return Resolved(.tabToOpen(id, at: .tail), .tail)
        }
    }

    private func cardTabDrop(_ id: ObjectIdentifier, group: UUID, y: CGFloat) -> Resolved? {
        let tabs = store.groupTabIDs[group] ?? []
        let others = tabs.filter { $0 != id }
        switch VerticalTabs.cardZone(y: y, in: card) {
        case .outside(let after):
            let mark = VerticalTabsStore.DropIndicator.Mark.groupEdge(group, after: after)
            if byProject, !isPinnedGroup(group) {
                // Any tab lands right there, as a standalone row (in the
                // group's place, when it was the group's only tab).
                let key = VerticalTabs.openSectionKey(group: group)
                return Resolved(.tabToOpen(id, at: openDestination(key, after: after)), mark)
            }
            guard let anchor = after ? others.last : others.first else { return nil }
            return Resolved(.tab(id, onto: anchor, zone: after ? .afterGroup : .beforeGroup), mark)

        case .header:
            // The start of the group, like its first row's top half.
            guard let first = cardRows.first else { return nil }
            let mark = line(first.id, after: false)
            guard first.tabID != id, let target = others.first else { return Resolved(nil, mark, group: group) }
            return Resolved(.tab(id, onto: target, zone: .before), mark, group: group)

        case let .row(index, fraction):
            guard cardRows.indices.contains(index) else { return nil }
            let row = cardRows[index]
            guard row.tabID != id else { return Resolved(nil, .none, group: group) }
            // A split tab's rows are one span: down it, before then after the tab.
            let after = tabFraction(index, fraction: fraction) >= 0.5
            return Resolved(.tab(id, onto: row.tabID, zone: after ? .after : .before), line(row.id, after: after),
                            group: group)

        case .join:
            guard !tabs.contains(id) else { return Resolved(nil, .none, group: group) }
            guard let last = tabs.last else { return nil }
            return Resolved(.tab(id, onto: last, zone: .after), .none, group: group)
        }
    }

    /// How far down its tab's run of split rows the pointer is, from row
    /// `index`'s own `fraction`.
    private func tabFraction(_ index: Int, fraction: Double) -> Double {
        let tab = cardRows[index].tabID
        var first = index, last = index
        while first > 0, cardRows[first - 1].tabID == tab { first -= 1 }
        while last + 1 < cardRows.count, cardRows[last + 1].tabID == tab { last += 1 }
        guard first != last, card.rows.indices.contains(last) else { return fraction }
        let top = card.rows[first].top, bottom = card.rows[last].bottom
        let y = card.rows[index].top + fraction * (card.rows[index].bottom - card.rows[index].top)
        return bottom > top ? (y - top) / (bottom - top) : fraction
    }

    // MARK: Groups

    private func groupDrop(_ dragged: UUID, y: CGFloat) -> Resolved? {
        switch target {
        case let .row(row, tab):
            if byProject, let key = store.standaloneKeyOfTab[tab] {
                let after = spanFraction(row, y: y) >= 0.5
                return Resolved(openGroupDrop(dragged, onto: key, after: after), line(row, after: after))
            }
            if byProject, let project = store.projectOf[row] {
                let after = projectSide(project, row: row, y: y)
                return Resolved(openGroupDrop(dragged, onto: project, after: after), .projectEdge(project, after: after))
            }
            let after = fraction(y) > 0.5
            return Resolved(.group(dragged, onto: tab, after: after), line(row, after: after))

        case .card(let group):
            guard group != dragged else { return Resolved(nil, .none) }
            guard let first = store.groupTabIDs[group]?.first else { return nil }
            let after: Bool
            switch VerticalTabs.cardZone(y: y, in: card) {
            case .outside(let side): after = side
            case .header: after = false
            case .row, .join: after = y >= card.height / 2
            }
            let mark = VerticalTabsStore.DropIndicator.Mark.groupEdge(group, after: after)
            if byProject, !isPinnedGroup(group) {
                return Resolved(openGroupDrop(dragged, onto: VerticalTabs.openSectionKey(group: group), after: after), mark)
            }
            return Resolved(.group(dragged, onto: first, after: after), mark)

        case .section(let pinned):
            if byProject, !pinned {
                return Resolved(openGroupDrop(dragged, onto: nil, after: false), .section(pinned: false))
            }
            return Resolved(.groupToSection(dragged, pinned: pinned), .section(pinned: pinned))

        case .project(let project):
            guard byProject else { return nil }
            let after = projectSide(project, row: nil, y: y)
            return Resolved(openGroupDrop(dragged, onto: project, after: after), .projectEdge(project, after: after))

        case .tail:
            guard byProject else { return nil }
            return Resolved(openGroupDrop(dragged, onto: nil, after: true), .tail)
        }
    }

    // MARK: Projects

    /// A dragged project header: before or after another project or an Open
    /// group. Pinned and the section headers don't take it.
    private func projectDrop(_ dragged: String, y: CGFloat) -> Resolved? {
        switch target {
        case let .row(row, tab):
            if let key = store.standaloneKeyOfTab[tab] {
                let after = spanFraction(row, y: y) >= 0.5
                return Resolved(.openItem(dragged, onto: key, after: after), line(row, after: after))
            }
            guard let project = store.projectOf[row] else { return nil }
            guard project != dragged else { return Resolved(nil, .none) }
            let after = projectSide(project, row: row, y: y)
            return Resolved(.openItem(dragged, onto: project, after: after), .projectEdge(project, after: after))

        case .project(let project):
            guard project != dragged else { return Resolved(nil, .none) }
            let after = projectSide(project, row: nil, y: y)
            return Resolved(.openItem(dragged, onto: project, after: after), .projectEdge(project, after: after))

        case .card(let group):
            guard !isPinnedGroup(group) else { return nil }
            let after: Bool
            switch VerticalTabs.cardZone(y: y, in: card) {
            case .outside(let side): after = side
            case .header: after = false
            case .row, .join: after = y >= card.height / 2
            }
            return Resolved(.openItem(dragged, onto: VerticalTabs.openSectionKey(group: group), after: after),
                            .groupEdge(group, after: after))

        case .section(let pinned):
            guard !pinned else { return nil }
            return Resolved(.openItem(dragged, onto: nil, after: false), .section(pinned: false))

        case .tail:
            return Resolved(.openItem(dragged, onto: nil, after: true), .tail)
        }
    }

    // MARK: DropDelegate

    func validateDrop(info: DropInfo) -> Bool {
        drag.isActive && info.hasItemsConforming(to: [Self.type])
    }

    func dropEntered(info: DropInfo) { show(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: show(info) ? .move : .forbidden)
    }

    @discardableResult
    private func show(_ info: DropInfo) -> Bool {
        let resolved = resolve(y: info.location.y)
        drag.dropOwner = target
        let indicator = resolved?.indicator
        if drag.drop != indicator { drag.drop = indicator }
        return resolved != nil
    }

    func dropExited(info: DropInfo) {
        drag.targetExited(target)
    }

    /// Keeps the accepted highlight up while the token loads, then commits
    /// on a later turn (not inside AppKit's drop callback, which detaching
    /// the selected window would re-enter) and ends the drag at once.
    func performDrop(info: DropInfo) -> Bool {
        let drag = drag
        guard let resolved = resolve(y: info.location.y), let expected = drag.token,
              info.hasItemsConforming(to: [Self.type]),
              let provider = info.itemProviders(for: [Self.type]).first else {
            drag.endDrag()
            return false
        }
        drag.holdForDrop()
        if drag.drop != resolved.indicator { drag.drop = resolved.indicator }
        let host = store.host
        _ = provider.loadDataRepresentation(forTypeIdentifier: Self.type.identifier) { data, _ in
            let token = data.flatMap { String(bytes: $0, encoding: .utf8) }.flatMap(UUID.init(uuidString:))
            DispatchQueue.main.async {
                // Tabs may have closed or moved meanwhile: the host checks
                // its snapshot and drops a move that no longer applies.
                if token == expected, let drop = resolved.drop { host?.perform(drop) }
                drag.endDrag()
            }
        }
        return true
    }
}

// MARK: - Drop overlays

/// A row's drop marks: an insertion line in its half of the gap, or the
/// outline of a new group. Observes the drag so the row doesn't.
struct VerticalTabsRowDropOverlay: View {
    @ObservedObject var drag: VerticalTabsDragState
    let row: VerticalTabs.RowID
    let cornerRadius: CGFloat
    let rowGap: CGFloat

    var body: some View {
        ZStack {
            switch drag.drop?.mark {
            case let .line(id, after)? where id == row:
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 2)
                    // Into the row's half of the gap, inside its own drop target.
                    .offset(y: (after ? 1 : -1) * rowGap / 2)
                    .frame(maxHeight: .infinity, alignment: after ? .bottom : .top)
            case .makeGroup(let id)? where id == row:
                let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                shape.fill(Color.accentColor.opacity(0.12))
                shape.strokeBorder(Color.accentColor, lineWidth: 1.5)
            default:
                EmptyView()
            }
        }
        .allowsHitTesting(false)
    }
}

/// A group card's (or pill's) drop marks: brighter when a drop lands in
/// it, or a line just outside it.
struct VerticalTabsGroupDropOverlay: View {
    @ObservedObject var drag: VerticalTabsDragState
    let group: UUID
    let tint: Color
    let gap: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: VerticalTabsGroupStyle.cornerRadius, style: .continuous)
        ZStack {
            if drag.drop?.group == group {
                shape.fill(tint.opacity(0.07))
                shape.strokeBorder(tint.opacity(0.75), lineWidth: 1.5)
            }
            if case let .groupEdge(id, after)? = drag.drop?.mark, id == group {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 2)
                    .offset(y: (after ? 1 : -1) * (gap / 4 + 1))
                    .frame(maxHeight: .infinity, alignment: after ? .bottom : .top)
            }
        }
        .allowsHitTesting(false)
    }
}

/// A project header lit: a tab drops at the top of its project.
struct VerticalTabsProjectHeaderDropOverlay: View {
    @ObservedObject var drag: VerticalTabsDragState
    let project: String

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(Color.accentColor.opacity(drag.drop?.mark == .project(project) ? 0.16 : 0))
            .allowsHitTesting(false)
    }
}

/// Where a dragged project or group would land around a project section.
struct VerticalTabsProjectEdgeDropOverlay: View {
    @ObservedObject var drag: VerticalTabsDragState
    let project: String

    var body: some View {
        ZStack {
            if case let .projectEdge(id, after)? = drag.drop?.mark, id == project {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 2)
                    .offset(y: after ? 1 : -1)
                    .frame(maxHeight: .infinity, alignment: after ? .bottom : .top)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The line above Open's tail drop area.
struct VerticalTabsTailDropOverlay: View {
    @ObservedObject var drag: VerticalTabsDragState

    var body: some View {
        ZStack {
            if drag.drop?.mark == .tail {
                Capsule().fill(Color.accentColor).frame(height: 2)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .allowsHitTesting(false)
    }
}

/// A section header's drop line.
struct VerticalTabsSectionDropOverlay: View {
    @ObservedObject var drag: VerticalTabsDragState
    let pinned: Bool

    var body: some View {
        ZStack {
            if drag.drop?.mark == .section(pinned: pinned) {
                Capsule().fill(Color.accentColor).frame(height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .allowsHitTesting(false)
    }
}

/// With Pinned empty, a drag gets a Pin chip to drop on, at any scroll
/// offset. Only a tab or group can pin; a project header can't.
struct VerticalTabsPinDropBanner: View {
    @ObservedObject var drag: VerticalTabsDragState
    let store: VerticalTabsStore
    let fontSize: CGFloat

    var body: some View {
        if drag.isDragging, drag.draggingProjectID == nil {
            let active = drag.drop?.mark == .section(pinned: true)
            Label("Pin", systemImage: "pin.fill")
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(active ? Color.white : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(active ? Color.accentColor : Color.primary.opacity(0.1)))
                .fixedSize()
                .modifier(VerticalTabsDropTarget(target: .section(pinned: true), store: store))
                .help("Drop to pin")
                .padding(.top, 4)
        }
    }
}
