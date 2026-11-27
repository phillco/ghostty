//
//  TerminalViewContainerTests.swift
//  Ghostty
//
//  Created by Lukas on 26.02.2026.
//

import SwiftUI
import Testing
@testable import Ghostty

class MockTerminalViewContainer: TerminalViewContainer {
    var _windowCornerRadius: CGFloat?
    override var windowThemeFrameView: NSView? {
        NSView()
    }

    override var windowCornerRadius: CGFloat? {
        _windowCornerRadius
    }
}

class MockConfig: Ghostty.Config {
    internal init(backgroundBlur: Ghostty.Config.BackgroundBlur, backgroundColor: Color, backgroundOpacity: Double) {
        self._backgroundBlur = backgroundBlur
        self._backgroundColor = backgroundColor
        self._backgroundOpacity = backgroundOpacity
        super.init(config: nil)
    }

    var _backgroundBlur: Ghostty.Config.BackgroundBlur
    var _backgroundColor: Color
    var _backgroundOpacity: Double

    override var backgroundBlur: Ghostty.Config.BackgroundBlur {
        _backgroundBlur
    }

    override var backgroundColor: Color {
        _backgroundColor
    }

    override var backgroundOpacity: Double {
        _backgroundOpacity
    }
}

struct TerminalViewContainerTests {
    @MainActor @Test func narrowWindowKeepsRoomForTheTerminal() throws {
        let container = TerminalViewContainer { EmptyView() }
        let terminal = try #require(container.subviews.first)
        container.frame = .init(x: 0, y: 0, width: 600, height: 400)
        container.leadingInset = 650
        container.layoutSubtreeIfNeeded()
        #expect(container.sidebarLayoutGuide.frame.width == 450)
        #expect(terminal.frame.minX == 450)
        #expect(terminal.frame.width == 150)
        #expect(container.sidebarWidth(for: 460) == container.sidebarWidth(for: 650))

        container.setFrameSize(.init(width: 1000, height: 400))
        container.layoutSubtreeIfNeeded()
        #expect(container.sidebarLayoutGuide.frame.width == 650)
        #expect(terminal.frame.minX == 650)
        #expect(terminal.frame.width == 350)
    }

    @Test func glassAvailability() async throws {
        let view = await MockTerminalViewContainer {
            EmptyView()
        }

        let config = MockConfig(backgroundBlur: .macosGlassRegular, backgroundColor: .clear, backgroundOpacity: 1)
        await view.ghosttyConfigDidChange(config, preferredBackgroundColor: nil)
        try await Task.sleep(nanoseconds: UInt64(1e8)) // wait for the view to be setup if needed
        if #available(macOS 26.0, *) {
            #expect(view.glassEffectView != nil)
        } else {
            #expect(view.glassEffectView == nil)
        }
    }
}
