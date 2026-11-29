import AppKit
import Combine
import Foundation
import WebKit

extension Notification.Name {
    /// Posted with the `Ghostty.SurfaceView` whose artifact card took keyboard focus, so its
    /// window treats that split as focused (no unfocused-split dimming, actions target it).
    static let ghosttyArtifactCardDidFocus = Notification.Name("com.mitchellh.ghostty.artifactCardDidFocus")
}

/// The one artifact card of a split. Owned by its `Ghostty.SurfaceView`, not by SwiftUI, so
/// split tree changes that rebuild `SurfaceWrapper` keep the card and its web view; closing
/// the split or releasing the view tears it down.
@MainActor
final class ArtifactCardController: ObservableObject {
    /// A card on screen.
    struct Presented {
        let meta: ArtifactMeta
        let store: ArtifactStore
        let webView: ArtifactWebView
        let handler: ArtifactSchemeHandler
        let navigation: ArtifactNavigationPolicy
    }

    @Published private(set) var presented: Presented?
    /// Nil while docked at the default spot; set once the card is moved or resized.
    @Published var layout: ArtifactCardLayout?

    private weak var surfaceView: Ghostty.SurfaceView?
    /// Bumped per open request (and on close) so a slow `meta.json` read can't present a
    /// card for a request that was superseded.
    private var generation = 0
    /// The id of the open request still loading, if any.
    private var pendingID: String?
    private let ioQueue = DispatchQueue(label: "com.mitchellh.ghostty.artifact-meta", qos: .userInitiated)

    init(surfaceView: Ghostty.SurfaceView) {
        self.surfaceView = surfaceView
    }

    deinit {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { presented.map(Self.tearDown) }
    }

    // MARK: Opening

    /// Handles a click on `ghostty-phil://artifact/<id>` in this split: toggles the card if it
    /// shows `id` (or is still opening it), else loads `meta.json` off main and replaces the card.
    func open(id: String, store: ArtifactStore = .default()) {
        if pendingID == id {
            generation += 1
            pendingID = nil
            return
        }
        if presented?.meta.id == id {
            close()
            return
        }
        generation += 1
        pendingID = id
        let mine = generation
        ioQueue.async { [weak self] in
            let meta = store.meta(id: id)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, mine == self.generation else { return }
                    guard let view = self.surfaceView, view.window != nil else {
                        self.pendingID = nil
                        return
                    }
                    guard let meta,
                          let policy = ArtifactResourcePolicy(id: meta.id, version: meta.version, kind: meta.kind)
                    else {
                        self.pendingID = nil
                        CopyToast.show("Artifact expired", over: view)
                        return
                    }
                    // Rules first, so the old card stays up until the new one can replace it.
                    ArtifactContentRules.load { [weak self] rules in
                        guard let self, mine == self.generation else { return }
                        self.pendingID = nil
                        guard let view = self.surfaceView, view.window != nil else { return }
                        self.present(meta: meta, store: store, policy: policy, rules: rules, over: view)
                    }
                }
            }
        }
    }

    private func present(
        meta: ArtifactMeta, store: ArtifactStore, policy: ArtifactResourcePolicy,
        rules: WKContentRuleList?, over view: NSView
    ) {
        let handler = ArtifactSchemeHandler(store: store, policy: policy)
        guard let config = ArtifactSandbox.configuration(handler: handler, rules: rules) else {
            CopyToast.show("Widget blocked: sandbox unavailable", over: view)
            return
        }
        if let old = presented {
            let refocus = ownsFirstResponder(old.webView)
            Self.tearDown(old)
            if refocus { restoreSurfaceFocus() }
        }

        let navigation = ArtifactNavigationPolicy(indexURL: policy.indexURL)
        let webView = ArtifactWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = navigation
        webView.uiDelegate = navigation
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        webView.underPageBackgroundColor = NSColor(calibratedWhite: 0.11, alpha: 1)
        webView.onFocusChange = { [weak self] focused in self?.webViewFocusChanged(focused) }
        webView.onEscape = { [weak self] in self?.close() }
        webView.load(URLRequest(url: policy.indexURL))

        layout = nil
        presented = Presented(meta: meta, store: store, webView: webView, handler: handler, navigation: navigation)
    }

    // MARK: Closing

    /// Closes the card. Keyboard focus returns to the terminal only if the card had it and
    /// the split is still in the key window.
    func close() {
        generation += 1
        pendingID = nil
        guard let p = presented else { return }
        let refocus = ownsFirstResponder(p.webView)
        presented = nil
        Self.tearDown(p)
        surfaceView?.artifactFocused = false
        if refocus { restoreSurfaceFocus() }
    }

    private static func tearDown(_ p: Presented) {
        let web = p.webView
        web.stopLoading()
        web.relinquishFocus()
        web.onFocusChange = nil
        web.onEscape = nil
        web.isHidden = true
        // Scripts run in order: once this one answers, the selection is gone. The navigation
        // policy stays installed (and retained by the closure) until the view is removed.
        let navigation = p.navigation
        web.evaluateJavaScript("0") { _, _ in
            web.stopLoading()
            web.removeFromSuperview()
            web.navigationDelegate = nil
            web.uiDelegate = nil
            withExtendedLifetime(navigation) {}
        }
    }

    private func ownsFirstResponder(_ webView: NSView) -> Bool {
        guard let responder = webView.window?.firstResponder as? NSView else { return false }
        return responder === webView || responder.isDescendant(of: webView)
    }

    private func restoreSurfaceFocus() {
        guard let view = surfaceView, let window = view.window, window.isKeyWindow else { return }
        window.makeFirstResponder(view)
    }

    // MARK: Header actions

    func copySource() {
        guard let p = presented else { return }
        let id = p.meta.id, store = p.store
        ioQueue.async { [weak self] in
            let source = store.source(id: id)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let view = self.surfaceView, view.window != nil else { return }
                    guard let source else {
                        CopyToast.show("Artifact expired", over: view)
                        return
                    }
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(source, forType: .string)
                    CopyToast.show("Copied", over: view)
                }
            }
        }
    }

    /// A click on the card's chrome: move keyboard focus into the web view.
    func focusCard() {
        guard let p = presented, let window = p.webView.window else { return }
        p.webView.allowFocus { window.makeFirstResponder(p.webView) }
    }

    private func webViewFocusChanged(_ focused: Bool) {
        guard let view = surfaceView else { return }
        view.artifactFocused = focused
        if focused {
            NotificationCenter.default.post(name: .ghosttyArtifactCardDidFocus, object: view)
        }
    }
}

