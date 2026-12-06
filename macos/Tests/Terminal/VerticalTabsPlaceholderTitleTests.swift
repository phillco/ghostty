import Combine
import Testing
@testable import Ghostty

/// `ag`'s frame-0 placeholder titles: U+2063 decoded at the surface's title
/// ingress, kept under overrides, and watched by the sidebar.
struct VerticalTabsPlaceholderTitleTests {
    typealias TerminalTitle = VerticalTabs.TerminalTitle
    typealias State = VerticalTabs.SurfaceTitleState

    // MARK: Decoding

    @Test(arguments: [
        ("\u{2063}\u{2060}New Session in ghostty", "\u{2060}New Session in ghostty"),
        ("New Session in ghostty\u{2063}\u{2060}", "New Session in ghostty\u{2060}"),
        ("Resu\u{2063}ming gem-1…\u{2060}", "Resuming gem-1…\u{2060}"),
        ("\u{2063}a\u{2063}b\u{2063}\u{2063}c\u{2063}", "abc"),
        ("\u{2063}", ""),
    ])
    func theMarkerIsStrippedAndTheWordJoinerKept(raw: String, text: String) {
        let title = TerminalTitle(raw: raw)
        #expect(title == .init(text: text, isPlaceholder: true))
        #expect(!title.text.unicodeScalars.contains("\u{2063}"))
        #expect(title.text.unicodeScalars.filter { $0 == "\u{2060}" }.count
            == raw.unicodeScalars.filter { $0 == "\u{2060}" }.count)
    }

    @Test(arguments: ["zsh", "", "\u{2060}Agent Title", "✳ Claude Code", "👩‍💻 dev"])
    func anUnmarkedTitleIsUntouched(raw: String) {
        #expect(TerminalTitle(raw: raw) == .init(text: raw))
    }

    // MARK: Overrides

    @Test func aTerminalPlaceholderIsShown() {
        var state = State()
        state.receive(.init(raw: "\u{2063}New Session in x"))
        #expect(state.shown == .init(text: "New Session in x", isPlaceholder: true))
        #expect(state.override == nil)
    }

    @Test func anOverrideIsUprightAndClearingRestoresThePlaceholder() {
        var state = State()
        state.receive(.init(raw: "\u{2063}New Session in x"))
        state.setOverride("Mine")
        #expect(state.shown == .init(text: "Mine"))
        #expect(state.override == "Mine")
        state.setOverride(nil)
        #expect(state.shown == .init(text: "New Session in x", isPlaceholder: true))
        #expect(state.override == nil)
    }

    @Test func titlesUnderAnOverrideKeepTheirFlagForWhenItClears() {
        var state = State()
        state.receive(.init(text: "zsh"))
        state.setOverride("Mine")
        state.receive(.init(raw: "\u{2063}Resuming gem-1…"))
        #expect(state.shown == .init(text: "Mine"))
        // Re-setting the override keeps the terminal's latest title under it.
        state.setOverride("Mine 2")
        state.setOverride("")
        #expect(state.shown == .init(text: "Resuming gem-1…", isPlaceholder: true))

        state.setOverride("Mine")
        state.receive(.init(text: "Settled"))
        state.setOverride(nil)
        #expect(state.shown == .init(text: "Settled"))
    }

    @Test func clearingWithoutAnOverrideChangesNothing() {
        var state = State()
        state.receive(.init(raw: "\u{2063}x"))
        let before = state
        state.setOverride(nil)
        #expect(state == before)
    }

    @Test func aRestoredUserTitleStaysAnOverride() {
        var state = State()
        state.restore("Saved", isUserSet: true)
        #expect(state.override == "Saved")
        state.receive(.init(text: "zsh"))
        #expect(state.shown.text == "Saved")

        state.restore("Plain", isUserSet: false)
        #expect(state.override == nil)
        state.receive(.init(text: "zsh"))
        #expect(state.shown.text == "zsh")
    }

    // MARK: Sidebar refreshes

    @Test func aStyleOnlyChangeIsNotDeduplicatedAway() {
        let title = CurrentValueSubject<String, Never>("New Session in x")
        let placeholder = CurrentValueSubject<Bool, Never>(true)
        var seen: [TerminalTitle] = []
        let cancellable = VerticalTabs.surfaceTitleChanges(title: title, isPlaceholder: placeholder)
            .sink { seen.append($0) }
        defer { cancellable.cancel() }

        // Subscribing isn't a change.
        #expect(seen.isEmpty)
        placeholder.send(false)
        #expect(seen == [.init(text: "New Session in x")])
        placeholder.send(true)
        #expect(seen.last == .init(text: "New Session in x", isPlaceholder: true))
        #expect(seen.count == 2)
        // Reassigning the same title and flag is still deduplicated.
        title.send("New Session in x")
        placeholder.send(true)
        #expect(seen.count == 2)
        title.send("Other")
        #expect(seen.last == .init(text: "Other", isPlaceholder: true))
        #expect(seen.count == 3)
    }
}
