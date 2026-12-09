import Testing
import Foundation
import AppKit
import Sparkle
@testable import Ghostty

struct IdleRestartTests {
    static let offer = StagedBuildOffer(manifest: StagedBuildTests.manifest(), age: .newer, idleIneligibility: nil)
    static let dirtyOffer = StagedBuildOffer(manifest: StagedBuildTests.manifest(dirty: true), age: .older,
                                             idleIneligibility: .dirty)

    static func armed(dismissed: Bool = false) -> UpdateState {
        .installing(.init(appcastItem: .empty(), retryTerminatingApplication: {}, isDismissed: dismissed))
    }

    // MARK: Combiner

    @Test func combinerPrefersVisibleSparkle() {
        #expect(UpdateViewModel.present(sparkle: .idle, staged: .none) == .hidden)
        #expect(UpdateViewModel.present(sparkle: Self.armed(), staged: .none) == .sparkle(Self.armed()))
        let checking = UpdateState.checking(.init(cancel: {}))
        #expect(UpdateViewModel.present(sparkle: checking, staged: .ready(Self.offer, dismissed: false)) ==
                .sparkle(checking))
    }

    @Test func combinerShowsStagedWhenSparkleIdle() {
        let ready = StagedBuildState.ready(Self.offer, dismissed: false)
        #expect(UpdateViewModel.present(sparkle: .idle, staged: ready) == .staged(ready))
        #expect(UpdateViewModel.present(sparkle: .idle, staged: .ready(Self.offer, dismissed: true)) == .hidden)
    }

    @Test func dismissedArmedSparkleSuppressesStagedOffer() {
        let ready = StagedBuildState.ready(Self.offer, dismissed: false)
        #expect(UpdateViewModel.present(sparkle: Self.armed(dismissed: true), staged: ready) == .hidden)
        let model = UpdateViewModel()
        model.sparkleState = Self.armed(dismissed: true)
        model.stagedState = ready
        #expect(model.sparkleArmed)
        #expect(model.stagedOffer == nil)
    }

    @Test func stagedInstallOrFailureShowsFirst() {
        let installing = StagedBuildState.installing(Self.offer, idle: false)
        let failed = StagedBuildState.failed(Self.offer, reason: "x")
        let checking = UpdateState.checking(.init(cancel: {}))
        #expect(UpdateViewModel.present(sparkle: checking, staged: installing) == .staged(installing))
        #expect(UpdateViewModel.present(sparkle: .idle, staged: failed) == .staged(failed))
    }

    @Test func sparkleCallbacksCannotClobberStagedState() {
        let model = UpdateViewModel()
        model.stagedState = .ready(Self.offer, dismissed: false)
        model.sparkleState = .checking(.init(cancel: {}))
        model.sparkleState = .idle
        #expect(model.stagedState == .ready(Self.offer, dismissed: false))
        #expect(model.text == "Restart to Update")
    }

    @Test func stagedPillTexts() {
        let model = UpdateViewModel()
        model.stagedState = .ready(Self.offer, dismissed: false)
        #expect(model.text == "Restart to Update")
        #expect(model.iconName == "power.circle")
        model.stagedState = .installing(Self.offer, idle: false)
        #expect(model.text == "Installing…")
        model.stagedState = .failed(Self.offer, reason: "boom")
        #expect(model.text == "Install Failed")
        #expect(model.description.contains("boom"))
        model.stagedState = .none
        #expect(model.isHidden)
        #expect(model.text == "")
    }

    // MARK: Candidates

    @Test func candidateSparkleFirst() {
        let ready = StagedBuildState.ready(Self.offer, dismissed: false)
        if case .sparkle = IdleRestart.candidate(sparkle: Self.armed(), staged: ready) {} else {
            Issue.record("Sparkle should win")
        }
        // Dismissed (Later) still installs: Sparkle applies it on any quit.
        if case .sparkle = IdleRestart.candidate(sparkle: Self.armed(dismissed: true), staged: .none) {} else {
            Issue.record("dismissed armed update is still a candidate")
        }
    }

    @Test func candidateNoneWhileSparkleInstallsManually() {
        let manual = UpdateState.installing(.init(appcastItem: nil, retryTerminatingApplication: {}))
        #expect(IdleRestart.candidate(sparkle: manual, staged: .ready(Self.offer, dismissed: false)) == nil)
    }

    @Test func candidateStagedOnlyWhenEligible() {
        #expect(IdleRestart.candidate(sparkle: .idle, staged: .ready(Self.offer, dismissed: false)) ==
                .staged(Self.offer))
        // Later hides the pill but the idle restart still applies.
        #expect(IdleRestart.candidate(sparkle: .idle, staged: .ready(Self.offer, dismissed: true)) ==
                .staged(Self.offer))
        #expect(IdleRestart.candidate(sparkle: .idle, staged: .ready(Self.dirtyOffer, dismissed: false)) == nil)
        #expect(IdleRestart.candidate(sparkle: .idle, staged: .installing(Self.offer, idle: true)) == nil)
        #expect(IdleRestart.candidate(sparkle: .idle, staged: .failed(Self.offer, reason: "")) == nil)
    }

    // MARK: Conditions

    static func conditions(enabled: Bool = true, idle: TimeInterval = 700, ui: String? = nil,
                           blockers: [IdleRestartTabGuard.Blocker] = [], conflict: String? = nil) -> IdleRestart.Conditions {
        .init(enabled: enabled, idleMinutes: 10, inputIdle: idle, uiBusy: ui, blockers: blockers,
              installerConflict: conflict)
    }

    @Test func vetoes() {
        #expect(Self.conditions().vetoReason == nil)
        #expect(Self.conditions(enabled: false).vetoReason == "disabled")
        #expect(Self.conditions(idle: 599).vetoReason == "active")
        #expect(Self.conditions(idle: 600).vetoReason == nil)
        #expect(Self.conditions(ui: "sheet").vetoReason == "sheet")
        #expect(Self.conditions(blockers: [.init("ssh")]).vetoReason == "tabs")
        #expect(Self.conditions(conflict: "OTA update armed").vetoReason == "OTA update armed")
    }

    // MARK: Gate

    @MainActor
    @Test func gateResamplesAfterTheTabScan() {
        // Input arrived during the scan.
        var committed = false
        let active = IdleRestart.gate(Self.conditions(), resample: { (2, nil) }, stillCurrent: { nil },
                                      saveSnapshot: { true }, revertSnapshot: {},
                                      commit: { committed = true; return true })
        #expect(active == .veto("active", Self.conditions(idle: 2)))
        // A sheet opened during the scan.
        let sheet = IdleRestart.gate(Self.conditions(), resample: { (700, "sheet") }, stillCurrent: { nil },
                                     saveSnapshot: { true }, revertSnapshot: {},
                                     commit: { committed = true; return true })
        #expect(sheet == .veto("sheet", Self.conditions(ui: "sheet")))
        #expect(!committed)
    }

    @MainActor
    @Test func gateVetoesWithoutResamplingOrCommitting() {
        var resampled = false
        var committed = false
        let tabs = IdleRestart.gate(Self.conditions(blockers: [.init("fish (input)")]),
                                    resample: { resampled = true; return (700, nil) },
                                    stillCurrent: { nil }, saveSnapshot: { true }, revertSnapshot: {},
                                    commit: { committed = true; return true })
        #expect(tabs == .veto("tabs", Self.conditions(blockers: [.init("fish (input)")])))
        #expect(!resampled && !committed)
        let gone = IdleRestart.gate(Self.conditions(), resample: { (700, nil) }, stillCurrent: { "staged build changed" },
                                    saveSnapshot: { true }, revertSnapshot: {},
                                    commit: { committed = true; return true })
        #expect(gone == .veto("staged build changed", Self.conditions()))
        #expect(!committed)
    }

    @MainActor
    @Test func gateVetoesWhenTheInstallerCantBeTold() {
        #expect(IdleRestart.gate(Self.conditions(), resample: { (700, nil) }, stillCurrent: { nil },
                                 saveSnapshot: { true }, revertSnapshot: {},
                                 commit: { false }) == .veto("installer gone", Self.conditions()))
        #expect(IdleRestart.gate(Self.conditions(), resample: { (800, nil) }, stillCurrent: { nil },
                                 saveSnapshot: { true }, revertSnapshot: {},
                                 commit: { true }) == .commit(Self.conditions(idle: 800)))
    }

    @MainActor
    @Test func gateVetoesBeforeCommittingWhenTheSnapshotFails() {
        var committed = false
        var reverted = false
        let decision = IdleRestart.gate(Self.conditions(), resample: { (700, nil) }, stillCurrent: { nil },
                                        saveSnapshot: { false }, revertSnapshot: { reverted = true },
                                        commit: { committed = true; return true })
        #expect(decision == .veto("window snapshot failed", Self.conditions()))
        #expect(!committed && !reverted)
    }

    @MainActor
    @Test func gateRevertsTheSnapshotWhenCommitFails() {
        var steps: [String] = []
        let decision = IdleRestart.gate(Self.conditions(), resample: { (700, nil) }, stillCurrent: { nil },
                                        saveSnapshot: { steps.append("save"); return true },
                                        revertSnapshot: { steps.append("revert") },
                                        commit: { steps.append("commit"); return false })
        #expect(decision == .veto("installer gone", Self.conditions()))
        #expect(steps == ["save", "commit", "revert"])
    }

    @MainActor
    @Test func gateResamplesAfterTheSnapshotWrite() {
        var steps: [String] = []
        var samples = [(700.0, nil as String?), (1.0, nil as String?)]
        let decision = IdleRestart.gate(Self.conditions(),
                                        resample: { steps.append("sample"); return samples.removeFirst() },
                                        stillCurrent: { nil },
                                        saveSnapshot: { steps.append("save"); return true },
                                        revertSnapshot: { steps.append("revert") },
                                        commit: { steps.append("commit"); return true })
        #expect(decision == .veto("active", Self.conditions(idle: 1)))
        #expect(steps == ["sample", "save", "sample", "revert"])
    }

    @MainActor
    @Test func gateSavesTheSnapshotBeforeCommitting() {
        var steps: [String] = []
        let decision = IdleRestart.gate(Self.conditions(), resample: { (700, nil) }, stillCurrent: { nil },
                                        saveSnapshot: { steps.append("save"); return true },
                                        revertSnapshot: { steps.append("revert") },
                                        commit: { steps.append("commit"); return true })
        #expect(decision == .commit(Self.conditions()))
        #expect(steps == ["save", "commit"])
    }

    /// A snapshot that isn't running, or can't be written, can't back an idle quit; one
    /// that saved keeps running (cleanQuit back to false) if the quit is called off.
    @MainActor
    @Test func windowSnapshotIdleQuitSave() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("window-snapshot.json")

        #expect(WindowSnapshot(url: url, enabled: true).saveForIdleQuit(windowSaveState: "never"))
        #expect(WindowSnapshot(url: url, enabled: false).saveForIdleQuit(windowSaveState: "always"))
        // Enabled but never started: nothing to restore from.
        #expect(!WindowSnapshot(url: url, enabled: true).saveForIdleQuit(windowSaveState: "always"))

        // The snapshot's directory is a file: the write fails.
        let blocker = dir.appendingPathComponent("blocked")
        try Data().write(to: blocker)
        let broken = WindowSnapshot(url: blocker.appendingPathComponent("window-snapshot.json"), enabled: true)
        broken.startTimer()
        defer { broken.stop() }
        #expect(!broken.saveForIdleQuit(windowSaveState: "default"))

        let snapshot = WindowSnapshot(url: url, enabled: true)
        snapshot.startTimer()
        defer { snapshot.stop() }
        #expect(snapshot.saveForIdleQuit(windowSaveState: "default"))
        #expect(try Self.cleanQuit(url) == true)
        #expect(!snapshot.isQuitting)
        snapshot.revertIdleQuitSave()
        #expect(try Self.cleanQuit(url) == false)
    }

    static func cleanQuit(_ url: URL) throws -> Bool? {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return object?["cleanQuit"] as? Bool
    }

    @Test func statusLines() {
        #expect(IdleRestart.status(enabled: false, idleMinutes: 10, ineligibility: nil, blockers: []).text ==
                "Auto-restart off in config")
        #expect(IdleRestart.status(enabled: true, idleMinutes: 10, ineligibility: nil, blockers: []).text ==
                "Auto-restart after 10m idle")
        #expect(IdleRestart.status(enabled: true, idleMinutes: 10, ineligibility: nil, blockers: [.init("ssh"), .init("npm")]).text ==
                "Auto-restart paused: 2 active non-ag tabs (ssh, npm)")
        #expect(IdleRestart.status(enabled: true, idleMinutes: 10, ineligibility: nil,
                                   blockers: [.init("ag (queued)", isAg: true)]).text ==
                "Auto-restart paused: 1 active tab (ag (queued))")
        // A named `ag` tab is still an `ag` tab, whatever its title says.
        #expect(IdleRestart.status(enabled: true, idleMinutes: 10, ineligibility: nil,
                                   blockers: [.init("SpeechLab Rework (dialog open)", isAg: true)]).text ==
                "Auto-restart paused: 1 active tab (SpeechLab Rework (dialog open))")
        #expect(IdleRestart.status(enabled: true, idleMinutes: 10, ineligibility: nil,
                                   blockers: [.init("ssh"), .init("Fix CI (running)", isAg: true)]).text ==
                "Auto-restart paused: 2 active tabs (ssh, Fix CI (running))")
        // A non-`ag` process named like one doesn't count.
        #expect(IdleRestart.status(enabled: true, idleMinutes: 10, ineligibility: nil,
                                   blockers: [.init("agent-runner")]).text ==
                "Auto-restart paused: 1 active non-ag tab (agent-runner)")
        #expect(IdleRestart.status(enabled: true, idleMinutes: 5, ineligibility: "dirty build", blockers: [.init("ssh")]).text ==
                "No auto-restart: dirty build")
    }

    @Test func installLockSharedUnlessHeldExclusively() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try #require(InstallLockHold.tryShared(at: url))
        let second = try #require(InstallLockHold.tryShared(at: url))
        second.release()
        first.release()

        let fd = open(url.path, O_RDONLY)
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        #expect(InstallLockHold.tryShared(at: url) == nil)
        flock(fd, LOCK_UN)
        #expect(InstallLockHold.tryShared(at: url).map { $0.release(); return true } == true)
    }

    @Test func timestamps() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = StagedBuildTests.date("2026-12-08T15:10:00Z")
        #expect(UpdateTimestamp.format(now.addingTimeInterval(-20), now: now, calendar: cal) == "now")
        #expect(UpdateTimestamp.format(now.addingTimeInterval(-300), now: now, calendar: cal) == "5m ago")
        #expect(UpdateTimestamp.format(StagedBuildTests.date("2026-12-08T03:10:00Z"), now: now, calendar: cal) ==
                "Today 3:10am")
        #expect(UpdateTimestamp.format(StagedBuildTests.date("2026-12-07T16:44:00Z"), now: now, calendar: cal) ==
                "Yesterday 4:44pm")
        #expect(UpdateTimestamp.format(StagedBuildTests.date("2026-11-27T16:44:00Z"), now: now, calendar: cal) ==
                "Nov 27, 4:44pm")
    }
}

