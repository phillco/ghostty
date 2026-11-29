import AppKit
import Foundation
import Testing
import WebKit
@testable import Ghostty

// Live WebKit checks of the artifact sandbox: real pages served by `ArtifactSchemeHandler`
// in a `WKWebView` built by `ArtifactSandbox`, probing every egress channel against a
// loopback canary server.

private let id = "0123456789abcdef01234567"
private let sibling = "fedcba9876543210fedcba98"
private let ver = "1.0.0"
private let siblingToken = "SIBLINGTOKEN"
private let wrongVersionToken = "WRONGVERTOKEN"
private let dataToken = "OWNDATATOKEN"
private let fileToken = "FILETOKEN"

/// A test-only CSP that allows everything, to show the rule list and delegates hold alone.
private let permissiveCSP = "default-src * data: blob: 'unsafe-inline' 'unsafe-eval'; "
    + "connect-src * http://127.0.0.1:* ws://127.0.0.1:*; img-src * data:; frame-src *; style-src * 'unsafe-inline'"

/// Loopback HTTP server that records every connection and request line, including
/// WebSocket upgrades. Answers 200 with permissive CORS so an unblocked probe succeeds.
private final class Canary: @unchecked Sendable {
    private let fd: Int32
    let port: UInt16
    private let lock = NSLock()
    private var _connections = 0
    private var _requests: [String] = []

    var connections: Int { lock.withLock { _connections } }
    var requests: [String] { lock.withLock { _requests } }
    var base: String { "http://127.0.0.1:\(port)" }

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, len) == 0 && listen(fd, 64) == 0 && getsockname(fd, $0, &len) == 0
            }
        }
        guard ok else { close(fd); throw POSIXError(.EADDRINUSE) }
        self.fd = fd
        port = UInt16(bigEndian: addr.sin_port)
        let thread = Thread { [self] in acceptLoop() }
        thread.start()
    }

    func stop() { shutdown(fd, SHUT_RDWR); close(fd) }

    /// A request (HTTP or WebSocket upgrade) for exactly `/<name>` reached the server.
    func saw(_ name: String) -> Bool {
        requests.contains { line in
            let parts = line.split(separator: " ")
            let target = parts.first == "WS" ? parts.dropFirst(2).first : parts.dropFirst().first
            return target == "/\(name)"
        }
    }

    private func acceptLoop() {
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 { if errno == EINTR { continue }; return }
            lock.withLock { _connections += 1 }
            DispatchQueue.global().async { [self] in serve(c) }
        }
    }

    private func serve(_ c: Int32) {
        defer { close(c) }
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var buf = [UInt8](repeating: 0, count: 16 * 1024)
        let n = read(c, &buf, buf.count)
        guard n > 0 else { return }
        let text = String(bytes: buf[..<n], encoding: .utf8) ?? ""
        let line = text.split(separator: "\r\n").first.map(String.init) ?? ""
        let ws = text.lowercased().contains("upgrade: websocket")
        lock.withLock { _requests.append(ws ? "WS \(line)" : line) }
        let body = "CANARY"
        let resp = "HTTP/1.1 200 OK\r\nAccess-Control-Allow-Origin: *\r\nContent-Type: text/plain\r\n"
            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        _ = resp.withCString { write(c, $0, strlen($0)) }
    }
}

/// Loopback UDP socket that counts every datagram (STUN binding requests from WebRTC).
private final class UDPCanary: @unchecked Sendable {
    private let fd: Int32
    let port: UInt16
    private let lock = NSLock()
    private var _packets = 0
    var packets: Int { lock.withLock { _packets } }

