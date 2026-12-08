import Testing
import Foundation
@testable import Ghostty

struct StagedBuildTests {
    static func manifest(id: String? = "abc123", revision: String = "1111111aaaa", dirty: Bool = false,
                         builtAt: String = "2026-12-08T12:00:00Z", swift: String = "release") -> StagedBuildManifest {
        StagedBuildManifest(artifactID: id, revision: revision, dirty: dirty, branch: "main", source: nil,
                            builtAt: builtAt, buildHost: "studio", swift: swift, summary: "a change")
    }

    static let utc = TimeZone(identifier: "UTC")!

    static func date(_ text: String) -> Date { StagedBuildRules.parseTimestamp(text, timeZone: utc)! }

    // MARK: Manifest parsing

    @Test func decodesCurrentManifest() throws {
        let json = """
        {"artifact_id":"4f1c","revision":"5acc26b7","dirty":false,"branch":"main","source":"/src",
         "built_at":"2026-12-08T16:00:02Z","build_host":"phillco@studio","swift":"release","summary":"fix tabs"}
        """
        let m = try #require(StagedBuildManifest.decode(Data(json.utf8)))
        #expect(m.artifactID == "4f1c")
        #expect(m.summary == "fix tabs")
        #expect(m.builtAtDate == Self.date("2026-12-08T16:00:02Z"))
    }

    @Test func decodesLegacyManifest() throws {
        let json = """
        {"revision":"5acc26b7","dirty":false,"branch":"main","source":"/src",
         "built_at":"2026-12-08T01:00:02","build_host":"phillco@studio","swift":"release"}
        """
        let m = try #require(StagedBuildManifest.decode(Data(json.utf8)))
        #expect(m.artifactID == nil)
        #expect(m.summary == nil)
        #expect(m.builtAtDate != nil)
    }

    @Test func rejectsGarbage() {
        #expect(StagedBuildManifest.decode(Data("{}".utf8)) == nil)
        #expect(StagedBuildManifest.decode(Data("not json".utf8)) == nil)
    }

    @Test func parsesUTCAndNaiveTimestamps() {
        let pacific = TimeZone(identifier: "America/Los_Angeles")!
        let zulu = StagedBuildRules.parseTimestamp("2026-12-08T20:00:00Z", timeZone: pacific)
        let naive = StagedBuildRules.parseTimestamp("2026-12-08T12:00:00", timeZone: pacific)
        let offset = StagedBuildRules.parseTimestamp("2026-12-08T12:00:00-08:00", timeZone: pacific)
        let fractional = StagedBuildRules.parseTimestamp("2026-12-08T12:00:00.123456", timeZone: pacific)
        #expect(zulu != nil)
        #expect(zulu == naive)
        #expect(zulu == offset)
        #expect(fractional.map { abs($0.timeIntervalSince(zulu!)) < 1 } == true)
        #expect(StagedBuildRules.parseTimestamp("") == nil)
        #expect(StagedBuildRules.parseTimestamp("yesterday") == nil)
    }

    @Test func parsesBuildNumber() {
        #expect(StagedBuildRules.parseBuildNumber("20261208120000") == Self.date("2026-12-08T12:00:00Z"))
        #expect(StagedBuildRules.parseBuildNumber("1") == nil)
        #expect(StagedBuildRules.parseBuildNumber("2026120812000a") == nil)
    }

    // MARK: Running identity

    @Test func runningIdentityFromInfoPlist() {
        let id = RunningBuildIdentity(infoDictionary: [
            "GhosttyPhilArtifactID": "abc", "GhosttyPhilBuiltAt": "2026-12-08T12:00:00Z",
            "GhosttyPhilSourceRevision": "1111111aaaa", "GhosttyPhilSourceDirty": false, "CFBundleVersion": "1",
        ])
        #expect(id.artifactID == "abc")
        #expect(id.builtAt == Self.date("2026-12-08T12:00:00Z"))
        #expect(id.revision == "1111111aaaa")
        #expect(id.dirty == false)
    }

    @Test func runningIdentityFallsBackToBuildNumber() {
        let id = RunningBuildIdentity(infoDictionary: ["CFBundleVersion": "20261208120000"])
        #expect(id.builtAt == Self.date("2026-12-08T12:00:00Z"))
        #expect(RunningBuildIdentity(infoDictionary: ["CFBundleVersion": "1"]).builtAt == nil)
        #expect(RunningBuildIdentity(infoDictionary: ["GhosttyPhilSourceDirty": "1"]).dirty == true)
    }

    // MARK: Eligibility

    @Test func differsByArtifactWhenBothKnown() {
        let running = RunningBuildIdentity(artifactID: "abc123", revision: "other")
        #expect(!StagedBuildRules.differs(Self.manifest(id: "abc123"), from: running))
        #expect(StagedBuildRules.differs(Self.manifest(id: "zzz"), from: running))
    }

