import Foundation

/// Tab groups: flat, contiguous runs of tabs drawn as one tinted card.
///
/// Invariants every operation here keeps, and `normalized` restores:
/// - A group's tabs are contiguous in the tab group's order, so a group
///   moves as one block.
/// - A group never mixes Pinned and Open tabs: Pinned rows always come
///   first in the native order, so a mixed group couldn't stay contiguous.
extension VerticalTabs {
    /// The curated tints, in auto-color order.
    enum GroupColor: String, CaseIterable, Codable, Equatable {
        case indigo, teal, amber, coral, sage, violet, sky, slate

        var title: String { rawValue.capitalized }

        /// The first color no group uses, else the least used (palette order
        /// breaks ties), so colors cycle deterministically past eight groups.
        static func next(after used: [GroupColor]) -> GroupColor {
            let counts = Dictionary(used.map { ($0, 1) }, uniquingKeysWith: +)
            return allCases.min { counts[$0, default: 0] < counts[$1, default: 0] } ?? .indigo
        }
    }

    struct Group: Equatable, Codable, Identifiable {
        var id = UUID()
        /// Empty: a headerless card.
        var name = ""
        /// The name follows the members' projects until the user names the group.
        var nameIsAuto = true
        var color: GroupColor = .indigo
        var isCollapsed = false
        /// One key (a surface UUID, like pins) per member tab, in order.
        /// Keys of tabs not restored yet stay, so a relaunch regroups them.
        var members: [String] = []
        /// When a member last matched a live tab; long-unseen groups expire.
        var lastSeen: Double = 0
    }

    // MARK: Naming

