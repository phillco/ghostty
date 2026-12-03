import AppKit
import Testing
@testable import Ghostty
import SwiftUI

@Suite
struct ConfigTests {
    // MARK: - Boolean Properties

    @Test func initialWindowDefaultsToTrue() throws {
        let config = try TemporaryConfig("")
        #expect(config.initialWindow == true)
    }

    @Test func initialWindowSetToFalse() throws {
        let config = try TemporaryConfig("initial-window = false")
        #expect(config.initialWindow == false)
    }

    @Test func quitAfterLastWindowClosedDefaultsToFalse() throws {
        let config = try TemporaryConfig("")
        #expect(config.shouldQuitAfterLastWindowClosed == false)
    }

    @Test func quitAfterLastWindowClosedSetToTrue() throws {
        let config = try TemporaryConfig("quit-after-last-window-closed = true")
        #expect(config.shouldQuitAfterLastWindowClosed == true)
    }

    @Test func windowStepResizeDefaultsToFalse() throws {
        let config = try TemporaryConfig("")
        #expect(config.windowStepResize == false)
    }

    @Test func focusFollowsMouseDefaultsToFalse() throws {
        let config = try TemporaryConfig("")
        #expect(config.focusFollowsMouse == false)
    }

    @Test func focusFollowsMouseSetToTrue() throws {
        let config = try TemporaryConfig("focus-follows-mouse = true")
        #expect(config.focusFollowsMouse == true)
    }

    @Test func windowDecorationsDefaultsToTrue() throws {
        let config = try TemporaryConfig("")
        #expect(config.windowDecorations == true)
    }

    @Test func windowDecorationsNone() throws {
        let config = try TemporaryConfig("window-decoration = none")
        #expect(config.windowDecorations == false)
    }

    @Test func macosWindowShadowDefaultsToTrue() throws {
        let config = try TemporaryConfig("")
        #expect(config.macosWindowShadow == true)
    }

    @Test func maximizeDefaultsToFalse() throws {
        let config = try TemporaryConfig("")
        #expect(config.maximize == false)
    }

    @Test func maximizeSetToTrue() throws {
        let config = try TemporaryConfig("maximize = true")
        #expect(config.maximize == true)
    }

    // MARK: - String / Optional String Properties

    @Test func titleDefaultsToNil() throws {
        let config = try TemporaryConfig("")
        #expect(config.title == nil)
    }

    @Test func titleSetToCustomValue() throws {
        let config = try TemporaryConfig("title = My Terminal")
        #expect(config.title == "My Terminal")
    }

    @Test func windowTitleFontFamilyDefaultsToNil() throws {
        let config = try TemporaryConfig("")
        #expect(config.windowTitleFontFamily == nil)
    }

    @Test func windowTitleFontFamilySetToValue() throws {
        let config = try TemporaryConfig("window-title-font-family = Menlo")
        #expect(config.windowTitleFontFamily == "Menlo")
    }

    // MARK: - Enum Properties

    @Test func macosTitlebarStyleDefaultsToTransparent() throws {
        let config = try TemporaryConfig("")
        #expect(config.macosTitlebarStyle == .transparent)
    }

    @Test(arguments: [
        ("native", Ghostty.Config.MacOSTitlebarStyle.native),
        ("transparent", Ghostty.Config.MacOSTitlebarStyle.transparent),
        ("tabs", Ghostty.Config.MacOSTitlebarStyle.tabs),
        ("hidden", Ghostty.Config.MacOSTitlebarStyle.hidden),
    ])
    func macosTitlebarStyleValues(raw: String, expected: Ghostty.Config.MacOSTitlebarStyle) throws {
        let config = try TemporaryConfig("macos-titlebar-style = \(raw)")
        #expect(config.macosTitlebarStyle == expected)
    }

    @Test func resizeOverlayDefaultsToAfterFirst() throws {
        let config = try TemporaryConfig("")
        #expect(config.resizeOverlay == .after_first)
    }

    @Test(arguments: [
        ("always", Ghostty.Config.ResizeOverlay.always),
        ("never", Ghostty.Config.ResizeOverlay.never),
        ("after-first", Ghostty.Config.ResizeOverlay.after_first),
    ])
    func resizeOverlayValues(raw: String, expected: Ghostty.Config.ResizeOverlay) throws {
        let config = try TemporaryConfig("resize-overlay = \(raw)")
        #expect(config.resizeOverlay == expected)
    }

    @Test func resizeOverlayPositionDefaultsToCenter() throws {
        let config = try TemporaryConfig("")
        #expect(config.resizeOverlayPosition == .center)
    }

    @Test func macosIconDefaultsToOfficial() throws {
        let config = try TemporaryConfig("")
        #expect(config.macosIcon == .official)
    }