    @Test func differsByRevisionDirtyOrTime() {
        let at = Self.date("2026-12-08T12:00:00Z")
        let same = RunningBuildIdentity(builtAt: at, revision: "1111111aaaa", dirty: false)
        #expect(!StagedBuildRules.differs(Self.manifest(id: nil), from: same))
        #expect(StagedBuildRules.differs(Self.manifest(id: nil, revision: "2222"), from: same))
        #expect(StagedBuildRules.differs(Self.manifest(id: nil, dirty: true), from: same))
        #expect(StagedBuildRules.differs(Self.manifest(id: nil, builtAt: "2026-12-08T13:00:00Z"), from: same))
        // Legacy running bundle: nothing stamped at all.
        #expect(StagedBuildRules.differs(Self.manifest(), from: RunningBuildIdentity()))
        // Same clean revision, no timestamps: the same code.
        let noTime = RunningBuildIdentity(revision: "1111111aaaa", dirty: false)
        #expect(!StagedBuildRules.differs(Self.manifest(id: nil), from: noTime))
    }

    @Test func offeredNeedsAppAndRelease() {
        let running = RunningBuildIdentity(artifactID: "old")
        #expect(StagedBuildRules.isOffered(Self.manifest(), appExists: true, running: running))
        #expect(!StagedBuildRules.isOffered(Self.manifest(), appExists: false, running: running))
        #expect(!StagedBuildRules.isOffered(Self.manifest(swift: "debug"), appExists: true, running: running))
        #expect(!StagedBuildRules.isOffered(Self.manifest(id: "old"), appExists: true, running: running))
    }

