import AppKit
import Combine

/// Persisted vertical tab preferences, shared by every sidebar.
final class VerticalTabsSettings: ObservableObject {
    static let shared = VerticalTabsSettings()

    /// `vertical-tabs-row-style`: how rows lay out.
    enum RowStyle: String, CaseIterable {
        /// Title, then a line of status, note, project and age.
        case twoLine = "two-line"
        /// One line: title, folder pill, badges, age.
        case compact
    }

    enum LeadingSlot: String, CaseIterable {
        case platform, project, status, none
    }

    enum TrailingSlot: String, CaseIterable {
        case shortcut, age, none

        func visible(hasShortcut: Bool, hasAge: Bool) -> Self {
            switch self {
            case .shortcut: return hasShortcut ? .shortcut : .none
            case .age: return hasAge ? .age : .none
            case .none: return .none
            }
        }
    }

    /// What the drawer under the tab list shows, in every window.
    enum DrawerMode: String, CaseIterable {
        /// `TabHistory`, newest first, with Back/Forward.
        case history
        /// Tabs that need you, finished, or are working; see `VerticalTabsInbox.swift`.
        case inbox
        /// Open agent tabs by the last message you sent them; see `VerticalTabsSent.swift`.
        case sent
    }

    enum UnreadStyle: String {
        case barAndWash = "bar-and-wash"
        case bar, wash, none

        var showsBar: Bool { self == .barAndWash || self == .bar }
        var showsWash: Bool { self == .barAndWash || self == .wash }
    }

    /// `vertical-tabs-draft-style`: how a row shows an unsent draft.
    enum DraftStyle: String, CaseIterable {
        case icon, italic, both, off

        var showsIcon: Bool { self == .icon || self == .both }
        var italicizes: Bool { self == .italic || self == .both }
    }

    /// `vertical-tabs-new-tab-position`: where Cmd+T puts a tab.
    enum NewTabPosition: String, CaseIterable {
        /// `window-new-tab-position`.
        case inherit, current, end
        /// `end` under Group by Project, else `window-new-tab-position`.
        case groupedEnd = "grouped-end"

        /// `current` or `end`: what `window` (`window-new-tab-position`)
        /// becomes under this setting.
        func resolved(window: String, groupByProject: Bool) -> String {
            switch self {
            case .current: return "current"
            case .end: return "end"
            case .groupedEnd where groupByProject: return "end"
            case .inherit, .groupedEnd: return window == "end" ? "end" : "current"
            }
        }

        /// New Tab Position's menu choices; `inherit` has none of its own.
        static let menuChoices: [(title: String, position: Self)] = [
            ("Next to Current", .current), ("End of List", .end), ("End When Grouped", .groupedEnd),
        ]

        /// The menu choice to check: `inherit` shows as whichever
        /// of `current` or `end` it follows.
        func menuChoice(window: String) -> Self {
            self == .inherit ? (window == "end" ? .end : .current) : self
        }
    }

    /// `tab-close-focus`: which tab takes focus when the selected tab closes.
    enum CloseFocus: String, CaseIterable {
        /// AppKit's neighbor.
        case adjacent
        /// The previous tab in this window from `TabHistory`.
        case history
    }

    struct IdlePreset: Equatable {
        private enum Unit: String {
            case minutes = "m"
            case hours = "h"
            case days = "d"

            var seconds: TimeInterval {
                switch self {
                case .minutes: return 60
                case .hours: return 3_600
                case .days: return 86_400
                }
            }
        }

        private let amount: Int
        private let unit: Unit

        var interval: TimeInterval { TimeInterval(amount) * unit.seconds }

        var label: String {
            let units: String
            switch unit {
            case .minutes: units = amount == 1 ? "minute" : "minutes"
            case .hours: units = amount == 1 ? "hour" : "hours"
            case .days: units = amount == 1 ? "day" : "days"
            }
            return "Older than \(amount) \(units)"
        }

        static let defaults = parseTokens("1h,4h,8h,24h,7d")

        static func parse(_ value: String) -> [Self] {
            let presets = parseTokens(value)
            return presets.isEmpty ? defaults : presets
        }

        private static func parseTokens(_ value: String) -> [Self] {
            var seen = Set<TimeInterval>()
            return value.split(separator: ",").compactMap { token in
                let token = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let suffix = token.last, let unit = Unit(rawValue: String(suffix)),
                      let amount = Int(token.dropLast()), amount > 0 else { return nil }
                let preset = Self(amount: amount, unit: unit)
                return seen.insert(preset.interval).inserted ? preset : nil
            }
        }
    }