    @Test func macosIconFrameDefaultsToAluminum() throws {
        let config = try TemporaryConfig("")
        #expect(config.macosIconFrame == .aluminum)
    }

    @Test func macosWindowButtonsDefaultsToVisible() throws {
        let config = try TemporaryConfig("")
        #expect(config.macosWindowButtons == .visible)
    }

    @Test func scrollbarDefaultsToSystem() throws {
        let config = try TemporaryConfig("")
        #expect(config.scrollbar == .system)
    }

    @Test func scrollbarSetToNever() throws {
        let config = try TemporaryConfig("scrollbar = never")
        #expect(config.scrollbar == .never)
    }

    // MARK: - Numeric Properties

    @Test func backgroundOpacityDefaultsToOne() throws {
        let config = try TemporaryConfig("")
        #expect(config.backgroundOpacity == 1.0)
    }

    @Test func backgroundOpacitySetToCustom() throws {
        let config = try TemporaryConfig("background-opacity = 0.5")
        #expect(config.backgroundOpacity == 0.5)
    }

    @Test func windowPositionDefaultsToNil() throws {
        let config = try TemporaryConfig("")
        #expect(config.windowPositionX == nil)
        #expect(config.windowPositionY == nil)
    }

    // MARK: - Config Loading

    @Test func loadedIsTrueForValidConfig() throws {
        let config = try TemporaryConfig("")
        #expect(config.loaded == true)
    }

    @Test func unfinalizedConfigIsLoaded() throws {
        let config = try TemporaryConfig("", finalize: false)
        #expect(config.loaded == true)
    }

    @Test func reloadConfig() throws {
        let config = try TemporaryConfig("background-opacity = 0.5")
        #expect(config.backgroundOpacity == 0.5)

        try config.reload("background-opacity = 0.7")
        #expect(config.backgroundOpacity == 0.7)
    }

    @Test func defaultConfigIsLoaded() throws {
        let config = try TemporaryConfig("")
        #expect(config.optionalAutoUpdateChannel != nil) // release or tip
        let config1 = try TemporaryConfig("", finalize: false)
        #expect(config1.optionalAutoUpdateChannel == nil)
    }

    @Test func errorsEmptyForValidConfig() throws {
        let config = try TemporaryConfig("")
        #expect(config.errors.isEmpty)
    }

    @Test func errorsReportedForInvalidConfig() throws {
        let config = try TemporaryConfig("not-a-real-key = value")
        #expect(!config.errors.isEmpty)
    }

    // MARK: - Multiple Config Lines

    @Test func verticalTabsSlotDefaults() throws {
        let config = try TemporaryConfig("")
        #expect(VerticalTabsSettings.ConfigValues(config) == .init())
        #expect(VerticalTabsSettings.ConfigValues(Ghostty.Config(config: nil)) == .init())
    }

    @Test(arguments: VerticalTabsSettings.LeadingSlot.allCases)
    func verticalTabsLeadingSlots(_ slot: VerticalTabsSettings.LeadingSlot) throws {
        let config = try TemporaryConfig("vertical-tabs-leading-top = \(slot.rawValue)")
        #expect(config.errors.isEmpty)
        #expect(VerticalTabsSettings.ConfigValues(config) == .init(leadingTop: slot))

        let bottom = try TemporaryConfig("vertical-tabs-leading-bottom = \(slot.rawValue)")
        #expect(bottom.errors.isEmpty)
        #expect(VerticalTabsSettings.ConfigValues(bottom) == .init(leadingBottom: slot))
    }

    @Test(arguments: VerticalTabsSettings.TrailingSlot.allCases)
    func verticalTabsTrailingSlots(_ slot: VerticalTabsSettings.TrailingSlot) throws {
        let config = try TemporaryConfig("vertical-tabs-trailing-top = \(slot.rawValue)")
        #expect(config.errors.isEmpty)
        #expect(VerticalTabsSettings.ConfigValues(config) == .init(trailingTop: slot))

        let bottom = try TemporaryConfig("vertical-tabs-trailing-bottom = \(slot.rawValue)")
        #expect(bottom.errors.isEmpty)
        #expect(VerticalTabsSettings.ConfigValues(bottom) == .init(trailingBottom: slot))
    }

    @Test(arguments: [
        ("jobs", VerticalTabsSettings.ConfigValues(showJobs: false)),
        ("folders", .init(showFolders: false)),
        ("idle-time", .init(showIdleTime: false)),
        ("shortcuts", .init(showShortcuts: false)),
        ("history", .init(showHistory: false)),
    ])
    func verticalTabsVisibilityKeys(suffix: String, expected: VerticalTabsSettings.ConfigValues) throws {
        let config = try TemporaryConfig("vertical-tabs-show-\(suffix) = false")
        #expect(config.errors.isEmpty)
        #expect(VerticalTabsSettings.ConfigValues(config) == expected)
    }

