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

    @Test func refusesToShadowXDG() {
        let result = VerticalTabsConfigWriter.target(
            configPath: nil, appSupportPath: "/as/config.ghostty", xdgPaths: ["/x/config.ghostty", "/x/config"]
        ) { $0 == "/x/config" }
        #expect(result == .failure(.onlyXDG("/x/config")))
    }

    @Test func createsAppSupportWhenNothingExists() throws {
        let result = VerticalTabsConfigWriter.target(
            configPath: nil, appSupportPath: "/as/config.ghostty", xdgPaths: ["/x/config"]) { _ in false }
        #expect(try result.get() == "/as/config.ghostty")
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
}
