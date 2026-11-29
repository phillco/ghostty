import AppKit
import WebKit

/// The content rule list every artifact web view runs under: block every load except
/// `richblock-local://app/...`, which the scheme handler then confines to one artifact.
/// WebKit enforces it in the network layer, so it holds even if a page's CSP doesn't.
///
/// Compiled once per process and policy version, then shared. Widgets run their own
/// scripts and never load without it (fail closed); declarative kinds only run richblock's
/// bundles, so they still open (under CSP alone) if compilation fails.
@MainActor
enum ArtifactContentRules {
    /// Bump with any change to `json`.
    static let identifier = "com.mitchellh.ghostty.artifact-zero-egress.v1"

    static let json = """
    [
      {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^richblock-local://app/"},"action":{"type":"ignore-previous-rules"}}
    ]
    """

    private static var compiled: WKContentRuleList?
    private static var waiting: [(WKContentRuleList?) -> Void]?

    /// Calls `completion` on main with the compiled list, or nil if it failed to compile
    /// (the next call retries).
    static func load(_ completion: @escaping (WKContentRuleList?) -> Void) {
        if let compiled { return completion(compiled) }
        if waiting != nil {
            waiting?.append(completion)
            return
        }
        waiting = [completion]
        guard let store = WKContentRuleListStore.default() else { return finish(nil) }
        store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if list == nil {
                        Ghostty.logger.warning("artifact content rules failed to compile: \(String(describing: error))")
                    }
                    finish(list)
                }
            }
        }
    }

    private static func finish(_ list: WKContentRuleList?) {
        compiled = list
        let callbacks = waiting ?? []
        waiting = nil
        callbacks.forEach { $0(list) }
    }
}

/// Builds one artifact's web view configuration.
enum ArtifactSandbox {
    /// WebRTC's ICE gathering sends STUN over UDP outside the loader, so neither the rule
    /// list nor CSP sees it. Remove the constructors before any page script runs.
    static let disableWebRTC = """
    for (const k of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel',
                     'RTCSessionDescription', 'RTCIceCandidate', 'RTCRtpTransceiver']) {
      try { delete window[k]; } catch (e) {}
    }
    """

    /// A fresh, ephemeral configuration serving only `handler`'s artifact, with `rules`
    /// installed before any web view exists. Nil for a widget without rules: it must not load.
    @MainActor
    static func configuration(handler: ArtifactSchemeHandler, rules: WKContentRuleList?) -> WKWebViewConfiguration? {
        if rules == nil, handler.policy.kind == .widget { return nil }
        let config = WKWebViewConfiguration()
        if let rules { config.userContentController.add(rules) }
        config.userContentController.addUserScript(WKUserScript(
            source: disableWebRTC, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(handler, forURLScheme: ArtifactResourcePolicy.scheme)
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = false
        config.preferences.isFraudulentWebsiteWarningEnabled = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.suppressesIncrementalRendering = true
        if #available(macOS 15.0, *) {
            // No Writing Tools affordance: it outlives the card when a split closes.
            config.writingToolsBehavior = .none
        }
        return config
    }
}
