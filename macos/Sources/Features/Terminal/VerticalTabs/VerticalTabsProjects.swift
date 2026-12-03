import Foundation

/// Group by Project (`vertical-tabs-group-by-project`): the Open rows drawn
/// under collapsible project headers. It's a projection only: the native tab
/// order and manual tab groups stay as they were, so turning it off brings
/// them back.
extension VerticalTabs {
    /// One project's header and rows.
    struct ProjectSection: Equatable, Identifiable {
        /// `ProjectIdentity.id`; empty for Other.
        let id: String
        /// Unique in the window: colliding names show their `~` path.
        var label: String
        var icon: ProjectIcon?
        var isCollapsed: Bool
        /// Its rows, each split under its own project: in the manual
        /// (native) tab order, then split tree order.
        var panes: [Pane]

        /// The tabs with a row here, in order.
        var tabIDs: [ObjectIdentifier] { uniqued(panes.map(\.tabID)) }
    }

    struct ProjectProjection: Equatable {
        var sections: [ProjectSection] = []
        /// Every Open tab in sidebar order, collapsed projects' included:
        /// where each tab's first split sits (it carries `Cmd+N`).
        var visualOpen: [Tab] = []
        /// Tabs whose every row is in a collapsed project.
        var hidden: Set<ObjectIdentifier> = []
    }

    /// Whole-tab rows keyed by tab.
    static func projectSections(
        open: [Tab], identities: [ObjectIdentifier: ProjectIdentity], order: [String],
        collapsed: Set<String>, home: String = NSHomeDirectory()
    ) -> ProjectProjection {
        let byRow = Dictionary(identities.map { (RowID.tab($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        return projectSections(open: open, rowIdentities: byRow, order: order, collapsed: collapsed, home: home)
    }

    /// Buckets Open tabs' rows by project, keeping their relative order. A
    /// split tab's rows can land under different projects. Projects listed
    /// in `order` come first, in that order; the rest follow in
    /// first-appearance order, Other last.
    static func projectSections(
        open: [Tab], rowIdentities identities: [RowID: ProjectIdentity], order: [String],
        collapsed: Set<String>, home: String = NSHomeDirectory()
    ) -> ProjectProjection {
        var buckets: [String: ProjectSection] = [:]
        var appearance: [String] = []
        for pane in open.flatMap(\.shownPanes) {
            let identity = identities[pane.id] ?? .other
            if buckets[identity.id] == nil {
                appearance.append(identity.id)
                buckets[identity.id] = ProjectSection(
                    id: identity.id, label: identity.label, icon: identity.icon,
                    isCollapsed: collapsed.contains(identity.id), panes: [])
            }
            buckets[identity.id]?.panes.append(pane)
        }
        let listed = order.filter { buckets[$0] != nil }
        let listedSet = Set(listed)
        let unlisted = appearance.filter { !listedSet.contains($0) && !$0.isEmpty }
        let other = appearance.contains("") && !listedSet.contains("") ? [""] : []
        var sections = (listed + unlisted + other).compactMap { buckets[$0] }

        // Two projects with one name (two `src` checkouts) show their paths.
        let counts = Dictionary(sections.map { ($0.label, 1) }, uniquingKeysWith: +)
        for index in sections.indices where counts[sections[index].label, default: 0] > 1 && !sections[index].id.isEmpty {
            sections[index].label = abbreviatedPath(sections[index].id, home: home) ?? sections[index].id
        }

        var result = ProjectProjection(sections: sections)
        let rows = sections.flatMap(\.panes)
        let byID = Dictionary(open.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // A tab goes where its first split is; a tab without one where it first shows.
        let primaries = uniqued(rows.filter(\.isPrimaryPane).map(\.tabID))
        result.visualOpen = uniqued(primaries + rows.map(\.tabID)).compactMap { byID[$0] }
        let shown = Set(sections.filter { !$0.isCollapsed }.flatMap(\.tabIDs))
        result.hidden = Set(open.map(\.id)).subtracting(shown)
        return result
    }

    /// `order` with `dragged` moved before or after `target`. Projects not in
    /// `order` yet take their place from `visible` (the sidebar's order), and
    /// saved projects not shown in this window keep their slots.
    static func movingProject(
        _ dragged: String, to target: String, after: Bool, order: [String], visible: [String]
    ) -> [String]? {
        guard dragged != target, visible.contains(dragged), visible.contains(target) else { return nil }
        let explicit = explicitProjectOrder(order, visible: visible)
        var result = explicit
        result.removeAll { $0 == dragged }
        guard let index = result.firstIndex(of: target) else { return nil }
        result.insert(dragged, at: after ? index + 1 : index)
        // A drop that leaves this window's headers as they were changes
        // nothing (and mustn't reshuffle another window's).
        let visibleSet = Set(visible)
        return result == explicit || result.filter(visibleSet.contains) == visible ? nil : result
    }

    /// `order` with every `visible` project listed, in the sidebar's order,
    /// so later tab moves can't reshuffle headers (unlisted projects follow
    /// tab order). Saved projects not shown here keep their slots.
    static func explicitProjectOrder(_ order: [String], visible: [String]) -> [String] {
        // Listed projects already show in `order`'s order; the unlisted ones
        // follow them, so they go after the last listed one shown, and every
        // saved entry keeps its slot (other windows' order survives).
        let listed = Set(order)
        let unlisted = visible.filter { !listed.contains($0) }
        guard !unlisted.isEmpty else { return order }
        let visibleSet = Set(visible)
        var result = order
        let insertAt = (order.lastIndex(where: visibleSet.contains) ?? order.count - 1) + 1
        result.insert(contentsOf: unlisted, at: insertAt)
        return result
    }

    /// Where `move_tab` by `amount` takes `id` among `rows` (its own project's
    /// or Pinned's), clamped to that list; nil when it can't move.
    static func moveTarget(_ id: ObjectIdentifier, by amount: Int, in rows: [ObjectIdentifier])
        -> (target: ObjectIdentifier, after: Bool)? {
        guard amount != 0, let index = rows.firstIndex(of: id) else { return nil }
        let destination = min(max(index + amount, 0), rows.count - 1)
        guard destination != index else { return nil }
        return (rows[destination], amount > 0)
    }
}

extension VerticalTabs.Arrangement {
    /// Moves `id` next to `target`, an Open tab, in tab order without
    /// touching any Open tab's group (Group by Project doesn't draw them). A
    /// pinned `id` unpins, leaving its pinned group.
    func reordering(_ id: ID, to target: ID, after: Bool) -> Self? {
        guard id != target, contains(id), unpinned.contains(target) else { return nil }
        var result = self
        if isPinned(id) {
            result.groupOf[id] = nil
            result.pinned.removeAll { $0 == id }
        } else {
            result.unpinned.removeAll { $0 == id }
        }
        guard let index = result.unpinned.firstIndex(of: target) else { return nil }
        result.unpinned.insert(id, at: after ? index + 1 : index)
        return result == self ? nil : result
    }
}
