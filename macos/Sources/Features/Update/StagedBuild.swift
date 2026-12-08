import Foundation

/// `ghostty-rebuild build` leaves `staged/build.json` beside `staged/Ghostty Phil.app`.
/// Legacy manifests lack `artifact_id` and `summary`, and stamp `built_at` as naive
/// local time; current ones use UTC with a trailing `Z`.
struct StagedBuildManifest: Codable, Equatable {
    var artifactID: String?
    var revision: String
    var dirty: Bool
    var branch: String?
    var source: String?
    var builtAt: String
    var buildHost: String?
    var swift: String
    var summary: String?

    enum CodingKeys: String, CodingKey {
        case artifactID = "artifact_id"
        case revision, dirty, branch, source
        case builtAt = "built_at"
        case buildHost = "build_host"
        case swift, summary
    }

    var builtAtDate: Date? { StagedBuildRules.parseTimestamp(builtAt) }
    var isRelease: Bool { swift == "release" }
    var shortRevision: String { String(revision.prefix(9)) }

    static func decode(_ data: Data) -> StagedBuildManifest? {
        try? JSONDecoder().decode(StagedBuildManifest.self, from: data)
    }
}

/// What the running bundle says about itself (`Info.plist`, stamped by `ghostty-rebuild`).
struct RunningBuildIdentity: Equatable {
    var artifactID: String?
    var builtAt: Date?
    var revision: String?
    var dirty: Bool?
    /// `CFBundleVersion`, which Sparkle compares against.
    var bundleVersion: String?

    init(artifactID: String? = nil, builtAt: Date? = nil, revision: String? = nil,
         dirty: Bool? = nil, bundleVersion: String? = nil) {
        self.artifactID = artifactID
        self.builtAt = builtAt
        self.revision = revision
        self.dirty = dirty
        self.bundleVersion = bundleVersion
    }

