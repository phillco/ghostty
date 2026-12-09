import Foundation
import Combine

/// Pure, AppKit-free logic behind the vertical tab sidebar. Everything here is
/// unit tested; the AppKit glue lives in `VerticalTabsManager`.
enum VerticalTabs {
    /// The default number of History drawer rows (`vertical-tabs-recents-limit`).
    static let historyRowLimit = 6

    /// Which agent produced a title, detected from its leading glyph.
    enum Platform: Equatable {
        case agy      // ✦ and the other `ag` title glyphs
        case claude   // ✳
        case codex    // no title glyph: known from its agentd session
        case terminal
    }

    /// A tab title with spinner and agent glyph prefixes removed.
    struct ParsedTitle: Equatable {
        let text: String
        /// `nil` when only an ambiguous spinner glyph was present.
        let platform: Platform?
    }

    /// Leading glyphs only `ag` puts in titles: its preset idle glyphs and
    /// spinner frames (`~/bin/go/ag/config.go` `titlePresets`), minus the moon
    /// frames, which Claude Code also uses.
    static let agyGlyphs: Set<Unicode.Scalar> = [
        "✦", "✧", "◜", "◝", "◞", "◟", "◠", "◡",
        "◴", "◷", "◶", "◵", "◉", "◌", "◎", "◈", "◇", "◆", "◢", "◣", "◤", "◥",
    ]

    /// Spinner frames both `ag` (moon preset) and Claude Code use.
    static let ambiguousSpinnerGlyphs: Set<Unicode.Scalar> = ["◐", "◑", "◒", "◓"]

    /// Strips leading whitespace, spinner characters, Ghostty's bell prefix and
    /// a leading agent glyph from a tab title.
    ///
    /// The platform is `nil` for an ambiguous moon spinner (`◐◑◒◓`); see
    /// `resolvePlatform`. Claude Code shows `✳` when idle and a Braille spinner
    /// while busy, so a non-blank Braille prefix without an `ag` glyph is Claude.
    static func parseTitle(_ raw: String) -> ParsedTitle {
        var scalars = Substring(raw).unicodeScalars[...]
        var platform: Platform? = .terminal
        var sawBraille = false

        func dropNoise() {
            while let first = scalars.first {
                if (0x2801...0x28FF).contains(first.value) {
                    sawBraille = true
                    scalars.removeFirst()
                } else if first.properties.isWhitespace || first == "\u{2800}" ||
                    first == "\u{FE0F}" || first == "🔔" {
                    scalars.removeFirst()
                } else {
                    break
                }
            }
        }

        dropNoise()
        if let first = scalars.first {
            if agyGlyphs.contains(first) {
                platform = .agy
                scalars.removeFirst()
            } else if first == "✳" {
                platform = .claude
                scalars.removeFirst()
            } else if ambiguousSpinnerGlyphs.contains(first) {
                platform = nil
                scalars.removeFirst()
            }
        }
        dropNoise()
        if platform != .agy, platform != .claude, sawBraille { platform = .claude }

        let text = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return .init(text: text, platform: platform)
    }

    /// The platform to show for a parsed title, and the agent platform to
    /// remember for the next title. An ambiguous spinner keeps the remembered
    /// platform (Claude if none), so busy tabs don't flip icons; a plain title
    /// (back at the shell) forgets it.
    static func resolvePlatform(
        _ parsed: Platform?, last: Platform?
    ) -> (shown: Platform, last: Platform?) {
        switch parsed {
        case nil: return (last ?? .claude, last)
        case .terminal?: return (.terminal, nil)
        case let platform?: return (platform, platform)
        }
    }

    /// The platform to show once agentd matched a session to the tab: a
    /// title without an agent glyph (Codex never sets one) takes the
    /// session's provider; a glyph wins otherwise.
    static func platform(_ shown: Platform, provider: String?) -> Platform {
        guard shown == .terminal else { return shown }
        switch provider?.lowercased() {
        case "codex"?: return .codex
        case "claude"?: return .claude
        case "agy"?, "antigravity"?: return .agy
        default: return shown
        }
    }

