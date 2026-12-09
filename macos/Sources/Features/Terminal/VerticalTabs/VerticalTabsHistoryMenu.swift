import AppKit
import SwiftUI

/// The History drawer's options as menu items, built at click time from the
/// effective config. Like the sidebar `⋯` menu, each choice writes Ghostty's
/// config file (`VerticalTabsConfigWriter`). `shared` is every item's target,
/// so items work in any menu, whoever owns it.
@MainActor
final class VerticalTabsHistoryMenu: NSObject {
    static let shared = VerticalTabsHistoryMenu()

    /// One config line an item writes, and how to tell it took.
    struct Change {
        let key: String
        let value: String
        let took: (VerticalTabsSettings.ConfigValues) -> Bool
    }

    typealias Config = VerticalTabsSettings.ConfigValues

    /// History text sizes offered; `Default` writes 0.
    static let textSizes: [CGFloat] = [10, 11, 12, 13, 14, 15, 16]
    static let visitDwells: [TimeInterval] = [0, 1, 2, 3, 5]
    static let promoteDelays: [TimeInterval] = [0, 2, 4, 8]

    /// The drawer header's context menu: appearance, then behavior in a submenu.
    static func headerMenu(_ config: Config) -> NSMenu {
        let menu = newMenu()
        addAppearanceItems(to: menu, config: config)
        menu.addItem(.separator())
        let behavior = menu.addItem(withTitle: "Behavior", action: nil, keyEquivalent: "")
        behavior.submenu = newMenu { addBehaviorItems(to: $0, config: config) }
        menu.addItem(.separator())
        let open = menu.addItem(
            withTitle: "Open Config…", action: #selector(openConfig), keyEquivalent: "")
        open.target = shared
        return menu
    }

    /// Every History option, for a `History` submenu in the sidebar `⋯` menu.
    static func fullMenu(_ config: Config) -> NSMenu {
        newMenu {
            addAppearanceItems(to: $0, config: config)
            $0.addItem(.separator())
            addBehaviorItems(to: $0, config: config)
        }
    }

    /// Text Size and the Show in History toggles.
    static func addAppearanceItems(to menu: NSMenu, config: Config) {
        header("Text Size", in: menu)
        addChoice("Default", to: menu, change: .init(key: "vertical-tabs-history-font-size", value: "0") {
            $0.historyFontSize == nil
        }, on: config.historyFontSize == nil)
        var sizes = textSizes
        if let custom = config.historyFontSize, !sizes.contains(custom) { sizes = (sizes + [custom]).sorted() }
        for size in sizes {
            let points = size.rounded() == size ? String(Int(size)) : String(format: "%g", Double(size))
            addChoice("\(points) pt", to: menu, change: .init(key: "vertical-tabs-history-font-size", value: points) {
                $0.historyFontSize == size
            }, on: config.historyFontSize == size)
        }

        menu.addItem(.separator())
        addShowItems(to: menu, config: config)
    }

    /// The Show in History row-indicator toggles.
    static func addShowItems(to menu: NSMenu, config: Config) {
        header("Show in History", in: menu)
        addToggle("Status Indicator", to: menu, key: "vertical-tabs-history-show-status",
                  on: config.historyShowStatus, \.historyShowStatus)
        addToggle("Group Color Bar", to: menu, key: "vertical-tabs-history-show-group-dot",
                  on: config.historyShowGroupDot, \.historyShowGroupDot)
        addToggle("Project Icons", to: menu, key: "vertical-tabs-history-show-project-icons",
                  on: config.historyShowProjectIcons, \.historyShowProjectIcons)
        addToggle("Platform Icons", to: menu, key: "vertical-tabs-history-show-platform-icons",
                  on: config.historyShowPlatformIcons, \.historyShowPlatformIcons)
        addToggle("Project Labels", to: menu, key: "vertical-tabs-history-show-folders",
                  on: config.historyShowFolders, \.historyShowFolders)
        addToggle("Idle Time", to: menu, key: "vertical-tabs-history-show-idle-time",
                  on: config.historyShowIdleTime, \.historyShowIdleTime)
    }

    /// Visit Dwell, Commit on Input/Scroll and Promote Delay: what history records.
    static func addBehaviorItems(to menu: NSMenu, config: Config) {
        let dwell = menu.addItem(withTitle: "Visit Dwell", action: nil, keyEquivalent: "")
        dwell.toolTip = "How long a tab must stay focused before history records it"
        dwell.submenu = newMenu { sub in
            for seconds in durations(visitDwells, current: config.tabHistoryVisitDwell) {
                addChoice(seconds == 0 ? "Off (Record Immediately)" : label(seconds), to: sub,
                          change: .init(key: "tab-history-visit-dwell", value: value(seconds)) {
                              $0.tabHistoryVisitDwell == seconds
                          }, on: config.tabHistoryVisitDwell == seconds)
            }
        }
        let input = addToggle("Commit on Input", to: menu, key: "tab-history-commit-on-input",
                              on: config.tabHistoryCommitOnInput, \.tabHistoryCommitOnInput)
        input.toolTip = "Typing, pasting or dictating into a tab records it at once"
        let scroll = addToggle("Commit on Scroll", to: menu, key: "tab-history-commit-on-scroll",
                               on: config.tabHistoryCommitOnScroll, \.tabHistoryCommitOnScroll)
        scroll.toolTip = "Scrolling a tab's terminal records it at once"
        if config.tabHistoryVisitDwell == 0 {
            for item in [input, scroll] { item.isEnabled = false }
        }

        let promote = menu.addItem(withTitle: "Promote Delay", action: nil, keyEquivalent: "")
        promote.toolTip = "How long a tab reached by Back or Forward must stay focused before it becomes the newest entry"
        promote.submenu = newMenu { sub in
            for seconds in durations(promoteDelays, current: config.tabHistorySettleDelay) {
                addChoice(seconds == 0 ? "Off" : label(seconds), to: sub,
                          change: .init(key: "tab-history-settle-delay", value: value(seconds)) {
                              $0.tabHistorySettleDelay == seconds
                          }, on: config.tabHistorySettleDelay == seconds)
            }
        }
    }

    // MARK: Building

    private static func newMenu(_ build: (NSMenu) -> Void = { _ in }) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        build(menu)
        return menu
    }