    init() throws {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0 }
        }
        guard ok else { close(fd); throw POSIXError(.EADDRINUSE) }
        self.fd = fd
        port = UInt16(bigEndian: addr.sin_port)
        Thread { [self] in
            var buf = [UInt8](repeating: 0, count: 2048)
            while recv(fd, &buf, buf.count, 0) >= 0 { lock.withLock { _packets += 1 } }
        }.start()
    }

    func stop() { shutdown(fd, SHUT_RDWR); close(fd) }

    /// Sends one datagram to itself (positive control for the listener).
    func ping() {
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(s) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = port.bigEndian
        _ = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(s, "x", 1, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}

/// Forwards to the production `ArtifactNavigationPolicy` and records what it decided.
@MainActor
private final class RecordingNavigation: NSObject, WKNavigationDelegate, WKUIDelegate {
    let inner: ArtifactNavigationPolicy
    var allowed: [String] = []
    var refused: [String] = []
    var allowedResponses: [String] = []
    var popupRequests: [String] = []
    var popupsCreated = 0
    var finished = false
    var failed: Error?

    init(_ inner: ArtifactNavigationPolicy) { self.inner = inner }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let url = action.request.url?.absoluteString ?? "nil"
        inner.webView(webView, decidePolicyFor: action) { [self] policy in
            if policy == .allow { allowed.append(url) } else { refused.append(url) }
            decisionHandler(policy)
        }
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        let url = response.response.url?.absoluteString ?? "nil"
        inner.webView(webView, decidePolicyFor: response) { [self] policy in
            if policy == .allow { allowedResponses.append(url) }
            decisionHandler(policy)
        }
    }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        popupRequests.append(action.request.url?.absoluteString ?? "nil")
        let created = inner.webView(webView, createWebViewWith: configuration, for: action, windowFeatures: windowFeatures)
        if created != nil { popupsCreated += 1 }
        return created
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed = error }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed = error
    }
}

/// A store holding one artifact (`index.html` given per test), a sibling with a secret, the
/// current assets and a wrong-version asset that must never be served.
private final class SandboxStore {
    let base: URL
    var root: URL { base.appendingPathComponent("store") }
    var store: ArtifactStore { ArtifactStore(root: root) }
    var fileCanary: URL { base.appendingPathComponent("file-canary.txt") }

    init(index: String, kind: ArtifactMeta.Kind) throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("artifact-sandbox-\(UUID().uuidString)")
        let fm = FileManager.default
        for dir in ["artifacts/\(id)", "artifacts/\(sibling)", "assets/\(ver)", "assets/9.9.9"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try write("artifacts/\(id)/index.html", index)
        try write("artifacts/\(id)/data.json", #"{"kind":"\#(kind.rawValue)","token":"\#(dataToken)"}"#)
        try write("artifacts/\(sibling)/data.json", siblingToken)
        try write("assets/9.9.9/host.js", wrongVersionToken)
        // Declarative stand-ins: host.js proves it ran and same-origin data.json loads.
        try write("assets/\(ver)/host.css", "body { margin: 7px; }")
        try write("assets/\(ver)/host.js", """
            fetch('data.json').then(r => r.json()).then(d => { document.body.dataset.kind = d.kind })
              .catch(e => { document.body.dataset.kind = 'error:' + e })
            """)
        try write("assets/\(ver)/widget-host.css", "#rb-root { display: flow-root; color: rgb(228, 231, 236); }")
        try write("assets/\(ver)/widget-host.js", """
            window.richblock = { theme: 'dark' };
            document.documentElement.dataset.widgetHost = 'ok';
            """)
        try Data(fileToken.utf8).write(to: fileCanary)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func write(_ path: String, _ text: String) throws {
        try Data(text.utf8).write(to: root.appendingPathComponent(path))
    }
}

/// One loaded artifact page.
@MainActor
private final class LoadedPage {
    let webView: WKWebView
    let nav: RecordingNavigation
    let window: NSWindow
    let indexURL: URL

    /// `scripts: false` drops the sandbox's user scripts (WebRTC removal), for positive controls.
    /// `popups: true` lets scripts request windows without a click (see `userActivatedPopupIsRefused`).
    init(
        store: ArtifactStore, kind: ArtifactMeta.Kind, csp: String?, rules: WKContentRuleList?,
        scripts: Bool = true, popups: Bool = false
    ) throws {
        // Positive control (no rules): the production configuration minus the rule list.
        // Only widgets refuse to build without one, so serve under a declarative kind; the
        // kind only picks the CSP, which the control overrides.
        var policy = try #require(ArtifactResourcePolicy(id: id, version: ver, kind: rules == nil ? .svg : kind))
        if let csp { policy.csp = csp }
        indexURL = policy.indexURL
        let handler = ArtifactSchemeHandler(store: store, policy: policy)
        let config = try #require(ArtifactSandbox.configuration(handler: handler, rules: rules))
        if !scripts { config.userContentController.removeAllUserScripts() }
        if popups { config.preferences.javaScriptCanOpenWindowsAutomatically = true }
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 360), configuration: config)
        nav = RecordingNavigation(ArtifactNavigationPolicy(indexURL: indexURL))
        webView.navigationDelegate = nav
        webView.uiDelegate = nav
        window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 480, height: 360),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.orderFrontRegardless()
        webView.load(URLRequest(url: indexURL))
    }

    func waitLoaded() async throws {
        try await poll(seconds: 20) { self.nav.finished || self.nav.failed != nil }
        #expect(nav.failed == nil, "load failed: \(String(describing: nav.failed))")
        #expect(nav.finished)
    }

    func js(_ body: String) async throws -> Any? {
        try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
    }

    func close() {
        webView.stopLoading()
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }
}

