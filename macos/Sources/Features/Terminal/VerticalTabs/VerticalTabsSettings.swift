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

    enum TextSize: String, CaseIterable {
        case small
        case medium
        case large

        /// Title point size; secondary text and icons scale from it.
        /// Two-line rows run a touch smaller, so the second line stays calm.
        func pointSize(for style: RowStyle) -> CGFloat {
            switch (self, style) {
            case (.small, _): return 12
            case (.medium, .twoLine): return 13
            case (.medium, .compact): return 14
            case (.large, .twoLine): return 15
            case (.large, .compact): return 16
            }
        }
    }

    /// The `vertical-tabs-*` keys from the Ghostty config, already validated.
    struct ConfigValues: Equatable {
        /// nil: use the View Options menu's `textSize`.
        var fontSize: CGFloat?
        /// nil: derived from the title size.
        var secondaryFontSize: CGFloat?
        /// History drawer rows before it scrolls; `0` hides it.
        var recentsLimit = VerticalTabs.historyRowLimit
        /// The ack dwell after previous/next; see `Agent.ackDwell`.
        var recentsDwell: TimeInterval = 1
        /// 0: no character limit (pills still stop at 40% of the sidebar).
        var pillMaxChars = 12
        /// Draw the dim new-activity edge bar (the unread bar always draws).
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
    }

    static let defaultWidth: CGFloat = 240
    static let widthRange: ClosedRange<CGFloat> = 160...420

    /// Pins not seen on any live tab for this long are dropped at launch.
    private static let pinExpiry: TimeInterval = 14 * 86_400

    private enum Key {
        static let enabled = "VerticalTabsEnabled"
        static let width = "VerticalTabsWidth"
        /// Retired with the two-line rows; removed at launch.
        static let density = "VerticalTabsDensity"
        /// The View Options menu's row style, and the configured style it overrides.
        static let rowStyle = "VerticalTabsRowStyle"
        static let rowStyleOverrides = "VerticalTabsRowStyleOverridesConfig"
        static let textSize = "VerticalTabsTextSize"
        /// The configured font size a menu preset overrides, so it survives restarts.
        static let textSizeOverrides = "VerticalTabsTextSizeOverridesConfig"
        static let showIcons = "VerticalTabsShowIcons"
        static let historyCollapsed = "VerticalTabsHistoryCollapsed"
        static let pins = "VerticalTabsPins"
        static let pinsSeen = "VerticalTabsPinsSeen"
        /// JSON `[VerticalTabs.Group]`.
        static let groups = "VerticalTabsGroups"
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

    @Published var width: CGFloat {
        didSet { save(Double(width), Key.width) }
    }

    /// The menu's row style while it overrides `config.rowStyle`; see `rowStyle`.
    @Published private(set) var rowStyleOverride: RowStyle?

    @Published var textSize: TextSize {
        didSet { save(textSize.rawValue, Key.textSize) }
    }

    /// Live `vertical-tabs-*` config values; see `applyConfig`.
    @Published private(set) var config = ConfigValues()

    /// Whether the title size comes from `config.fontSize` rather than `textSize`.
    /// Picking a menu size turns it off until the configured size changes.
    @Published private(set) var useConfigFontSize = false

    /// Takes new config values. A changed `vertical-tabs-font-size` takes over
    /// from the menu's size, unless a preset was picked over that same size;
    /// removing it falls back to the menu's size.
    func applyConfig(_ values: ConfigValues) {
        // Also at a launch without one, so a later same-size key isn't overridden.
        if values.fontSize == nil { defaults.removeObject(forKey: Key.textSizeOverrides) }
        let first = !configApplied
        configApplied = true
        guard values != config else {
            // The real config at last: a stored row style override can be judged.
            if first {
                loadRowStyleOverride()
                loadViewOptionOverrides()
            }
            return
        }
        let fontChanged = values.fontSize != config.fontSize
        let styleChanged = values.rowStyle != config.rowStyle
        config = values
        if styleChanged || first { loadRowStyleOverride() }
        loadViewOptionOverrides()
        guard fontChanged else { return }
        let overridden = defaults.object(forKey: Key.textSizeOverrides) as? Double
        useConfigFontSize = values.fontSize.map { Double($0) != overridden } ?? false
        if useConfigFontSize { defaults.removeObject(forKey: Key.textSizeOverrides) }
    }

    /// The Text Size menu's choice: nil is the configured size.
    var textSizeChoice: TextSize? {
        get { useConfigFontSize ? nil : textSize }
        set {
            if let newValue { textSize = newValue }
            useConfigFontSize = newValue == nil && config.fontSize != nil
            if let size = config.fontSize, !useConfigFontSize {
                defaults.set(Double(size), forKey: Key.textSizeOverrides)
            } else {
                defaults.removeObject(forKey: Key.textSizeOverrides)
            }
        }
    }

    /// The row style in effect: the menu's pick while it overrides the
    /// configured style it was picked over, else `vertical-tabs-row-style`.
    var rowStyle: RowStyle {
        get { rowStyleOverride ?? config.rowStyle }
        set {
            if newValue == config.rowStyle {
                rowStyleOverride = nil
                defaults.removeObject(forKey: Key.rowStyle)
                defaults.removeObject(forKey: Key.rowStyleOverrides)
            } else {
                rowStyleOverride = newValue
                defaults.set(newValue.rawValue, forKey: Key.rowStyle)
                defaults.set(config.rowStyle.rawValue, forKey: Key.rowStyleOverrides)
            }
        }
    }

    /// Whether `applyConfig` has run: until then `config` is a placeholder.
    private var configApplied = false

    /// The stored menu pick, if it was made over the configured style now in
    /// effect. Once the real config is known, a pick over another configured
    /// style is dropped: the config changed since, and a config change takes over.
    private func loadRowStyleOverride() {
        let stored = defaults.string(forKey: Key.rowStyle).flatMap(RowStyle.init(rawValue:))
        let against = defaults.string(forKey: Key.rowStyleOverrides).flatMap(RowStyle.init(rawValue:))
        var override: RowStyle?
        if let stored, against == config.rowStyle, stored != config.rowStyle {
            override = stored
        } else if configApplied, stored != nil || against != nil {
            defaults.removeObject(forKey: Key.rowStyle)
            defaults.removeObject(forKey: Key.rowStyleOverrides)
        }
        if rowStyleOverride != override { rowStyleOverride = override }
    }

    var fontSize: CGFloat {
        let preset = textSize.pointSize(for: rowStyle)
        return useConfigFontSize ? config.fontSize ?? preset : preset
    }

    var secondaryFontSize: CGFloat {
        if let size = config.secondaryFontSize { return size }
        switch rowStyle {
        case .twoLine: return max(10, fontSize - 2)
        case .compact: return max(9, fontSize - 3.5)
        }
    }

    /// `14pt`, `14.5pt`.
    static func pointLabel(_ size: CGFloat) -> String {
        String(format: "%gpt", Double(size))
    }

    private enum ViewOption: String, CaseIterable {
        case folders = "VerticalTabsShowFolders"
        case idleTime = "VerticalTabsShowIdleTime"
        case shortcuts = "VerticalTabsShowShortcuts"
        case history = "VerticalTabsShowHistory"

        var baselineKey: String { rawValue + "OverridesConfig" }

        var configKey: KeyPath<ConfigValues, Bool> {
            switch self {
            case .folders: return \.showFolders
            case .idleTime: return \.showIdleTime
            case .shortcuts: return \.showShortcuts
            case .history: return \.showHistory
            }
        }
    }

    @Published private var viewOptionOverrides: [ViewOption: Bool] = [:]

    private func viewOption(_ option: ViewOption) -> Bool {
        viewOptionOverrides[option] ?? config[keyPath: option.configKey]
    }

    private func setViewOption(_ option: ViewOption, to value: Bool) {
        let configured = config[keyPath: option.configKey]
        if value == configured {
            viewOptionOverrides.removeValue(forKey: option)
            defaults.removeObject(forKey: option.rawValue)
            defaults.removeObject(forKey: option.baselineKey)
        } else {
            viewOptionOverrides[option] = value
            defaults.set(value, forKey: option.rawValue)
            defaults.set(configured, forKey: option.baselineKey)
        }
    }

    private func loadViewOptionOverrides() {
        var overrides: [ViewOption: Bool] = [:]
        for option in ViewOption.allCases {
            let configured = config[keyPath: option.configKey]
            let stored = defaults.object(forKey: option.rawValue) as? Bool
            let baseline = defaults.object(forKey: option.baselineKey) as? Bool
            // Existing menu preferences were picked over the old default of true.
            if let stored, stored != configured, (baseline ?? true) == configured {
                overrides[option] = stored
            } else if configApplied, stored != nil || baseline != nil {
                defaults.removeObject(forKey: option.rawValue)
                defaults.removeObject(forKey: option.baselineKey)
            }
        }
        if viewOptionOverrides != overrides { viewOptionOverrides = overrides }
    }

    var showFolders: Bool {
        get { viewOption(.folders) }
        set { setViewOption(.folders, to: newValue) }
    }

    var showIdleTime: Bool {
        get { viewOption(.idleTime) }
        set { setViewOption(.idleTime, to: newValue) }
    }

    var showShortcuts: Bool {
        get { viewOption(.shortcuts) }
        set { setViewOption(.shortcuts, to: newValue) }
    }

    /// Agent / terminal glyphs at the start of each row.
    @Published var showIcons: Bool {
        didSet { save(showIcons, Key.showIcons) }
    }

    /// The History drawer at the bottom of the sidebar.
    var showHistory: Bool {
        get { viewOption(.history) }
        set { setViewOption(.history, to: newValue) }
    }

    /// The History drawer folded down to its header bar.
    @Published var historyCollapsed: Bool {
        didSet { save(historyCollapsed, Key.historyCollapsed) }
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
        width = stored.width
        textSize = stored.textSize
        showIcons = stored.showIcons
        historyCollapsed = stored.historyCollapsed
        pins = stored.pins
        pinsSeen = stored.pinsSeen
        groups = stored.groups
        stored.pruneExpiredPins(in: defaults)
        defaults.removeObject(forKey: Key.density)
        loadRowStyleOverride()
        loadViewOptionOverrides()
    }

    /// Re-reads every preference another process (`ghostty-test-mirror`) may
    /// have written while we run. Publishes only values that changed.
    func reloadFromDefaults() {
        let stored = Stored(defaults: defaults)
        isLoading = true
        defer { isLoading = false }
        if enabled != stored.enabled { enabled = stored.enabled }
        if width != stored.width { width = stored.width }
        loadRowStyleOverride()
        if textSize != stored.textSize { textSize = stored.textSize }
        if let size = config.fontSize {
            let useConfig = Double(size) != defaults.object(forKey: Key.textSizeOverrides) as? Double
            if useConfigFontSize != useConfig { useConfigFontSize = useConfig }
        }
        loadViewOptionOverrides()
        if showIcons != stored.showIcons { showIcons = stored.showIcons }
        if historyCollapsed != stored.historyCollapsed { historyCollapsed = stored.historyCollapsed }
        if pins != stored.pins { pins = stored.pins }
        if groups != stored.groups { groups = stored.groups }
        pinsSeen = stored.pinsSeen
        stored.pruneExpiredPins(in: defaults)
    }

    /// Every preference as stored, with defaults applied and expired pins dropped.
    private struct Stored {
        let enabled: Bool
        let width: CGFloat
        let textSize: TextSize
        let showIcons: Bool
        let historyCollapsed: Bool
        let pins: VerticalTabs.Pins
        let pinsSeen: [String: Double]
        let groups: [VerticalTabs.Group]
        /// Stored pin keys, before expiry.
        private let storedPins: [String]
        private let storedGroupCount: Int

        init(defaults: UserDefaults) {
            enabled = defaults.bool(forKey: Key.enabled)
            let storedWidth = defaults.double(forKey: Key.width)
            width = storedWidth > 0 ? VerticalTabsSettings.clamp(CGFloat(storedWidth)) : VerticalTabsSettings.defaultWidth
            textSize = defaults.string(forKey: Key.textSize).flatMap(TextSize.init(rawValue:)) ?? .medium
            showIcons = defaults.object(forKey: Key.showIcons) as? Bool ?? true
            historyCollapsed = defaults.bool(forKey: Key.historyCollapsed)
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
        }

        func pruneExpiredPins(in defaults: UserDefaults) {
            if pins.keys != storedPins { defaults.set(pins.keys, forKey: Key.pins) }
            if groups.count != storedGroupCount { VerticalTabsSettings.store(groups, in: defaults) }
        }
    }

    static func clamp(_ width: CGFloat) -> CGFloat {
        min(max(width, widthRange.lowerBound), widthRange.upperBound)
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
            recentsLimit: config.verticalTabsRecentsLimit,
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
            showHistory: config.verticalTabsShowHistory)
    }
}
