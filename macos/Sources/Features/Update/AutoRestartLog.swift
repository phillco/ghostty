import Foundation

/// One line per automatic restart in `~/.local/share/ghostty-rebuild/auto-restarts.ndjson`.
/// An attempt is only pending (`pendingURL`) until the relaunched Ghostty finds itself
/// running the build it restarted into (`confirmPending`): an install that's deferred or
/// fails, or a quit that's vetoed, never reaches the log.
enum AutoRestartLog {
    struct Entry: Codable, Equatable {
        var at: Date
        /// `sparkle` (a downloaded OTA update) or `staged` (a `ghostty-rebuild` build).
        var source: String
        var fromVersion: String?
        var fromRevision: String?
        var fromArtifactID: String?
        /// Sparkle's target `CFBundleVersion`.
        var toVersion: String?
        var toRevision: String?
        /// The staged build's `artifact_id`.
        var toArtifactID: String?
        var inputIdleSeconds: Double
        var idleThresholdMinutes: Int
    }

    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/share/ghostty-rebuild")
    static let url = directory.appendingPathComponent("auto-restarts.ndjson")
    static let pendingURL = directory.appendingPathComponent("auto-restart-pending.json")
    /// A pending attempt older than this at launch belongs to some earlier quit.
    static let pendingLifetime: TimeInterval = 2 * 3600

    static func line(_ entry: Entry) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(entry) + Data("\n".utf8)
    }

    private static func decode(_ data: Data) -> Entry? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Entry.self, from: data)
    }

    static func append(_ entry: Entry, to url: URL = url) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try line(entry)
        guard let handle = try? FileHandle(forUpdating: url) else {
            return try data.write(to: url, options: .withoutOverwriting)
        }
        defer { try? handle.close() }
        // A torn last line (a crash mid-write) gets its own line, so it can't swallow this one.
        let end = try handle.seekToEnd()
        var torn = false
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            torn = try handle.read(upToCount: 1) != Data("\n".utf8)
            try handle.seekToEnd()
        }
        try handle.write(contentsOf: torn ? Data("\n".utf8) + data : data)
    }

    static func setPending(_ entry: Entry, at url: URL = pendingURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try line(entry).write(to: url, options: .atomic)
    }

    static func readPending(at url: URL = pendingURL) -> Entry? {
        (try? Data(contentsOf: url)).flatMap(decode)
    }

    static func clearPending(at url: URL = pendingURL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Whether this launch is the restart `entry` started: recent, and running its target
    /// (Sparkle by `CFBundleVersion`, a staged build by `artifact_id`).
    static func confirms(_ entry: Entry, now: Date, running: RunningBuildIdentity) -> Bool {
        let age = now.timeIntervalSince(entry.at)
        guard age >= 0, age < pendingLifetime else { return false }
        switch entry.source {
        case "sparkle":
            return entry.toVersion != nil && entry.toVersion == running.bundleVersion
        case "staged":
            return entry.toArtifactID != nil && entry.toArtifactID == running.artifactID
        default:
            return false
        }
    }

    /// At launch: logs the pending attempt if this launch completed it, and drops it either way.
    @discardableResult
    static func confirmPending(running: RunningBuildIdentity, now: Date = Date(),
                               pending: URL = pendingURL, log: URL = url) -> Entry? {
        guard let entry = readPending(at: pending) else { return nil }
        defer { clearPending(at: pending) }
        guard confirms(entry, now: now, running: running) else { return nil }
        // The app may have quit after appending the line and before removing its pending file.
        if last(in: log) != entry {
            do { try append(entry, to: log) } catch { return nil }
        }
        return entry
    }

    /// The newest readable line.
    static func last(in url: URL = url) -> Entry? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return data.split(separator: 0x0A).reversed().lazy.compactMap { decode(Data($0)) }.first
    }
}