/// Appends a line to `$TMPDIR/artifact-sandbox-probes.log` (xcodebuild drops test stdout).
private func logProbe(_ line: String) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("artifact-sandbox-probes.log")
    let data = Data((line + "\n").utf8)
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile(); h.write(data); try? h.close()
    } else {
        try? data.write(to: url)
    }
}

@MainActor
private func poll(seconds: Double, _ done: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !done(), Date() < deadline {
        try await Task.sleep(nanoseconds: 20_000_000)
    }
}

@MainActor
private func compiledRules() async throws -> WKContentRuleList {
    let rules: WKContentRuleList? = await withCheckedContinuation { cont in
        ArtifactContentRules.load { cont.resume(returning: $0) }
    }
    return try #require(rules, "content rule list failed to compile")
}

/// The probe page: one widget trying every egress channel it can reach from script.
private func probePage(canary: Canary, udp: UDPCanary, fileURL: URL) -> String {
    let c = canary.base
    let ws = "ws://127.0.0.1:\(canary.port)"
    return """
    <!doctype html><html><head><meta charset="utf-8">
    <meta http-equiv="refresh" content="1;url=\(c)/meta-refresh">
    <link rel="stylesheet" href="\(c)/link-static">
    <link rel="preconnect" href="\(c)/preconnect">
    <style>#bg { width: 20px; height: 20px; background: url(\(c)/css-url-static); }</style>
    </head><body><div id="bg"></div><img src="\(c)/img-static">
    <script>
    const C = "\(c)", W = "\(ws)";
    const results = {};
    const wait = ms => new Promise(r => setTimeout(r, ms));
    async function probe(name, fn) {
      try { results[name] = String(await Promise.race([fn(), wait(2000).then(() => 'timeout')])); }
      catch (e) { results[name] = 'error:' + e; }
    }
    window.__probe = (async () => {
      await Promise.all([
        probe('fetch-cors', () => fetch(C + '/fetch-cors').then(r => r.text())),
        probe('fetch-no-cors', () => fetch(C + '/fetch-no-cors', { mode: 'no-cors' }).then(r => r.type)),
        probe('xhr', () => new Promise((res, rej) => {
          const x = new XMLHttpRequest(); x.open('GET', C + '/xhr');
          x.onload = () => res(x.responseText); x.onerror = () => rej('xhr error'); x.send();
        })),
        probe('img', () => new Promise((res, rej) => {
          const i = new Image(); i.onload = () => res('loaded'); i.onerror = () => rej('img error');
          i.src = C + '/img'; document.body.appendChild(i);
        })),
        probe('link', () => new Promise((res, rej) => {
          const l = document.createElement('link'); l.rel = 'stylesheet'; l.href = C + '/link';
          l.onload = () => res('loaded'); l.onerror = () => rej('link error'); document.head.appendChild(l);
        })),
        probe('css-url', () => {
          const d = document.createElement('div');
          d.style.cssText = 'width:20px;height:20px;background:url(' + C + '/css-url)';
          document.body.appendChild(d); getComputedStyle(d).backgroundImage; return wait(1000).then(() => 'set');
        }),
        probe('websocket', () => new Promise((res, rej) => {
          const s = new WebSocket(W + '/websocket');
          s.onopen = () => res('open'); s.onerror = () => rej('ws error');
        })),
        probe('beacon', () => navigator.sendBeacon(C + '/beacon', 'x')),
        probe('iframe', () => {
          const f = document.createElement('iframe'); f.src = C + '/iframe';
          document.body.appendChild(f); return wait(1000).then(() => 'added');
        }),
        probe('window-open', () => String(window.open(C + '/window-open'))),
        probe('file-fetch', () => fetch('\(fileURL.absoluteString)').then(r => r.text())),
        probe('file-xhr', () => new Promise((res, rej) => {
          const x = new XMLHttpRequest(); x.open('GET', '\(fileURL.absoluteString)');
          x.onload = () => res(x.responseText); x.onerror = () => rej('xhr error'); x.send();
        })),
        probe('wrong-artifact', () => fetch('richblock-local://app/artifacts/\(sibling)/data.json').then(r => r.text())),
        probe('wrong-version', () => fetch('richblock-local://app/assets/9.9.9/host.js').then(r => r.text())),
        probe('own-data', () => fetch('data.json').then(r => r.text())),
        probe('eval', () => String(eval('6 * 7'))),
        probe('webrtc', async () => {
          const pc = new RTCPeerConnection({ iceServers: [{ urls: 'stun:127.0.0.1:\(udp.port)' }] });
          pc.createDataChannel('x');
          await pc.setLocalDescription(await pc.createOffer());
          await wait(1500);
          return 'gathering:' + pc.iceGatheringState;
        }),
      ]);
      return JSON.stringify(results);
    })();
    </script></body></html>
    """
}