    /// The `vertical-tabs-*` keys from the Ghostty config, already validated.
    struct ConfigValues: Equatable {
        /// nil: 13 pt for two-line rows, 14 pt for compact rows.
        var fontSize: CGFloat?
        /// nil: derived from the title size.
        var secondaryFontSize: CGFloat?
        /// Default visible History rows; `0` hides the drawer.
        var historyLimit = VerticalTabs.historyRowLimit
        /// The ack dwell after previous/next; see `Agent.ackDwell`.
        var recentsDwell: TimeInterval = 1
        /// 0: no character limit (pills still stop at 40% of the sidebar).
        var pillMaxChars = 12
        /// Draw the dim new-activity edge bar.
        var activityIndicator = true
        var rowStyle: RowStyle = .twoLine
        var leadingTop: LeadingSlot = .platform
        var leadingBottom: LeadingSlot = .project
        var trailingTop: TrailingSlot = .shortcut
        var trailingBottom: TrailingSlot = .age
        var showJobs = true
        var showFolders = true
        var showIdleTime = true
        var showShortcuts = true
        var showHistory = true
        /// Unpinned tabs sit under collapsible project headers.
        var groupByProject = false
        /// Two-line rows draw a project icon spanning both lines.
        var largeProjectIcons = false
        /// Each split of a tab gets its own row.
        var showSplits = true
        /// Masks `platform` leading slots (and the large icon's badge).
        var showPlatformIcons = true
        /// Masks `project` leading slots, large icons and project header icons.
        var showProjectIcons = true
        var newTabPosition: NewTabPosition = .inherit
        /// `window-new-tab-position`, which `inherit` follows.
        var windowNewTabPosition = "current"
        var closeFocus: CloseFocus = .adjacent
        var closeIdlePresets = IdlePreset.defaults
        var historyFontSize: CGFloat?
        var historyMaxHeight: CGFloat = 0.35
        /// History drawer row indicators.
        var historyShowStatus = true
        var historyShowGroupDot = true
        var historyShowProjectIcons = false
        var historyShowPlatformIcons = false
        var historyShowFolders = false
        var historyShowIdleTime = true
        /// `TabHistory`'s own keys, so the History menu can show and write them.
        var tabHistorySettleDelay: TimeInterval = TabHistory.defaultPromoteDelay
        var tabHistoryVisitDwell: TimeInterval = TabHistory.defaultVisitDwell
        var tabHistoryCommitOnInput = true
        var tabHistoryCommitOnScroll = false
        var width: CGFloat?
        var widthRange = VerticalTabsSettings.defaultWidthRange
        var rowPadding: CGFloat?
        var rowGap: CGFloat?
        var groupGap: CGFloat = 12
        var groupIntensity: Double = 1
        var groupInactiveIntensity: Double = 0.5
        var unreadStyle: UnreadStyle = .barAndWash
        var readTitleOpacity: Double = 0.74
        var draftStyle: DraftStyle = .icon
    }

    static let defaultWidth: CGFloat = 240
    static let defaultWidthRange: ClosedRange<CGFloat> = 160...420

    /// Pins (and Open placements) not seen on any live tab for this long
    /// are dropped at launch.
    static let pinExpiry: TimeInterval = 14 * 86_400

    private enum Key {
        static let enabled = "VerticalTabsEnabled"
        static let width = "VerticalTabsWidth"
        static let widthOverrides = "VerticalTabsWidthOverridesConfig"
        static let density = "VerticalTabsDensity"
        static let historyCollapsed = "VerticalTabsHistoryCollapsed"
        static let historyPinned = "VerticalTabsHistoryPinned"
        static let historyHeight = "VerticalTabsHistoryHeight"
        static let historyHeightLimit = "VerticalTabsHistoryHeightOverridesConfig"
        static let drawerMode = "VerticalTabsDrawerMode"
        static let pins = "VerticalTabsPins"
        static let pinsSeen = "VerticalTabsPinsSeen"
        /// JSON `[VerticalTabs.Group]`.
        static let groups = "VerticalTabsGroups"
        /// Group by Project's header order: `ProjectIdentity.id`s.
        static let projectOrder = "VerticalTabsProjectOrder"
        static let collapsedProjects = "VerticalTabsCollapsedProjects"
        /// JSON `[String: VerticalTabs.OpenPlacement]`, by pin key.
        static let openPlacements = "VerticalTabsOpenPlacements"
        static let openPlacementsSeen = "VerticalTabsOpenPlacementsSeen"
    }

