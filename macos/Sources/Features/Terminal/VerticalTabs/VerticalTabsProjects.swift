import Foundation

/// Group by Project (`vertical-tabs-group-by-project`): Open's loose tabs
/// drawn under collapsible project headers, between Open's manual groups
/// (drawn as cards, whatever projects their tabs are in). It's a projection
/// only: the native tab order and manual tab groups stay as they were, so
/// turning it off brings them back.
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

    /// One thing in Open under Group by Project: a project's section, or a
    /// manual group's card. They share one saved order (`projectOrder`).
    enum OpenSectionItem: Equatable, Identifiable {
        case project(ProjectSection)
        /// A manual group and its tabs, in order.
        case group(UUID, tabIDs: [ObjectIdentifier])

        /// Its key in `projectOrder`.
        var key: String {
            switch self {
            case .project(let section): return section.id
            case .group(let id, _): return VerticalTabs.openSectionKey(group: id)
            }
        }

        var id: String { key }
    }

    /// A manual group's key in `projectOrder`, beside the project paths.
    static func openSectionKey(group: UUID) -> String { "group:" + group.uuidString }

    static func groupID(fromOpenSectionKey key: String) -> UUID? {
        guard key.hasPrefix("group:") else { return nil }
        return UUID(uuidString: String(key.dropFirst("group:".count)))
    }

    /// `order` without keys of groups that no longer exist.
    static func pruningGroupKeys(_ order: [String], groups: Set<UUID>) -> [String] {
        order.filter { key in groupID(fromOpenSectionKey: key).map(groups.contains) ?? true }
    }

    struct ProjectProjection: Equatable {
        var items: [OpenSectionItem] = []
        /// Every Open tab in sidebar order, collapsed projects' and groups'
        /// included: where each tab's first split sits (it carries `Cmd+N`).
        var visualOpen: [Tab] = []
        /// Loose tabs whose every row is in a collapsed project. (Collapsed
        /// groups hide their tabs too; the host adds those.)
        var hidden: Set<ObjectIdentifier> = []

        var sections: [ProjectSection] {
            items.compactMap { if case .project(let section) = $0 { section } else { nil } }
        }

        var keys: [String] { items.map(\.key) }
    }

    /// Whole-tab rows keyed by tab.
    static func projectSections(
        open: [Tab], identities: [ObjectIdentifier: ProjectIdentity], order: [String],
        collapsed: Set<String>, home: String = NSHomeDirectory()
    ) -> ProjectProjection {
        let byRow = Dictionary(identities.map { (RowID.tab($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        return projectSections(open: open, rowIdentities: byRow, order: order, collapsed: collapsed, home: home)
    }

    /// `openProjection` with no manual groups in Open.
    static func projectSections(
        open: [Tab], rowIdentities identities: [RowID: ProjectIdentity], order: [String],
        collapsed: Set<String>, home: String = NSHomeDirectory()
    ) -> ProjectProjection {
        openProjection(open: open, rowIdentities: identities, groupOf: [:], order: order, collapsed: collapsed,
                       home: home)
    }

    /// Open under Group by Project. Tabs in a manual group (`groupOf`) make
    /// that group's card, keeping their order; every other tab's rows go to
    /// their projects, keeping their relative order (a split tab's rows can
    /// land under different projects).
    ///
    /// Items listed in `order` show in that order; manual groups not listed
    /// go first and projects not listed after the listed ones (both in
    /// first-appearance order), Other last.
    static func openProjection(
        open: [Tab], rowIdentities identities: [RowID: ProjectIdentity], groupOf: [ObjectIdentifier: UUID],
        order: [String], collapsed: Set<String>, home: String = NSHomeDirectory()
    ) -> ProjectProjection {
        var buckets: [String: ProjectSection] = [:]
        var groupTabs: [UUID: [ObjectIdentifier]] = [:]
        var appearance: [String] = []
        for tab in open {
            if let group = groupOf[tab.id] {
                if groupTabs[group] == nil { appearance.append(openSectionKey(group: group)) }
                groupTabs[group, default: []].append(tab.id)
                continue
            }
            for pane in tab.shownPanes {
                let identity = identities[pane.id] ?? .other
                if buckets[identity.id] == nil {
                    appearance.append(identity.id)
                    buckets[identity.id] = ProjectSection(
                        id: identity.id, label: identity.label, icon: identity.icon,
                        isCollapsed: collapsed.contains(identity.id), panes: [])
                }
                buckets[identity.id]?.panes.append(pane)
            }
        }
        // Two projects with one name (two `src` checkouts) show their paths.
        let counts = Dictionary(buckets.values.map { ($0.label, 1) }, uniquingKeysWith: +)
        for (key, section) in buckets where counts[section.label, default: 0] > 1 && !key.isEmpty {
            buckets[key]?.label = abbreviatedPath(key, home: home) ?? key
        }

        let present = Set(appearance)
        let listed = order.filter(present.contains)
        let listedSet = Set(listed)
        let unlisted = appearance.filter { !listedSet.contains($0) }
        let groupsFirst = unlisted.filter { groupID(fromOpenSectionKey: $0) != nil }
        let projectsAfter = unlisted.filter { groupID(fromOpenSectionKey: $0) == nil && !$0.isEmpty }
        let other = unlisted.contains("") ? [""] : []
        var result = ProjectProjection()
        result.items = (groupsFirst + VerticalTabs.uniqued(listed) + projectsAfter + other).compactMap { key in
            if let group = groupID(fromOpenSectionKey: key) {
                return groupTabs[group].map { .group(group, tabIDs: $0) }
            }
            return buckets[key].map { .project($0) }
        }

        let byID = Dictionary(open.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let rows: [Pane] = result.items.flatMap { item -> [Pane] in
            switch item {
            case .project(let section): return section.panes
            case .group(_, let tabIDs): return tabIDs.compactMap { byID[$0] }.flatMap(\.shownPanes)
            }
        }
        // A tab goes where its first split is; a tab without one where it first shows.
        let primaries = uniqued(rows.filter(\.isPrimaryPane).map(\.tabID))
        result.visualOpen = uniqued(primaries + rows.map(\.tabID)).compactMap { byID[$0] }
        let shown = Set(result.sections.filter { !$0.isCollapsed }.flatMap(\.tabIDs))
        let loose = open.map(\.id).filter { groupOf[$0] == nil }
        result.hidden = Set(loose).subtracting(shown)
        return result
    }

    /// `order` with `dragged` (a project or `group:` key) moved before or
    /// after `target`, or to the top of Open when `target` is nil, given
    /// `visible` (the sidebar's order). Untouched items keep their places
    /// (see `explicitOpenOrder`); a saved item trades slots with this
    /// window's others, a never-saved one goes next to its target, and
    /// items not shown in this window stay where they are.
    /// Nil when this window's order wouldn't change.
    static func movingOpenItem(
        _ dragged: String, to target: String?, after: Bool, order: [String], visible: [String]
    ) -> [String]? {
        guard dragged != target, visible.contains(dragged), target.map(visible.contains) ?? true else { return nil }
        let visibleSet = Set(visible)
        // This window's items in their new order.
        var shown = visible
        shown.removeAll { $0 == dragged }
        let index: Int
        if let target {
            guard let at = shown.firstIndex(of: target) else { return nil }
            index = after ? at + 1 : at
        } else {
            index = 0
        }
        shown.insert(dragged, at: index)
        guard shown != visible else { return nil }
        // Every untouched item gets a place first (unsaved ones where they
        // show), so the move can't carry one across another.
        let base = explicitOpenOrder(order, visible: visible)
        if order.contains(dragged) {
            // A saved item trades slots with this window's others, so keys
            // hidden here (another window's, or a group pinned for now)
            // keep their place between them.
            var next = shown.makeIterator()
            return base.map { visibleSet.contains($0) ? next.next()! : $0 }
        }
        // A new one takes no slot: it goes next to its target.
        var result = base.filter { $0 != dragged }
        let at: Int
        if let target, let index = result.firstIndex(of: target) {
            at = after ? index + 1 : index
        } else {
            at = result.firstIndex(where: visibleSet.contains) ?? 0
        }
        result.insert(dragged, at: at)
        return result
    }

    /// `order` with every `visible` item listed, in the sidebar's order, so
    /// later tab moves can't reshuffle them. Unlisted groups show first, so
    /// they go before the first listed item shown; unlisted projects show
    /// after the listed ones, so they go after the last. Saved items not
    /// shown here keep their slots (other windows' order survives).
    static func explicitOpenOrder(_ order: [String], visible: [String]) -> [String] {
        let listed = Set(order)
        let unlisted = visible.filter { !listed.contains($0) }
        guard !unlisted.isEmpty else { return order }
        let visibleSet = Set(visible)
        var result = order
        let projects = unlisted.filter { groupID(fromOpenSectionKey: $0) == nil }
        if !projects.isEmpty {
            let insertAt = (order.lastIndex(where: visibleSet.contains) ?? order.count - 1) + 1
            result.insert(contentsOf: projects, at: insertAt)
        }
        let groups = unlisted.filter { groupID(fromOpenSectionKey: $0) != nil }
        if !groups.isEmpty {
            let insertAt = result.firstIndex(where: visibleSet.contains) ?? result.count
            result.insert(contentsOf: groups, at: insertAt)
        }
        return result
    }

    /// Where `move_tab` by `amount` takes `id` among `rows` (its own
    /// project's, group's or Pinned's), clamped to that list; nil when it
    /// can't move.
    static func moveTarget(_ id: ObjectIdentifier, by amount: Int, in rows: [ObjectIdentifier])
        -> (target: ObjectIdentifier, after: Bool)? {
        guard amount != 0, let index = rows.firstIndex(of: id) else { return nil }
        let destination = min(max(index + amount, 0), rows.count - 1)
        guard destination != index else { return nil }
        return (rows[destination], amount > 0)
    }
}