    init(infoDictionary info: [String: Any]?) {
        func string(_ key: String) -> String? {
            (info?[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        artifactID = string("GhosttyPhilArtifactID")
        revision = string("GhosttyPhilSourceRevision")
        bundleVersion = string("CFBundleVersion")
        if let flag = info?["GhosttyPhilSourceDirty"] as? Bool {
            dirty = flag
        } else if let text = string("GhosttyPhilSourceDirty") {
            dirty = ["1", "true", "yes"].contains(text.lowercased())
        }
        builtAt = string("GhosttyPhilBuiltAt").flatMap { StagedBuildRules.parseTimestamp($0) }
            ?? bundleVersion.flatMap(StagedBuildRules.parseBuildNumber)
    }

    static let current = RunningBuildIdentity(infoDictionary: Bundle.main.infoDictionary)
}

/// How a staged build compares with the running one.
enum StagedBuildAge: Equatable {
    case newer, older, unknown
}

/// Why a staged build can't be installed unattended. Manual installs still may.
enum StagedIdleIneligibility: Equatable {
    case dirty
    case notRelease
    case failedBefore
    case notNewer(StagedBuildAge)
    /// Legacy manifest without `artifact_id`: the installer can't pin it.
    case noArtifactID

    var label: String {
        switch self {
        case .dirty: return "dirty build"
        case .notRelease: return "not a Release build"
        case .failedBefore: return "its install failed before"
        case .notNewer(.older): return "older than running"
        case .notNewer: return "build age unknown"
        case .noArtifactID: return "build has no artifact ID"
        }
    }
}

/// Pure eligibility rules for staged builds.
enum StagedBuildRules {
    /// UTC (`Z` or offset) ISO-8601, or a naive timestamp read as local time.
    static func parseTimestamp(_ text: String, timeZone: TimeZone = .current) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let zoned = ISO8601DateFormatter()
        zoned.formatOptions = [.withInternetDateTime]
        if let date = zoned.date(from: trimmed) { return date }
        zoned.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = zoned.date(from: trimmed) { return date }

        let naive = DateFormatter()
        naive.locale = Locale(identifier: "en_US_POSIX")
        naive.timeZone = timeZone
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss",
                       "yyyy-MM-dd HH:mm:ss"] {
            naive.dateFormat = format
            if let date = naive.date(from: trimmed) { return date }
        }
        return nil
    }

    /// A 14-digit UTC `CFBundleVersion` (`20261206183000`).
    static func parseBuildNumber(_ text: String) -> Date? {
        guard text.count == 14, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.date(from: text)
    }

    /// True when the staged build isn't the one running.
    static func differs(_ staged: StagedBuildManifest, from running: RunningBuildIdentity) -> Bool {
        if let stagedID = staged.artifactID, let runningID = running.artifactID {
            return stagedID != runningID
        }
        if let revision = running.revision, revision != staged.revision { return true }
        if let dirty = running.dirty, dirty != staged.dirty { return true }
        if running.revision == nil { return true }
        guard let stagedAt = staged.builtAtDate, let runningAt = running.builtAt else {
            // Same revision and dirtiness, and no timestamps to tell them apart: a dirty
            // build may still differ, a clean one is the same code.
            return staged.dirty
        }
        return abs(stagedAt.timeIntervalSince(runningAt)) >= 1
    }

    static func age(_ staged: StagedBuildManifest, running: RunningBuildIdentity) -> StagedBuildAge {
        guard let stagedAt = staged.builtAtDate, let runningAt = running.builtAt else { return .unknown }
        if stagedAt > runningAt { return .newer }
        if stagedAt < runningAt { return .older }
        return .unknown
    }

    /// Offered for a click: the staged app exists, is a Release build, and isn't running.
    static func isOffered(_ staged: StagedBuildManifest, appExists: Bool, running: RunningBuildIdentity) -> Bool {
        appExists && staged.isRelease && differs(staged, from: running)
    }

    /// Recorded in `failed-staged-installs` when an install fails.
    static func failureKey(_ staged: StagedBuildManifest) -> String {
        staged.artifactID ?? "\(staged.revision)@\(staged.builtAt)"
    }

    /// Nil when the build may install unattended.
    static func idleIneligibility(_ staged: StagedBuildManifest, running: RunningBuildIdentity,
                                  failed: Set<String>) -> StagedIdleIneligibility? {
        if !staged.isRelease { return .notRelease }
        if staged.dirty { return .dirty }
        if staged.artifactID == nil { return .noArtifactID }
        if failed.contains(failureKey(staged)) { return .failedBefore }
        let age = age(staged, running: running)
        return age == .newer ? nil : .notNewer(age)
    }

    /// Only the production app at its install path watches staged builds: Test and Debug
    /// bundles, other copies, OTA installs (Sparkle owns those) and unit tests never do.
    static func watcherIsActive(sparkleSupported: Bool, bundleIdentifier: String?, bundlePath: String,
                                expectedPath: String, isTesting: Bool) -> Bool {
        guard !isTesting, !sparkleSupported,
              bundleIdentifier == UpdateController.otaBundleIdentifier else { return false }
        let normalize = { (path: String) in
            URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        }
        return normalize(bundlePath) == normalize(expectedPath)
    }

    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }
}

/// A staged build ready to offer, with what the popover and idle restarter need.
struct StagedBuildOffer: Equatable {
    var manifest: StagedBuildManifest
    var age: StagedBuildAge
    /// Nil when it may install unattended.
    var idleIneligibility: StagedIdleIneligibility?

    var key: String { StagedBuildRules.failureKey(manifest) }
    var isIdleEligible: Bool { idleIneligibility == nil }
}

/// The local staged-build channel's state, an input to `UpdateViewModel`.
enum StagedBuildState: Equatable {
    case none
    case ready(StagedBuildOffer, dismissed: Bool)
    case installing(StagedBuildOffer, idle: Bool)
    case failed(StagedBuildOffer, reason: String)

    var offer: StagedBuildOffer? {
        switch self {
        case .none: return nil
        case .ready(let offer, _), .installing(let offer, _), .failed(let offer, _): return offer
        }
    }

    var isHidden: Bool {
        switch self {
        case .none: return true
        case .ready(_, let dismissed): return dismissed
        case .installing, .failed: return false
        }
    }

    var isInstalling: Bool {
        if case .installing = self { return true }
        return false
    }
}

/// The popover's actions on a staged build, wired by `StagedBuildController`.
struct StagedBuildActions {
    var install: () -> Void
    var dismiss: () -> Void
    var viewLog: () -> Void
}
