import Foundation

/// Where Ghostty Phil's source lives, and how build metadata maps onto it.
///
/// Fork commits don't exist upstream, so commit links must point at the fork.
enum GhosttyPhilSource {
    static let repositoryURL = URL(string: "https://github.com/phillco/ghostty")!

    static func commitURL(_ hash: String) -> URL {
        repositoryURL.appendingPathComponent("commit/\(hash)")
    }

    static func compareURL(from old: String, to new: String) -> URL {
        repositoryURL.appendingPathComponent("compare/\(old)...\(new)")
    }

    /// The first standalone git hash in `text`, if any.
    ///
    /// All-digit runs are rejected: build numbers such as `20261206183000` are
    /// timestamps, not abbreviated hashes.
    static func gitHash(in text: String) -> String? {
        let pattern = #"(?<![0-9A-Za-z])[0-9a-f]{7,40}(?![0-9A-Za-z])"#
        var searchRange = text.startIndex..<text.endIndex
        while let range = text.range(of: pattern, options: .regularExpression, range: searchRange) {
            let candidate = String(text[range])
            if candidate.contains(where: { $0.isLetter }) { return candidate }
            searchRange = range.upperBound..<text.endIndex
        }
        return nil
    }

    /// The running build's commit, if it can be linked.
    ///
    /// Release CI stamps `GhosttyCommit`; `ghostty-rebuild` stamps
    /// `GhosttyPhilSourceRevision` and leaves `GhosttyCommit` empty. A dirty
    /// snapshot's revision isn't the shipped source, so it isn't returned.
    static func currentCommit(infoDictionary: [String: Any]?) -> String? {
        if let commit = infoDictionary?["GhosttyCommit"] as? String,
           let hash = gitHash(in: commit), hash == commit {
            return hash
        }
        if infoDictionary?["GhosttyPhilSourceDirty"] as? Bool == true { return nil }
        if let revision = infoDictionary?["GhosttyPhilSourceRevision"] as? String,
           let hash = gitHash(in: revision), hash == revision {
            return hash
        }
        return nil
    }
}

/// Version and build lines for an update.
///
/// Fork builds share one marketing version (e.g. `1.4.1-dev`), so the build
/// number is what tells two updates apart.
struct UpdateVersionDisplay: Equatable {
    let version: String
    let build: String?

    init(displayVersion: String, build: String) {
        let version = displayVersion.trimmingCharacters(in: .whitespaces)
        let build = build.trimmingCharacters(in: .whitespaces)
        self.version = version.isEmpty ? build : version
        if build.isEmpty || build == self.version {
            self.build = nil
        } else {
            self.build = Self.formatBuild(build)
        }
    }

    /// `20261206183000` → `2026-12-06 18:30`; anything else is shown as-is.
    static func formatBuild(_ build: String) -> String {
        guard build.count == 14, build.allSatisfy(\.isASCII), build.allSatisfy(\.isNumber) else {
            return build
        }
        let digits = Array(build)
        func part(_ from: Int, _ to: Int) -> String { String(digits[from..<to]) }
        return "\(part(0, 4))-\(part(4, 6))-\(part(6, 8)) \(part(8, 10)):\(part(10, 12))"
    }
}
