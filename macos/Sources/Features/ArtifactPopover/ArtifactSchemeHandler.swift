import Foundation
import WebKit

/// Which `richblock-local://app/...` URLs one artifact's web view may load, and as what.
/// Bound to exactly one artifact id, asset version and kind.
struct ArtifactResourcePolicy: Equatable {
    static let scheme = "richblock-local"
    static let host = "app"

    /// The shared bundles richblock extracts to `assets/<ver>/`.
    static let assetFiles: Set<String> = [
        "host.js", "host.css", "table-explorer.js",
        "vega.min.js", "vega-lite.min.js", "vega-embed.min.js", "vega-interpreter.min.js",
        "mermaid.min.js", "widget-host.js", "widget-host.css",
    ]

    /// Declarative kinds: only richblock's own bundles run.
    static let declarativeCSP = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
        + "img-src 'self' data:; font-src 'self' data:; connect-src 'self'; frame-src 'none'; "
        + "object-src 'none'; base-uri 'none'; form-action 'none'"

    /// Widgets run their own inline scripts, so they get no network at all: no fetch (even
    /// same-origin), frames, workers, media, `blob:` or eval.
    static let widgetCSP = "default-src 'none'; script-src 'self' 'unsafe-inline'; "
        + "style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; "
        + "media-src 'none'; connect-src 'none'; frame-src 'none'; child-src 'none'; "
        + "worker-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"

    static func csp(for kind: ArtifactMeta.Kind) -> String {
        kind == .widget ? widgetCSP : declarativeCSP
    }

    let id: String
    let version: String
    let kind: ArtifactMeta.Kind
    /// Sent on every response. Settable only so tests can prove the other layers hold
    /// without it.
    var csp: String

    init?(id: String, version: String, kind: ArtifactMeta.Kind) {
        guard ArtifactLink.isValidID(id), ArtifactLink.isValidVersion(version) else { return nil }
        self.id = id
        self.version = version
        self.kind = kind
        self.csp = Self.csp(for: kind)
    }

    var indexURL: URL {
        URL(string: "\(Self.scheme)://\(Self.host)/artifacts/\(id)/index.html")!
    }

    /// A resource the policy allows: its store path components and MIME type.
    struct Resource: Equatable {
        var components: [String]
        var mimeType: String
    }

    /// Nil for anything but this artifact's `index.html` / `data.json` and the known assets
    /// of this version. The raw path must be plain: no percent escapes, dot segments, empty
    /// segments, query, credentials or port.
    func resolve(_ url: URL) -> Resource? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme?.lowercased() == Self.scheme, c.host == Self.host,
              c.user == nil, c.password == nil, c.port == nil, c.query == nil
        else { return nil }
        let raw = c.percentEncodedPath
        guard raw.hasPrefix("/"), !raw.contains("%"), !raw.contains("\\") else { return nil }
        let parts = raw.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts.allSatisfy(ConfinedFile.isSafeComponent) else { return nil }

        switch (parts[0], parts[1], parts[2]) {
        case ("artifacts", id, "index.html"):
            return Resource(components: parts, mimeType: "text/html; charset=utf-8")
        case ("artifacts", id, "data.json"):
            return Resource(components: parts, mimeType: "application/json")
        case ("assets", version, let file) where Self.assetFiles.contains(file):
            guard let mime = Self.mimeType(file) else { return nil }
            return Resource(components: parts, mimeType: mime)
        default:
            return nil
        }
    }

    static func mimeType(_ file: String) -> String? {
        switch (file as NSString).pathExtension.lowercased() {
        case "html": "text/html; charset=utf-8"
        case "json": "application/json"
        case "js": "application/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "png": "image/png"
        case "svg": "image/svg+xml"
        default: nil
        }
    }

    func headers(mimeType: String, length: Int) -> [String: String] {
        [
            "Content-Type": mimeType,
            "Content-Length": String(length),
            "Content-Security-Policy": csp,
            "X-Content-Type-Options": "nosniff",
            "Cache-Control": "no-store",
            "Referrer-Policy": "no-referrer",
            "Cross-Origin-Resource-Policy": "same-origin",
        ]
    }
}

/// Serves one artifact's files from the store under its `ArtifactResourcePolicy`.
///
/// WebKit calls `start` and `stop` on the main thread. Reads happen on a background queue;
/// completion hops back to main and only touches a task still in `active`, so nothing is sent
/// to a task after `stop` (which raises an Objective-C exception) when a card is replaced or
/// its split closes mid-load.
final class ArtifactSchemeHandler: NSObject, WKURLSchemeHandler {
    static let maxBytes = 16 * 1024 * 1024

    let store: ArtifactStore
    let policy: ArtifactResourcePolicy
    private var active: Set<ObjectIdentifier> = []
    private let queue = DispatchQueue(label: "com.mitchellh.ghostty.artifact-files", qos: .userInitiated)

    init(store: ArtifactStore, policy: ArtifactResourcePolicy) {
        self.store = store
        self.policy = policy
    }

    /// Tasks started and neither finished nor stopped (tests).
    var activeTaskCount: Int { active.count }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        dispatchPrecondition(condition: .onQueue(.main))
        let key = ObjectIdentifier(task)
        active.insert(key)
        let url = task.request.url
        let resource = url.flatMap(policy.resolve)
        let root = store.root
        queue.async { [weak self] in
            let data = resource.flatMap { ConfinedFile.read(root: root, $0.components, maxBytes: Self.maxBytes) }
            DispatchQueue.main.async {
                guard let self, self.active.remove(key) != nil else { return }
                guard let url, let resource, let data,
                      let response = HTTPURLResponse(
                        url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                        headerFields: self.policy.headers(mimeType: resource.mimeType, length: data.count))
                else {
                    let code = resource == nil ? NSURLErrorNoPermissionsToReadFile : NSURLErrorFileDoesNotExist
                    task.didFailWithError(NSError(domain: NSURLErrorDomain, code: code))
                    return
                }
                task.didReceive(response)
                task.didReceive(data)
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        dispatchPrecondition(condition: .onQueue(.main))
        active.remove(ObjectIdentifier(task))
    }
}

/// Lets one web view load only its artifact's index page: every other navigation, new window
/// and download is refused.
final class ArtifactNavigationPolicy: NSObject, WKNavigationDelegate, WKUIDelegate {
    let indexURL: URL
    private var allowedInitial = false

    init(indexURL: URL) {
        self.indexURL = indexURL
    }

    /// Whether a main-frame navigation to `url` may proceed. True once, for the index page.
    func allowNavigation(to url: URL?, mainFrame: Bool) -> Bool {
        guard !allowedInitial, mainFrame, url?.absoluteString == indexURL.absoluteString else { return false }
        allowedInitial = true
        return true
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let ok = !navigationAction.shouldPerformDownload
            && allowNavigation(to: navigationAction.request.url, mainFrame: navigationAction.targetFrame?.isMainFrame == true)
        decisionHandler(ok ? .allow : .cancel)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        let ok = navigationResponse.isForMainFrame && navigationResponse.canShowMIMEType
            && navigationResponse.response.url?.absoluteString == indexURL.absoluteString
        decisionHandler(ok ? .allow : .cancel)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }
}
