import AppKit
import Foundation
import Testing
@testable import Ghostty

/// The store's derived icons: repo logos, `auto.toml`, `requests.json` and
/// project roots, against real folders.
struct VerticalTabsProjectIconStoreTests {
    typealias Icons = VerticalTabs.ProjectIcons

    private let fm = FileManager.default

    /// A fresh fake home (real path: `/private/var/…`) with XDG folders beside it.
    private struct Sandbox {
        let root: String
        let home: String
        let env: [String: String]
        var cache: String { env["XDG_CACHE_HOME"]! + "/project-icons" }
        var configFile: String { env["XDG_CONFIG_HOME"]! + "/project-icons.toml" }
        var autoFile: String { cache + "/auto.toml" }
    }

    private func sandbox() throws -> Sandbox {
        let raw = (NSTemporaryDirectory() as NSString).appendingPathComponent("vtpi-\(UUID().uuidString)")
        try fm.createDirectory(atPath: raw, withIntermediateDirectories: true)
        let root = URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
        let home = root + "/home"
        try fm.createDirectory(atPath: home + "/src", withIntermediateDirectories: true)
        return Sandbox(root: root, home: home, env: ["XDG_CONFIG_HOME": root + "/config", "XDG_CACHE_HOME": root + "/cache"])
    }

    private func store(_ box: Sandbox, delay: TimeInterval = 0.05) -> VerticalTabsProjectIconStore {
        VerticalTabsProjectIconStore(home: box.home, environment: box.env, requestDelay: delay) { $0 != "not.a.symbol" }
    }

    @discardableResult
    private func dir(_ path: String, markers: [String] = []) throws -> String {
        try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
        for marker in markers {
            let full = (path as NSString).appendingPathComponent(marker)
            if marker.hasPrefix(".") {
                try fm.createDirectory(atPath: full, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                fm.createFile(atPath: full, contents: Data())
            }
        }
        return path
    }

    private func write(_ text: String, to path: String) throws {
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: false, encoding: .utf8)
    }

    /// Like the nudger: a sibling temp file renamed over the target.
    private func writeAtomically(_ text: String, to path: String) throws {
        let temp = path + ".tmp-\(UUID().uuidString)"
        try write(text, to: temp)
        #expect(rename(temp, path) == 0)
    }

    private func png(_ path: String, width: Int, height: Int) throws {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemTeal.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
        NSGraphicsContext.restoreGraphicsState()
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }

    private func autoEntry(_ path: String, symbol: String, requestID: String? = nil) -> String {
        """
        [projects."\(path)"]
        sf_symbol = "\(symbol)"
        color = "#4DA6FF"
        source = "auto"
        model = "gpt-5-mini"
        request_id = "\(requestID ?? "auto:" + path)"

        """
    }

    private func symbol(_ icon: VerticalTabs.ProjectIcon?) -> String? {
        if case .sfSymbol(let name)? = icon?.source { return name }
        return nil
    }

    private func imagePath(_ icon: VerticalTabs.ProjectIcon?) -> String? {
        if case .image(let path)? = icon?.source { return path }
        return nil
    }

    /// Polls with the main queue free, so FSEvents and debounced writes run.
    @MainActor
    private func eventually(_ timeout: TimeInterval = 8, _ condition: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    // MARK: auto.toml

    @Test func autoDecoratesOnlyTheExactIdentity() throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let foo = try dir(box.home + "/src/vtpi-foo", markers: [".git"])
        try dir(foo + "/sub/deeper")
        let child = try dir(foo + "/vendor/vtpi-child", markers: [".git"])
        let bar = try dir(box.home + "/src/vtpi-bar", markers: [".git"])
        // A parent folder's entry must not swallow its projects.
        try write(autoEntry(foo, symbol: "cylinder") + autoEntry(box.home + "/src", symbol: "tray"), to: box.autoFile)

        let store = store(box)
        let inner = store.identity(forPath: foo + "/sub/deeper")
        #expect(inner.id == foo)
        #expect(symbol(inner.icon) == "cylinder")
        #expect(inner.icon?.project == "vtpi-foo")
        // Rows and headers agree.
        #expect(symbol(store.icon(forPath: foo + "/sub/deeper")) == "cylinder")
        #expect(symbol(store.icon(forPath: foo)) == "cylinder")

        let nested = store.identity(forPath: child)
        #expect(nested.id == child)
        #expect(nested.icon == nil)
        #expect(store.icon(forPath: child) == nil)

        #expect(store.identity(forPath: bar).id == bar)
        #expect(store.identity(forPath: bar).icon == nil)
        // Exact: the parent folder itself, as its own identity, does take its entry.
        #expect(store.identity(forPath: box.home + "/src").id == box.home + "/src")
        #expect(symbol(store.identity(forPath: box.home + "/src").icon) == "tray")
    }

