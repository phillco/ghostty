import Foundation
import Testing
@testable import Ghostty

struct VerticalTabsConfigWriterTests {
    private func set(_ key: String, _ value: String, in text: String) -> String {
        String(bytes: VerticalTabsConfigWriter.setting(key, to: value, in: Data(text.utf8)), encoding: .utf8) ?? ""
    }

    // MARK: Editing

    @Test func replacesTheLineInPlace() {
        let text = "font-size = 13\nvertical-tabs-group-by-project = false\ntheme = dark\n"
        #expect(set("vertical-tabs-group-by-project", "true", in: text)
            == "font-size = 13\nvertical-tabs-group-by-project = true\ntheme = dark\n")
    }

    @Test func tabFlowMenuWrites() {
        let text = "window-new-tab-position = end\n"
        #expect(set("vertical-tabs-new-tab-position", "grouped-end", in: text)
            == "window-new-tab-position = end\nvertical-tabs-new-tab-position = grouped-end\n")
        #expect(set("tab-close-focus", "adjacent", in: "tab-close-focus = history\n") == "tab-close-focus = adjacent\n")
    }

    /// View Options' New Tab Position checks: `inherit` shows as what it follows.
    @Test func newTabPositionMenu() {
        typealias Position = VerticalTabsSettings.NewTabPosition
        #expect(Position.menuChoices.map(\.title) == ["Next to Current", "End of List", "End When Grouped"])
        #expect(Position.menuChoices.map(\.position.rawValue) == ["current", "end", "grouped-end"])
        #expect(Position.inherit.menuChoice(window: "current") == .current)
        #expect(Position.inherit.menuChoice(window: "end") == .end)
        #expect(Position.groupedEnd.menuChoice(window: "end") == .groupedEnd)
        #expect(Position.current.menuChoice(window: "end") == .current)
    }

    @Test func keepsIndentAndIgnoresSpacingAroundEquals() {
        let text = "  vertical-tabs-row-style=compact\n"
        #expect(set("vertical-tabs-row-style", "two-line", in: text) == "  vertical-tabs-row-style = two-line\n")
    }

    @Test func bareBooleanKey() {
        #expect(set("vertical-tabs-large-project-icons", "false", in: "vertical-tabs-large-project-icons\n")
            == "vertical-tabs-large-project-icons = false\n")
    }

    @Test func emptyReset() {
        #expect(set("vertical-tabs-font-size", "14", in: "a = 1\nvertical-tabs-font-size =\n")
            == "a = 1\nvertical-tabs-font-size = 14\n")
    }

    @Test func lastActiveOccurrenceWins() {
        let text = "vertical-tabs-show-jobs = false\nx = 1\nvertical-tabs-show-jobs = true\n"
        #expect(set("vertical-tabs-show-jobs", "false", in: text)
            == "vertical-tabs-show-jobs = false\nx = 1\nvertical-tabs-show-jobs = false\n")
    }

    @Test func commentsNeverMatch() {
        let text = "# vertical-tabs-show-jobs = true\n  #vertical-tabs-show-jobs\n"
        #expect(set("vertical-tabs-show-jobs", "false", in: text) == text + "vertical-tabs-show-jobs = false\n")
    }

    @Test func prefixKeysDontMatch() {
        let text = "vertical-tabs-show-jobs-extra = 1\n"
        #expect(set("vertical-tabs-show-jobs", "true", in: text) == text + "vertical-tabs-show-jobs = true\n")
    }

    @Test func appendsAfterAMissingNewline() {
        #expect(set("k", "v", in: "a = 1") == "a = 1\nk = v\n")
        #expect(set("k", "v", in: "") == "k = v\n")
    }

    @Test func keepsCRLF() {
        let text = "a = 1\r\nk = old\r\nb = 2\r\n"
        #expect(set("k", "new", in: text) == "a = 1\r\nk = new\r\nb = 2\r\n")
        #expect(set("z", "1", in: "a = 1\r\n") == "a = 1\r\nz = 1\r\n")
    }

    @Test func mixedEndingsStayByteForByte() {
        let text = "a = 1\r\nb = 2\nk = 0\r\nc = 3\n"
        #expect(set("k", "1", in: text) == "a = 1\r\nb = 2\nk = 1\r\nc = 3\n")
    }

    @Test func keepsTheBOM() {
        let bom = Data([0xEF, 0xBB, 0xBF])
        let out = VerticalTabsConfigWriter.setting("k", to: "2", in: bom + Data("k = 1\n".utf8))
        #expect(out == bom + Data("k = 2\n".utf8))
        let empty = VerticalTabsConfigWriter.setting("k", to: "2", in: bom)
        #expect(empty == bom + Data("k = 2\n".utf8))
    }

    @Test func unchangedTextIsIdentical() {
        let text = "# hi\n\nk = v\n"
        #expect(set("k", "v", in: text) == text)
    }

    // MARK: Target

    @Test func configPathWins() throws {
        let result = VerticalTabsConfigWriter.target(
            configPath: "/tmp/test.ghostty", appSupportPath: "/as/config.ghostty", xdgPaths: []) { _ in true }
        #expect(try result.get() == "/tmp/test.ghostty")
    }

    @Test func appSupportWhenItExists() throws {
        let result = VerticalTabsConfigWriter.target(
            configPath: nil, appSupportPath: "/as/config.ghostty", xdgPaths: ["/x/config"]) { _ in true }
        #expect(try result.get() == "/as/config.ghostty")
    }

    @Test func refusesToShadowXDGWithoutAPhilFile() {
        let result = VerticalTabsConfigWriter.target(
            configPath: nil, appSupportPath: "/as/config.ghostty", xdgPaths: ["/x/config.ghostty", "/x/config"]
        ) { $0 == "/x/config" }
        #expect(result == .failure(.onlyXDG("/x/config")))
    }

    /// Issue #6: only stock `~/.config/ghostty/config` exists, so a new
    /// Phil file takes the write, not the stock file or App Support.
    @Test func onlyXDGCreatesAPhilFile() throws {
        let new = "/x/ghostty-phil/config.ghostty"
        let result = VerticalTabsConfigWriter.target(
            configPath: nil, phil: nil, philNew: .success(new), appSupportPath: "/as/config.ghostty",
            xdgPaths: ["/x/ghostty/config.ghostty", "/x/ghostty/config"]) { $0 == "/x/ghostty/config" }
        #expect(try result.get() == new)
        // Its refusal stands too.
        let shared = VerticalTabsConfigWriter.target(
            configPath: nil, phil: nil, philNew: .failure(.sharedPhilDir("/x/ghostty-phil")),
            appSupportPath: "/as/config.ghostty", xdgPaths: ["/x/ghostty/config"]) { $0 == "/x/ghostty/config" }
        #expect(shared == .failure(.sharedPhilDir("/x/ghostty-phil")))
        // An existing App Support config, or a config path, still wins.
        let appSupport = VerticalTabsConfigWriter.target(
            configPath: nil, phil: nil, philNew: .success(new), appSupportPath: "/as/config.ghostty",
            xdgPaths: ["/x/ghostty/config"]) { _ in true }
        #expect(try appSupport.get() == "/as/config.ghostty")
        let env = VerticalTabsConfigWriter.target(
            configPath: "/tmp/t.ghostty", phil: nil, philNew: .success(new), appSupportPath: "/as/config.ghostty",
            xdgPaths: ["/x/ghostty/config"]) { $0 == "/x/ghostty/config" }
        #expect(try env.get() == "/tmp/t.ghostty")
    }

    @Test func createsAppSupportWhenNothingExists() throws {
        let result = VerticalTabsConfigWriter.target(
            configPath: nil, appSupportPath: "/as/config.ghostty", xdgPaths: ["/x/config"]) { _ in false }
        #expect(try result.get() == "/as/config.ghostty")
    }

    @Test func philPathBeatsAppSupportButNotConfigPath() throws {
        let phil = VerticalTabsConfigWriter.target(
            configPath: nil, phil: .success("/x/ghostty-phil/local.ghostty"), appSupportPath: "/as/config.ghostty",
            xdgPaths: ["/x/ghostty/config"]) { _ in true }
        #expect(try phil.get() == "/x/ghostty-phil/local.ghostty")
        let env = VerticalTabsConfigWriter.target(
            configPath: "/tmp/test.ghostty", phil: .success("/x/ghostty-phil/local.ghostty"),
            appSupportPath: "/as/config.ghostty", xdgPaths: []) { _ in true }
        #expect(try env.get() == "/tmp/test.ghostty")
    }

    @Test func includesLocal() {
        let dir = "/h/.config/ghostty-phil", local = "/h/.config/ghostty-phil/local.ghostty"
        func check(_ text: String) -> Bool {
            VerticalTabsConfigWriter.includes(local, text: text, dir: dir, home: "/h")
        }
        #expect(check("config-file = ?local.ghostty\n"))
        #expect(check("a = 1\n  config-file=local.ghostty\n"))
        #expect(check("config-file = \"?./local.ghostty\"\n"))
        #expect(check("config-file = ?\"./local.ghostty\"\n"))
        #expect(check("config-file = ?~/.config/ghostty-phil/local.ghostty\n"))
        #expect(check("config-file = /h/.config/ghostty-phil/local.ghostty\r\n"))
        #expect(!check("# config-file = ?local.ghostty\n"))
        #expect(!check("config-file = ?~/.config/ghostty-local.ghostty\n"))
        #expect(!check("config-file = ?other/local.ghostty\n"))
    }

    // MARK: Files

    private func tempDir() throws -> String {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("vtabs-writer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    private func read(_ path: String) -> String? {
        FileManager.default.contents(atPath: path).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    @Test func writesThroughASymlink() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let real = (dir as NSString).appendingPathComponent("dotfiles/phil.ghostty")
        try FileManager.default.createDirectory(
            atPath: (real as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "font-size = 12\n".write(toFile: real, atomically: false, encoding: .utf8)
        let link = (dir as NSString).appendingPathComponent("config.ghostty")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "dotfiles/phil.ghostty")

        #expect(try VerticalTabsConfigWriter.write("vertical-tabs-group-by-project", value: "true", toFileAt: link))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == "dotfiles/phil.ghostty")
        #expect(read(real) == "font-size = 12\nvertical-tabs-group-by-project = true\n")
    }

    @Test func danglingSymlinkCreatesItsTarget() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let real = (dir as NSString).appendingPathComponent("new/target.ghostty")
        let link = (dir as NSString).appendingPathComponent("config.ghostty")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)

        try VerticalTabsConfigWriter.write("k", value: "v", toFileAt: link)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == real)
        #expect(read(real) == "k = v\n")
    }

    @Test func symlinkLoopFails() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let a = (dir as NSString).appendingPathComponent("a"), b = (dir as NSString).appendingPathComponent("b")
        try FileManager.default.createSymbolicLink(atPath: a, withDestinationPath: b)
        try FileManager.default.createSymbolicLink(atPath: b, withDestinationPath: a)
        #expect(throws: VerticalTabsConfigWriter.Failure.self) {
            try VerticalTabsConfigWriter.write("k", value: "v", toFileAt: a)
        }
    }

    @Test func keepsPermissions() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = (dir as NSString).appendingPathComponent("config")
        try "a = 1\n".write(toFile: path, atomically: false, encoding: .utf8)
        chmod(path, 0o600)
        try VerticalTabsConfigWriter.write("k", value: "v", toFileAt: path)
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(read(path) == "a = 1\nk = v\n")
        // No temp files left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir) == ["config"])
    }

    @Test func refusesADirectory() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(throws: VerticalTabsConfigWriter.Failure.notRegularFile(dir)) {
            try VerticalTabsConfigWriter.write("k", value: "v", toFileAt: dir)
        }
    }

    @Test func noChangeLeavesTheFileAlone() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = (dir as NSString).appendingPathComponent("config")
        try "k = v\n".write(toFile: path, atomically: false, encoding: .utf8)
        #expect(try !VerticalTabsConfigWriter.write("k", value: "v", toFileAt: path))
    }

    @Test func anEmptyFileIsntActive() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let empty = (dir as NSString).appendingPathComponent("config.ghostty")
        FileManager.default.createFile(atPath: empty, contents: Data())
        #expect(!VerticalTabsConfigWriter.isActive(empty))
        try "a = 1\n".write(toFile: empty, atomically: false, encoding: .utf8)
        #expect(VerticalTabsConfigWriter.isActive(empty))
        let dangling = (dir as NSString).appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: dangling, withDestinationPath: "/nonexistent/x")
        #expect(!VerticalTabsConfigWriter.isActive(dangling))
        #expect(!VerticalTabsConfigWriter.isActive((dir as NSString).appendingPathComponent("missing")))
    }

    @Test func newFileWrites() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = (dir as NSString).appendingPathComponent("sub/config.ghostty")
        #expect(try VerticalTabsConfigWriter.write("k", value: "v", toFileAt: path))
        #expect(read(path) == "k = v\n")
        #expect(try VerticalTabsConfigWriter.write("k", value: "w", toFileAt: path))
        #expect(read(path) == "k = w\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: (path as NSString).deletingLastPathComponent) == ["config.ghostty"])
    }

    // MARK: ~/.config/ghostty-phil

    private func philFixture() throws -> (root: String, phil: String, local: String) {
        let root = try tempDir()
        let phil = (root as NSString).appendingPathComponent(".config/ghostty-phil")
        try FileManager.default.createDirectory(atPath: phil, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            atPath: (root as NSString).appendingPathComponent("bin-shared/ghostty"), withIntermediateDirectories: true)
        return (root, phil, (phil as NSString).appendingPathComponent("local.ghostty"))
    }

    @Test func philTargetNeedsAMainConfig() throws {
        let (root, phil, _) = try philFixture()
        defer { try? FileManager.default.removeItem(atPath: root) }
        #expect(VerticalTabsConfigWriter.philTarget(dir: phil) == nil)
        #expect(VerticalTabsConfigWriter.philTarget(dir: (root as NSString).appendingPathComponent("missing")) == nil)
        // A lone local.ghostty, or an empty config, isn't loaded by core.
        try "k = v\n".write(toFile: (phil as NSString).appendingPathComponent("local.ghostty"),
                             atomically: false, encoding: .utf8)
        FileManager.default.createFile(atPath: (phil as NSString).appendingPathComponent("config.ghostty"),
                                       contents: Data())
        #expect(VerticalTabsConfigWriter.philTarget(dir: phil) == nil)
    }

    @Test func philRegularConfigIsEditedDirectly() throws {
        let (root, phil, local) = try philFixture()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let main = (phil as NSString).appendingPathComponent("config.ghostty")
        try "font-size = 12\n".write(toFile: main, atomically: false, encoding: .utf8)
        #expect(VerticalTabsConfigWriter.philTarget(dir: phil) == .success(main))

        // Once it includes local.ghostty, that file loads later and would win.
        try "font-size = 12\nconfig-file = ?local.ghostty\n".write(toFile: main, atomically: false, encoding: .utf8)
        #expect(VerticalTabsConfigWriter.philTarget(dir: phil) == .success(local))

        // The legacy extensionless name counts as well.
        try FileManager.default.removeItem(atPath: main)
        let legacy = (phil as NSString).appendingPathComponent("config")
        try "font-size = 12\n".write(toFile: legacy, atomically: false, encoding: .utf8)
        #expect(VerticalTabsConfigWriter.philTarget(dir: phil) == .success(legacy))
    }

    /// The shared config stays clean: toggles land in a new local.ghostty.
    @Test func philSymlinkedConfigWritesLocal() throws {
        let (root, phil, local) = try philFixture()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let shared = (root as NSString).appendingPathComponent("bin-shared/ghostty/phil.ghostty")
        let sharedText = "vertical-tabs-group-by-project = false\nconfig-file = ?local.ghostty\n"
        try sharedText.write(toFile: shared, atomically: false, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: (phil as NSString).appendingPathComponent("config.ghostty"), withDestinationPath: shared)

        let target = try #require(VerticalTabsConfigWriter.philTarget(dir: phil)).get()
        #expect(target == local)
        #expect(!FileManager.default.fileExists(atPath: local))
        #expect(try VerticalTabsConfigWriter.write("vertical-tabs-group-by-project", value: "true", toFileAt: target))
        #expect(read(local) == "vertical-tabs-group-by-project = true\n")
        #expect(read(shared) == sharedText)
    }

    @Test func philSymlinkedLocalIsWrittenThrough() throws {
        let (root, phil, local) = try philFixture()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let shared = (root as NSString).appendingPathComponent("bin-shared/ghostty/phil.ghostty")
        try "config-file = ?local.ghostty\n".write(toFile: shared, atomically: false, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: (phil as NSString).appendingPathComponent("config.ghostty"), withDestinationPath: shared)
        let dotfiles = (root as NSString).appendingPathComponent("dotfiles/ghostty/phil.local.ghostty")
        try FileManager.default.createSymbolicLink(atPath: local, withDestinationPath: dotfiles)

        // Dangling at first: the target is created, the link kept.
        let target = try #require(VerticalTabsConfigWriter.philTarget(dir: phil)).get()
        try VerticalTabsConfigWriter.write("vertical-tabs-show-jobs", value: "false", toFileAt: target)
        try VerticalTabsConfigWriter.write("vertical-tabs-row-style", value: "compact", toFileAt: target)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: local) == dotfiles)
        #expect(read(dotfiles) == "vertical-tabs-show-jobs = false\nvertical-tabs-row-style = compact\n")
        #expect(read(shared) == "config-file = ?local.ghostty\n")
    }

    /// A shared config that doesn't include local.ghostty: nothing here would
    /// both load and stay local. Refuse rather than fall back: App Support
    /// may link to the same shared file.
    @Test func philSharedConfigWithoutLocalRefuses() throws {
        let (root, phil, _) = try philFixture()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let shared = (root as NSString).appendingPathComponent("bin-shared/ghostty/phil.ghostty")
        try "font-size = 12\n".write(toFile: shared, atomically: false, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: (phil as NSString).appendingPathComponent("config.ghostty"), withDestinationPath: shared)
        let main = (phil as NSString).appendingPathComponent("config.ghostty")
        #expect(VerticalTabsConfigWriter.philTarget(dir: phil) == .failure(.sharedPhil(main)))

        // The refusal stands even when App Support exists (and links to the same file).
        let appSupport = (root as NSString).appendingPathComponent("AppSupport/config")
        try FileManager.default.createDirectory(
            atPath: (appSupport as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: appSupport, withDestinationPath: shared)
        let result = VerticalTabsConfigWriter.target(
            configPath: nil, phil: VerticalTabsConfigWriter.philTarget(dir: phil), appSupportPath: appSupport,
            xdgPaths: [], exists: VerticalTabsConfigWriter.isActive)
        #expect(result == .failure(.sharedPhil(main)))
        #expect(read(shared) == "font-size = 12\n")
    }

    /// A symlinked ghostty-phil dir is shared whole, local.ghostty included.
    @Test func philSymlinkedDirRefuses() throws {
        let (root, _, _) = try philFixture()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let sharedDir = (root as NSString).appendingPathComponent("bin-shared/ghostty-phil")
        try FileManager.default.createDirectory(atPath: sharedDir, withIntermediateDirectories: true)
        try "config-file = ?local.ghostty\n".write(
            toFile: (sharedDir as NSString).appendingPathComponent("config.ghostty"), atomically: false, encoding: .utf8)
        let link = (root as NSString).appendingPathComponent(".config/ghostty-phil-linked")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: sharedDir)
        #expect(VerticalTabsConfigWriter.philTarget(dir: link) == .failure(.sharedPhilDir(link)))
        #expect(VerticalTabsConfigWriter.philTarget(dir: link + "/") == .failure(.sharedPhilDir(link + "/")))
        #expect(VerticalTabsConfigWriter.philTarget(dir: sharedDir) == .success((sharedDir as NSString).appendingPathComponent("local.ghostty")))
    }

    // MARK: Issue #6: only the stock XDG config

    /// End to end on disk: ghostty-phil/ doesn't exist; the write creates it
    /// and config.ghostty, and the stock config stays byte for byte.
    @Test func onlyStockConfigCreatesPhilConfig() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let config = (root as NSString).appendingPathComponent(".config")
        let stockDir = (config as NSString).appendingPathComponent("ghostty")
        try FileManager.default.createDirectory(atPath: stockDir, withIntermediateDirectories: true)
        let stock = (stockDir as NSString).appendingPathComponent("config")
        let stockText = "font-size = 14\nvertical-tabs-group-by-project = false\n"
        try stockText.write(toFile: stock, atomically: false, encoding: .utf8)
        let philDir = (config as NSString).appendingPathComponent("ghostty-phil")
        let appSupport = (root as NSString).appendingPathComponent("AppSupport/config.ghostty")

        let phil = VerticalTabsConfigWriter.philTarget(dir: philDir)
        #expect(phil == nil)
        let path = try VerticalTabsConfigWriter.target(
            configPath: nil, phil: phil, philNew: VerticalTabsConfigWriter.philNewTarget(dir: philDir),
            appSupportPath: appSupport, xdgPaths: [stockDir + "/config.ghostty", stock],
            exists: VerticalTabsConfigWriter.isActive).get()
        #expect(path == (philDir as NSString).appendingPathComponent("config.ghostty"))
        #expect(try VerticalTabsConfigWriter.write("vertical-tabs-group-by-project", value: "true", toFileAt: path))
        #expect(read(path) == "vertical-tabs-group-by-project = true\n")
        #expect(read(stock) == stockText)
        #expect(!FileManager.default.fileExists(atPath: appSupport))
        // The next toggle edits the new file through philTarget.
        #expect(VerticalTabsConfigWriter.philTarget(dir: philDir) == .success(path))
    }

    @Test func philNewTargetRefusesSharedPaths() throws {
        let (root, phil, _) = try philFixture()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let main = (phil as NSString).appendingPathComponent("config.ghostty")
        #expect(VerticalTabsConfigWriter.philNewTarget(dir: phil) == .success(main))
        // An empty file isn't loaded but is ours to fill.
        FileManager.default.createFile(atPath: main, contents: Data())
        #expect(VerticalTabsConfigWriter.philNewTarget(dir: phil) == .success(main))
        try FileManager.default.removeItem(atPath: main)
        // A dangling link into shared dotfiles: never create its target.
        let shared = (root as NSString).appendingPathComponent("bin-shared/ghostty/phil.ghostty")
        try FileManager.default.createSymbolicLink(atPath: main, withDestinationPath: shared)
        #expect(VerticalTabsConfigWriter.philNewTarget(dir: phil) == .failure(.sharedPhil(main)))
        // A symlinked dir is shared whole.
        let sharedDir = (root as NSString).appendingPathComponent("bin-shared/ghostty")
        let linkedDir = (root as NSString).appendingPathComponent(".config/ghostty-phil-linked")
        try FileManager.default.createSymbolicLink(atPath: linkedDir, withDestinationPath: sharedDir)
        #expect(VerticalTabsConfigWriter.philNewTarget(dir: linkedDir) == .failure(.sharedPhilDir(linkedDir)))
    }
}
