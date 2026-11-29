import Foundation
import Testing
import WebKit
@testable import Ghostty

private let id = "0123456789abcdef01234567"
private let sibling = "fedcba9876543210fedcba98"
private let ver = "1.0.0"

/// A throwaway store: one artifact, one sibling, one asset version.
private final class StoreFixture {
    let base: URL
    var root: URL { base.appendingPathComponent("store") }
    var store: ArtifactStore { ArtifactStore(root: root) }

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("artifact-\(UUID().uuidString)")
        let fm = FileManager.default
        for dir in ["artifacts/\(id)", "artifacts/\(sibling)", "assets/\(ver)"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try write("artifacts/\(id)/index.html", "<!doctype html><p>hi</p>")
        try write("artifacts/\(id)/data.json", #"{"kind":"svg"}"#)
        try write("artifacts/\(id)/source.txt", "SOURCE")
        try write("artifacts/\(id)/meta.json",
                  #"{"id":"\#(id)","kind":"vega-lite","title":"T","version":"\#(ver)","theme":"dark","width":680,"height":420}"#)
        try write("artifacts/\(sibling)/data.json", "SECRET")
        try write("assets/\(ver)/host.js", "console.log(1)")
        try write("assets/\(ver)/host.css", "body{}")
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func write(_ path: String, _ text: String) throws {
        try Data(text.utf8).write(to: root.appendingPathComponent(path))
    }

    func url(_ path: String) -> URL { URL(string: "richblock-local://app/\(path)")! }
}

struct ArtifactResourcePolicyTests {
    let policy = ArtifactResourcePolicy(id: id, version: ver, kind: .vegaLite)!

    private func resolve(_ s: String) -> ArtifactResourcePolicy.Resource? {
        URL(string: s).flatMap(policy.resolve)
    }

    @Test func allowsOnlyThisArtifactAndKnownAssets() {
        #expect(resolve("richblock-local://app/artifacts/\(id)/index.html")?.mimeType == "text/html; charset=utf-8")
        #expect(resolve("richblock-local://app/artifacts/\(id)/data.json")?.mimeType == "application/json")
        #expect(resolve("richblock-local://app/assets/\(ver)/host.js")?.components == ["assets", ver, "host.js"])
        #expect(resolve("richblock-local://app/assets/\(ver)/host.css")?.mimeType == "text/css; charset=utf-8")
        #expect(policy.indexURL.absoluteString == "richblock-local://app/artifacts/\(id)/index.html")
    }

    @Test(arguments: [
        "richblock-local://app/artifacts/\(sibling)/index.html",
        "richblock-local://app/artifacts/\(sibling)/data.json",
        "richblock-local://app/artifacts/\(id)/source.txt",
        "richblock-local://app/artifacts/\(id)/meta.json",
        "richblock-local://app/artifacts/\(id)/../\(sibling)/data.json",
        "richblock-local://app/artifacts/\(id)/%2e%2e/\(sibling)/data.json",
        "richblock-local://app/artifacts/\(id)/%64ata.json",
        "richblock-local://app/artifacts/\(id)//data.json",
        "richblock-local://app/artifacts/\(id)/./data.json",
        "richblock-local://app/artifacts/\(id)/data.json?x=1",
        "richblock-local://app/assets/\(ver)/evil.js",
        "richblock-local://app/assets/\(ver)/../../artifacts/\(sibling)/data.json",
        "richblock-local://app/assets/2.0.0/host.js",
        "richblock-local://app/assets/\(ver)/host.js/x",
        "richblock-local://other/artifacts/\(id)/index.html",
        "richblock-local://app:8080/artifacts/\(id)/index.html",
        "richblock-local://u@app/artifacts/\(id)/index.html",
        "https://app/artifacts/\(id)/index.html",
        "richblock-local://app/",
    ])
    func rejectsEverythingElse(_ s: String) {
        #expect(resolve(s) == nil)
    }

    @Test func rejectsBadBindings() {
        #expect(ArtifactResourcePolicy(id: "nothex", version: ver, kind: .svg) == nil)
        #expect(ArtifactResourcePolicy(id: id, version: "..", kind: .svg) == nil)
        #expect(ArtifactResourcePolicy(id: id, version: "a/b", kind: .svg) == nil)
    }

    @Test func headersCarryCSPAndMIME() {
        let h = policy.headers(mimeType: "application/json", length: 3)
        #expect(h["Content-Security-Policy"] == ArtifactResourcePolicy.declarativeCSP)
        #expect(h["Content-Type"] == "application/json")
        #expect(h["X-Content-Type-Options"] == "nosniff")
    }

    @Test(arguments: [ArtifactMeta.Kind.vegaLite, .mermaid, .svg, .table])
    func declarativeKindsKeepStrictCSP(_ kind: ArtifactMeta.Kind) throws {
        let p = try #require(ArtifactResourcePolicy(id: id, version: ver, kind: kind))
        #expect(p.csp == "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
            + "img-src 'self' data:; font-src 'self' data:; connect-src 'self'; frame-src 'none'; "
            + "object-src 'none'; base-uri 'none'; form-action 'none'")
    }

    @Test func widgetCSPHasNoNetwork() throws {
        let p = try #require(ArtifactResourcePolicy(id: id, version: ver, kind: .widget))
        #expect(p.csp == "default-src 'none'; script-src 'self' 'unsafe-inline'; "
            + "style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; "
            + "media-src 'none'; connect-src 'none'; frame-src 'none'; child-src 'none'; "
            + "worker-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'")
        #expect(!p.csp.contains("blob:") && !p.csp.contains("unsafe-eval"))
        #expect(p.headers(mimeType: "text/html", length: 1)["Content-Security-Policy"] == p.csp)
    }

    @Test func widgetAssetsAllowed() {
        #expect(resolve("richblock-local://app/assets/\(ver)/widget-host.js")?.mimeType
            == "application/javascript; charset=utf-8")
        #expect(resolve("richblock-local://app/assets/\(ver)/widget-host.css")?.mimeType == "text/css; charset=utf-8")
        #expect(resolve("richblock-local://app/assets/\(ver)/widget.html") == nil)
    }
}

