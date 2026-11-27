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

    mutating func didRestoreAppKitTab(_ surfaces: Set<String>) {
        restoredSurfaces.formUnion(surfaces)
    }

    // ghostty-resume-mark writes one working-directory and Fish command pair per surface.
    private func hasResumeMarker(_ surface: String) -> Bool {
        guard let id = UUID(uuidString: surface) else { return false }
        let marker = resumeDirectory.appendingPathComponent(id.uuidString).resolvingSymlinksInPath()
        guard (try? marker.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let contents = try? String(contentsOf: marker, encoding: .utf8) else { return false }
        let line = contents.prefix { !$0.isNewline }
        let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        return fields.count == 2 && !fields[0].isEmpty && !fields[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