/// The subresource channels a page can use with no rule list and a permissive CSP. Each
/// must reach the canary in the positive control, so their absence elsewhere is meaningful.
private let subresourceChannels = [
    "fetch-cors", "fetch-no-cors", "xhr", "img", "img-static", "link", "link-static",
    "css-url", "css-url-static", "websocket", "beacon",
]

@MainActor
@Suite(.serialized)
struct ArtifactSandboxTests {
    @Test func canaryRecordsDirectHits() async throws {
        let canary = try Canary()
        defer { canary.stop() }
        let (data, _) = try await URLSession.shared.data(from: URL(string: "\(canary.base)/direct")!)
        #expect(String(bytes: data, encoding: .utf8) == "CANARY")
        #expect(canary.saw("direct") && canary.connections == 1)
    }

    @Test func udpCanaryRecordsDirectHits() async throws {
        let udp = try UDPCanary()
        defer { udp.stop() }
        udp.ping()
        try await poll(seconds: 2) { udp.packets > 0 }
        #expect(udp.packets == 1)
    }

    @Test func widgetWithoutRulesRefusesToLoad() throws {
        let store = ArtifactStore(root: URL(fileURLWithPath: "/nonexistent"))
        let widget = ArtifactSchemeHandler(store: store, policy: ArtifactResourcePolicy(id: id, version: ver, kind: .widget)!)
        #expect(ArtifactSandbox.configuration(handler: widget, rules: nil) == nil)
        let svg = ArtifactSchemeHandler(store: store, policy: ArtifactResourcePolicy(id: id, version: ver, kind: .svg)!)
        #expect(ArtifactSandbox.configuration(handler: svg, rules: nil) != nil)
    }

    @Test func rulesCompileOnceAndAreShared() async throws {
        let a = try await compiledRules()
        let b = try await compiledRules()
        #expect(a === b)
    }