    /// A name for a group from its members' project or folder names: the
    /// shared name (`PopLab`, `PopLab` → `PopLab`), else their shared
    /// leading word (`Clarc-observer`, `Clarc-mobile` → `Clarc`), else empty
    /// for a headerless card. Short of that, a name most of them share
    /// (`PopLab`, `PopLab`, `scratch` → `PopLab`), so one stray tab doesn't
    /// erase a group's name. Home and root folders don't name anything.
    static func autoGroupName(_ names: [String?]) -> String {
        let names = names.compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "~" && $0 != "/" }
        guard let first = names.first else { return "" }
        if names.allSatisfy({ $0.lowercased() == first.lowercased() }) { return first }
        let shared = sharedPrefixName(names)
        if !shared.isEmpty { return shared }
        let counts = Dictionary(names.map { ($0.lowercased(), 1) }, uniquingKeysWith: +)
        if let (top, count) = counts.max(by: { $0.value < $1.value }), count * 2 > names.count {
            return names.first { $0.lowercased() == top } ?? ""
        }
        // Most names share a leading word (Clarc-observer, Clarc-mobile, scratch).
        let byWord = Dictionary(grouping: names) { firstWord($0).lowercased() }
        guard let most = byWord.values.max(by: { $0.count < $1.count }), most.count * 2 > names.count else {
            return ""
        }
        return sharedPrefixName(most)
    }

    /// A name up to its first word boundary.
    private static func firstWord(_ name: String) -> String {
        let chars = Array(name)
        let end = (1...chars.count).first { isWordBoundary(chars, at: $0) } ?? chars.count
        return String(chars.prefix(end))
    }

    /// The leading word every name shares, or empty.
    private static func sharedPrefixName(_ names: [String]) -> String {
        let lowered = names.map { Array($0.lowercased()) }
        var length = lowered.map(\.count).min() ?? 0
        for index in 0..<length where lowered.contains(where: { $0[index] != lowered[0][index] }) {
            length = index
            break
        }
        // Back off to a word boundary every name shares.
        let originals = names.map(Array.init)
        while length > 0 {
            let atBoundary = originals.allSatisfy { isWordBoundary($0, at: length) }
            if atBoundary { break }
            length -= 1
        }
        var prefix = String(originals[0].prefix(length))
        while let last = prefix.last, wordDelimiters.contains(last) { prefix.removeLast() }
        return prefix.count >= 2 ? prefix : ""
    }

    private static let wordDelimiters: Set<Character> = ["-", "_", ".", " "]

    /// Whether a word ends before `index`: the name ends, a delimiter
    /// follows, or camel case starts a new word (`PopLab|Web`).
    private static func isWordBoundary(_ name: [Character], at index: Int) -> Bool {
        guard index > 0 else { return false }
        if index >= name.count { return true }
        let before = name[index - 1], after = name[index]
        if wordDelimiters.contains(after) || wordDelimiters.contains(before) { return true }
        return before.isLowercase && after.isUppercase
    }

    // MARK: Dropping

    /// Where a dragged tab lands on a row.
    enum DropZone: Equatable {
        /// Before or after the row; inside its group, if it has one.
        case before, after
        /// Onto an ungrouped row: the two become a new group.
        case makeGroup
        /// Just outside the row's group, before or after the whole block.
        case beforeGroup, afterGroup
    }

    /// The zone at `y` (from the top) on a row `height` tall. Ungrouped rows
    /// reorder at their edges and group in the middle; the outer edges of a
    /// group's first and last rows drop outside the group.
    static func dropZone(
        y: Double, height: Double, grouped: Bool, firstInGroup: Bool = false, lastInGroup: Bool = false,
        canMakeGroup: Bool = true
    ) -> DropZone {
        guard height > 0 else { return .before }
        let fraction = min(max(y / height, 0), 1)
        if grouped {
            if firstInGroup, fraction < 0.22 { return .beforeGroup }
            if lastInGroup, fraction > 0.78 { return .afterGroup }
            return fraction < 0.5 ? .before : .after
        }
        if fraction < 0.28 { return .before }
        if fraction > 0.72 { return .after }
        guard canMakeGroup else { return fraction < 0.5 ? .before : .after }
        return .makeGroup
    }

    /// A group card as measured for drops (points from the top of its drop
    /// area, which includes the half gaps above and below it).
    struct CardLayout: Equatable {
        struct Span: Equatable {
            var top: Double
            var bottom: Double
        }

        var height: Double = 0
        /// Each outer half gap's height.
        var edge: Double = 0
        /// `vertical-tabs-group-gap`.
        var gap: Double = 12
        var isCollapsed = false
        /// The named header, if any.
        var header: Span?
        /// Member rows, top to bottom.
        var rows: [Span] = []
    }

    /// Where a drag is over a group card. Zones run strictly top to bottom
    /// (outside before, header, rows, outside after), so a drag moving one
    /// way never flips back to an earlier zone.
    enum CardZone: Equatable {
        /// Just outside the card: the gap above or below it, and with a gap
        /// under 12pt a thin strip of the card's own edge.
        case outside(after: Bool)
        /// The named header, and the padding above it.
        case header
        /// A member row (the padding above the first and below the last
        /// count as theirs); `fraction` down it.
        case row(Int, fraction: Double)
        /// A collapsed pill's middle.
        case join
    }

    /// The outer strip of a card's own edge that still drops outside it when
    /// the gap is too thin to aim at.
    static let thinGapStrip: Double = 4

    static func cardZone(y: Double, in layout: CardLayout) -> CardZone {
        let y = min(max(y, 0), layout.height)
        let top = layout.edge, bottom = layout.height - layout.edge
        if layout.isCollapsed {
            if y < top { return .outside(after: false) }
            if y > bottom { return .outside(after: true) }
            let fraction = bottom > top ? (y - top) / (bottom - top) : 0.5
            if fraction < 0.25 { return .outside(after: false) }
            if fraction > 0.75 { return .outside(after: true) }
            return .join
        }
        let strip = layout.gap < 12 ? thinGapStrip : 0
        if y < top + strip { return .outside(after: false) }
        if y > bottom - strip { return .outside(after: true) }
        if let header = layout.header, y < header.bottom { return .header }
        guard let last = layout.rows.indices.last else { return .join }
        let index = layout.rows.firstIndex { y < $0.bottom } ?? last
        let row = layout.rows[index]
        let height = row.bottom - row.top
        let fraction = height > 0 ? min(max((y - row.top) / height, 0), 1) : 0.5
        return .row(index, fraction: fraction)
    }

    // MARK: New tab directory

    /// Where a group's `+` opens its new tab, from its tabs' working
    /// directories (`pwds`, in display order; only directories that still
    /// exist count):
    /// 1. The directory most of them are in, if one leads outright.
    /// 2. Else, when every directory is in one git checkout, its root. A
    ///    checkout is the nearest folder with a `.git` entry (a worktree's is
    ///    a file), so separate worktrees or repos never meet above it.
    /// 3. Else the selected tab's directory, if it's one of the leaders,
    ///    else the last leader's.
    ///
    /// Nil when no directory exists: the new tab takes Ghostty's default.
    static func groupWorkingDirectory(
        pwds: [String?], selected: Int? = nil, home: String = NSHomeDirectory(),
        directoryExists: (String) -> Bool = isDirectory,
        hasGitEntry: (String) -> Bool = containsGitEntry,
        resolvingSymlinks resolve: (String) -> String = { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    ) -> String? {
        let dirs: [String?] = pwds.map { pwd in
            guard let pwd, !pwd.isEmpty else { return nil }
            let path = (URL(string: pwd).flatMap { $0.isFileURL ? $0 : nil } ?? URL(fileURLWithPath: pwd))
                .standardizedFileURL.path
            return directoryExists(path) ? path : nil
        }
        // Votes go by real path: a symlinked spelling is the same folder, and
        // finds its checkout.
        let real = dirs.map { $0.map(resolve) }
        let valid = real.compactMap { $0 }
        guard !valid.isEmpty else { return nil }
        /// The selected tab's spelling of a real path, else the last tab's.
        func spelling(_ path: String) -> String? {
            if let selected, real.indices.contains(selected), real[selected] == path { return dirs[selected] }
            return real.indices.last { real[$0] == path }.flatMap { dirs[$0] }
        }
        let counts = Dictionary(valid.map { ($0, 1) }, uniquingKeysWith: +)
        let top = counts.values.max() ?? 0
        let leaders = Set(counts.filter { $0.value == top }.keys)
        if leaders.count == 1, let leader = leaders.first { return spelling(leader) }

        let home = resolve(URL(fileURLWithPath: home).standardizedFileURL.path)
        let roots = Set(counts.keys.map { gitRoot(of: $0, home: home, hasGitEntry: hasGitEntry) })
        if roots.count == 1, let root = roots.first ?? nil, directoryExists(root) { return root }

        if let selected, real.indices.contains(selected), let path = real[selected], leaders.contains(path) {
            return dirs[selected]
        }
        return real.indices.last { real[$0].map(leaders.contains) ?? false }.flatMap { dirs[$0] }
    }

    /// The nearest folder at or above `path` with a `.git` file or folder,
    /// short of the home folder, any folder holding it, and `/` (a dotfiles
    /// repo doesn't join unrelated projects).
    static func gitRoot(of path: String, home: String, hasGitEntry: (String) -> Bool) -> String? {
        var dir = path
        while dir != home, !home.hasPrefix(dir + "/"), dir != "/", !dir.isEmpty {
            if hasGitEntry(dir) { return dir }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static func containsGitEntry(_ dir: String) -> Bool {
        FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent(".git"))
    }

    // MARK: Arrangement

    /// The order drags and group commands edit: Pinned (pin order), then
    /// every other tab in tab group order (Open), and each
    /// tab's group. The native tab order is `pinned + unpinned`.
    struct Arrangement: Equatable {
        typealias ID = ObjectIdentifier

        var pinned: [ID]
        var unpinned: [ID]
        var groupOf: [ID: UUID] = [:]

        var native: [ID] { pinned + unpinned }

        func contains(_ id: ID) -> Bool { pinned.contains(id) || unpinned.contains(id) }
        func isPinned(_ id: ID) -> Bool { pinned.contains(id) }

        /// A group's tabs, in order.
        func members(of group: UUID) -> [ID] {
            native.filter { groupOf[$0] == group }
        }

        /// Groups in sidebar order.
        var groupIDs: [UUID] {
            var seen = Set<UUID>()
            return native.compactMap { groupOf[$0] }.filter { seen.insert($0).inserted }
        }

        fileprivate mutating func remove(_ ids: [ID]) {
            let set = Set(ids)
            pinned.removeAll(where: set.contains)
            unpinned.removeAll(where: set.contains)
        }

        /// Inserts into the section holding `anchor`, at its index (+1 after).
        fileprivate mutating func insert(_ ids: [ID], at anchor: ID, after: Bool) {
            if let index = pinned.firstIndex(of: anchor) {
                pinned.insert(contentsOf: ids, at: index + (after ? 1 : 0))
            } else if let index = unpinned.firstIndex(of: anchor) {
                unpinned.insert(contentsOf: ids, at: index + (after ? 1 : 0))
            }
        }

        /// Restores both invariants after state from elsewhere (a restore, a
        /// pin made outside a group command): a group whose tabs straddle
        /// Pinned and Open keeps the section most of them are in (ties: the
        /// first tab's), and the rest leave it; each group then gathers at its
        /// first tab, the rest following in order.
        ///
        /// `previous`: the order before this change, if known. A loose tab
        /// that landed inside a group's run (Move Tab stepping across it) goes
        /// to the side it was heading for rather than back where it was.
        func normalized(previous: Arrangement? = nil) -> Arrangement {
            var result = self
            for group in groupIDs {
                let members = self.members(of: group)
                let pinnedCount = members.filter(pinned.contains).count
                guard pinnedCount > 0, pinnedCount < members.count else { continue }
                // Tabs that just arrived (back from another window, where the
                // group was pinned or unpinned without them) take the section
                // of the members already here.
                if let previous {
                    let stayed = members.filter(previous.contains)
                    let stayedPinned = Set(stayed.map(pinned.contains))
                    if stayedPinned.count == 1, let keepPinned = stayedPinned.first {
                        for id in members where !previous.contains(id) && pinned.contains(id) != keepPinned {
                            if keepPinned {
                                result.unpinned.removeAll { $0 == id }
                                result.pinned.append(id)
                            } else {
                                result.pinned.removeAll { $0 == id }
                                result.unpinned.insert(id, at: 0)
                            }
                        }
                        continue
                    }
                }
                let keepPinned = pinnedCount * 2 == members.count
                    ? pinned.contains(members[0]) : pinnedCount * 2 > members.count
                for id in members where pinned.contains(id) != keepPinned { result.groupOf[id] = nil }
            }
            let before = previous?.native
            /// Whether loose `id` came from after `group`'s tabs.
            func cameFromAfter(_ id: ID, _ group: UUID) -> Bool {
                guard let before, let at = before.firstIndex(of: id),
                      let last = before.lastIndex(where: { previous?.groupOf[$0] == group }) else { return false }
                return at > last
            }
            func gathered(_ list: [ID]) -> [ID] {
                var placed = Set<UUID>()
                var out: [ID] = []
                // Loose tabs caught inside a run wait to go after it.
                var after: [ID] = []
                var open: UUID?
                func close() {
                    out += after
                    after = []
                    open = nil
                }
                for (index, id) in list.enumerated() {
                    guard let group = result.groupOf[id] else {
                        // Inside the run of the group being placed?
                        if let open, list[(index + 1)...].contains(where: { result.groupOf[$0] == open }) {
                            if cameFromAfter(id, open) {
                                let start = out.firstIndex { result.groupOf[$0] == open } ?? out.count
                                out.insert(id, at: start)
                            } else {
                                after.append(id)
                            }
                            continue
                        }
                        close()
                        out.append(id)
                        continue
                    }
                    if open != group { close() }
                    guard placed.insert(group).inserted else { continue }
                    out += list.filter { result.groupOf[$0] == group }
                    open = group
                }
                close()
                return out
            }
            result.pinned = gathered(result.pinned)
            result.unpinned = gathered(result.unpinned)
            return result
        }

        /// Drops tab `id` on `target` in `zone`; nil when nothing would change.
        /// The tab takes the target's section (pinned or not) and, for
        /// `before`/`after`, the target's group. `makeGroup` puts both in
        /// `newGroup`.
        func movingTab(_ id: ID, to target: ID, zone: DropZone, newGroup: UUID = UUID()) -> Arrangement? {
            guard id != target, contains(id), contains(target) else { return nil }
            var result = self
            let targetGroup = groupOf[target]
            result.remove([id])
            result.groupOf[id] = nil
            switch zone {
            case .makeGroup:
                guard targetGroup == nil else { return nil }
                result.insert([id], at: target, after: true)
                result.groupOf[target] = newGroup
                result.groupOf[id] = newGroup
            case .before, .after:
                result.insert([id], at: target, after: zone == .after)
                result.groupOf[id] = targetGroup
            case .beforeGroup, .afterGroup:
                let block = targetGroup.map { result.members(of: $0) } ?? []
                let anchor = (zone == .beforeGroup ? block.first : block.last) ?? target
                result.insert([id], at: anchor, after: zone == .afterGroup)
            }
            return result == self ? nil : result
        }

        /// Moves a whole group before or after `target` (or, when `target` is
        /// in another group, that group's block), into `target`'s section.
        func movingGroup(_ group: UUID, to target: ID, after: Bool) -> Arrangement? {
            let members = self.members(of: group)
            guard !members.isEmpty, !members.contains(target), contains(target) else { return nil }
            var result = self
            result.remove(members)
            let block = groupOf[target].map { result.members(of: $0) } ?? [target]
            guard let anchor = after ? block.last : block.first else { return nil }
            result.insert(members, at: anchor, after: after)
            return result == self ? nil : result
        }

        /// Pins a group's tabs at the end of Pinned, or unpins them to the
        /// start of Open, keeping their order.
        func settingGroup(_ group: UUID, pinned pin: Bool) -> Arrangement? {
            let members = self.members(of: group)
            guard !members.isEmpty else { return nil }
            var result = self
            result.remove(members)
            if pin { result.pinned += members } else { result.unpinned.insert(contentsOf: members, at: 0) }
            return result == self ? nil : result
        }

        /// Takes `id` out of its group, placing it just after the rest of it.
        func removingFromGroup(_ id: ID) -> Arrangement? {
            guard let group = groupOf[id] else { return nil }
            var result = self
            result.groupOf[id] = nil
            let rest = result.members(of: group)
            if let last = rest.last {
                result.remove([id])
                result.insert([id], at: last, after: true)
            }
            return result
        }

        /// Drops tab `id` on a section header: out of its group, to the end
        /// of Pinned or the start of Open.
        func movingTab(_ id: ID, intoSection pin: Bool) -> Arrangement? {
            guard contains(id) else { return nil }
            var result = self
            result.remove([id])
            result.groupOf[id] = nil
            if pin { result.pinned.append(id) } else { result.unpinned.insert(id, at: 0) }
            return result == self ? nil : result
        }

        /// Ungroups every tab of `group`, leaving them in place.
        func ungrouping(_ group: UUID) -> Arrangement {
            var result = self
            for (id, value) in groupOf where value == group { result.groupOf[id] = nil }
            return result
        }

        /// Where a new tab opened from tab `parent` (Cmd+T, a split moved to
        /// its own tab) joins `parent`'s group: just after `parent`, or after
        /// the group's last tab with `atEnd` (`window-new-tab-position =
        /// end`). Nil for a loose parent.
        func inheritedGroup(forNewTabFrom parent: ID, atEnd: Bool) -> InheritedGroup? {
            guard let group = groupOf[parent], contains(parent) else { return nil }
            let anchor = atEnd ? members(of: group).last ?? parent : parent
            return InheritedGroup(group: group, anchor: anchor, isPinned: isPinned(parent))
        }

        /// Toggles one tab's pin. A tab in a larger group leaves it first (a
        /// group can't straddle the sections); a group's only tab takes its
        /// group along. Pinning appends to Pinned; unpinning leads Open.
        func togglingPin(_ id: ID) -> Arrangement? {
            guard contains(id) else { return nil }
            let pin = !isPinned(id)
            if let group = groupOf[id] {
                if members(of: group).count == 1 { return settingGroup(group, pinned: pin) }
                var result = self
                result.groupOf[id] = nil
                result.remove([id])
                if pin { result.pinned.append(id) } else { result.unpinned.insert(id, at: 0) }
                return result.normalized()
            }
            var result = self
            result.remove([id])
            if pin { result.pinned.append(id) } else { result.unpinned.insert(id, at: 0) }
            return result
        }
    }

    /// A new tab's place in its parent's group: attached natively just after
    /// `anchor` and, in a pinned group, pinned right after `anchor`'s pin.
    struct InheritedGroup: Equatable {
        var group: UUID
        var anchor: Arrangement.ID
        var isPinned: Bool
    }

    // MARK: Membership

    /// Which group each tab is in: the group it claimed last refresh (it
    /// keeps it while splits come and go), else one listing one of its
    /// surfaces (a relaunch).
    static func groupMembership(tabs: [Tab], groups: [Group]) -> [ObjectIdentifier: UUID] {
        let ids = Set(groups.map(\.id))
        // Each member key's first listing group (by index), built once.
        var firstGroupOf: [String: Int] = [:]
        for (index, group) in groups.enumerated() {
            for key in group.members where firstGroupOf[key] == nil { firstGroupOf[key] = index }
        }
        var result: [ObjectIdentifier: UUID] = [:]
        for tab in tabs {
            if let claimed = tab.groupID {
                if ids.contains(claimed) { result[tab.id] = claimed }
                continue
            }
            if let index = tab.surfaceIDs.compactMap({ firstGroupOf[$0] }).min() {
                result[tab.id] = groups[index].id
            }
        }
        return result
    }

    /// What `reconcileGroups` knows about keys outside this window.
    struct GroupKeyContext {
        /// The tab group holding each live key outside this window.
        var elsewhere: [String: ObjectIdentifier] = [:]
        /// Keys seen on a live tab since launch. A listed key that's neither
        /// live nor seen belongs to a tab not restored yet, so it stays.
        var seen: Set<String> = []
        /// Keys whose tab closed within the undo window: they stay too, so
        /// undoing a close (even Close Group) brings the tab back grouped.
        var recentlyGone: Set<String> = []
        var now: Double = Date().timeIntervalSince1970

        func isPending(_ key: String, local: Set<String>) -> Bool {
            !local.contains(key) && elsewhere[key] == nil && (!seen.contains(key) || recentlyGone.contains(key))
        }
    }

    /// Brings the group records in line with `arrangement`'s membership.
    ///
    /// - New group IDs get a record with the next free color.
    /// - Members are this window's tabs in order (by `Tab.pinKey`), then keys
    ///   that live in another window or belong to tabs not restored yet.
    /// - A group with no members left goes. A single tab keeps its group
    ///   (a place to park tabs); only `Ungroup` or removing it ends one.
    /// - `renaming`: groups whose membership a command just changed; an
    ///   auto-named one renames from its tabs' `names` (project or folder).
    ///
    /// Returns the records and the membership after any dissolve.
    static func reconcileGroups(
        _ groups: [Group], arrangement: Arrangement, tabs: [Tab], names: [ObjectIdentifier: String] = [:],
        context: GroupKeyContext = .init(), renaming: Set<UUID> = []
    ) -> (groups: [Group], groupOf: [ObjectIdentifier: UUID]) {
        var groupOf = arrangement.groupOf.filter { arrangement.contains($0.key) }
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let local = Set(tabs.flatMap(\.surfaceIDs))
        var result = groups
        let localGroups = Set(groupOf.values)
        var known = Set(result.map(\.id))
        for id in arrangement.groupIDs where !known.contains(id) {
            let used = result.filter { localGroups.contains($0.id) }.map(\.color)
            result.append(Group(id: id, color: .next(after: used)))
            known.insert(id)
        }

        // Each group's tabs in native order, gathered in one pass.
        var memberTabsOf: [UUID: [Tab]] = [:]
        for tabID in arrangement.native {
            guard let group = groupOf[tabID], let tab = byID[tabID] else { continue }
            memberTabsOf[group, default: []].append(tab)
        }

        var dissolved = Set<UUID>()
        for index in result.indices {
            let id = result[index].id
            let memberTabs = memberTabsOf[id] ?? []
            let localKeys = memberTabs.compactMap(\.pinKey)
            let localKeySet = Set(localKeys)
            let kept = result[index].members.filter {
                !local.contains($0) && (context.elsewhere[$0] != nil || context.isPending($0, local: local))
            }
            var members = localKeys + kept.filter { !localKeySet.contains($0) }
            // A group split across windows: keep the stored order when only
            // the other window's keys sit elsewhere in it, so the windows
            // don't rewrite it back and forth.
            let old = result[index].members
            if Set(old) == Set(members), old.filter(localKeySet.contains) == localKeys { members = old }
            if members.isEmpty {
                dissolved.insert(id)
                continue
            }
            if result[index].members != members { result[index].members = members }
            // At most a write a day for an unchanged group.
            if !memberTabs.isEmpty, context.now - result[index].lastSeen > 86_400 {
                result[index].lastSeen = context.now
            }
            if renaming.contains(id), result[index].nameIsAuto {
                result[index].name = autoGroupName(memberTabs.map { names[$0.id] ?? $0.folder })
            }
        }
        result.removeAll { dissolved.contains($0.id) }
        groupOf = groupOf.filter { !dissolved.contains($0.value) }
        return (result, groupOf)
    }

    /// The nearest tab to `id` that isn't hidden in a collapsed group, after
    /// it first at each distance; nil when every other tab is hidden.
    static func nearestVisible(to id: ObjectIdentifier, in rows: [Tab], hidden: Set<ObjectIdentifier>) -> Tab? {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
        for distance in 1..<max(rows.count, 1) {
            for candidate in [index + distance, index - distance] where rows.indices.contains(candidate) {
                if !hidden.contains(rows[candidate].id) { return rows[candidate] }
            }
        }
        return nil
    }
}

extension VerticalTabs.Group {
    private enum CodingKeys: String, CodingKey {
        case id, name, nameIsAuto, color, isCollapsed, members, lastSeen
    }

    /// Missing or unknown values fall back to defaults, so older or newer
    /// records still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        nameIsAuto = try c.decodeIfPresent(Bool.self, forKey: .nameIsAuto) ?? true
        color = (try? c.decodeIfPresent(VerticalTabs.GroupColor.self, forKey: .color)) ?? .indigo
        isCollapsed = try c.decodeIfPresent(Bool.self, forKey: .isCollapsed) ?? false
        members = try c.decodeIfPresent([String].self, forKey: .members) ?? []
        lastSeen = try c.decodeIfPresent(Double.self, forKey: .lastSeen) ?? 0
    }
}
