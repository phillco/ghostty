import Foundation
import Testing
@testable import Ghostty

struct ConfigWatcherTests {
    typealias WatchSet = ConfigWatcher.WatchSet

    /// A real (symlink-free) temp root with `.config`, `bin-shared` and `AppSupport`.
    private struct Fixture {
        let root: String
        var config: String { join("home/.config") }
        var shared: String { join("bin-shared") }
        var appSupport: String { join("AppSupport/io.phillip.ghostty-phil") }

        init() throws {
            let raw = (NSTemporaryDirectory() as NSString).appendingPathComponent("cfgwatch-\(UUID().uuidString)")
            try FileManager.default.createDirectory(atPath: raw, withIntermediateDirectories: true)
            root = WatchSet.canonical(raw)
            for dir in ["home/.config", "bin-shared/ghostty/themes", "bin-shared/dotfiles"] {
                try FileManager.default.createDirectory(atPath: join(dir), withIntermediateDirectories: true)
            }
        }

        func join(_ sub: String) -> String { (root as NSString).appendingPathComponent(sub) }
        func write(_ sub: String, _ text: String = "a = 1\n") throws {
            try FileManager.default.createDirectory(
                atPath: (join(sub) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try text.write(toFile: join(sub), atomically: false, encoding: .utf8)
        }
        func link(_ sub: String, to destination: String) throws {
            try FileManager.default.createSymbolicLink(atPath: join(sub), withDestinationPath: destination)
        }
        func watchSet(appSupport: Bool = false) -> WatchSet {
            WatchSet.compute(xdgConfigHome: config, appSupportDir: appSupport ? self.appSupport : nil)
        }
        func remove() { try? FileManager.default.removeItem(atPath: root) }
    }

    @Test func directorySymlinkedGhosttyDir() throws {
        let fx = try Fixture()
        defer { fx.remove() }
        try fx.write("bin-shared/ghostty/config.ghostty")
        try fx.link("home/.config/ghostty", to: fx.join("bin-shared/ghostty"))
        let set = fx.watchSet()

        #expect(set.matches(fx.join("bin-shared/ghostty/config.ghostty")))
        #expect(set.matches(fx.join("bin-shared/ghostty/themes/mine")))
        #expect(set.matches(fx.join("bin-shared/ghostty/new.ghostty")))
        // Repointing the link itself.
        #expect(set.matches(fx.join("home/.config/ghostty")))
        #expect(!set.matches(fx.join("bin-shared/ghostty/.config.ghostty.swp")))
        #expect(!set.matches(fx.join("bin-shared/dotfiles/other")))
    }

    @Test func realGhosttyDirWithSymlinkedThemesDir() throws {
        let fx = try Fixture()
        defer { fx.remove() }
        try fx.write("home/.config/ghostty/config.ghostty")
        try fx.write("bin-shared/ghostty/shared.ghostty")
        try fx.link("home/.config/ghostty/themes", to: fx.join("bin-shared/ghostty/themes"))
        try fx.link("home/.config/ghostty/shared.ghostty", to: "../../../bin-shared/ghostty/shared.ghostty")
        let set = fx.watchSet()

        // A symlinked dir is a watched root: anything under it counts.
        #expect(set.dirs.contains(fx.join("bin-shared/ghostty/themes")))
        #expect(set.matches(fx.join("bin-shared/ghostty/themes/new-theme")))
        // A symlinked file is watched by exact path, not its siblings.
        #expect(set.matches(fx.join("bin-shared/ghostty/shared.ghostty")))
        #expect(!set.matches(fx.join("bin-shared/ghostty/unrelated.ghostty")))
        #expect(set.matches(fx.join("home/.config/ghostty/config.ghostty")))
        // Streamed from, possibly via an enclosing root (shared.ghostty's dir).
        let themes = fx.join("bin-shared/ghostty/themes")
        #expect(set.roots.contains { themes == $0 || themes.hasPrefix($0 + "/") })
    }

    @Test func ghosttyLocalBesideTheDir() throws {
        let fx = try Fixture()
        defer { fx.remove() }
        // Absent at first: its creation still counts, and ~/.config is a root.
        var set = fx.watchSet()
        #expect(set.matches(fx.join("home/.config/ghostty-local.ghostty")))
        #expect(!set.matches(fx.join("home/.config/other-tool.toml")))
        #expect(set.roots.contains(fx.config))

        // Symlinked: both the link and its target count.
        try fx.write("bin-shared/dotfiles/ghostty-local.ghostty")
        try fx.link("home/.config/ghostty-local.ghostty", to: fx.join("bin-shared/dotfiles/ghostty-local.ghostty"))
        set = fx.watchSet()
        #expect(set.matches(fx.join("home/.config/ghostty-local.ghostty")))
        #expect(set.matches(fx.join("bin-shared/dotfiles/ghostty-local.ghostty")))
        #expect(!set.matches(fx.join("bin-shared/dotfiles/other.ghostty")))
    }

    @Test func ghosttyPhilDir() throws {
        let fx = try Fixture()
        defer { fx.remove() }
        // Not created yet: anything config-like appearing in it counts.
        var set = fx.watchSet()
        #expect(set.matches(fx.join("home/.config/ghostty-phil")))
        #expect(set.matches(fx.join("home/.config/ghostty-phil/config.ghostty")))

        try fx.write("bin-shared/ghostty/phil.ghostty", "config-file = ?local.ghostty\n")
        try FileManager.default.createDirectory(atPath: fx.join("home/.config/ghostty-phil"),
                                                withIntermediateDirectories: true)
        try fx.link("home/.config/ghostty-phil/config.ghostty", to: fx.join("bin-shared/ghostty/phil.ghostty"))
        set = fx.watchSet()
        // The link (repointed), its target, and local.ghostty before it exists.
        #expect(set.matches(fx.join("home/.config/ghostty-phil/config.ghostty")))
        #expect(set.matches(fx.join("bin-shared/ghostty/phil.ghostty")))
        #expect(set.matches(fx.join("home/.config/ghostty-phil/local.ghostty")))
        #expect(set.matches(fx.join("home/.config/ghostty-phil/config")))
        #expect(!set.matches(fx.join("home/.config/ghostty-phil/notes.txt")))
        #expect(!set.matches(fx.join("home/.config/ghostty-phil/local.ghostty~")))

        // A symlinked local.ghostty: its target counts too.
        try fx.write("bin-shared/dotfiles/phil.local.ghostty")
        try fx.link("home/.config/ghostty-phil/local.ghostty", to: fx.join("bin-shared/dotfiles/phil.local.ghostty"))
        let relinked = fx.watchSet()
        #expect(relinked != set) // the watcher restarts to pick the target up
        #expect(relinked.matches(fx.join("bin-shared/dotfiles/phil.local.ghostty")))
    }

    /// Issue #6: only the stock config at launch; ghostty-phil/ appears later.
    /// Its creation counts and the set doesn't change, so the stream (rooted
    /// at `.config`) keeps covering later edits without a restart.
    @Test func ghosttyPhilDirCreatedAfterLaunch() throws {
        let fx = try Fixture()
        defer { fx.remove() }
        try fx.write("home/.config/ghostty/config")
        let before = fx.watchSet()
        #expect(before.roots == [fx.config])
        try fx.write("home/.config/ghostty-phil/config.ghostty")
        #expect(before.matches(fx.join("home/.config/ghostty-phil")))
        #expect(before.matches(fx.join("home/.config/ghostty-phil/config.ghostty")))
        #expect(!before.matches(fx.join("home/.config/ghostty-phil/.config.ghostty.vtabs-1234abcd")))
        let after = fx.watchSet()
        #expect(after == before)
        #expect(after.roots == [fx.config])
    }

    /// The real FSEvents stream: creating ghostty-phil/config.ghostty after
    /// start reloads, and so does each later edit.
    @Test func liveReloadOfALaterPhilConfig() async throws {
        let fx = try Fixture()
        defer { fx.remove() }
        try fx.write("home/.config/ghostty/config")
        let watcher = await MainActor.run {
            let watcher = ConfigWatcher(watchSet: { fx.watchSet() }) {
                MainActor.assumeIsolated { Self.reloads += 1 }
            }
            watcher.start()
            return watcher
        }
        /// Waits up to 10s for the reload count to reach `count`.
        func reloads(reach count: Int) async -> Bool {
            for _ in 0..<100 {
                if await MainActor.run(body: { Self.reloads >= count }) { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return false
        }
        // FSEvents only reports changes after the stream starts.
        try await Task.sleep(for: .milliseconds(500))
        let start = await MainActor.run { Self.reloads }
        try fx.write("home/.config/ghostty-phil/config.ghostty", "vertical-tabs-group-by-project = true\n")
        #expect(await reloads(reach: start + 1))
        try await Task.sleep(for: .milliseconds(500))
        let first = await MainActor.run { Self.reloads }
        try fx.write("home/.config/ghostty-phil/config.ghostty", "vertical-tabs-group-by-project = false\n")
        #expect(await reloads(reach: first + 1))
        await MainActor.run { watcher.stop() }
    }

    /// The live test's reload count (the stream calls back on main).
    @MainActor private static var reloads = 0

    @Test func appSupportOnlyConfigFiles() throws {
        let fx = try Fixture()
        defer { fx.remove() }
        #expect(fx.watchSet(appSupport: true).configDirs.allSatisfy { !$0.hasPrefix(fx.join("AppSupport")) })

        try fx.write("bin-shared/dotfiles/as.ghostty")
        try fx.write("AppSupport/io.phillip.ghostty-phil/window-snapshot.json")
        try fx.link("AppSupport/io.phillip.ghostty-phil/config.ghostty", to: fx.join("bin-shared/dotfiles/as.ghostty"))
        let set = fx.watchSet(appSupport: true)
        #expect(set.matches(fx.join("AppSupport/io.phillip.ghostty-phil/config.ghostty")))
        #expect(set.matches(fx.join("AppSupport/io.phillip.ghostty-phil/config")))
        #expect(set.matches(fx.join("AppSupport/io.phillip.ghostty-phil/extra.ghostty")))
        #expect(set.matches(fx.join("bin-shared/dotfiles/as.ghostty")))
        #expect(!set.matches(fx.join("AppSupport/io.phillip.ghostty-phil/window-snapshot.json")))
    }

    @Test func canonicalKeepsAMissingTail() throws {
        let fx = try Fixture()
        defer { fx.remove() }
        try fx.link("home/.config/ghostty", to: fx.join("bin-shared/ghostty"))
        #expect(WatchSet.canonical(fx.join("home/.config/ghostty/missing/x"))
            == fx.join("bin-shared/ghostty/missing/x"))
        #expect(WatchSet.linkPath(fx.join("home/.config/ghostty")) == fx.join("home/.config/ghostty"))
    }
}