struct AutoRestartLogTests {
    static func entry(source: String = "sparkle", at: Date = Date(), toVersion: String? = "20261208120000",
                      toArtifactID: String? = nil) -> AutoRestartLog.Entry {
        .init(at: at, source: source, fromVersion: "20261201000000", fromRevision: "r", fromArtifactID: nil,
              toVersion: toVersion, toRevision: nil, toArtifactID: toArtifactID, inputIdleSeconds: 650.5,
              idleThresholdMinutes: 10)
    }

    static func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func confirmsSparkleByBundleVersion() {
        let now = Date()
        let e = Self.entry(at: now.addingTimeInterval(-30))
        #expect(AutoRestartLog.confirms(e, now: now, running: .init(bundleVersion: "20261208120000")))
        #expect(!AutoRestartLog.confirms(e, now: now, running: .init(bundleVersion: "20261201000000")))
        #expect(!AutoRestartLog.confirms(Self.entry(at: now.addingTimeInterval(-3 * 3600)), now: now,
                                         running: .init(bundleVersion: "20261208120000")))
        #expect(!AutoRestartLog.confirms(Self.entry(at: now.addingTimeInterval(60)), now: now,
                                         running: .init(bundleVersion: "20261208120000")))
    }

    @Test func confirmsStagedByArtifactID() {
        let now = Date()
        let e = Self.entry(source: "staged", at: now, toVersion: nil, toArtifactID: "art")
        #expect(AutoRestartLog.confirms(e, now: now, running: .init(artifactID: "art")))
        #expect(!AutoRestartLog.confirms(e, now: now, running: .init(artifactID: "other")))
        let noID = Self.entry(source: "staged", at: now, toVersion: nil, toArtifactID: nil)
        #expect(!AutoRestartLog.confirms(noID, now: now, running: .init(artifactID: nil)))
    }

    @Test func confirmPendingAppendsOnceAndClears() throws {
        let dir = Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pending = dir.appendingPathComponent("pending.json")
        let log = dir.appendingPathComponent("log.ndjson")
        let e = Self.entry(at: Date(timeIntervalSince1970: 1_765_000_000))
        try AutoRestartLog.setPending(e, at: pending)
        let running = RunningBuildIdentity(bundleVersion: "20261208120000")
        let now = Date(timeIntervalSince1970: 1_765_000_100)
        #expect(AutoRestartLog.confirmPending(running: running, now: now, pending: pending, log: log) == e)
        #expect(!FileManager.default.fileExists(atPath: pending.path))
        #expect(AutoRestartLog.last(in: log) == e)

        // A crash between append and clearing the pending file must not log twice.
        try AutoRestartLog.setPending(e, at: pending)
        _ = AutoRestartLog.confirmPending(running: running, now: now, pending: pending, log: log)
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 1)
    }

    @Test func confirmPendingDropsMismatch() throws {
        let dir = Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pending = dir.appendingPathComponent("pending.json")
        let log = dir.appendingPathComponent("log.ndjson")
        try AutoRestartLog.setPending(Self.entry(), at: pending)
        #expect(AutoRestartLog.confirmPending(running: .init(bundleVersion: "old"), pending: pending, log: log) == nil)
        #expect(!FileManager.default.fileExists(atPath: pending.path))
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    @Test func appendRepairsTornLine() throws {
        let dir = Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("log.ndjson")
        try Data("{\"torn\":".utf8).write(to: log)
        let e = Self.entry(at: Date(timeIntervalSince1970: 1_765_000_000))
        try AutoRestartLog.append(e, to: log)
        #expect(AutoRestartLog.last(in: log) == e)
    }
}

struct IdleRestartQuitIntentTests {
    static func key(_ chars: String, _ mods: NSEvent.ModifierFlags, at: TimeInterval = 100) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: at, windowNumber: 0,
                         context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                         keyCode: 12)
    }

    @Test func onlyCommandQCounts() {
        #expect(IdleRestarter.quitIsUserInitiated(Self.key("q", .command), now: 100.5))
        // Ordinary typing while a restart is pending must veto, not pass through.
        #expect(!IdleRestarter.quitIsUserInitiated(Self.key("q", []), now: 100.5))
        #expect(!IdleRestarter.quitIsUserInitiated(Self.key("w", .command), now: 100.5))
        #expect(!IdleRestarter.quitIsUserInitiated(Self.key("q", .command), now: 110))
        #expect(!IdleRestarter.quitIsUserInitiated(nil))
        let click = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 100,
                                       windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        #expect(!IdleRestarter.quitIsUserInitiated(click, now: 100.5))
    }
}