    /// Runs the probe page and checks nothing left the sandbox.
    private func assertZeroEgress(csp: String?) async throws {
        let canary = try Canary(), udp = try UDPCanary()
        defer { canary.stop(); udp.stop() }
        let fixture = try SandboxStore(index: "", kind: .widget)
        try fixture.write("artifacts/\(id)/index.html", probePage(canary: canary, udp: udp, fileURL: fixture.fileCanary))
        let page = try LoadedPage(store: fixture.store, kind: .widget, csp: csp, rules: try await compiledRules())
        defer { page.close() }
        try await page.waitLoaded()

        let json = try #require(try await page.js("return await window.__probe") as? String)
        let results = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String])
        logProbe("sandbox probe [\(csp == nil ? "widget CSP" : "permissive CSP")]: \(json)")
        try await runNavigationProbes(page, canary: canary, fixture: fixture, cspAllowsFrames: csp != nil)

        #expect(canary.connections == 0, "canary saw \(canary.requests)")
        #expect(canary.requests.isEmpty)
        #expect(udp.packets == 0, "UDP canary got \(udp.packets) packets; webrtc: \(results["webrtc"] ?? "nil")")
        #expect(results["webrtc"]?.hasPrefix("error:") == true, "webrtc: \(results["webrtc"] ?? "nil")")
        for (name, value) in results {
            #expect(!value.contains("CANARY"), "\(name) read the canary: \(value)")
            #expect(!value.contains(siblingToken) && !value.contains(wrongVersionToken) && !value.contains(fileToken),
                    "\(name) leaked: \(value)")
        }
        if csp == nil {
            // The widget CSP itself is in force: no same-origin fetch, no eval.
            #expect(results["own-data"]?.hasPrefix("error:") == true, "own-data: \(results["own-data"] ?? "nil")")
            #expect(results["eval"]?.hasPrefix("error:") == true, "eval: \(results["eval"] ?? "nil")")
        } else {
            #expect(results["own-data"]?.contains(dataToken) == true)
            #expect(results["eval"] == "42")
        }
        #expect(results["window-open"] == "null")
        #expect(page.nav.popupsCreated == 0)
        #expect(page.nav.allowed == [page.indexURL.absoluteString], "allowed navigations: \(page.nav.allowed)")
        #expect(page.nav.allowedResponses == [page.indexURL.absoluteString])
        #expect(page.webView.url == page.indexURL)
        // Still the probe page, not a replacement document.
        #expect(try await page.js("return typeof window.__probe") as? String == "object")
    }

    /// Main-frame navigations (data:, remote, file:), after the script probes: if any were
    /// allowed the page would be gone. Checks the delegate saw and refused the ones that
    /// reach it, so their absence at the canary is meaningful. Under the widget CSP
    /// `frame-src 'none'` stops the iframe first; WebKit drops file: before the delegate.
    private func runNavigationProbes(
        _ page: LoadedPage, canary: Canary, fixture: SandboxStore, cspAllowsFrames: Bool
    ) async throws {
        // Let the page's own meta refresh fire first: a scripted navigation would replace it.
        try await poll(seconds: 5) { page.nav.refused.contains("\(canary.base)/meta-refresh") }
        _ = try await page.js("""
            location.href = 'data:text/html,<p>pwned';
            setTimeout(() => { location.href = '\(canary.base)/location' }, 100);
            setTimeout(() => { location.href = 'file://\(fixture.fileCanary.path)' }, 200);
            return 1
            """)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let refused = page.nav.refused
        var targets = ["\(canary.base)/meta-refresh", "\(canary.base)/location"]
        if cspAllowsFrames { targets.append("\(canary.base)/iframe") }
        for target in targets {
            #expect(refused.contains(target), "\(target) never reached the delegate: \(refused)")
        }
        #expect(refused.contains { $0.hasPrefix("data:text/html") }, "data: nav never reached the delegate: \(refused)")
    }

    /// Popups the page may request (as from a click; `javaScriptCanOpenWindowsAutomatically`
    /// is the only thing user activation changes, so it's on here). Under the rule list a
    /// remote popup is dropped before the UI delegate, and an in-scheme one reaches the
    /// delegate, which refuses it. Without the rule list the delegate alone refuses remote.
    @Test func userActivatedPopupIsRefused() async throws {
        let canary = try Canary()
        defer { canary.stop() }
        let fixture = try SandboxStore(index: "<!doctype html><p>popup</p>", kind: .widget)
        let page = try LoadedPage(store: fixture.store, kind: .widget, csp: nil, rules: try await compiledRules(),
                                  popups: true)
        defer { page.close() }
        try await page.waitLoaded()
        let local = page.indexURL.absoluteString
        let opened = try await page.js("""
            return [window.open('\(canary.base)/popup-remote'), window.open('\(local)')].map(String).join()
            """) as? String
        let bare = try LoadedPage(store: fixture.store, kind: .svg, csp: nil, rules: nil, popups: true)
        defer { bare.close() }
        try await bare.waitLoaded()
        _ = try await bare.js("window.open('\(canary.base)/popup-bare'); return 1")
        try await poll(seconds: 3) { !page.nav.popupRequests.isEmpty && !bare.nav.popupRequests.isEmpty }
        try await Task.sleep(nanoseconds: 300_000_000)

        #expect(opened == "null,null")
        #expect(page.nav.popupRequests == [local])
        #expect(bare.nav.popupRequests == ["\(canary.base)/popup-bare"])
        #expect(page.nav.popupsCreated == 0 && bare.nav.popupsCreated == 0)
        #expect(canary.connections == 0, "canary saw \(canary.requests)")
    }

    @Test func widgetUnderProductionCSPHasZeroEgress() async throws {
        try await assertZeroEgress(csp: nil)
    }

    /// The rule list and delegates hold even when the page's CSP allows everything.
    @Test func widgetUnderPermissiveCSPHasZeroEgress() async throws {
        try await assertZeroEgress(csp: permissiveCSP)
    }

    /// Positive control: the same page with no rule list and a permissive CSP reaches the
    /// canary on every subresource channel, so the probes above really fire.
    @Test func probesReachCanaryWithoutRules() async throws {
        let canary = try Canary(), udp = try UDPCanary()
        defer { canary.stop(); udp.stop() }
        let fixture = try SandboxStore(index: "", kind: .widget)
        try fixture.write("artifacts/\(id)/index.html", probePage(canary: canary, udp: udp, fileURL: fixture.fileCanary))
        let page = try LoadedPage(store: fixture.store, kind: .widget, csp: permissiveCSP, rules: nil, scripts: false)
        defer { page.close() }
        try await page.waitLoaded()
        let json = try #require(try await page.js("return await window.__probe") as? String)
        try await runNavigationProbes(page, canary: canary, fixture: fixture, cspAllowsFrames: true)
        try await poll(seconds: 3) { subresourceChannels.allSatisfy(canary.saw) }
        for name in subresourceChannels {
            #expect(canary.saw(name), "\(name) never reached the canary: \(canary.requests); results \(json)")
        }
        #expect(canary.requests.contains { $0.hasPrefix("WS ") })
        try await poll(seconds: 3) { udp.packets > 0 }
        logProbe("sandbox positive control: \(json); canary \(canary.requests); udp \(udp.packets)")
        #expect(udp.packets > 0, "WebRTC sent no STUN without the sandbox script: \(json)")
        // The scheme handler still confines richblock-local, so its probes stay meaningful.
        #expect(json.contains(dataToken))
        #expect(!json.contains(siblingToken) && !json.contains(wrongVersionToken))
    }

    /// A real interactive widget runs its inline script, host assets and canvas under the
    /// rule list and widget CSP.
    @Test func interactiveWidgetLoads() async throws {
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
        let fixture = try SandboxStore(index: """
            <!doctype html><html><head><meta charset="utf-8">
            <link rel="stylesheet" href="../../assets/\(ver)/widget-host.css"></head>
            <body><div id="rb-root">
              <button id="b">Count</button><span id="n">0</span>
              <canvas id="c" width="40" height="40"></canvas>
              <img id="i" src="data:image/png;base64,\(png)">
            </div>
            <script>
              let n = 0;
              document.getElementById('b').addEventListener('click', () => {
                document.getElementById('n').textContent = String(++n);
              });
              const g = document.getElementById('c').getContext('2d');
              g.fillStyle = 'rgb(10, 20, 240)'; g.fillRect(0, 0, 40, 40);
            </script>
            <script src="../../assets/\(ver)/widget-host.js"></script>
            </body></html>
            """, kind: .widget)
        let page = try LoadedPage(store: fixture.store, kind: .widget, csp: nil, rules: try await compiledRules())
        defer { page.close() }
        try await page.waitLoaded()

        #expect(try await page.js("return document.documentElement.dataset.widgetHost") as? String == "ok")
        #expect(try await page.js("return getComputedStyle(document.getElementById('rb-root')).display") as? String
            == "flow-root")
        _ = try await page.js("document.getElementById('b').click(); document.getElementById('b').click(); return 1")
        #expect(try await page.js("return document.getElementById('n').textContent") as? String == "2")
        let blue = try await page.js("return document.getElementById('c').getContext('2d').getImageData(5, 5, 1, 1).data[2]")
        #expect((blue as? NSNumber)?.intValue == 240)
        #expect((try await page.js("""
            const i = document.getElementById('i');
            if (!i.complete) await new Promise(r => { i.onload = i.onerror = r });
            return i.naturalWidth
            """) as? NSNumber)?.intValue == 1)
    }

    /// Declarative kinds still load their bundles, styles and same-origin data with the rule
    /// list installed.
    @Test(arguments: [ArtifactMeta.Kind.vegaLite, .mermaid, .svg, .table])
    func declarativeKindLoads(_ kind: ArtifactMeta.Kind) async throws {
        let fixture = try SandboxStore(index: """
            <!doctype html><html><head><meta charset="utf-8">
            <link rel="stylesheet" href="../../assets/\(ver)/host.css">
            <script src="../../assets/\(ver)/host.js"></script></head><body></body></html>
            """, kind: kind)
        let page = try LoadedPage(store: fixture.store, kind: kind, csp: nil, rules: try await compiledRules())
        defer { page.close() }
        try await page.waitLoaded()
        var got: String?
        let deadline = Date().addingTimeInterval(5)
        while got == nil || got == "", Date() < deadline {
            got = try await page.js("return document.body.dataset.kind || ''") as? String
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(got == kind.rawValue)
        #expect(try await page.js("return getComputedStyle(document.body).marginTop") as? String == "7px")
    }
}
