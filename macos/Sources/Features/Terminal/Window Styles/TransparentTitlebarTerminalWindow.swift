import AppKit

/// A terminal window style that provides a transparent titlebar effect. With this effect, the titlebar
/// matches the background color of the window.
class TransparentTitlebarTerminalWindow: TerminalWindow {
    /// Stores the last surface configuration to reapply appearance when needed.
    /// This is necessary because various macOS operations (tab switching, tab bar
    /// visibility changes) can reset the titlebar appearance.
    private(set) var lastSurfaceConfig: Ghostty.SurfaceView.DerivedConfig?

    /// The pending delayed macOS 27 glass pass; a newer request replaces it.
    private var glassWorkItem: DispatchWorkItem?

    // MARK: NSWindow

    override func becomeMain() {
        super.becomeMain()

        guard let lastSurfaceConfig else { return }
        syncAppearance(lastSurfaceConfig)

        // This is a nasty edge case. If we're going from 2 to 1 tab and the tab bar
        // automatically disappears, then we need to resync our appearance because
        // at some point macOS replaces the tab views.
        if tabGroup?.windows.count ?? 0 == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in
                self?.syncAppearance(self?.lastSurfaceConfig ?? lastSurfaceConfig)
            }
        }
    }

    /// The group's windows, selection or tab bar changed (AppKit may have
    /// replaced the tab bar and titlebar views): reapply our titlebar.
    /// Only the selected tab gets this; see `TerminalTabGroupObserver`.
    override func tabGroupDidChange() {
        super.tabGroupDidChange()
        guard let lastSurfaceConfig else { return }
        syncAppearance(lastSurfaceConfig)
    }

    override func update() {
        super.update()

        // On macOS 13 to 15, we need to hide the NSVisualEffectView in order to allow our
        // titlebar to be truly transparent.
        if #unavailable(macOS 26) {
            if !effectViewIsHidden {
                hideEffectView()
            }
        }
    }

    // MARK: Appearance

    override func desiredAppearance(for surfaceConfig: Ghostty.SurfaceView.DerivedConfig) -> NSAppearance? {
        // Match the terminal's background color.
        guard let preferredBackgroundColor else { return super.desiredAppearance(for: surfaceConfig) }
        return NSAppearance(named: preferredBackgroundColor.isLightColor ? .aqua : .darkAqua)
    }

    override func syncAppearance(_ surfaceConfig: Ghostty.SurfaceView.DerivedConfig) {
        // Save our config in case we need to reapply, even while hidden: it's
        // what this tab reapplies once selected.
        lastSurfaceConfig = surfaceConfig

        super.syncAppearance(surfaceConfig)

        // The titlebar views are only worth fixing up on the tab that shows them.
        guard isVisible, isSelectedTab else { return }

        if #available(macOS 26.0, *) {
            syncAppearanceTahoe(surfaceConfig)
        } else {
            syncAppearanceVentura(surfaceConfig)
        }
    }

    @available(macOS 26.0, *)
    private func syncAppearanceTahoe(_ surfaceConfig: Ghostty.SurfaceView.DerivedConfig) {
        // When we have transparency, we need to set the titlebar background to match the
        // window background but with opacity. The window background is set using the
        // "preferred background color" property.
        //
        // Even if we aren't transparent, we still set this because this becomes the
        // color of the titlebar in native fullscreen view.
        if let titlebarView = titlebarContainer?.firstDescendant(withClassName: "NSTitlebarView") {
            titlebarView.wantsLayer = true

            // For glass background styles, use a transparent titlebar to let the glass effect show through
            // Only apply this for transparent and tabs titlebar styles
            let isGlassStyle = derivedConfig.backgroundBlur.isGlassStyle
            let isTransparentTitlebar = derivedConfig.macosTitlebarStyle == .transparent ||
            derivedConfig.macosTitlebarStyle == .tabs

            let color = (isGlassStyle && isTransparentTitlebar)
                ? NSColor.clear.cgColor
                : preferredBackgroundColor?.cgColor
            if titlebarView.layer?.backgroundColor != color { titlebarView.layer?.backgroundColor = color }
        }

        // In all cases, we have to hide the background view since this has multiple subviews
        // that force a background color.
        if let titlebarBackgroundView, !titlebarBackgroundView.isHidden { titlebarBackgroundView.isHidden = true }

        if #available(macOS 27.0, *) {
            // Add some delay to cover the cases where:
            // 1. AppKit resets the style after exiting fullscreen
            // 2. AppKit resets the style after adding a new tab
            scheduleGlassPass()
        }

    }

    @available(macOS 13.0, *)
    private func syncAppearanceVentura(_ surfaceConfig: Ghostty.SurfaceView.DerivedConfig) {
        guard let titlebarContainer else { return }

        // Setup the titlebar background color to match ours
        titlebarContainer.wantsLayer = true
        titlebarContainer.layer?.backgroundColor = preferredBackgroundColor?.cgColor

        // See the docs for the function that sets this to true on why
        effectViewIsHidden = false

        // Necessary to not draw the border around the title
        titlebarAppearsTransparent = true
    }

    /// Runs `reduceTabBarBackgroundGoldenGate` in 50ms, once per burst, if this
    /// tab is still the one showing.
    @available(macOS 27.0, *)
    final func scheduleGlassPass() {
        glassWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.glassWorkItem = nil
            guard self.isVisible, self.isSelectedTab else { return }
            self.reduceTabBarBackgroundGoldenGate()
        }
        glassWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50), execute: item)
    }

    @available(macOS 27.0, *)
    final func reduceTabBarBackgroundGoldenGate() {
        titlebarContainer?.firstDescendant(withClassName: "NSSubduedGlassEffectView")?.subviews.first?.alphaValue = 0.5
    }

    // MARK: View Finders

    private var titlebarBackgroundView: NSView? {
        titlebarContainer?.firstDescendant(withClassName: "NSTitlebarBackgroundView")
    }

    // MARK: macOS 13 to 15

    // We only need to set this once, but need to do it after the window has been created in order
    // to determine if the theme is using a very dark background, in which case we don't want to
    // remove the effect view if the default tab bar is being used since the effect created in
    // `updateTabsForVeryDarkBackgrounds` creates a confusing visual design.
    private var effectViewIsHidden = false

    private func hideEffectView() {
        guard !effectViewIsHidden else { return }

        // By hiding the visual effect view, we allow the window's (or titlebar's in this case)
        // background color to show through. If we were to set `titlebarAppearsTransparent` to true
        // the selected tab would look fine, but the unselected ones and new tab button backgrounds
        // would be an opaque color. When the titlebar isn't transparent, however, the system applies
        // a compositing effect to the unselected tab backgrounds, which makes them blend with the
        // titlebar's/window's background.
        if let effectView = titlebarContainer?.descendants(withClassName: "NSVisualEffectView").first {
            effectView.isHidden = true
        }

        effectViewIsHidden = true
    }
}