    @Test func multipleConfigValues() throws {
        let config = try TemporaryConfig("""
        initial-window = false
        quit-after-last-window-closed = true
        maximize = true
        focus-follows-mouse = true
        """)
        #expect(config.initialWindow == false)
        #expect(config.shouldQuitAfterLastWindowClosed == true)
        #expect(config.maximize == true)
        #expect(config.focusFollowsMouse == true)
    }

    // MARK: - Keybind

    @MainActor @Test
    func uppercasedLetterShouldBeNormalized() throws {
        let config = try TemporaryConfig("""
        keybind=cmd+L=goto_split:left
        """)
        let shortcut = try #require(config.keyboardShortcut(for: "goto_split:left"))
        #expect(shortcut == .init("l", modifiers: [.command]))

        let config2 = try TemporaryConfig("""
        keybind=cmd+Ä=goto_split:left
        """)
        let shortcut2 = try #require(config2.keyboardShortcut(for: "goto_split:left"))
        #expect(shortcut2 == .init("ä", modifiers: [.command]))
    }

    @MainActor @Test
    func emptyConfigShouldBeHaveDefaultShortcut() throws {
        let config = try TemporaryConfig("")
        let newWindow = try #require(config.keyboardShortcut(for: "new_window"))
        #expect(newWindow == .init("n", modifiers: [.command]))
    }

    @MainActor @Test
    func tabHistoryAndSplitShortcutsSyncIndependently() throws {
        let config = try TemporaryConfig("")
        let manager = Ghostty.MenuShortcutManager()
        let back = NSMenuItem()
        let forward = NSMenuItem()
        let previousSplit = NSMenuItem()
        let nextSplit = NSMenuItem()
        manager.syncMenuShortcut(config, action: "tab_history_back", menuItem: back)
        manager.syncMenuShortcut(config, action: "tab_history_forward", menuItem: forward)
        manager.syncMenuShortcut(config, action: "goto_split:previous", menuItem: previousSplit)
        manager.syncMenuShortcut(config, action: "goto_split:next", menuItem: nextSplit)
        #expect(back.keyEquivalent == "[")
        #expect(back.keyEquivalentModifierMask == .command)
        #expect(forward.keyEquivalent == "]")
        #expect(forward.keyEquivalentModifierMask == .command)
        #expect(previousSplit.keyEquivalent.isEmpty)
        #expect(nextSplit.keyEquivalent.isEmpty)

        let rebound = try TemporaryConfig("""
        keybind=super+[=goto_split:previous
        keybind=super+opt+[=tab_history_back
        """)
        manager.reset()
        manager.syncMenuShortcut(rebound, action: "tab_history_back", menuItem: back)
        manager.syncMenuShortcut(rebound, action: "goto_split:previous", menuItem: previousSplit)
        #expect(back.keyEquivalent == "[")
        #expect(back.keyEquivalentModifierMask == [.command, .option])
        #expect(previousSplit.keyEquivalent == "[")
        #expect(previousSplit.keyEquivalentModifierMask == .command)
    }

    // MARK: - Tab flow

    @Test func newTabPositionDefaultsToInheritAndCloseFocusToAdjacent() throws {
        let config = try TemporaryConfig("")
        #expect(config.verticalTabsNewTabPosition == .inherit)
        #expect(config.tabCloseFocus == .adjacent)
    }

    @Test(arguments: [
        // vertical-tabs-new-tab-position, window-new-tab-position, group by project, sidebar on → effective
        ("inherit", "current", false, true, "current"),
        ("inherit", "end", false, true, "end"),
        ("current", "end", true, true, "current"),
        ("end", "current", false, true, "end"),
        ("grouped-end", "current", true, true, "end"),
        ("grouped-end", "current", false, true, "current"),
        ("grouped-end", "end", false, true, "end"),
        // The sidebar off: only window-new-tab-position counts.
        ("end", "current", true, false, "current"),
        ("grouped-end", "current", true, false, "current"),
    ])
    func newTabPosition(
        _ position: String, _ window: String, _ grouped: Bool, _ verticalTabs: Bool, _ expected: String
    ) throws {
        let config = try TemporaryConfig("""
        vertical-tabs-new-tab-position = \(position)
        window-new-tab-position = \(window)
        vertical-tabs-group-by-project = \(grouped)
        """)
        #expect(config.verticalTabsNewTabPosition.rawValue == position)
        #expect(TerminalController.newTabPosition(config, verticalTabs: verticalTabs) == expected)
    }

    @Test func tabCloseFocusHistory() throws {
        let config = try TemporaryConfig("tab-close-focus = history")
        #expect(config.tabCloseFocus == .history)
        #expect(VerticalTabsSettings.ConfigValues(config).closeFocus == .history)
    }
}