/// The card's web view. Takes keyboard focus only from a click inside it (or the card's
/// chrome), so page scripts can't pull focus from the terminal, and closes the card on Esc.
final class ArtifactWebView: WKWebView {
    var onFocusChange: ((Bool) -> Void)?
    var onEscape: (() -> Void)?
    private var focusAllowed = false

    override var acceptsFirstResponder: Bool {
        focusAllowed || isClickInside(NSApp.currentEvent) ? super.acceptsFirstResponder : false
    }

    override func becomeFirstResponder() -> Bool {
        guard focusAllowed || isClickInside(NSApp.currentEvent) else { return false }
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }

    /// Ghostty's Edit › Copy has no ⌘C (the surface handles it as a binding), so map ⌘C and
    /// ⌘A to the standard actions while the card has focus.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, let responder = window?.firstResponder as? NSView,
           responder === self || responder.isDescendant(of: self),
           event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    /// Gives up keyboard focus (if held) and clears the page selection and input context,
    /// so no selection UI is left once the view leaves its window.
    func relinquishFocus() {
        inputContext?.discardMarkedText()
        if let window, let responder = window.firstResponder as? NSView,
           responder === self || responder.isDescendant(of: self) {
            window.makeFirstResponder(nil)
        }
        inputContext?.deactivate()
        evaluateJavaScript("getSelection().removeAllRanges()", completionHandler: nil)
    }

    func allowFocus(_ body: () -> Void) {
        focusAllowed = true
        defer { focusAllowed = false }
        body()
    }

    private func isClickInside(_ event: NSEvent?) -> Bool {
        guard let event, let window, event.window === window else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return bounds.contains(convert(event.locationInWindow, from: nil))
        default:
            return false
        }
    }
}