    /// The presets plus a hand-set value, ascending.
    private static func durations(_ presets: [TimeInterval], current: TimeInterval) -> [TimeInterval] {
        presets.contains(current) ? presets : (presets + [current]).sorted()
    }

    private static func label(_ seconds: TimeInterval) -> String { "\(value(seconds)) s" }

    private static func value(_ seconds: TimeInterval) -> String { String(format: "%g", seconds) }

    private static func header(_ title: String, in menu: NSMenu) {
        if #available(macOS 14, *) {
            menu.addItem(.sectionHeader(title: title))
        } else {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
        }
    }

    @discardableResult
    private static func addToggle(
        _ title: String, to menu: NSMenu, key: String, on: Bool, _ path: KeyPath<Config, Bool>
    ) -> NSMenuItem {
        let value = !on
        return addChoice(title, to: menu, change: .init(key: key, value: value ? "true" : "false") {
            $0[keyPath: path] == value
        }, on: on)
    }

    @discardableResult
    private static func addChoice(_ title: String, to menu: NSMenu, change: Change, on: Bool) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: #selector(applyChange(_:)), keyEquivalent: "")
        item.target = shared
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
}

/// Shows an AppKit context menu on right-click (or Control-click) over the
/// view it overlays, without blocking its other clicks or hover: hit testing
/// only claims the point while a context-menu click is being dispatched.
struct VerticalTabsContextMenuCatcher: NSViewRepresentable {
    let menu: () -> NSMenu

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.menuBuilder = menu
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.menuBuilder = menu
    }

    final class CatcherView: NSView {
        var menuBuilder: (() -> NSMenu)?

        static func isContextClick(_ event: NSEvent) -> Bool {
            switch event.type {
            case .rightMouseDown: return true
            case .leftMouseDown: return event.modifierFlags.contains(.control)
            default: return false
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, Self.isContextClick(event) else { return nil }
            return super.hitTest(point)
        }

        override func rightMouseDown(with event: NSEvent) { showMenu(event) }

        override func mouseDown(with event: NSEvent) {
            guard Self.isContextClick(event) else { return super.mouseDown(with: event) }
            showMenu(event)
        }

        private func showMenu(_ event: NSEvent) {
            guard let menu = menuBuilder?() else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }
}
