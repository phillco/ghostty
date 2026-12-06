import AppKit

/// Builds the sidebar's `⋯` menu and its `History ▸` submenu from the
/// effective config. Items write Ghostty's config file; see
/// `VerticalTabsConfigWriter`. Menu items target this object weakly, so its
/// owner keeps it alive while a menu it built is open.
@MainActor
final class VerticalTabsSidebarMenu: NSObject {
    /// One config line a menu item writes, and how to tell it took.
    struct Change {
        let key: String
        let value: String
        let took: (VerticalTabsSettings.ConfigValues) -> Bool
    }

    private struct IdleSelection {
        let interval: TimeInterval
        let ids: Set<ObjectIdentifier>
    }

    weak var store: VerticalTabsStore?

    /// Row text sizes offered; `Default` writes 0.
    static let textSizes: [CGFloat] = [12, 13, 14, 15, 16, 18]
    /// History text sizes offered; `Default` writes 0.
    static let historyTextSizes: [CGFloat] = [10, 11, 12, 13, 14]
    /// `tab-history-settle-delay` presets; `Off` writes 0.
    static let promoteDelays: [TimeInterval] = [2, 4, 8]

    static let notInSlots = "Not in leading slots"
    static let twoLineOnly = "Two-line rows only"

    init(store: VerticalTabsStore? = nil) {
        self.store = store
    }

    // MARK: Menus

