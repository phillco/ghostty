import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Ghostty

/// `project-icons.toml`: parsing, path normalization and matching.
struct VerticalTabsProjectIconsTests {
    typealias Icons = VerticalTabs.ProjectIcons
    typealias Icon = VerticalTabs.ProjectIcon

    private let home = "/Users/p"

    private func parse(_ text: String) -> Icons.Config { Icons.parse(text, home: home) }

    private func icon(
        _ path: String?, _ config: Icons.Config, apps: [String: String] = [:]
    ) -> Icon? {
        Icons.icon(forPath: path, config: config, home: home) { apps[$0] }
    }

    // MARK: Parsing

    @Test func parsesEveryIconSource() throws {
        let config = parse("""
        # Shared with Clarc.
        [projects."~/src/ports/ghostty"]
        app = "~/Applications/Ghostty Phil.app"

        [projects."~/bin"]   # trailing comment
        emoji = "🧰"

        [projects.'/opt/tools']
        sf_symbol = "wrench.and.screwdriver.fill"
        color = "#FF8000"

        [projects."~/src/notes"]
        glyph = "\\uF02D"
        """)
        #expect(config.warnings.isEmpty)
        #expect(config.entries.map(\.path) == ["/Users/p/src/ports/ghostty", "/Users/p/bin", "/opt/tools", "/Users/p/src/notes"])
        #expect(config.entries.map(\.icon) == [
            Icon(source: .app(path: "/Users/p/Applications/Ghostty Phil.app"), project: "ghostty"),
            Icon(source: .emoji("🧰"), project: "bin"),
            Icon(source: .sfSymbol("wrench.and.screwdriver.fill"), tint: .rgb(red: 1, green: 128.0 / 255, blue: 0),
                 project: "tools"),
            Icon(source: .glyph("\u{F02D}"), tint: .auto, project: "notes"),
        ])
    }

    @Test func tintRules() throws {
        let config = parse("""
        [projects."/a"]
        sf_symbol = "star"
        color = "auto"
        [projects."/b"]
        emoji = "🤖"
        color = "#0f0"
        [projects."/c"]
        emoji = "🤖"
        tint = true
        [projects."/d"]
        app = "/Applications/X.app"
        tint = true
        color = "00FF00"
        """)
        #expect(config.warnings.isEmpty)
        #expect(config.entries.map(\.icon.tint) == [
            .auto,
            .none, // emoji and apps keep their colors unless `tint = true`
            .auto,
            .rgb(red: 0, green: 1, blue: 0),
        ])
    }

    @Test func stringsAndKeys() {
        let config = parse(#"""
        [ projects . "~/odd \"quoted\" dir" ]
        "emoji" = 'C:\no\escapes'
        [projects.bare_key-1]
        emoji = "\u00e9\t"
        """#)
        #expect(config.entries.first?.path == #"/Users/p/odd "quoted" dir"#)
        #expect(config.entries.first?.icon.source == .emoji(#"C:\no\escapes"#))
        // A bare key isn't an absolute path: skipped with a warning.
        #expect(config.entries.count == 1)
        #expect(config.warnings == ["line 3: bare_key-1: not an absolute or ~ path"])
        let relative = parse("[projects.bare]\nemoji = \"x\"")
        #expect(relative.entries.isEmpty)
        #expect(relative.warnings.count == 1)
    }

    @Test func malformedLinesAreSkippedNotFatal() {
        let config = parse("""
        [projects."~/a"
        emoji = "lost"
        [projects."~/b"]
        emoji = "🅱️"
        oops
        color = #fff
        note = 3
        unterminated = "abc
        multi = \"\"\"x\"\"\"
        emoji2 = "ok" trailing
        [projects."~/c"]
        color = "#zzzzzz"
        sf_symbol = "star"
        [projects."~/d"]
        exact = true
        [other.table]
        emoji = "ignored"
        [[array]]
        title = "ignored"
        [projects."~/e"]
        emoji = "🅴"
        """)
        // ~/a's header was malformed, so its key had no table; ~/c's color and
        // ~/d's missing source drop those entries.
        #expect(config.entries.map(\.path) == ["/Users/p/b", "/Users/p/e"])
        #expect(config.entries.first?.icon.source == .emoji("🅱️"))
        #expect(config.warnings.count == 9)
        #expect(config.warnings.first == "line 1: malformed table header")
    }

    @Test func appPathsAreNotFoldedLikeWorktrees() {
        let config = parse("""
        [projects."~/repo"]
        app = "~/repo.worktrees/branch/build/Demo.app"
        """)
        #expect(config.entries.first?.path == "/Users/p/repo")
        #expect(config.entries.first?.icon.source == .app(path: "/Users/p/repo.worktrees/branch/build/Demo.app"))
    }

    @Test func laterTablesForTheSamePathWin() {
        let config = parse("""
        [projects."~/x"]
        emoji = "1"
        [projects."~/x/"]
        emoji = "2"
        """)
        #expect(config.entries.map(\.icon.source) == [.emoji("2")])
    }

    @Test func sourcePrecedenceIsAppEmojiSymbolGlyph() {
        let config = parse("""
        [projects."/x"]
        glyph = "g"
        sf_symbol = "s"
        emoji = "e"
        """)
        #expect(config.entries.first?.icon.source == .emoji("e"))
    }

    @Test(arguments: [("#FF0000", true), ("ff0000", true), ("#f00", true), ("#ff00", false), ("#gg0000", false), ("", false)])
    func colors(text: String, valid: Bool) {
        #expect((Icons.parseColor(text) != nil) == valid)
    }

    // MARK: Paths

    @Test(arguments: [
        ("~", "/Users/p"),
        ("~/", "/Users/p"),
        ("~/src//ghostty/", "/Users/p/src/ghostty"),
        ("/a/./b/../c", "/a/c"),
        ("file:///Users/p/bin/", "/Users/p/bin"),
        ("/Users/p/src/ports/ghostty.worktrees/2026-11-22-x", "/Users/p/src/ports/ghostty"),
        ("/Users/p/src/ports/ghostty.worktrees/2026-11-22-x/macos/Sources", "/Users/p/src/ports/ghostty/macos/Sources"),
        ("/Users/p/src/a.worktrees", "/Users/p/src/a.worktrees"),
        ("/Users/p/src/.worktrees/x", "/Users/p/src/.worktrees/x"),
        ("/", "/"),
    ])
    func normalizes(raw: String, expected: String) {
        #expect(Icons.normalize(raw, home: home) == expected)
    }

    @Test func relativePathsDontNormalize() {
        #expect(Icons.normalize("src/x", home: home) == nil)
        #expect(Icons.normalize("", home: home) == nil)
        #expect(Icons.normalize("~other/x", home: home) == nil)
    }

    // MARK: Matching

    private var seeded: Icons.Config {
        parse("""
        [projects."~/src/ports/ghostty"]
        app = "/Users/p/Applications/Ghostty Phil.app"
        [projects."~/src/Clarc-observer"]
        app = "/Users/p/Applications/Clarc Observer.app"
        [projects."~/src"]
        emoji = "📁"
        [projects."~/bin"]
        emoji = "🧰"
        [projects."~"]
        emoji = "🏠"
        exact = true
        """)
    }

    @Test func longestPrefixWins() {
        #expect(icon("/Users/p/src/ports/ghostty/macos", seeded)?.project == "ghostty")
        #expect(icon("/Users/p/src/ports/ghostty", seeded)?.project == "ghostty")
        #expect(icon("/Users/p/src/agentic", seeded)?.project == "src")
        #expect(icon("/Users/p/bin/pc", seeded)?.source == .emoji("🧰"))
    }

    @Test func prefixesMatchWholeFolders() {
        #expect(icon("/Users/p/src/ports/ghostty-old", seeded)?.project == "src")
        #expect(icon("/Users/p/binary", seeded) == nil)
    }

    @Test func worktreesInheritTheirRepo() {
        let path = "/Users/p/src/Clarc-observer.worktrees/2026-11-22-note/Sources"
        #expect(icon(path, seeded)?.project == "Clarc-observer")
        #expect(icon("/Users/p/src/ports/ghostty.worktrees/2026-11-22-vtabs-2line-icons", seeded)?.project == "ghostty")
    }

    @Test func exactEntriesMatchOnlyThemselves() {
        #expect(icon("/Users/p", seeded)?.source == .emoji("🏠"))
        #expect(icon("/Users/p/", seeded)?.source == .emoji("🏠"))
        #expect(icon("/Users/p/Downloads", seeded) == nil)
    }

    @Test func noPathNoIcon() {
        #expect(icon(nil, seeded) == nil)
        #expect(icon("", seeded) == nil)
        #expect(icon("relative", seeded) == nil)
    }

    @Test func sameNamedAppsFillInWithoutAnEntry() {
        let apps = ["PopLab": "/Applications/PopLab.app", "Sources": "/Applications/Sources.app",
                    "Users": "/Applications/Users.app", "tmp": "/Applications/tmp.app"]
        let none = Icons.Config()
        // The shallowest matching folder, so a project's subfolders keep its icon.
        let poplab = icon("/Users/p/src/experiments/PopLab/Sources", none, apps: apps)
        #expect(poplab == Icon(source: .app(path: "/Applications/PopLab.app"), project: "PopLab"))
        // Any entry beats an app, even a shallower one (sc#7ac1).
        let configured = parse("[projects.\"~/src/swiftprojects/PopLab\"]\nemoji = \"🐴\"")
        #expect(icon("/Users/p/src/swiftprojects/PopLab/PopLab", configured, apps: apps)?.source == .emoji("🐴"))
        #expect(icon("/Users/p/src/agentic", seeded, apps: apps)?.source == .emoji("📁"))
        // Only folders inside home count (outside it, only the last).
        #expect(icon("/Users/p/Downloads", none, apps: apps) == nil)
        #expect(icon("/Users/p", none, apps: apps) == nil)
        #expect(icon("/tmp", none, apps: apps)?.project == "tmp")
        #expect(icon("/Users", none, apps: apps)?.project == "Users")
        // Hidden folders never match.
        #expect(icon("/Users/p/.PopLab", none, apps: [".PopLab": "/x.app"]) == nil)
    }

    @Test func appLookupsOnlyWithoutAnEntry() {
        var asked: [String] = []
        let lookup: (String) -> String? = { asked.append($0); return nil }
        _ = Icons.icon(forPath: "/Users/p/src/ports/ghostty/macos", config: seeded, home: home, appNamed: lookup)
        #expect(asked.isEmpty)
        _ = Icons.icon(forPath: "/Users/p/Downloads/x", config: .init(), home: home, appNamed: lookup)
        #expect(asked == ["Downloads", "x"])
    }

    /// The starter file in `~/bin/dotfiles` parses cleanly.
    @Test func starterConfigParses() {
        let config = parse("""
        # Project icons for Ghostty Phil's vertical tabs and Clarc.
        [projects."~/src/ports/ghostty"]
        app = "/Users/p/Applications/Ghostty Phil.app"

        [projects."~/src/swiftprojects/SpeechLab"]
        app = "/Users/p/Applications/SpeechLab.app"

        [projects."~/src/agentic"]
        emoji = "🤖"

        [projects."~"]
        emoji = "🏠"
        exact = true
        """)
        #expect(config.warnings.isEmpty)
        #expect(config.entries.count == 4)
        #expect(config.entries.last?.exact == true)
    }

    // MARK: View

    @MainActor @Test func iconsFitTheRail() {
        let metrics = VerticalTabsMetrics(fontSize: 13, secondarySize: 11)
        for source: Icon.Source in [.emoji("🧰"), .sfSymbol("wrench.and.screwdriver.fill"), .glyph("G")] {
            let view = VerticalTabsProjectIconView(icon: Icon(source: source, project: "x"), metrics: metrics)
            let width = NSHostingView(rootView: view).fittingSize.width
            #expect(width <= metrics.railWidth, "\(source): \(width)")
        }
    }
}
