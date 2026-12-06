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
        /// Rows adopted from another project (an `OpenPlacement.project`
        /// override): they keep their own project's icon.
        var guests: Set<RowID> = []

        /// The tabs with a row here, in order.
        var tabIDs: [ObjectIdentifier] { uniqued(panes.map(\.tabID)) }

        /// Its own rows: not adopted from elsewhere.
        var nativePanes: [Pane] { panes.filter { !guests.contains($0.id) } }
    }

    /// Where a loose Open tab shows under Group by Project, overriding the
    /// projects its splits are detected in (their shells are untouched).
    /// Stored by the tab's pin key; no entry means each split goes to its
    /// detected project.
    enum OpenPlacement: Equatable, Codable {
        /// A row of its own at Open's top level, between projects and
        /// groups (keyed `tab:<pin key>` in `projectOrder`).
        case standalone
        /// The whole tab in this project's folder (`ProjectIdentity.id`,
        /// empty for Other).
        case project(String)
    }

    /// One thing in Open under Group by Project: a project's section, a
    /// manual group's card, or a standalone tab. They share one saved order
    /// (`projectOrder`).
    enum OpenSectionItem: Equatable, Identifiable {
        case project(ProjectSection)
        /// A manual group and its tabs, in order.
        case group(UUID, tabIDs: [ObjectIdentifier])
        /// A standalone tab (`OpenPlacement.standalone`) and its key.
        case tab(ObjectIdentifier, orderKey: String)

        /// Its key in `projectOrder`.
        var key: String {
            switch self {
            case .project(let section): return section.id
            case .group(let id, _): return VerticalTabs.openSectionKey(group: id)
            case .tab(_, let key): return key
            }
        }

        var id: String { key }
    }

    /// Where an Open item goes in `projectOrder`, relative to what this
    /// window shows.
    enum OpenDestination: Equatable {
        case top, tail
        case before(String), after(String)
        /// Into that item's slot, which it leaves (a new group made from a
        /// standalone tab).
        case replacing(String)
    }

    /// A manual group's key in `projectOrder`, beside the project paths.
    static func openSectionKey(group: UUID) -> String { "group:" + group.uuidString }

    /// A standalone tab's key in `projectOrder`.
    static func openSectionKey(tab pinKey: String) -> String { "tab:" + pinKey }

    static func groupID(fromOpenSectionKey key: String) -> UUID? {
        guard key.hasPrefix("group:") else { return nil }
        return UUID(uuidString: String(key.dropFirst("group:".count)))
    }

    /// The pin key of a standalone tab's `tab:` key.
    static func tabKey(fromOpenSectionKey key: String) -> String? {
        key.hasPrefix("tab:") ? String(key.dropFirst("tab:".count)) : nil
    }

    /// Groups and standalone tabs never placed lead Open; projects follow.
    static func isLeadingOpenKey(_ key: String) -> Bool {
        groupID(fromOpenSectionKey: key) != nil || tabKey(fromOpenSectionKey: key) != nil
    }

    /// `order` without keys of groups that no longer exist.
    static func pruningGroupKeys(_ order: [String], groups: Set<UUID>) -> [String] {
        order.filter { key in groupID(fromOpenSectionKey: key).map(groups.contains) ?? true }
    }

    /// `order` without keys of groups that no longer exist or tabs no
    /// longer standalone.
    static func pruningOpenKeys(
        _ order: [String], groups: Set<UUID>, placements: [String: OpenPlacement]
    ) -> [String] {
        pruningGroupKeys(order, groups: groups).filter { key in
            tabKey(fromOpenSectionKey: key).map { placements[$0] == .standalone } ?? true
        }
    }

    /// A project known only by its saved ID (an adopted tab's folder with
    /// none of its own tabs): named for its folder, never re-detected (the
    /// config or checkout may have changed since).
    static func savedProjectIdentity(
        _ id: String, icon: ProjectIcon? = nil, home: String = NSHomeDirectory()
    ) -> ProjectIdentity {
        guard !id.isEmpty else { return .other }
        return ProjectIdentity(id: id, label: folderName(forPath: id, home: home) ?? abbreviatedPath(id, home: home) ?? id,
                               icon: icon)
    }

    struct ProjectProjection: Equatable {
        var items: [OpenSectionItem] = []
        /// Every Open tab in sidebar order, collapsed projects' and groups'
        /// included: where each tab's first split sits (it carries `Cmd+N`).
        var visualOpen: [Tab] = []
        /// Loose tabs whose every row is in a collapsed project. (Collapsed
        /// groups hide their tabs too; the host adds those.)
        var hidden: Set<ObjectIdentifier> = []
        /// The project section each loose row is drawn in (after placements).
        var projectOfRow: [RowID: String] = [:]
        /// Each standalone tab's `tab:` key.
        var standaloneKeys: [ObjectIdentifier: String] = [:]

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
    /// that group's card, keeping their order; a standalone tab
    /// (`placements`) is an item of its own; every other tab's rows go to
    /// their projects (an adopted tab's all to its placement's), keeping
    /// their relative order (a split tab's rows can land under different
    /// projects).
    ///
    /// Items listed in `order` show in that order; manual groups and
    /// standalone tabs not listed go first and projects not listed after
    /// the listed ones (both in first-appearance order), Other last.
    ///
    /// - Parameters:
    ///   - placementKeys: each tab's pin key, which `placements` is keyed by.
    ///   - savedIdentity: a project only guests are in, from its saved ID.
    static func openProjection(
        open: [Tab], rowIdentities identities: [RowID: ProjectIdentity], groupOf: [ObjectIdentifier: UUID],
        placements: [String: OpenPlacement] = [:], placementKeys: [ObjectIdentifier: String] = [:],
        savedIdentity: (String) -> ProjectIdentity = { savedProjectIdentity($0) },
        order: [String], collapsed: Set<String>, home: String = NSHomeDirectory()
    ) -> ProjectProjection {
        var result = ProjectProjection()
        var buckets: [String: ProjectSection] = [:]
        var groupTabs: [UUID: [ObjectIdentifier]] = [:]
        var appearance: [String] = []
        // Natives name a project first; a project of only guests goes by its saved ID.
        var known: [String: ProjectIdentity] = [:]
        for identity in identities.values where known[identity.id] == nil { known[identity.id] = identity }
        for tab in open {
            if let group = groupOf[tab.id] {
                if groupTabs[group] == nil { appearance.append(openSectionKey(group: group)) }
                groupTabs[group, default: []].append(tab.id)
                continue
            }
            let placement = placementKeys[tab.id].flatMap { placements[$0] }
            if placement == .standalone, let key = placementKeys[tab.id] {
                let orderKey = openSectionKey(tab: key)
                result.standaloneKeys[tab.id] = orderKey
                appearance.append(orderKey)
                continue
            }
            for pane in tab.shownPanes {
                let detected = identities[pane.id] ?? .other
                var identity = detected
                if case .project(let host) = placement, host != detected.id {
                    identity = known[host] ?? savedIdentity(host)
                }
                if buckets[identity.id] == nil {
                    appearance.append(identity.id)
                    buckets[identity.id] = ProjectSection(
                        id: identity.id, label: identity.label, icon: identity.icon,
                        isCollapsed: collapsed.contains(identity.id), panes: [])
                }
                buckets[identity.id]?.panes.append(pane)
                if identity.id != detected.id { buckets[identity.id]?.guests.insert(pane.id) }
                result.projectOfRow[pane.id] = identity.id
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
        let leading = unlisted.filter(isLeadingOpenKey)
        let projectsAfter = unlisted.filter { !isLeadingOpenKey($0) && !$0.isEmpty }
        let other = unlisted.contains("") ? [""] : []
        let standalone = Dictionary(result.standaloneKeys.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        result.items = (leading + VerticalTabs.uniqued(listed) + projectsAfter + other).compactMap { key in
            if let group = groupID(fromOpenSectionKey: key) {
                return groupTabs[group].map { .group(group, tabIDs: $0) }
            }
            if let tab = standalone[key] { return .tab(tab, orderKey: key) }
            return buckets[key].map { .project($0) }
        }

        let byID = Dictionary(open.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let rows: [Pane] = result.items.flatMap { item -> [Pane] in
            switch item {
            case .project(let section): return section.panes
            case .group(_, let tabIDs): return tabIDs.compactMap { byID[$0] }.flatMap(\.shownPanes)
            case .tab(let id, _): return byID[id]?.shownPanes ?? []
            }
        }
        // A tab goes where its first split is; a tab without one where it first shows.
        let primaries = uniqued(rows.filter(\.isPrimaryPane).map(\.tabID))
        result.visualOpen = uniqued(primaries + rows.map(\.tabID)).compactMap { byID[$0] }
        let shown = Set(result.sections.filter { !$0.isCollapsed }.flatMap(\.tabIDs))
            .union(result.standaloneKeys.keys)
        let loose = open.map(\.id).filter { groupOf[$0] == nil }
        result.hidden = Set(loose).subtracting(shown)
        return result
    }

    /// `order` with `dragged` (a project, `group:` or `tab:` key) moved
    /// before or after `target`, or to the top of Open when `target` is nil
    /// (its tail with `after`), given `visible` (the sidebar's order).
    /// Untouched items keep their places (see `explicitOpenOrder`); a saved
    /// item trades slots with this window's others, a never-saved one goes
    /// next to its target, and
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
            index = after ? shown.count : 0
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
            at = after
                ? (result.lastIndex(where: visibleSet.contains).map { $0 + 1 } ?? result.count)
                : (result.firstIndex(where: visibleSet.contains) ?? 0)
        }
        result.insert(dragged, at: at)
        return result
    }

    /// `order` with every `visible` item listed, in the sidebar's order, so
    /// later tab moves can't reshuffle them. Unlisted groups (and standalone
    /// tabs) show first, so
    /// they go before the first listed item shown; unlisted projects show
    /// after the listed ones, so they go after the last. Saved items not
    /// shown here keep their slots (other windows' order survives).
    static func explicitOpenOrder(_ order: [String], visible: [String]) -> [String] {
        let listed = Set(order)
        let unlisted = visible.filter { !listed.contains($0) }
        guard !unlisted.isEmpty else { return order }
        let visibleSet = Set(visible)
        var result = order
        let projects = unlisted.filter { !isLeadingOpenKey($0) }
        if !projects.isEmpty {
            let insertAt = (order.lastIndex(where: visibleSet.contains) ?? order.count - 1) + 1
            result.insert(contentsOf: projects, at: insertAt)
        }
        let groups = unlisted.filter(isLeadingOpenKey)
        if !groups.isEmpty {
            let insertAt = result.firstIndex(where: visibleSet.contains) ?? result.count
            result.insert(contentsOf: groups, at: insertAt)
        }
        return result
    }

    /// `order` with `key` placed at `destination`, from `visible` (the
    /// sidebar's order before the change; `key` may be new to it, like a
    /// tab just floated out of a project or a group just made). Every other
    /// visible item is listed where it shows, so the change can't reshuffle
    /// them; saved items trade the slots they hold, so keys hidden here
    /// (another window's, a group pinned for now) keep their place; and an
    /// unsaved `key` goes next to its neighbors, taking no slot. A
    /// `.replacing` key gives `key` its saved slot. Nil when an anchor isn't
    /// shown.
    static func placingOpenItem(
        _ key: String, at destination: OpenDestination, order: [String], visible: [String]
    ) -> [String]? {
        var order = order
        var shown = visible.filter { $0 != key }
        switch destination {
        case .top: shown.insert(key, at: 0)
        case .tail: shown.append(key)
        case .before(let anchor), .after(let anchor):
            guard let index = shown.firstIndex(of: anchor) else { return nil }
            shown.insert(key, at: destination == .after(anchor) ? index + 1 : index)
        case .replacing(let old):
            guard let index = shown.firstIndex(of: old) else { return nil }
            shown[index] = key
            if order.contains(old) {
                order.removeAll { $0 == key }
                order = order.map { $0 == old ? key : $0 }
            }
        }
        // Everything else shown is saved where it is.
        order = explicitOpenOrder(order, visible: shown.filter { $0 != key })
        let listed = Set(order)
        let moving = Set(shown).intersection(listed)
        var saved = shown.filter(moving.contains).makeIterator()
        var result = order.map { moving.contains($0) ? saved.next()! : $0 }
        guard !listed.contains(key), let position = shown.firstIndex(of: key) else { return result }
        if position > 0, let before = result.firstIndex(of: shown[position - 1]) {
            result.insert(key, at: before + 1)
        } else if let next = shown[(position + 1)...].lazy.compactMap({ result.firstIndex(of: $0) }).first {
            result.insert(key, at: next)
        } else {
            result.append(key)
        }
        return result
    }

    // MARK: Placements

    /// Placements whose tab lost the split they're keyed by (closed, or
    /// moved to another tab): re-key each to the split the tab now goes by,
    /// as pins do.
    static func placementRekeys(tabs: [Tab], placements: [String: OpenPlacement]) -> [(old: String, new: String)] {
        tabs.compactMap { tab in
            guard let claimed = tab.claimedPlacementKey, placements[claimed] != nil,
                  !tab.surfaceIDs.contains(claimed), let replacement = tab.pinKey,
                  placements[replacement] == nil else { return nil }
            return (claimed, replacement)
        }
    }

    /// The placement key each tab goes by: the one it claimed, else any of
    /// its splits with a placement; each key goes to one tab.
    static func placementClaims(tabs: [Tab], placements: [String: OpenPlacement]) -> [ObjectIdentifier: String] {
        var used = Set<String>()
        var claims: [ObjectIdentifier: String] = [:]
        // Claims first, so a split that left still can't take its old tab's key.
        for tab in tabs {
            guard let claimed = tab.claimedPlacementKey, placements[claimed] != nil,
                  tab.surfaceIDs.contains(claimed), used.insert(claimed).inserted else { continue }
            claims[tab.id] = claimed
        }
        for tab in tabs where claims[tab.id] == nil {
            guard let key = tab.surfaceIDs.first(where: { placements[$0] != nil && !used.contains($0) }) else { continue }
            used.insert(key)
            claims[tab.id] = key
        }
        return claims
    }

    /// Return to…'s title for a placed tab whose splits are detected in
    /// `detected` (by `ProjectIdentity.id`); nil when it's adopted by the
    /// one project they're all in anyway.
    static func returnTitle(placement: OpenPlacement, detected: [String], labels: [String: String]) -> String? {
        let projects = uniqued(detected)
        if case .project(let host) = placement, projects == [host] { return nil }
        guard projects.count == 1 else { return "Return to Detected Projects" }
        return "Return to \(labels[projects[0]] ?? ProjectIdentity.other.label)"
    }

    /// Where `move_tab` by `amount` takes standalone Open item `key` among
    /// Open's `keys`: past the next item, stopping at Open's ends.
    static func openMoveTarget(_ key: String, by amount: Int, in keys: [String]) -> (target: String, after: Bool)? {
        guard amount != 0, let index = keys.firstIndex(of: key) else { return nil }
        let destination = min(max(index + amount, 0), keys.count - 1)
        guard destination != index else { return nil }
        return (keys[destination], amount > 0)
    }

    /// Where a tab drag is over a project header's drop area.
    enum ProjectHeaderZone: Equatable {
        /// The header's own gap above its divider: before the project.
        case before
        /// The header itself: into the project, at its top.
        case header
        /// A collapsed header's bottom edge: after the project.
        case after
    }

    /// The zone at `y` (from the top) of a project header `height` tall
    /// whose top `gap` sits above its divider (at least a thin strip, so
    /// it's always reachable).
    static func projectHeaderZone(y: Double, height: Double, gap: Double, collapsed: Bool) -> ProjectHeaderZone {
        let strip = max(gap, thinGapStrip + 2)
        guard height > strip else { return .header }
        if y < strip { return .before }
        if collapsed, y > height - max(strip, (height - strip) * 0.3) { return .after }
        return .header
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