    private let defaults: UserDefaults
    /// Set while values are read from defaults, so `didSet` doesn't write them back.
    private var isLoading = false

    private func save(_ value: Any, _ key: String) {
        if !isLoading { defaults.set(value, forKey: key) }
    }

    @Published var enabled: Bool {
        didSet { save(enabled, Key.enabled) }
    }

    @Published private(set) var width: CGFloat

    func clampWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, config.widthRange.lowerBound), config.widthRange.upperBound)
    }

    func setWidth(_ width: CGFloat) {
        defaults.set(Double(clampWidth(width)), forKey: Key.width)
        if let configured = config.width {
            defaults.set(Double(configured), forKey: Key.widthOverrides)
        } else {
            defaults.removeObject(forKey: Key.widthOverrides)
        }
        loadWidth()
    }

    private func loadWidth() {
        let saved = Self.savedWidth(in: defaults)
        let overridden = defaults.object(forKey: Key.widthOverrides) as? Double
        let configured = config.width.flatMap { Double($0) == overridden ? nil : $0 }
        let effective = clampWidth(configured ?? saved)
        if effective != width { width = effective }
    }

    private static func savedWidth(in defaults: UserDefaults) -> CGFloat {
        let width = defaults.double(forKey: Key.width)
        return width.isFinite && width > 0 ? CGFloat(width) : defaultWidth
    }

    @Published private(set) var config = ConfigValues()
    private var configApplied = false

    func applyConfig(_ values: ConfigValues) {
        let widthChanged = values.width != config.width
        if let overridden = defaults.object(forKey: Key.widthOverrides) as? Double,
           values.width != CGFloat(overridden) || (configApplied && widthChanged) {
            defaults.removeObject(forKey: Key.widthOverrides)
        }
        let previousHistoryLimit = configApplied
            ? config.historyLimit : defaults.object(forKey: Key.historyHeightLimit) as? Int
        if previousHistoryLimit != values.historyLimit {
            setHistoryHeight(nil)
        }
        configApplied = true
        if values != config { config = values }
        loadWidth()
    }

    var fontSize: CGFloat {
        config.fontSize ?? (config.rowStyle == .compact ? 14 : 13)
    }

    var secondaryFontSize: CGFloat {
        if let size = config.secondaryFontSize { return size }
        switch config.rowStyle {
        case .twoLine: return max(10, fontSize - 2)
        case .compact: return max(9, fontSize - 3.5)
        }
    }

    /// An unpinned drawer peeks per sidebar. Only its pinned state is shared.
    @Published var historyPinned: Bool {
        didSet { save(historyPinned, Key.historyPinned) }
    }

    /// History, Inbox or Sent, in every window. Only the user switches it.
    @Published var drawerMode: DrawerMode {
        didSet { save(drawerMode.rawValue, Key.drawerMode) }
    }

    /// A user-set cap on the rows' viewport, in points, until the configured row limit changes.
    @Published private(set) var historyHeight: CGFloat?

    func setHistoryHeight(_ height: CGFloat?) {
        if historyHeight != height { historyHeight = height }
        if let height {
            defaults.set(Double(height), forKey: Key.historyHeight)
            defaults.set(config.historyLimit, forKey: Key.historyHeightLimit)
        } else {
            defaults.removeObject(forKey: Key.historyHeight)
            defaults.removeObject(forKey: Key.historyHeightLimit)
        }
    }

    @Published var pins: VerticalTabs.Pins {
        didSet {
            guard !isLoading, pins != oldValue else { return }
            defaults.set(pins.keys, forKey: Key.pins)
            markSeen(pins.keys.filter { !oldValue.keys.contains($0) })
        }
    }

    /// Last time each pin key matched a live tab.
    private var pinsSeen: [String: Double]

    /// Tab groups in every window; see `VerticalTabsGroups.swift`.
    @Published var groups: [VerticalTabs.Group] {
        didSet {
            guard !isLoading, groups != oldValue else { return }
            Self.store(groups, in: defaults)
            pruneProjectOrder()
        }
    }

    /// Group by Project's per-tab overrides, by pin key (see
    /// `VerticalTabs.OpenPlacement`), in every window.
    @Published var openPlacements: [String: VerticalTabs.OpenPlacement] {
        didSet {
            guard !isLoading, openPlacements != oldValue else { return }
            Self.store(openPlacements, in: defaults)
            markPlacementsSeen(openPlacements.keys.filter { oldValue[$0] == nil })
            pruneProjectOrder()
        }
    }

    /// Last time each placement key matched a live tab. Apart from
    /// `openPlacements`, so a refresh marking it rewrites no JSON and
    /// publishes nothing.
    private var openPlacementsSeen: [String: Double]

    /// A group gone everywhere, or a tab no longer standalone, has no slot
    /// left in Open's order.
    private func pruneProjectOrder() {
        let order = VerticalTabs.pruningOpenKeys(
            projectOrder, groups: Set(groups.map(\.id)), placements: openPlacements)
        if order != projectOrder { projectOrder = order }
    }

    /// Moves a placement (and its Open slot) to the key its tab now goes
    /// by: its keyed split closed or moved to another tab.
    func rekeyPlacement(old: String, new: String) {
        guard old != new, let placement = openPlacements[old], openPlacements[new] == nil else { return }
        let oldSlot = VerticalTabs.openSectionKey(tab: old), newSlot = VerticalTabs.openSectionKey(tab: new)
        // The slot first: the placement's didSet would prune the old key.
        if placement == .standalone, projectOrder.contains(oldSlot) {
            projectOrder = projectOrder.map { $0 == oldSlot ? newSlot : $0 }
        }
        if let seen = openPlacementsSeen.removeValue(forKey: old) { openPlacementsSeen[new] = seen }
        var placements = openPlacements
        placements[old] = nil
        placements[new] = placement
        openPlacements = placements
        defaults.set(openPlacementsSeen, forKey: Key.openPlacementsSeen)
    }

    /// Records that these placement keys matched live tabs; at most once a day per key.
    func markPlacementsSeen(_ keys: [String]) {
        let now = Date().timeIntervalSince1970
        var changed = false
        for key in keys where now - (openPlacementsSeen[key] ?? 0) > 86_400 {
            openPlacementsSeen[key] = now
            changed = true
        }
        if changed { defaults.set(openPlacementsSeen, forKey: Key.openPlacementsSeen) }
    }

    /// Group by Project's Open order, shared by every window: project ids
    /// and `group:` keys (`VerticalTabs.openSectionKey`). Projects never
    /// dragged follow in tab order; groups never placed lead.
    @Published var projectOrder: [String] {
        didSet {
            guard !isLoading, projectOrder != oldValue else { return }
            defaults.set(projectOrder, forKey: Key.projectOrder)
        }
    }

    /// Projects whose header is collapsed, in every window.
    @Published var collapsedProjects: Set<String> {
        didSet {
            guard !isLoading, collapsedProjects != oldValue else { return }
            defaults.set(collapsedProjects.sorted(), forKey: Key.collapsedProjects)
        }
    }

    private static func store(_ placements: [String: VerticalTabs.OpenPlacement], in defaults: UserDefaults) {
        if placements.isEmpty {
            defaults.removeObject(forKey: Key.openPlacements)
        } else if let data = try? JSONEncoder().encode(placements) {
            defaults.set(data, forKey: Key.openPlacements)
        }
    }

    private static func store(_ groups: [VerticalTabs.Group], in defaults: UserDefaults) {
        if groups.isEmpty {
            defaults.removeObject(forKey: Key.groups)
        } else if let data = try? JSONEncoder().encode(groups) {
            defaults.set(data, forKey: Key.groups)
        }
    }

    init(defaults: UserDefaults = .ghostty) {
        self.defaults = defaults
        let stored = Stored(defaults: defaults)
        enabled = stored.enabled
        let range = Self.defaultWidthRange
        width = min(max(Self.savedWidth(in: defaults), range.lowerBound), range.upperBound)
        historyPinned = stored.historyPinned
        drawerMode = stored.drawerMode
        historyHeight = stored.historyHeight
        pins = stored.pins
        pinsSeen = stored.pinsSeen
        groups = stored.groups
        projectOrder = stored.projectOrder
        collapsedProjects = stored.collapsedProjects
        openPlacements = stored.openPlacements
        openPlacementsSeen = stored.openPlacementsSeen
        stored.pruneExpiredPins(in: defaults)
        defaults.removeObject(forKey: Key.density)
    }

    /// Re-reads every preference another process (`ghostty-test-mirror`) may
    /// have written while we run. Publishes only values that changed.
    func reloadFromDefaults() {
        let stored = Stored(defaults: defaults)
        isLoading = true
        defer { isLoading = false }
        if enabled != stored.enabled { enabled = stored.enabled }
        loadWidth()
        if historyPinned != stored.historyPinned { historyPinned = stored.historyPinned }
        if drawerMode != stored.drawerMode { drawerMode = stored.drawerMode }
        let storedLimit = defaults.object(forKey: Key.historyHeightLimit) as? Int
        let height = !configApplied || storedLimit == config.historyLimit ? stored.historyHeight : nil
        if historyHeight != height { historyHeight = height }
        if pins != stored.pins { pins = stored.pins }
        if groups != stored.groups { groups = stored.groups }
        if projectOrder != stored.projectOrder { projectOrder = stored.projectOrder }
        if collapsedProjects != stored.collapsedProjects { collapsedProjects = stored.collapsedProjects }
        if openPlacements != stored.openPlacements { openPlacements = stored.openPlacements }
        pinsSeen = stored.pinsSeen
        openPlacementsSeen = stored.openPlacementsSeen
        stored.pruneExpiredPins(in: defaults)
    }

    /// Every preference as stored, with defaults applied and expired pins dropped.
    private struct Stored {
        let enabled: Bool
        let historyPinned: Bool
        let drawerMode: DrawerMode
        let historyHeight: CGFloat?
        let pins: VerticalTabs.Pins
        let pinsSeen: [String: Double]
        let groups: [VerticalTabs.Group]
        let projectOrder: [String]
        let collapsedProjects: Set<String>
        let openPlacements: [String: VerticalTabs.OpenPlacement]
        let openPlacementsSeen: [String: Double]
        /// Stored pin keys, before expiry.
        private let storedPins: [String]
        private let storedGroupCount: Int
        private let storedPlacementCount: Int

        init(defaults: UserDefaults) {
            enabled = defaults.bool(forKey: Key.enabled)
            historyPinned = defaults.object(forKey: Key.historyPinned) as? Bool
                ?? !defaults.bool(forKey: Key.historyCollapsed)
            drawerMode = defaults.string(forKey: Key.drawerMode).flatMap(DrawerMode.init(rawValue:)) ?? .history
            let height = defaults.double(forKey: Key.historyHeight)
            historyHeight = height.isFinite && height > 0 ? CGFloat(height) : nil
            let storedOrder = defaults.stringArray(forKey: Key.projectOrder) ?? []
            collapsedProjects = Set(defaults.stringArray(forKey: Key.collapsedProjects) ?? [])
            let seen = defaults.dictionary(forKey: Key.pinsSeen) as? [String: Double] ?? [:]

            // Drop pins whose tab has been gone for a long time (closed tabs never come back).
            let now = Date().timeIntervalSince1970
            storedPins = defaults.stringArray(forKey: Key.pins) ?? []
            let live = storedPins.filter { now - (seen[$0] ?? now) < VerticalTabsSettings.pinExpiry }
            pins = .init(keys: live)
            pinsSeen = seen.filter { live.contains($0.key) }

            // Groups expire like pins: unseen for the pin expiry.
            let storedGroups = defaults.data(forKey: Key.groups)
                .flatMap { try? JSONDecoder().decode([VerticalTabs.Group].self, from: $0) } ?? []
            storedGroupCount = storedGroups.count
            groups = storedGroups.filter { $0.lastSeen == 0 || now - $0.lastSeen < VerticalTabsSettings.pinExpiry }

            // Placements expire like pins: unseen for the pin expiry.
            let storedPlacements = defaults.data(forKey: Key.openPlacements)
                .flatMap { try? JSONDecoder().decode([String: VerticalTabs.OpenPlacement].self, from: $0) } ?? [:]
            storedPlacementCount = storedPlacements.count
            let placementsSeen = defaults.dictionary(forKey: Key.openPlacementsSeen) as? [String: Double] ?? [:]
            let livePlacements = storedPlacements.filter {
                now - (placementsSeen[$0.key] ?? now) < VerticalTabsSettings.pinExpiry
            }
            openPlacements = livePlacements
            openPlacementsSeen = placementsSeen.filter { livePlacements[$0.key] != nil }

            let liveGroups = Set(groups.map(\.id))
            projectOrder = VerticalTabs.pruningOpenKeys(storedOrder, groups: liveGroups, placements: livePlacements)
        }

        func pruneExpiredPins(in defaults: UserDefaults) {
            if pins.keys != storedPins { defaults.set(pins.keys, forKey: Key.pins) }
            if groups.count != storedGroupCount { VerticalTabsSettings.store(groups, in: defaults) }
            if openPlacements.count != storedPlacementCount {
                VerticalTabsSettings.store(openPlacements, in: defaults)
                defaults.set(openPlacementsSeen, forKey: Key.openPlacementsSeen)
            }
        }
    }

    /// Records that these pin keys matched live tabs. Writes at most once a day per key.
    func markSeen(_ keys: [String]) {
        let now = Date().timeIntervalSince1970
        var changed = false
        for key in keys where now - (pinsSeen[key] ?? 0) > 86_400 {
            pinsSeen[key] = now
            changed = true
        }
        if changed { defaults.set(pinsSeen, forKey: Key.pinsSeen) }
    }
}