    /// The whole `⋯` menu. `hasPinned`: Large Project Icons still reaches
    /// pinned tabs under Group by Project.
    func sidebarMenu(_ config: VerticalTabsSettings.ConfigValues, hasPinned: Bool) -> NSMenu {
        let menu = Self.menu()
        addToggle("Group by Project", to: menu, key: "vertical-tabs-group-by-project",
                  on: config.groupByProject, \.groupByProject)
        addSubmenu("Row Style", rowStyleMenu(config), to: menu)
        addSubmenu("Text Size", textSizeMenu(config), to: menu)
        addSubmenu("Show", showMenu(config, hasPinned: hasPinned), to: menu)
        addSubmenu("History", historyMenu(config), to: menu)
        menu.addItem(.separator())

        addSubmenu("New Tab Position", newTabPositionMenu(config), to: menu)
        addChoice("Focus History on Close", to: menu, change: Self.closeFocusChange(
            config.closeFocus == .history ? .adjacent : .history), on: config.closeFocus == .history)
        menu.addItem(.separator())

        addSubmenu("Close Idle Tabs", closeIdleMenu(config), to: menu)
        let open = menu.addItem(withTitle: "Open Config…", action: #selector(openConfig), keyEquivalent: "")
        open.target = self
        return menu
    }

    /// `History ▸`: the drawer, its text size and the promote delay.
    func historyMenu(_ config: VerticalTabsSettings.ConfigValues) -> NSMenu {
        let menu = Self.menu()
        let drawer = addToggle("Show History Drawer", to: menu, key: "vertical-tabs-show-history",
                               on: config.showHistory, \.showHistory)
        if config.historyLimit == 0 {
            Self.annotate(drawer, "vertical-tabs-history-limit is 0", disable: true)
        }
        menu.addItem(.separator())

        let sizes = Self.sizeChoices(
            key: "vertical-tabs-history-font-size", presets: Self.historyTextSizes,
            current: config.historyFontSize, \.historyFontSize)
        addSubmenu("Text Size", choicesMenu(sizes), to: menu)
        menu.addItem(.separator())

        addSubmenu("Promote Delay", choicesMenu(Self.promoteDelayChoices(config.tabHistorySettleDelay)), to: menu)
        return menu
    }

    private func rowStyleMenu(_ config: VerticalTabsSettings.ConfigValues) -> NSMenu {
        let menu = Self.menu()
        for style in VerticalTabsSettings.RowStyle.allCases {
            addChoice(style == .twoLine ? "Two-Line" : "Compact", to: menu,
                      change: .init(key: "vertical-tabs-row-style", value: style.rawValue) { $0.rowStyle == style },
                      on: config.rowStyle == style)
        }
        return menu
    }

    private func textSizeMenu(_ config: VerticalTabsSettings.ConfigValues) -> NSMenu {
        choicesMenu(Self.sizeChoices(
            key: "vertical-tabs-font-size", presets: Self.textSizes, current: config.fontSize, \.fontSize))
    }

    private func showMenu(_ config: VerticalTabsSettings.ConfigValues, hasPinned: Bool) -> NSMenu {
        let menu = Self.menu()
        let slots = [config.leadingTop, config.leadingBottom]

        let platform = addToggle("Platform Icons", to: menu, key: "vertical-tabs-show-platform-icons",
                                 on: config.showPlatformIcons, \.showPlatformIcons)
        if !slots.contains(.platform) { Self.annotate(platform, Self.notInSlots, disable: true) }

        let project = addToggle("Project Icons", to: menu, key: "vertical-tabs-show-project-icons",
                                on: config.showProjectIcons, \.showProjectIcons)
        // Group by Project's headers show project icons whatever the rows do.
        if !config.groupByProject {
            if !slots.contains(.project) {
                Self.annotate(project, Self.notInSlots, disable: true)
            } else if config.rowStyle == .compact {
                Self.annotate(project, Self.twoLineOnly, disable: true)
            }
        }

        // Grouped Open rows never draw it, so with nothing pinned it does nothing.
        if !(config.groupByProject && !hasPinned) {
            let large = addToggle("Large Project Icons", to: menu, key: "vertical-tabs-large-project-icons",
                                  on: config.largeProjectIcons, \.largeProjectIcons)
            if config.rowStyle == .compact {
                Self.annotate(large, Self.twoLineOnly, disable: true)
            } else if !config.showProjectIcons {
                Self.annotate(large, "Project icons are hidden", disable: true)
            } else if !slots.contains(.project) {
                Self.annotate(large, Self.notInSlots, disable: true)
            } else if config.groupByProject {
                Self.annotate(large, "Pinned tabs only", disable: false)
            }
        }

        addToggle("Project Labels", to: menu, key: "vertical-tabs-show-folders", on: config.showFolders, \.showFolders)
        addToggle("Idle Time", to: menu, key: "vertical-tabs-show-idle-time", on: config.showIdleTime, \.showIdleTime)
        addToggle("Shortcuts", to: menu, key: "vertical-tabs-show-shortcuts", on: config.showShortcuts, \.showShortcuts)
        addToggle("Jobs", to: menu, key: "vertical-tabs-show-jobs", on: config.showJobs, \.showJobs)
        addToggle("Splits", to: menu, key: "vertical-tabs-show-splits", on: config.showSplits, \.showSplits)
        menu.addItem(.separator())

        addToggle("Activity Indicator", to: menu, key: "vertical-tabs-activity-indicator",
                  on: config.activityIndicator, \.activityIndicator)
        let unread: [(String, VerticalTabsSettings.UnreadStyle)] = [
            ("Bar & Wash", .barAndWash), ("Bar", .bar), ("Wash", .wash), ("None", .none),
        ]
        addSubmenu("Unread Style", choicesMenu(unread.map { title, style in
            (title, Change(key: "vertical-tabs-unread-style", value: style.rawValue) { $0.unreadStyle == style },
             config.unreadStyle == style)
        }), to: menu)
        return menu
    }

    private func newTabPositionMenu(_ config: VerticalTabsSettings.ConfigValues) -> NSMenu {
        let menu = Self.menu()
        let checked = config.newTabPosition.menuChoice(window: config.windowNewTabPosition)
        for (title, position) in VerticalTabsSettings.NewTabPosition.menuChoices {
            let item = addChoice(title, to: menu, change: Self.newTabPositionChange(position), on: checked == position)
            // Inherited: picking it again mustn't pin it, or a later
            // window-new-tab-position change would stop applying.
            if config.newTabPosition == .inherit, checked == position {
                item.action = nil
                Self.annotate(item, "From window-new-tab-position", disable: false)
            }
        }
        return menu
    }

    private func closeIdleMenu(_ config: VerticalTabsSettings.ConfigValues) -> NSMenu {
        let menu = Self.menu()
        let now = Date()
        for preset in config.closeIdlePresets {
            let ids = store?.host?.idleTabIDs(olderThan: preset.interval, now: now) ?? []
            let item = menu.addItem(
                withTitle: "\(preset.label) (\(ids.count))", action: #selector(closeIdleTabs(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = IdleSelection(interval: preset.interval, ids: Set(ids))
            item.isEnabled = !ids.isEmpty
        }
        return menu
    }

    // MARK: Choices

    typealias Choice = (title: String, change: Change, on: Bool)

    /// `Default` (0), then each preset point size, plus a configured custom size.
    static func sizeChoices(
        key: String, presets: [CGFloat], current: CGFloat?,
        _ path: KeyPath<VerticalTabsSettings.ConfigValues, CGFloat?>
    ) -> [Choice] {
        var sizes = presets
        if let current, !sizes.contains(current) { sizes = (sizes + [current]).sorted() }
        let custom: [Choice] = sizes.map { size in
            let points = Self.points(size)
            return ("\(points) pt", Change(key: key, value: points) { $0[keyPath: path] == size }, current == size)
        }
        return [("Default", Change(key: key, value: "0") { $0[keyPath: path] == nil }, current == nil)] + custom
    }

    /// `Off` (0), then each preset in seconds, plus a configured custom delay.
    static func promoteDelayChoices(_ current: TimeInterval) -> [Choice] {
        let key = "tab-history-settle-delay"
        var delays = promoteDelays
        if current > 0, !delays.contains(current) { delays = (delays + [current]).sorted() }
        let off: Choice = ("Off", Change(key: key, value: "0") { $0.tabHistorySettleDelay == 0 }, current == 0)
        return [off] + delays.map { delay in
            let seconds = Self.points(CGFloat(delay))
            return ("\(seconds)s", Change(key: key, value: seconds) { $0.tabHistorySettleDelay == delay },
                    current == delay)
        }
    }

    private static func newTabPositionChange(_ position: VerticalTabsSettings.NewTabPosition) -> Change {
        .init(key: "vertical-tabs-new-tab-position", value: position.rawValue) { $0.newTabPosition == position }
    }

    private static func closeFocusChange(_ focus: VerticalTabsSettings.CloseFocus) -> Change {
        .init(key: "tab-close-focus", value: focus.rawValue) { $0.closeFocus == focus }
    }

    /// `13`, or `13.5` for a fractional size.
    static func points(_ size: CGFloat) -> String {
        size.rounded() == size ? String(Int(size)) : String(format: "%g", Double(size))
    }

    // MARK: Items

    private static func menu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        return menu
    }

    /// A note on why an item is off or limited: a subtitle where AppKit has
    /// them, and a tooltip everywhere.
    static func annotate(_ item: NSMenuItem, _ note: String, disable: Bool) {
        if disable { item.isEnabled = false }
        item.toolTip = note
        if #available(macOS 14.4, *) { item.subtitle = note }
    }

    private func addSubmenu(_ title: String, _ submenu: NSMenu, to menu: NSMenu) {
        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
    }

    private func choicesMenu(_ choices: [Choice]) -> NSMenu {
        let menu = Self.menu()
        for choice in choices { addChoice(choice.title, to: menu, change: choice.change, on: choice.on) }
        return menu
    }

    @discardableResult
    private func addToggle(
        _ title: String, to menu: NSMenu, key: String, on: Bool,
        _ path: KeyPath<VerticalTabsSettings.ConfigValues, Bool>
    ) -> NSMenuItem {
        let value = !on
        return addChoice(title, to: menu, change: .init(key: key, value: value ? "true" : "false") {
            $0[keyPath: path] == value
        }, on: on)
    }

    @discardableResult
    private func addChoice(_ title: String, to menu: NSMenu, change: Change, on: Bool) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: #selector(applyChange(_:)), keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        item.representedObject = change
        return item
    }

    // MARK: Actions

    @objc private func applyChange(_ item: NSMenuItem) {
        guard let change = item.representedObject as? Change else { return }
        // After menu tracking ends: the reload redraws every sidebar.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                VerticalTabsConfigWriter.apply(change.key, change.value, took: change.took)
            }
        }
    }

    @objc private func openConfig() {
        DispatchQueue.main.async {
            (NSApp.delegate as? AppDelegate)?.ghostty.openConfig()
        }
    }

    @objc private func closeIdleTabs(_ item: NSMenuItem) {
        guard let selection = item.representedObject as? IdleSelection else { return }
        store?.host?.closeIdleTabs(olderThan: selection.interval, offered: selection.ids)
    }
}