struct ConfinedFileTests {
    @Test func readsRegularFilesAndMeta() throws {
        let f = try StoreFixture()
        #expect(ConfinedFile.read(root: f.root, ["artifacts", id, "data.json"], maxBytes: 100)
            == Data(#"{"kind":"svg"}"#.utf8))
        let meta = try #require(f.store.meta(id: id))
        #expect(meta.kind == .vegaLite && meta.version == ver && meta.title == "T")
        #expect(meta.aspect != nil)
        #expect(f.store.source(id: id) == "SOURCE")
        #expect(f.store.meta(id: sibling) == nil)
    }

    @Test func decodesWidgetMeta() throws {
        let f = try StoreFixture()
        try f.write("artifacts/\(id)/meta.json", #"{"id":"\#(id)","kind":"widget","title":"W","version":"\#(ver)"}"#)
        let meta = try #require(f.store.meta(id: id))
        #expect(meta.kind == .widget && meta.kind.label == "Widget")
    }

    @Test func rejectsSymlinkedFile() throws {
        let f = try StoreFixture()
        let link = f.root.appendingPathComponent("artifacts/\(id)/data.json")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: f.root.appendingPathComponent("artifacts/\(sibling)/data.json"))
        #expect(ConfinedFile.read(root: f.root, ["artifacts", id, "data.json"], maxBytes: 100) == nil)
    }

    @Test func rejectsSymlinkedArtifactDirectory() throws {
        let f = try StoreFixture()
        let fake = "aaaaaaaaaaaaaaaaaaaaaaaa"
        try FileManager.default.createSymbolicLink(
            at: f.root.appendingPathComponent("artifacts/\(fake)"),
            withDestinationURL: f.root.appendingPathComponent("artifacts/\(sibling)"))
        #expect(ConfinedFile.read(root: f.root, ["artifacts", fake, "data.json"], maxBytes: 100) == nil)
    }

    @Test func rejectsNonRegularAndOversizedFiles() throws {
        let f = try StoreFixture()
        let fifo = f.root.appendingPathComponent("artifacts/\(id)/fifo.json").path
        #expect(mkfifo(fifo, 0o600) == 0)
        #expect(ConfinedFile.read(root: f.root, ["artifacts", id, "fifo.json"], maxBytes: 100) == nil)
        #expect(ConfinedFile.read(root: f.root, ["artifacts", id], maxBytes: 100) == nil)
        #expect(ConfinedFile.read(root: f.root, ["artifacts", id, "data.json"], maxBytes: 3) == nil)
    }

    @Test func rejectsTraversalComponents() throws {
        let f = try StoreFixture()
        #expect(ConfinedFile.read(root: f.root, ["artifacts", id, "..", sibling, "data.json"], maxBytes: 100) == nil)
        #expect(ConfinedFile.read(root: f.root, ["artifacts", "\(id)/../\(sibling)", "data.json"], maxBytes: 100) == nil)
    }

    /// Every version `meta.json` accepts must also load its assets.
    @Test func leadingDotVersionLoads() throws {
        let f = try StoreFixture()
        let dir = f.root.appendingPathComponent("assets/.preview")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try f.write("assets/.preview/host.js", "x")
        let policy = try #require(ArtifactResourcePolicy(id: id, version: ".preview", kind: .widget))
        let res = try #require(policy.resolve(f.url("assets/.preview/host.js")))
        #expect(ConfinedFile.read(root: f.root, res.components, maxBytes: 10) == Data("x".utf8))
    }

    @Test func rejectsSymlinkedIntermediateDirectory() throws {
        let f = try StoreFixture()
        let assets = f.root.appendingPathComponent("assets")
        try FileManager.default.moveItem(at: assets, to: f.base.appendingPathComponent("real-assets"))
        try FileManager.default.createSymbolicLink(at: assets, withDestinationURL: f.base.appendingPathComponent("real-assets"))
        #expect(ConfinedFile.read(root: f.root, ["assets", ver, "host.js"], maxBytes: 100) == nil)
    }

    @Test func allowsSymlinkedStoreRoot() throws {
        let f = try StoreFixture()
        let alias = f.base.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.root)
        #expect(ArtifactStore(root: alias).meta(id: id)?.id == id)
    }