    @Test func autoNeverEntersGrouping() {
        // Pure: an auto config passed as the grouping config would win step 1;
        // the store keeps it out, so `identity` with an empty config groups by checkout.
        let home = "/Users/u"
        let identity = Icons.identity(
            forPath: "/Users/u/src/foo/sub", config: .init(), home: home,
            appNamed: { _ in nil }, gitRoot: { _ in "/Users/u/src/foo" })
        #expect(identity == .init(id: "/Users/u/src/foo", label: "foo", icon: nil))
    }

    @Test func undrawableSymbolFallsBackWithoutRequesting() async throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let proj = try dir(box.home + "/src/vtpi-old", markers: [".git"])
        try write(autoEntry(proj, symbol: "not.a.symbol"), to: box.autoFile)

        let store = store(box)
        #expect(store.identity(forPath: proj).icon == nil)
        #expect(store.icon(forPath: proj) == nil)
        #expect(store.requestFile.requests.isEmpty)
        #expect(store.canRegenerateIcon(forProject: proj, showing: nil))

        store.regenerateIcon(forProject: proj, showing: nil)
        let request = try #require(store.requestFile.requests.first)
        #expect(request.force)
        #expect(request.rejectSymbol == "") // nothing was shown
    }

    // MARK: Precedence

    @Test func precedenceConfigAppAppIconSetLogoAuto() throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let name = "vtpi-prec-\(UUID().uuidString.prefix(6))"
        let proj = try dir(box.home + "/src/" + name, markers: [".git"])
        try write(autoEntry(proj, symbol: "cylinder"), to: box.autoFile)
        #expect(symbol(store(box).identity(forPath: proj).icon) == "cylinder")

        try png(proj + "/logo.png", width: 64, height: 64)
        #expect(imagePath(store(box).identity(forPath: proj).icon) == proj + "/logo.png")
        #expect(imagePath(store(box).icon(forPath: proj)) == proj + "/logo.png")

        let set = proj + "/App/Assets.xcassets/AppIcon.appiconset"
        try png(set + "/icon.png", width: 64, height: 64)
        #expect(imagePath(store(box).identity(forPath: proj).icon) == set + "/icon.png")

        try dir(box.home + "/Applications/\(name).app")
        if case .app(let app)? = store(box).identity(forPath: proj).icon?.source {
            #expect(app == box.home + "/Applications/\(name).app")
        } else {
            Issue.record("expected the same-named app")
        }

        try write("[projects.\"\(proj)\"]\nemoji = \"🧪\"\n", to: box.configFile)
        #expect(store(box).identity(forPath: proj).icon?.source == .emoji("🧪"))
        // Nothing derived is regenerable.
        let configured = store(box)
        _ = configured.identity(forPath: proj)
        #expect(!configured.canRegenerateIcon(forProject: proj, showing: configured.identity(forPath: proj).icon))
    }

    // MARK: Local logos

    @Test func localLogosMustBeSquareishAndBigEnough() throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let proj = try dir(box.home + "/src/vtpi-logo", markers: ["go.mod"])
        try png(proj + "/icon.png", width: 400, height: 80) // a wordmark banner
        try png(proj + "/logo.png", width: 16, height: 16) // too small
        try png(proj + "/docs/logo.png", width: 64, height: 64)
        #expect(Icons.LocalAssets.icon(inProject: proj) == proj + "/docs/logo.png")
        #expect(!Icons.LocalAssets.isAcceptable(proj + "/icon.png"))
        #expect(Icons.LocalAssets.isIconShaped(width: 64, height: 64))
        #expect(Icons.LocalAssets.isIconShaped(width: 70, height: 50))
        #expect(!Icons.LocalAssets.isIconShaped(width: 400, height: 80))
        #expect(!Icons.LocalAssets.isIconShaped(width: 31, height: 31))

        try "not a png".write(toFile: proj + "/favicon.png", atomically: true, encoding: .utf8)
        #expect(!Icons.LocalAssets.isAcceptable(proj + "/favicon.png"))

        // Only a banner: no logo, so it's requested instead.
        try fm.removeItem(atPath: proj + "/docs/logo.png")
        let store = store(box)
        #expect(store.identity(forPath: proj).icon == nil)
        #expect(store.requestFile.requests.map(\.path) == [proj])
    }

    @Test func plainFoldersDontTakeLogos() throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let pictures = try dir(box.home + "/vtpi-pictures")
        try png(pictures + "/logo.png", width: 64, height: 64)
        #expect(store(box).identity(forPath: pictures).icon == nil)
    }

    // MARK: Requests

    @MainActor @Test func passiveRequestsAreDebouncedAndWrittenOnce() async throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let one = try dir(box.home + "/src/vtpi-one", markers: ["package.json"])
        let two = try dir(box.home + "/src/vtpi-two", markers: [".jj"])
        try dir(box.home + "/src/vtpi-plain")

        let store = store(box, delay: 0.3)
        _ = store.identity(forPath: one)
        _ = store.identity(forPath: two)
        _ = store.identity(forPath: one + "/") // same project again: no duplicate
        #expect(!fm.fileExists(atPath: box.cache + "/requests.json")) // still debouncing
        #expect(try await eventually { fm.fileExists(atPath: box.cache + "/requests.json") })

        let data = try #require(fm.contents(atPath: box.cache + "/requests.json"))
        let file = try #require(Icons.RequestFile.decode(data))
        #expect(file.version == 1)
        #expect(file.requests.map(\.path) == [one, two])
        let first = file.requests[0]
        #expect(first.requestID == "auto:" + one)
        #expect(!first.force)
        #expect(first.rejectSymbol == "")
        #expect(first.name == "vtpi-one")
        #expect(first.siblings.contains("vtpi-plain"))
        #expect(!first.siblings.contains("vtpi-one"))
        // The wire format.
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let raw = try #require((json["requests"] as? [[String: Any]])?.first)
        #expect(Set(raw.keys) == ["path", "name", "siblings", "request_id", "force", "reject_symbol"])
        // No stray temp files.
        #expect(try fm.contentsOfDirectory(atPath: box.cache).sorted() == [".requests.lock", "requests.json"])
    }

    @Test func broadAndUnmarkedFoldersAreNeverRequested() throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let store = store(box)
        for path in ["Desktop", "Downloads", "Documents"].map({ box.home + "/" + $0 }) {
            try dir(path, markers: ["Makefile"])
            _ = store.identity(forPath: path)
            #expect(!store.canRegenerateIcon(forProject: path, showing: nil))
        }
        _ = store.identity(forPath: box.home)
        _ = store.identity(forPath: try dir(box.home + "/src/vtpi-nothing"))
        #expect(store.requestFile.requests.isEmpty)
        #expect(Icons.isBroadRoot("/tmp", home: box.home))
        #expect(Icons.isBroadRoot("/private/tmp", home: box.home))
        #expect(Icons.isBroadRoot("/var", home: box.home))
        #expect(Icons.isBroadRoot("/", home: box.home))
        #expect(Icons.isBroadRoot("", home: box.home))
        #expect(!Icons.isBroadRoot(box.home + "/src/x", home: box.home))
    }

    @Test func buildFilesMakeARequestableRoot() throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let store = store(box)
        for marker in ["Makefile", "BUILD", "CMakeLists.txt", "Cargo.toml", "pyproject.toml", "Package.swift", "App.xcodeproj/x"] {
            let proj = try dir(box.home + "/src/vtpi-m-\(marker.prefix(4))", markers: [marker])
            _ = store.identity(forPath: proj)
            #expect(store.requestFile.requests.contains { $0.path == proj }, "\(marker)")
        }
    }

    @MainActor @Test func regenerateWritesAForcedRequestNow() async throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let proj = try dir(box.home + "/src/vtpi-regen", markers: [".git"])
        try write(autoEntry(proj, symbol: "cylinder"), to: box.autoFile)

        let store = store(box, delay: 60)
        #expect(symbol(store.identity(forPath: proj).icon) == "cylinder")
        let shown = store.identity(forPath: proj).icon
        #expect(store.canRegenerateIcon(forProject: proj, showing: shown))
        #expect(!store.canRegenerateIcon(forProject: proj, showing: .init(source: .emoji("🧪"), project: "x")))
        #expect(!store.canRegenerateIcon(forProject: "", showing: nil))
        store.regenerateIcon(forProject: proj, showing: shown)

        // Written at once, not after the 60 s debounce.
        let data = try #require(fm.contents(atPath: box.cache + "/requests.json"))
        let request = try #require(Icons.RequestFile.decode(data)?.requests.first)
        #expect(request.path == proj)
        #expect(request.force)
        #expect(request.rejectSymbol == "cylinder")
        #expect(UUID(uuidString: request.requestID) != nil)

        // A second regenerate replaces it.
        store.regenerateIcon(forProject: proj, showing: shown)
        let again = try #require(Icons.RequestFile.decode(fm.contents(atPath: box.cache + "/requests.json")!))
        #expect(again.requests.count == 1)
        #expect(again.requests[0].requestID != request.requestID)
    }

    @MainActor @Test func twoStoresMergeTheirRequests() async throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let shared = try dir(box.home + "/src/vtpi-shared", markers: [".git"])
        let other = try dir(box.home + "/src/vtpi-other", markers: [".git"])
        let first = store(box, delay: 60)
        let second = store(box, delay: 60)
        _ = first.identity(forPath: shared)
        first.regenerateIcon(forProject: shared, showing: nil)
        // The second store asks passively for the same project and another.
        _ = second.identity(forPath: shared)
        _ = second.identity(forPath: other)
        second.writeRequests()
        let file = try #require(Icons.RequestFile.decode(fm.contents(atPath: box.cache + "/requests.json")!))
        #expect(file.requests.map(\.path).sorted() == [other, shared])
        #expect(file.requests.first { $0.path == shared }?.force == true)
    }

    @Test func regenerateFollowsTheHeadersIcon() throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let proj = try dir(box.home + "/src/vtpi-exact", markers: [".git"])
        try dir(proj + "/sub")
        try write("[projects.\"\(proj)\"]\nemoji = \"🧪\"\nexact = true\n", to: box.configFile)
        let store = store(box)
        let root = store.identity(forPath: proj)
        let sub = store.identity(forPath: proj + "/sub")
        #expect(sub.id == proj)
        #expect(sub.icon == nil)
        // The header shows the configured icon, whichever lookup came last.
        #expect(!store.canRegenerateIcon(forProject: proj, showing: root.icon))
        #expect(store.canRegenerateIcon(forProject: proj, showing: nil))
    }

    @MainActor @Test func failedWritesKeepTheirRequests() throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let one = try dir(box.home + "/src/vtpi-fail-one", markers: [".git"])
        let two = try dir(box.home + "/src/vtpi-fail-two", markers: [".git"])
        let store = store(box, delay: 60)
        _ = store.identity(forPath: one)
        // A folder in the way: the rename fails.
        try fm.createDirectory(atPath: box.cache + "/requests.json/x", withIntermediateDirectories: true)
        store.writeRequests()
        try fm.removeItem(atPath: box.cache + "/requests.json")
        _ = store.identity(forPath: two)
        store.writeRequests()
        let file = try #require(Icons.RequestFile.decode(fm.contents(atPath: box.cache + "/requests.json")!))
        #expect(file.requests.map(\.path) == [one, two])
    }

    @Test func configuredIconsArentRegenerableEvenWhenTheyMatch() throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let proj = try dir(box.home + "/src/vtpi-same", markers: [".git"])
        try write(autoEntry(proj, symbol: "cylinder"), to: box.autoFile)
        try write("[projects.\"\(proj)\"]\nsf_symbol = \"cylinder\"\n", to: box.configFile)
        let store = store(box)
        let icon = store.identity(forPath: proj).icon
        #expect(symbol(icon) == "cylinder")
        #expect(icon?.isGenerated == false)
        #expect(!store.canRegenerateIcon(forProject: proj, showing: icon))
    }

    @Test func answeredRequestsArePruned() {
        var file = Icons.RequestFile()
        file.add(.init(path: "/p/a", name: "a", siblings: [], requestID: "auto:/p/a", force: false, rejectSymbol: ""))
        file.add(.init(path: "/p/b", name: "b", siblings: [], requestID: "uuid-1", force: true, rejectSymbol: "x"))
        let stale = Icons.Entry(path: "/p/b", icon: .init(source: .sfSymbol("x"), project: "b"), requestID: "auto:/p/b")
        let answered = Icons.Entry(path: "/p/a", icon: .init(source: .sfSymbol("y"), project: "a"), requestID: "auto:/p/a")
        let pruned = file.prune(answeredBy: ["/p/a": answered, "/p/b": stale])
        #expect(pruned)
        #expect(file.requests.map(\.path) == ["/p/b"]) // the forced one still waits
    }

    // MARK: Roots

    @Test func jjAndManifestsAreProjectRoots() throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let go = try dir(box.home + "/src/vtpi-go", markers: ["go.mod"])
        try dir(go + "/cmd/tool")
        let node = try dir(box.home + "/src/vtpi-node", markers: ["package.json"])
        try dir(node + "/src/lib")
        let jj = try dir(box.home + "/src/vtpi-jj", markers: [".jj"])
        try dir(jj + "/packages/web/src", markers: [])
        try dir(jj + "/packages/web", markers: ["package.json"])

        let store = store(box)
        #expect(store.gitRoot(of: go + "/cmd/tool") == go)
        #expect(store.gitRoot(of: node + "/src/lib") == node)
        // Version control beats a nested manifest.
        #expect(store.gitRoot(of: jj + "/packages/web/src") == jj)
        #expect(store.identity(forPath: go + "/cmd/tool").id == go)
        #expect(Icons.AppIconSets.isProjectRoot(go))
        #expect(!Icons.AppIconSets.isProjectRoot(box.home + "/src"))
    }

    // MARK: Watching

    @Test func realPathsKeepPrivate() {
        #expect(VerticalTabsProjectIconStore.realPath("/var/nonexistent-vtpi/auto.toml") == "/private/var/nonexistent-vtpi/auto.toml")
        #expect(VerticalTabsProjectIconStore.realPath("/tmp") == "/private/tmp")
    }

    @Test func eventClassification() {
        let config: Set<String> = ["/c/project-icons.toml"]
        let auto: Set<String> = ["/k/project-icons/auto.toml"]
        func change(_ paths: [String], _ flags: [Int] = []) -> VerticalTabsProjectIconStore.Change {
            VerticalTabsProjectIconStore.change(
                paths: paths, flags: flags.map(FSEventStreamEventFlags.init), config: config, auto: auto)
        }
        #expect(change(["/k/project-icons/requests.json"]) == .none)
        #expect(change(["/k/project-icons/auto.toml"]) == .auto)
        #expect(change(["/k/project-icons/auto.toml", "/c/project-icons.toml"]) == .all)
        #expect(change(["/k"], [kFSEventStreamEventFlagMustScanSubDirs]) == .all)
        #expect(change(["/k"], [kFSEventStreamEventFlagRootChanged]) == .all)
    }

    @MainActor @Test func autoReloadsLiveWithoutWipingOtherCaches() async throws {
        let box = try sandbox()
        defer { try? fm.removeItem(atPath: box.root) }
        let proj = try dir(box.home + "/src/vtpi-live", markers: [".git"])
        try dir(proj + "/sub")

        let store = store(box)
        var changes = 0
        store.onChange = { changes += 1 }
        #expect(store.identity(forPath: proj + "/sub").icon == nil)
        #expect(store.identity(forPath: proj + "/sub").id == proj)
        try await Task.sleep(nanoseconds: 300_000_000) // let the stream settle

        // The checkout marker goes: only a full reload would notice.
        try fm.removeItem(atPath: proj + "/.git")

        try writeAtomically(autoEntry(proj, symbol: "cylinder"), to: box.autoFile)
        #expect(try await eventually { symbol(store.identity(forPath: proj + "/sub").icon) == "cylinder" })
        #expect(changes >= 1)
        // gitRoots survived the auto-only reload.
        #expect(store.identity(forPath: proj + "/sub").id == proj)
        // Answered: the passive request is gone.
        #expect(try await eventually { store.requestFile.requests.isEmpty })

        // Back-to-back renames: the last one wins, none is lost.
        try writeAtomically(autoEntry(proj, symbol: "tray"), to: box.autoFile)
        try writeAtomically(autoEntry(proj, symbol: "shippingbox"), to: box.autoFile)
        #expect(try await eventually { symbol(store.icon(forPath: proj + "/sub")) == "shippingbox" })
        try writeAtomically(autoEntry(proj, symbol: "leaf"), to: box.autoFile)
        #expect(try await eventually { symbol(store.icon(forPath: proj + "/sub")) == "leaf" })

        // A config change reloads everything: now the missing checkout shows.
        try write("# nothing\n", to: box.configFile)
        #expect(try await eventually { store.identity(forPath: proj + "/sub").id == proj + "/sub" })
    }
}