    /// A folder name shortened for its pill, so long repo names don't starve the title.
    /// `maxChars` 0 means no character limit.
    static func pillText(_ folder: String, maxChars: Int = 12) -> String {
        guard maxChars > 0, folder.count > maxChars else { return folder }
        return String(folder.prefix(maxChars - 1)) + "…"
    }

    /// The short folder name shown in a row's pill: the last path component,
    /// or `~` for the home directory.
    static func folderName(forPath path: String?, home: String = NSHomeDirectory()) -> String? {
        guard var path, !path.isEmpty else { return nil }
        if let url = URL(string: path), url.scheme == "file" { path = url.path }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if path == home { return "~" }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// A working directory for display: a plain path with `~` for the home
    /// directory, no trailing slash.
    static func abbreviatedPath(_ path: String?, home: String = NSHomeDirectory()) -> String? {
        guard var path, !path.isEmpty else { return nil }
        if let url = URL(string: path), url.scheme == "file" { path = url.path }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// A deterministic hue in 0..<1 for a folder name (FNV-1a; Swift's
    /// `hashValue` is randomized per launch).
    static func hue(for folder: String) -> Double {
        var hash: UInt32 = 2_166_136_261
        for byte in folder.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return Double(hash % 360) / 360
    }

    /// Ignore startup titles, unchanged assignments and bell-prefix toggles.
    /// Spinner frames are real changes, so they count.
    static func titleChangeIsActivity(from old: String?, to new: String?, isPlaceholder: Bool = false) -> Bool {
        func strip(_ title: String?) -> String? {
            guard let title else { return nil }
            return title.hasPrefix("🔔 ") ? String(title.dropFirst(2)) : title
        }
        guard !isPlaceholder, let old = strip(old), !old.isEmpty,
              let new = strip(new), !new.isEmpty,
              !new.unicodeScalars.contains(TerminalTitle.placeholderMarker) else { return false }
        return old != new
    }

    /// A terminal (OSC 2) title with `ag`'s placeholder marker decoded.
    /// `ag` embeds U+2063 (Invisible Separator) in a frame-0 stand-in title
    /// (`New Session in <dir>`, `Resuming …`) for the sidebar to italicize.
    /// Only that marker is stripped: U+2060 (Word Joiner) marks agent titles
    /// for Hammerspoon and Talon, so it must reach `AXTitle` intact.
    struct TerminalTitle: Equatable {
        static let placeholderMarker: Unicode.Scalar = "\u{2063}"

        var text: String
        var isPlaceholder = false

        init(text: String, isPlaceholder: Bool = false) {
            self.text = text
            self.isPlaceholder = isPlaceholder
        }

        init(raw: String) {
            guard raw.unicodeScalars.contains(Self.placeholderMarker) else {
                self.init(text: raw)
                return
            }
            var scalars = String.UnicodeScalarView()
            scalars.append(contentsOf: raw.unicodeScalars.filter { $0 != Self.placeholderMarker })
            self.init(text: String(scalars), isPlaceholder: true)
        }
    }

    /// A surface's title: the terminal's, or the user's override over it.
    struct SurfaceTitleState: Equatable {
        /// What the surface shows (`surface.title`, the window title, `AXTitle`).
        private(set) var shown = TerminalTitle(text: "")
        /// The terminal's latest title while an override hides it; nil
        /// without an override.
        private(set) var underOverride: TerminalTitle?

        var override: String? { underOverride != nil ? shown.text : nil }

        /// A title from the terminal: shown unless overridden, and then kept
        /// (placeholder flag and all) for when the override clears.
        mutating func receive(_ title: TerminalTitle) {
            if underOverride != nil {
                underOverride = title
            } else {
                shown = title
            }
        }

        /// Sets (non-empty) or clears the override. An override is never a
        /// placeholder; clearing restores the terminal's title and its flag.
        mutating func setOverride(_ newValue: String?) {
            if let newValue, !newValue.isEmpty {
                if underOverride == nil { underOverride = shown }
                shown = TerminalTitle(text: newValue)
                return
            }
            guard let previous = underOverride else { return }
            underOverride = nil
            shown = previous
        }

        /// A saved title restored at launch; a user-set one stays an override.
        mutating func restore(_ title: String, isUserSet: Bool) {
            shown = TerminalTitle(text: title)
            underOverride = isUserSet ? shown : nil
        }
    }

    /// A split's title as the sidebar watches it: style-only changes (the
    /// same text gaining or losing the placeholder italic) still count.
    static func surfaceTitleChanges<T: Publisher, P: Publisher>(
        title: T, isPlaceholder: P
    ) -> AnyPublisher<TerminalTitle, Never>
    where T.Output == String, T.Failure == Never, P.Output == Bool, P.Failure == Never {
        title.combineLatest(isPlaceholder)
            .map { TerminalTitle(text: $0, isPlaceholder: $1) }
            .dropFirst()
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    /// Compact relative age: `now` under a minute, then `2m`, `3h`, `4d`.
    static func ageText(since date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(Int(seconds / 60))m"
        case ..<86_400: return "\(Int(seconds / 3600))h"
        default: return "\(Int(seconds / 86_400))d"
        }
    }

    // MARK: Tabs and sections

    /// A snapshot of one tab, in tab group order.
    struct Tab: Equatable, Identifiable {
        /// Session-local identity (the window).
        let id: ObjectIdentifier
        /// Surface UUIDs in this tab. A pin matches a tab when its key is one of these.
        var surfaceIDs: [String]
        var title: String
        /// Draw `title` in italics: a provisional `agentd` auto-title.
        var isProvisionalTitle = false
        /// The rename `agentd` suggests, for the context menu.
        var titleSuggestion: Agent.TitleSuggestion?
        var folder: String?
        /// The focused split's working directory, for the tooltip and project icon.
        var path: String?
        var platform: Platform = .terminal
        var bell: Bool = false
        var isSelected: Bool = false
        /// Last title change or bell ring, else when the tab was last left; drives the idle age.
        var lastActive: Date?
        /// Latest known tab interaction or agent activity, for Close Idle Tabs.
        var idleSince: Date?
        /// The pin key this tab matched last time, if any. A claimed key keeps
        /// matching this tab even after its surface moves to another tab (split
        /// promoted to a new tab); the manager then re-keys the pin.
        var claimedPinKey: String?
        /// The `openPlacements` key this tab matched last refresh: like
        /// `claimedPinKey`, it follows the tab when its keyed split goes.
        var claimedPlacementKey: String?
        /// Live agent state from `agentd` across this tab's splits; nil without one.
        var agent: Agent.Summary?
        /// `Agent.hasLiveWork` over its splits' sessions, kept apart from `agent`,
        /// which an all-`unknown` tab lacks.
        var hasLiveWork = false
        /// The unread/activity bar, apart from `agent`: it survives an
        /// `unknown` status, which yields no summary.
        var agentEdge: Agent.EdgeMark?
        /// `Agent.hasDraft` over its splits, apart from `agent` like `agentEdge`.
        var agentHasDraft = false
        /// The tab group this tab was in last refresh; see `groupMembership`.
        var groupID: UUID?
        /// Its rows, in split tree order; empty draws the whole tab as one.
        var panes: [Pane] = []

        /// The key a new pin (or group membership) for this tab is stored under.
        var pinKey: String? { surfaceIDs.first }
    }

    /// A goto_tab target: `goto_tab:N`, `last_tab`, `previous_tab` or `next_tab`.
    enum Shortcut: Equatable {
        case number(Int)
        case last
        case previous
        case next
    }

    struct Sections: Equatable {
        var pinned: [Tab] = []
        var open: [Tab] = []
        /// Rows inside collapsed tab groups: previous/next tab skip them.
        var hidden: Set<ObjectIdentifier> = []

        /// The rows `Cmd+1..9` address: Pinned then Open.
        var numbered: [Tab] { pinned + open }

        /// Every row in sidebar order; previous/next tab step through it.
        var visual: [Tab] { pinned + open }

        /// Open tabs Close Idle Tabs may close: unselected, idle past `interval`,
        /// not errored, and no split busy (working, awaiting, waiting on
        /// background tasks or child jobs, focused or not).
        func idleTabIDs(olderThan interval: TimeInterval, now: Date, selectedID: ObjectIdentifier?) -> [ObjectIdentifier] {
            let cutoff = now.addingTimeInterval(-interval)
            return open.compactMap { tab in
                guard !tab.isSelected, tab.id != selectedID,
                      !tab.hasLiveWork, tab.agent?.hasActiveSplit != true, tab.agent?.display != .error,
                      let idleSince = tab.idleSince, idleSince <= cutoff else { return nil }
                return tab.id
            }
        }

        /// The tabs the menu `offered` that are still idle now: rechecked after
        /// the confirmation sheet, which a tab can outlast by turning busy.
        func idleTabIDs(
            offered: Set<ObjectIdentifier>, olderThan interval: TimeInterval, now: Date, selectedID: ObjectIdentifier?
        ) -> [ObjectIdentifier] {
            idleTabIDs(olderThan: interval, now: now, selectedID: selectedID).filter(offered.contains)
        }

        /// The shortcut label for a tab, following Ghostty's default bindings:
        /// `Cmd+1..8` are `goto_tab:1..8` and `Cmd+9` is `last_tab`. So the first
        /// eight numbered rows show 1–8, and the last numbered row shows 9 once
        /// there are at least nine.
        func shortcutNumber(for id: ObjectIdentifier) -> Int? {
            shortcutNumbers()[id]
        }

        /// Every numbered tab's shortcut label (see `shortcutNumber(for:)`), in
        /// one pass: a refresh labels every row.
        func shortcutNumbers() -> [ObjectIdentifier: Int] {
            let list = numbered
            var result: [ObjectIdentifier: Int] = [:]
            for (index, tab) in list.prefix(8).enumerated() where result[tab.id] == nil {
                result[tab.id] = index + 1
            }
            if list.count > 8, let last = list.last, result[last.id] == nil { result[last.id] = 9 }
            return result
        }

        /// A row's shortcut label: only a tab's first split carries it.
        func shortcutNumber(for pane: Pane) -> Int? {
            pane.isPrimaryPane ? shortcutNumber(for: pane.tabID) : nil
        }

        /// The tab a goto_tab shortcut selects. Numbers past the end pick the last
        /// numbered tab, matching Ghostty's horizontal behavior. Previous/next
        /// wrap around the sidebar's visual order, skipping rows hidden in
        /// collapsed groups. With no other visible row they stay put, unless
        /// the selection itself is hidden: then they step into the hidden
        /// rows (selecting one expands its group).
        func tab(for shortcut: Shortcut) -> Tab? {
            tab(for: shortcut, from: nil)
        }

        /// Like `tab(for:)`, but previous/next step from tab `from` (a
        /// scrub's highlight) rather than the selected tab. A `from` no
        /// longer listed falls back to the selection.
        func tab(for shortcut: Shortcut, from: ObjectIdentifier?) -> Tab? {
            switch shortcut {
            case .last:
                return numbered.last
            case .number(let n):
                let list = numbered
                guard n >= 1, !list.isEmpty else { return nil }
                return list[min(n - 1, list.count - 1)]
            case .previous, .next:
                let list = visual
                let start = from.flatMap { id in list.firstIndex { $0.id == id } }
                guard let index = start ?? list.firstIndex(where: \.isSelected) else {
                    return list.first { !hidden.contains($0.id) } ?? list.first
                }
                let step = shortcut == .next ? 1 : -1
                let count = list.count
                for distance in 1..<max(count, 1) {
                    let candidate = list[((index + step * distance) % count + count) % count]
                    if !hidden.contains(candidate.id) { return candidate }
                }
                // The only visible tab stays put; a hidden selection steps on.
                return hidden.contains(list[index].id) ? list[(index + step + count) % count] : list[index]
            }
        }
    }

    /// Splits tabs into Pinned (in `pins` order) and Open (tab group order),
    /// so no tab appears twice. Selecting a tab never moves it.
    static func sections(tabs: [Tab], pins: [String]) -> Sections {
        var result = Sections()
        var used = Set<ObjectIdentifier>()
        for match in pinMatches(tabs: tabs, pins: pins) {
            guard let tab = tabs.first(where: { $0.id == match.tab }) else { continue }
            result.pinned.append(tab)
            used.insert(tab.id)
        }
        result.open = tabs.filter { !used.contains($0.id) }
        return result
    }

    /// Matches pin keys to tabs, in pin order. A tab that claimed a key wins over
    /// a tab that merely contains that surface; each tab matches at most one pin.
    static func pinMatches(tabs: [Tab], pins: [String]) -> [(key: String, tab: ObjectIdentifier)] {
        var used = Set<ObjectIdentifier>()
        var result: [(key: String, tab: ObjectIdentifier)] = []
        for key in pins {
            let claimed = tabs.first { $0.claimedPinKey == key }
            let containing = tabs.first {
                ($0.claimedPinKey == nil || !pins.contains($0.claimedPinKey!)) && $0.surfaceIDs.contains(key)
            }
            guard let tab = claimed ?? containing, !used.contains(tab.id) else { continue }
            used.insert(tab.id)
            result.append((key, tab.id))
        }
        return result
    }

    /// The tab group order that matches the sidebar: Pinned first, then every
    /// other tab in its existing relative order.
    static func groupOrder(tabs: [Tab], pins: [String]) -> [ObjectIdentifier] {
        let pinned = sections(tabs: tabs, pins: pins).pinned.map(\.id)
        let pinnedSet = Set(pinned)
        return pinned + tabs.map(\.id).filter { !pinnedSet.contains($0) }
    }

    /// The tab group order to restore when the native order no longer puts
    /// pinned tabs first (a new tab opened next to a pinned one, a merge, a
    /// restore), or nil when it already matches.
    static func pinnedFirstOrder(tabs: [Tab], pins: [String]) -> [ObjectIdentifier]? {
        let order = groupOrder(tabs: tabs, pins: pins)
        return order == tabs.map(\.id) ? nil : order
    }

    // MARK: Pins

    /// Ordered, persisted pin keys (surface UUIDs).
    struct Pins: Equatable, Codable {
        var keys: [String] = []

        /// The pin key that belongs to `tab`, considering every visible tab.
        func key(for tab: Tab, among tabs: [Tab]) -> String? {
            VerticalTabs.pinMatches(tabs: tabs, pins: keys).first { $0.tab == tab.id }?.key
        }

        func isPinned(_ tab: Tab, among tabs: [Tab]) -> Bool {
            key(for: tab, among: tabs) != nil
        }

        /// Pins append to the end of the Pinned list.
        mutating func pin(_ tab: Tab, among tabs: [Tab]) {
            guard !isPinned(tab, among: tabs), let key = tab.pinKey else { return }
            keys.removeAll { $0 == key }
            keys.append(key)
        }

        mutating func unpin(_ tab: Tab, among tabs: [Tab]) {
            guard let key = key(for: tab, among: tabs) else { return }
            keys.removeAll { $0 == key }
        }

        mutating func toggle(_ tab: Tab, among tabs: [Tab]) {
            if isPinned(tab, among: tabs) { unpin(tab, among: tabs) } else { pin(tab, among: tabs) }
        }

        /// Moves pinned rows using `onMove` offsets over the visible pinned list.
        /// Pins for tabs that aren't visible (other windows, not yet restored) keep
        /// their positions relative to each other.
        mutating func move(visible: [Tab], among tabs: [Tab], fromOffsets source: IndexSet, toOffset destination: Int) {
            var visibleKeys = visible.compactMap { key(for: $0, among: tabs) }
            guard visibleKeys.count == visible.count else { return }
            let slots = visibleKeys.compactMap { keys.firstIndex(of: $0) }.sorted()
            visibleKeys.move(fromOffsets: source, toOffset: destination)
            for (slot, key) in zip(slots, visibleKeys) { keys[slot] = key }
        }

        /// Makes `order` the visible Pinned rows: tabs left out unpin, new ones
        /// pin, and the visible pins take `order`'s order where the first of
        /// them was. Pins for tabs not visible keep their relative order.
        mutating func setVisible(_ order: [Tab], among tabs: [Tab]) {
            let visible = Set(VerticalTabs.pinMatches(tabs: tabs, pins: keys).map(\.key))
            let newKeys = order.compactMap { key(for: $0, among: tabs) ?? $0.pinKey }
            let slot = keys.firstIndex(where: visible.contains) ?? keys.count
            let insertAt = keys[..<slot].filter { !visible.contains($0) && !newKeys.contains($0) }.count
            var rest = keys.filter { !visible.contains($0) && !newKeys.contains($0) }
            rest.insert(contentsOf: newKeys, at: insertAt)
            keys = rest
        }

        /// Pins a new tab's `key` just after `anchor`'s pin (the end without
        /// one). `rekeying`: a pin to move off `key` first, when the new tab
        /// is a split promoted out of the pinned tab whose key it was; the
        /// anchor follows its pin to the new key.
        mutating func insert(_ key: String, after anchor: String?, rekeying stale: (old: String, new: String)? = nil) {
            var anchor = anchor
            if let stale, stale.old == key, keys.contains(stale.old) {
                rekey(old: stale.old, new: stale.new)
                if anchor == stale.old { anchor = stale.new }
            }
            keys.removeAll { $0 == key }
            let index = anchor.flatMap { keys.firstIndex(of: $0) }.map { $0 + 1 } ?? keys.count
            keys.insert(key, at: index)
        }

        /// How to reverse `insert(key, …)` made when the keys were `before`
        /// (undoing a split's move to a new tab): drop `key`'s pin and hand
        /// `key` back to the pin re-keyed off it, if any. Worked out now: later
        /// pin changes mustn't be mistaken for the re-key.
        func insertUndo(_ key: String, before: [String]) -> (key: String, replacement: String?)? {
            guard keys != before else { return nil }
            return (key, before.contains(key) ? keys.first { !before.contains($0) && $0 != key } : nil)
        }

        mutating func undoInsert(_ undo: (key: String, replacement: String?)) {
            keys.removeAll { $0 == undo.key }
            if let replacement = undo.replacement, let index = keys.firstIndex(of: replacement) {
                keys[index] = undo.key
            }
        }

        /// If a pinned tab's key surface closed but the tab lives on (splits),
        /// re-key the pin to a surface that still exists.
        mutating func rekey(old: String, new: String) {
            guard let index = keys.firstIndex(of: old), !keys.contains(new) else { return }
            keys[index] = new
        }
    }

    /// Reorders `subset` (a subsequence of `order`, e.g. the Open rows) with
    /// `onMove` offsets, leaving every other element in its slot.
    static func move<ID: Hashable>(
        _ subset: [ID], in order: [ID], fromOffsets source: IndexSet, toOffset destination: Int
    ) -> [ID] {
        let members = Set(subset)
        let current = order.filter(members.contains)
        guard current.count == subset.count else { return order }
        var moved = subset
        moved.move(fromOffsets: source, toOffset: destination)
        var iterator = moved.makeIterator()
        return order.map { members.contains($0) ? iterator.next()! : $0 }
    }
}
