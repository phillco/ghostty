import Foundation

/// Shared launch-time policy for AppKit and snapshot restoration.
struct WindowRestorePolicy {
    /// The complete tab layouts from a confirmed quit, when available.
    let allowedTabs: Set<Set<String>>?
    let closedSurfaces: Set<String>
    /// Nil when plain shell tabs should also restore.
    let pinnedSurfaces: Set<String>?
    let resumeDirectory: URL

    private var restoredSurfaces: Set<String> = []
    private(set) var skippedUnmarkedTab = false

    init(allowedTabs: Set<Set<String>>?, closedSurfaces: Set<String>,
         pinnedSurfaces: Set<String>?, resumeDirectory: URL) {
        self.allowedTabs = allowedTabs
        self.closedSurfaces = closedSurfaces
        self.pinnedSurfaces = pinnedSurfaces
        self.resumeDirectory = resumeDirectory
    }

    mutating func allowsTab(_ surfaces: Set<String>, fromAppKit: Bool) -> Bool {
        guard !surfaces.isEmpty, closedSurfaces.isDisjoint(with: surfaces) else { return false }
        if fromAppKit {
            guard allowedTabs?.contains(surfaces) != false,
                  restoredSurfaces.isDisjoint(with: surfaces) else { return false }
        }
        guard let pinnedSurfaces else { return true }
        if !pinnedSurfaces.isDisjoint(with: surfaces) || surfaces.contains(where: hasResumeMarker) { return true }
        skippedUnmarkedTab = true
        return false
    }

    mutating func didRestoreTab(_ surfaces: Set<String>) {
        restoredSurfaces.formUnion(surfaces)
    }

    /// Any agent's resume marker keeps the tab, whether or not `ag` can resume it natively.
    private func hasResumeMarker(_ surface: String) -> Bool {
        guard let id = UUID(uuidString: surface) else { return false }
        return SurfaceResumeRecord.load(id, in: resumeDirectory) != nil
    }
}