    @Test func storeRootFromEnvironment() {
        #expect(ArtifactStore.default(environment: ["RICHBLOCK_STATE_DIR": "/tmp/rb"]).root.path == "/tmp/rb")
        #expect(ArtifactStore.default(environment: ["RICHBLOCK_STATE_DIR": ""]).root.path.hasSuffix("/.local/state/richblock"))
    }
}

/// Records what the handler sends a task.
private final class FakeTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    var response: HTTPURLResponse?
    var data = Data()
    var finished = false
    var error: Error?
    var calls = 0

    init(_ url: URL) { request = URLRequest(url: url) }

    func didReceive(_ response: URLResponse) { calls += 1; self.response = response as? HTTPURLResponse }
    func didReceive(_ data: Data) { calls += 1; self.data.append(data) }
    func didFinish() { calls += 1; finished = true }
    func didFailWithError(_ error: any Error) { calls += 1; self.error = error }
}

@MainActor
struct ArtifactSchemeHandlerTests {
    private func settle(until done: () -> Bool) async throws {
        for _ in 0..<200 where !done() {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @Test func servesAllowedFileWithHeaders() async throws {
        let f = try StoreFixture()
        let handler = ArtifactSchemeHandler(store: f.store, policy: .init(id: id, version: ver, kind: .vegaLite)!)
        let task = FakeTask(f.url("artifacts/\(id)/data.json"))
        handler.webView(WKWebView(), start: task)
        try await settle { task.finished || task.error != nil }
        #expect(task.finished && task.error == nil)
        #expect(task.data == Data(#"{"kind":"svg"}"#.utf8))
        #expect(task.response?.statusCode == 200)
        #expect(task.response?.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(task.response?.value(forHTTPHeaderField: "Content-Security-Policy") == ArtifactResourcePolicy.declarativeCSP)
        #expect(handler.activeTaskCount == 0)
    }

    @Test(arguments: [
        "artifacts/\(sibling)/data.json",
        "artifacts/\(id)/source.txt",
        "artifacts/\(id)/../\(sibling)/data.json",
        "assets/\(ver)/missing.js",
    ])
    func failsDisallowedRequests(_ path: String) async throws {
        let f = try StoreFixture()
        let handler = ArtifactSchemeHandler(store: f.store, policy: .init(id: id, version: ver, kind: .vegaLite)!)
        let task = FakeTask(f.url(path))
        handler.webView(WKWebView(), start: task)
        try await settle { task.error != nil || task.finished }
        #expect(task.error != nil && !task.finished && task.data.isEmpty)
    }

    @Test func symlinkEscapeFails() async throws {
        let f = try StoreFixture()
        let link = f.root.appendingPathComponent("artifacts/\(id)/data.json")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        let handler = ArtifactSchemeHandler(store: f.store, policy: .init(id: id, version: ver, kind: .vegaLite)!)
        let task = FakeTask(f.url("artifacts/\(id)/data.json"))
        handler.webView(WKWebView(), start: task)
        try await settle { task.error != nil || task.finished }
        #expect(task.error != nil && task.data.isEmpty)
    }

    /// `stop` before the read completes: the task must never hear from the handler again.
    @Test func stopBeforeFinishSendsNothing() async throws {
        let f = try StoreFixture()
        let handler = ArtifactSchemeHandler(store: f.store, policy: .init(id: id, version: ver, kind: .vegaLite)!)
        let web = WKWebView()
        let tasks = (0..<20).map { _ in FakeTask(f.url("artifacts/\(id)/index.html")) }
        for t in tasks {
            handler.webView(web, start: t)
            handler.webView(web, stop: t)
        }
        #expect(handler.activeTaskCount == 0)
        // Let every background read and main-queue completion run.
        let control = FakeTask(f.url("artifacts/\(id)/index.html"))
        handler.webView(web, start: control)
        try await settle { control.finished }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(control.finished)
        #expect(tasks.allSatisfy { $0.calls == 0 })
    }
}

@MainActor
struct ArtifactNavigationPolicyTests {
    @Test func allowsOnlyTheInitialIndexNavigation() {
        let index = ArtifactResourcePolicy(id: id, version: ver, kind: .vegaLite)!.indexURL
        let nav = ArtifactNavigationPolicy(indexURL: index)
        #expect(!nav.allowNavigation(to: URL(string: "https://example.com"), mainFrame: true))
        #expect(!nav.allowNavigation(to: index, mainFrame: false))
        #expect(nav.allowNavigation(to: index, mainFrame: true))
        #expect(!nav.allowNavigation(to: index, mainFrame: true))
    }
}
