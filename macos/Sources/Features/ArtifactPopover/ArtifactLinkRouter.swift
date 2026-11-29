import AppKit
import OSLog

/// Routes `ghostty-phil://artifact/<id>` links (`ArtifactLink`).
@MainActor
enum ArtifactLinkRouter {
    static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.mitchellh.ghostty", category: "artifact")

    /// What a click should do; separated from `handleClick` for tests.
    enum Decision: Equatable {
        case notOurs
        case drop
        case open(id: String)
    }

    static func decide(_ url: String, isOSC8: Bool, hasView: Bool, schemes: Set<String>) -> Decision {
        switch ArtifactLink.classify(url, schemes: schemes) {
        case .notOurs: return .notOurs
        case .rejected: return .drop
        case .open(let id): return isOSC8 && hasView ? .open(id: id) : .drop
        }
    }

    /// A link opened from a surface. False when `url` isn't an artifact link. Called under
    /// the core's link dispatch, so the card opens on a later main-loop turn.
    static func handleClick(_ url: String, isOSC8: Bool, view: Ghostty.SurfaceView?) -> Bool {
        switch decide(url, isOSC8: isOSC8, hasView: view != nil, schemes: FocusLink.schemes) {
        case .notOurs:
            return false
        case .drop:
            logger.info("ignored artifact link (malformed, other build, or not an OSC 8 click)")
            if let view, isOSC8 {
                DispatchQueue.main.async { CopyToast.show("Invalid artifact link", over: view) }
            }
            return true
        case .open(let id):
            guard let view else { return true }
            DispatchQueue.main.async { [weak view] in view?.artifactCard.open(id: id) }
            return true
        }
    }

    /// A Launch Services open: artifact links are always claimed and dropped.
    static func handleExternal(_ url: String) -> Bool {
        guard ArtifactLink.classify(url, schemes: FocusLink.schemes) != .notOurs else { return false }
        logger.info("ignored external artifact link")
        return true
    }
}