    @Test func idleEligibility() {
        let running = RunningBuildIdentity(artifactID: "old", builtAt: Self.date("2026-12-08T11:00:00Z"))
        #expect(StagedBuildRules.idleIneligibility(Self.manifest(), running: running, failed: []) == nil)
        #expect(StagedBuildRules.idleIneligibility(Self.manifest(dirty: true), running: running, failed: []) == .dirty)
        #expect(StagedBuildRules.idleIneligibility(Self.manifest(swift: "debug"), running: running, failed: []) == .notRelease)
        #expect(StagedBuildRules.idleIneligibility(Self.manifest(), running: running, failed: ["abc123"]) == .failedBefore)
        #expect(StagedBuildRules.idleIneligibility(Self.manifest(id: nil), running: running, failed: []) == .noArtifactID)
        #expect(StagedBuildRules.idleIneligibility(Self.manifest(builtAt: "2026-12-08T10:00:00Z"),
                                                   running: running, failed: []) == .notNewer(.older))
        #expect(StagedBuildRules.idleIneligibility(Self.manifest(), running: RunningBuildIdentity(artifactID: "old"),
                                                   failed: []) == .notNewer(.unknown))
    }

    @Test func failureKeys() {
        #expect(StagedBuildRules.failureKey(Self.manifest()) == "abc123")
        #expect(StagedBuildRules.failureKey(Self.manifest(id: nil)) == "1111111aaaa@2026-12-08T12:00:00Z")
    }

    @Test func watcherOnlyForProductionInstallPath() {
        let id = UpdateController.otaBundleIdentifier
        let path = "/Users/x/Applications/Ghostty Phil.app"
        #expect(StagedBuildRules.watcherIsActive(sparkleSupported: false, bundleIdentifier: id, bundlePath: path,
                                                 expectedPath: path, isTesting: false))
        #expect(!StagedBuildRules.watcherIsActive(sparkleSupported: true, bundleIdentifier: id, bundlePath: path,
                                                  expectedPath: path, isTesting: false))
        #expect(!StagedBuildRules.watcherIsActive(sparkleSupported: false, bundleIdentifier: id + ".debug",
                                                  bundlePath: path, expectedPath: path, isTesting: false))
        #expect(!StagedBuildRules.watcherIsActive(sparkleSupported: false, bundleIdentifier: id,
                                                  bundlePath: "/tmp/Ghostty Phil.app", expectedPath: path,
                                                  isTesting: false))
        #expect(!StagedBuildRules.watcherIsActive(sparkleSupported: false, bundleIdentifier: id, bundlePath: path,
                                                  expectedPath: path, isTesting: true))
    }

    // MARK: Controller

    @Test func installArguments() {
        let offer = StagedBuildOffer(manifest: Self.manifest(), age: .newer, idleIneligibility: nil)
        let result = URL(fileURLWithPath: "/r.json")
        #expect(StagedBuildController.arguments(offer: offer, idle: false, confirmFD: nil, requesterPID: 42,
                                                resultFile: result) ==
                ["install", "--from-app", "--expected-artifact-id", "abc123", "--requester-pid", "42",
                 "--result-file", "/r.json"])
        #expect(StagedBuildController.arguments(offer: offer, idle: true, confirmFD: 7, requesterPID: 42,
                                                resultFile: result) ==
                ["install", "--from-app", "--idle", "--expected-artifact-id", "abc123", "--confirm-fd", "7",
                 "--requester-pid", "42", "--result-file", "/r.json"])
        let legacy = StagedBuildOffer(manifest: Self.manifest(id: nil), age: .unknown, idleIneligibility: .noArtifactID)
        #expect(!StagedBuildController.arguments(offer: legacy, idle: false, confirmFD: nil, requesterPID: 1,
                                                 resultFile: result).contains("--expected-artifact-id"))
    }

    @Test func environmentScrubsAgentsAndAugmentsPath() {
        let home = URL(fileURLWithPath: "/Users/x")
        let env = StagedBuildController.environment(
            base: ["CLAUDECODE": "1", "CODEX_THREAD_ID": "t", "CODEX_SESSION_ID": "s", "HOME": "/Users/x",
                   "PATH": "/usr/bin:/bin:/opt/homebrew/bin"], home: home)
        #expect(env["CLAUDECODE"] == nil)
        #expect(env["CODEX_THREAD_ID"] == nil)
        #expect(env["CODEX_SESSION_ID"] == nil)
        #expect(env["HOME"] == "/Users/x")
        #expect(env["PATH"] == "/opt/homebrew/bin:/Users/x/.local/bin:/usr/bin:/bin")
        #expect(StagedBuildController.augmentedPath(home: home, existing: nil).hasPrefix("/opt/homebrew/bin:/Users/x/.local/bin:"))
    }

    @Test func outcomes() {
        typealias SBC = StagedBuildController
        #expect(SBC.outcome(exitStatus: 0, result: nil) == .succeeded)
        #expect(SBC.outcome(exitStatus: 4, result: nil) == .deferred)
        #expect(SBC.outcome(exitStatus: 10, result: nil) == .restaged)
        #expect(SBC.outcome(exitStatus: 1, result: nil) == .failed("exit 1"))
        let result = SBC.InstallResult(artifactID: "a", status: 2, reason: "signature", at: 1)
        #expect(SBC.outcome(exitStatus: 0, result: result) == .failed("signature"))
        #expect(SBC.outcome(exitStatus: 1, result: SBC.InstallResult(artifactID: "a", status: 10, reason: nil, at: 1)) == .restaged)
    }

    @Test func decodesInstallResult() throws {
        let json = #"{"artifact_id":"a","revision":"r","built_at":"x","status":4,"reason":"busy","at":1765.5}"#
        let r = try JSONDecoder().decode(StagedBuildController.InstallResult.self, from: Data(json.utf8))
        #expect(r == .init(artifactID: "a", status: 4, reason: "busy", at: 1765.5))
    }

    @MainActor
    @Test func watcherOffersDismissesAndReoffers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = StagedBuildController.Paths(stateDirectory: dir, home: dir)
        try FileManager.default.createDirectory(at: paths.app, withIntermediateDirectories: true)
        let running = RunningBuildIdentity(artifactID: "old", builtAt: Self.date("2026-12-08T11:00:00Z"))
        let controller = StagedBuildController(paths: paths, running: running, isActive: true)
        let model = UpdateViewModel()
        controller.viewModel = model

        func write(_ m: StagedBuildManifest) throws {
            let encoder = JSONEncoder()
            try encoder.encode(m).write(to: paths.manifest)
            controller.refresh(force: true)
        }

        controller.refresh(force: true)
        #expect(controller.state == .none)

        try write(Self.manifest(id: "one"))
        guard case .ready(let offer, false) = controller.state else {
            Issue.record("expected an offer, got \(controller.state)")
            return
        }
        #expect(offer.isIdleEligible)
        #expect(model.stagedState == controller.state)
        #expect(model.text == "Restart to Update")

        controller.dismiss()
        #expect(model.isHidden)
        try write(Self.manifest(id: "one"))
        #expect(controller.state == .ready(offer, dismissed: true))

        controller.undismiss()
        #expect(controller.state == .ready(offer, dismissed: false))

        controller.dismiss()
        try write(Self.manifest(id: "two"))
        guard case .ready(let second, false) = controller.state else {
            Issue.record("a different build should reappear")
            return
        }
        #expect(second.manifest.artifactID == "two")

        try "two\n".write(to: paths.failedList, atomically: true, encoding: .utf8)
        controller.refresh(force: true)
        #expect(controller.state.offer?.idleIneligibility == .failedBefore)

        try FileManager.default.removeItem(at: paths.app)
        controller.refresh()
        #expect(controller.state == .none)
    }

    @MainActor
    @Test func inactiveControllerNeverInstalls() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let controller = StagedBuildController(paths: .init(stateDirectory: dir, home: dir), isActive: false)
        controller.install(StagedBuildOffer(manifest: Self.manifest(), age: .newer, idleIneligibility: nil), idle: false)
        #expect(controller.state == .none)
    }
}