extension VerticalTabsSettings.ConfigValues {
    init(_ config: Ghostty.Config) {
        self.init(
            fontSize: config.verticalTabsFontSize,
            secondaryFontSize: config.verticalTabsSecondaryFontSize,
            historyLimit: config.verticalTabsHistoryLimit,
            recentsDwell: config.verticalTabsRecentsDwell,
            pillMaxChars: config.verticalTabsPillMaxChars,
            activityIndicator: config.verticalTabsActivityIndicator,
            rowStyle: config.verticalTabsRowStyle,
            leadingTop: config.verticalTabsLeadingTop,
            leadingBottom: config.verticalTabsLeadingBottom,
            trailingTop: config.verticalTabsTrailingTop,
            trailingBottom: config.verticalTabsTrailingBottom,
            showJobs: config.verticalTabsShowJobs,
            showFolders: config.verticalTabsShowFolders,
            showIdleTime: config.verticalTabsShowIdleTime,
            showShortcuts: config.verticalTabsShowShortcuts,
            showHistory: config.verticalTabsShowHistory,
            groupByProject: config.verticalTabsGroupByProject,
            largeProjectIcons: config.verticalTabsLargeProjectIcons,
            showSplits: config.verticalTabsShowSplits,
            showPlatformIcons: config.verticalTabsShowPlatformIcons,
            showProjectIcons: config.verticalTabsShowProjectIcons,
            newTabPosition: config.verticalTabsNewTabPosition,
            windowNewTabPosition: config.windowNewTabPosition == "end" ? "end" : "current",
            closeFocus: config.tabCloseFocus,
            closeIdlePresets: config.verticalTabsCloseIdlePresets,
            historyFontSize: config.verticalTabsHistoryFontSize,
            historyMaxHeight: config.verticalTabsHistoryMaxHeight,
            historyShowStatus: config.verticalTabsHistoryShowStatus,
            historyShowGroupDot: config.verticalTabsHistoryShowGroupDot,
            historyShowProjectIcons: config.verticalTabsHistoryShowProjectIcons,
            historyShowPlatformIcons: config.verticalTabsHistoryShowPlatformIcons,
            historyShowFolders: config.verticalTabsHistoryShowFolders,
            historyShowIdleTime: config.verticalTabsHistoryShowIdleTime,
            tabHistorySettleDelay: config.tabHistorySettleDelay,
            tabHistoryVisitDwell: config.tabHistoryVisitDwell,
            tabHistoryCommitOnInput: config.tabHistoryCommitOnInput,
            tabHistoryCommitOnScroll: config.tabHistoryCommitOnScroll,
            width: config.verticalTabsWidth,
            widthRange: config.verticalTabsWidthRange,
            rowPadding: config.verticalTabsRowPadding,
            rowGap: config.verticalTabsRowGap,
            groupGap: config.verticalTabsGroupGap,
            groupIntensity: config.verticalTabsGroupIntensity,
            groupInactiveIntensity: config.verticalTabsGroupInactiveIntensity,
            unreadStyle: config.verticalTabsUnreadStyle,
            readTitleOpacity: config.verticalTabsReadTitleOpacity,
            draftStyle: config.verticalTabsDraftStyle)
    }
}
