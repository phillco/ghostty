import AppKit
import Darwin

/// Pure rules for restarting by itself into a ready update once the Mac has been idle:
/// a downloaded Sparkle OTA update, or (local builds) a clean, newer staged Release build.
/// `IdleRestarter` applies them.
enum IdleRestart {
    /// After a deferral (the installer's `defer` / exit 4), wait this long before trying again.
    static let retryCooldown: TimeInterval = 60
    /// An idle quit we started must reach `applicationShouldTerminate` within this window;
    /// past it a quit is the user's own and isn't gated.
    static let pendingQuitLifetime: TimeInterval = 30

    enum Candidate: Equatable {
        /// Sparkle has an update armed to install on quit (`willInstallUpdateOnQuit`).
        case sparkle(version: String?)
        case staged(StagedBuildOffer)
    }

    /// Sparkle first: it installs on any quit anyway, so a staged install racing it is
    /// never offered. Nothing while either installer is already under way.
    static func candidate(sparkle: UpdateState, staged: StagedBuildState) -> Candidate? {
        if case .installing(let installing) = sparkle {
            guard let item = installing.appcastItem else { return nil }
            return .sparkle(version: item.versionString)
        }
        if case .ready(let offer, _) = staged, offer.isIdleEligible {
            return .staged(offer)
        }
        return nil
    }

    /// Everything the gate checks, read at one moment.
    struct Conditions: Equatable {
        var enabled: Bool
        var idleMinutes: Int
        /// Seconds since the last keyboard or pointer event.
        var inputIdle: TimeInterval
        /// A modal, sheet, palette, field editor or the update popover is open.
        var uiBusy: String?
        /// Blocking tabs (empty when every tab is safe).
        var blockers: [IdleRestartTabGuard.Blocker]
        /// Another installer holds or races this update.
        var installerConflict: String?

        var isIdle: Bool { inputIdle >= TimeInterval(idleMinutes * 60) }

        /// Nil when the restart may go ahead.
        var vetoReason: String? {
            if !enabled { return "disabled" }
            if !isIdle { return "active" }
            if let uiBusy { return uiBusy }
            if let installerConflict { return installerConflict }
            if !blockers.isEmpty { return "tabs" }
            return nil
        }
    }

    /// The popover's status line.
    enum Status: Equatable {
        case off
        case ineligible(String)
        case waiting(minutes: Int)
        case paused(blockers: [IdleRestartTabGuard.Blocker])

        var text: String {
            switch self {
            case .off:
                return "Auto-restart off in config"
            case .ineligible(let reason):
                return "No auto-restart: \(reason)"
            case .waiting(let minutes):
                return "Auto-restart after \(minutes)m idle"
            case .paused(let blockers):
                let noun = blockers.count == 1 ? "tab" : "tabs"
                let kind = blockers.contains(where: \.isAg) ? "active" : "active non-ag"
                let summary = IdleRestartTabGuard.summarize(blockers.map(\.label))
                return "Auto-restart paused: \(blockers.count) \(kind) \(noun) (\(summary))"
            }
        }

        var isPaused: Bool {
            if case .paused = self { return true }
            return false
        }
    }

    enum GateDecision: Equatable {
        case commit(Conditions)
        case veto(String, Conditions)
    }

    /// The quit gate's order. `conditions` include the tab scan, which takes a while
    /// (process snapshot, `ag` round trips), so input or UI that arrived meanwhile is
    /// sampled again (`resample`) before committing. The relaunch restores tabs from the
    /// window snapshot, so `saveSnapshot` must write a clean-quit one first; a failed write
    /// vetoes, and so does input during the write (sampled again). `commit` then tells a staged installer to go ahead; if it can't be told (it
    /// exited or hung up), nobody would swap the build or reopen Ghostty, so that vetoes
    /// too. A veto after the save calls `revertSnapshot` to mark it as not quitting again.
    @MainActor
    static func gate(_ conditions: Conditions, resample: () -> (inputIdle: TimeInterval, uiBusy: String?),
                     stillCurrent: () -> String?, saveSnapshot: () -> Bool,
                     revertSnapshot: () -> Void, commit: () -> Bool) -> GateDecision {
        var conditions = conditions
        if let reason = conditions.vetoReason { return .veto(reason, conditions) }
        (conditions.inputIdle, conditions.uiBusy) = resample()
        if let reason = conditions.vetoReason ?? stillCurrent() { return .veto(reason, conditions) }
        guard saveSnapshot() else { return .veto("window snapshot failed", conditions) }
        // The write blocks; input that arrived during it still vetoes.
        (conditions.inputIdle, conditions.uiBusy) = resample()
        if let reason = conditions.vetoReason {
            revertSnapshot()
            return .veto(reason, conditions)
        }
        guard commit() else {
            revertSnapshot()
            return .veto("installer gone", conditions)
        }
        return .commit(conditions)
    }

    static func status(enabled: Bool, idleMinutes: Int, ineligibility: String?,
                       blockers: [IdleRestartTabGuard.Blocker]) -> Status {
        guard enabled else { return .off }
        if let ineligibility { return .ineligible(ineligibility) }
        if !blockers.isEmpty { return .paused(blockers: blockers) }
        return .waiting(minutes: idleMinutes)
    }
}

/// `~/.local/state/ghostty-phil-install.lock`: `ghostty-rebuild install` holds it
/// exclusively. A shared, non-blocking hold proves no local install is under way.
struct InstallLockHold {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/state/ghostty-phil-install.lock")

    let fd: Int32

    static func tryShared(at url: URL = url) -> InstallLockHold? {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_RDONLY | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_SH | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return InstallLockHold(fd: fd)
    }

    func release() {
        flock(fd, LOCK_UN)
        close(fd)
    }
}

/// Checks every 10s whether a ready update is waiting and the Mac has been idle long
/// enough, then restarts into it. The final say is `gateTermination()`, called first
/// thing in `applicationShouldTerminate`, which rechecks everything on the quit's own turn.
@MainActor
final class IdleRestarter {
    enum PendingQuit: Equatable {
        case sparkle(version: String?)
        case staged(StagedBuildOffer)
    }

    private weak var updateController: UpdateController?
    private let config: () -> Ghostty.Config?
    private var timer: Timer?
    private(set) var pendingQuit: (kind: PendingQuit, at: Date)?
    private var lockHold: InstallLockHold?
    private var lastDeferral: Date?

    init(updateController: UpdateController, config: @escaping () -> Ghostty.Config?) {
        self.updateController = updateController
        self.config = config
    }

    func start() {
        guard timer == nil, !StagedBuildRules.isRunningUnitTests else { return }
        if let entry = AutoRestartLog.confirmPending(running: .current) {
            AppDelegate.logger.info("restarted by itself into \(entry.toVersion ?? entry.toArtifactID ?? "?", privacy: .public) (\(entry.source, privacy: .public))")
        }
        updateController?.stagedBuilds.onIdleOutcome = { [weak self] outcome in self?.stagedIdleOutcome(outcome) }
        updateController?.stagedBuilds.onIdleReady = { [weak self] offer in self?.stagedReady(offer) }
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refreshStatus(scanTabs: false)
    }

    private var viewModel: UpdateViewModel? { updateController?.viewModel }

    private var settings: (enabled: Bool, minutes: Int) {
        guard let config = config() else { return (false, 10) }
        return (config.autoUpdateIdleRelaunch, config.autoUpdateIdleMinutes)
    }

    static func inputIdleSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// Why the UI isn't idle, if it isn't.
    func uiBusyReason() -> String? {
        if NSApp.modalWindow != nil { return "modal" }
        if NSApp.windows.contains(where: { $0.attachedSheet != nil }) { return "sheet" }
        if viewModel?.isPopoverOpen == true { return "update popover" }
        let controllers: [BaseTerminalController] = TerminalController.all
            + [(NSApp.delegate as? AppDelegate)?.initializedQuickController].compactMap { $0 }
        if controllers.contains(where: \.commandPaletteIsShowing) { return "command palette" }
        if NSApp.windows.contains(where: { ($0.firstResponder as? NSTextView)?.isFieldEditor == true }) {
            return "editing"
        }
        return nil
    }

    /// Installer ownership for `candidate`.
    private func installerConflict(_ candidate: IdleRestart.Candidate) -> String? {
        guard let controller = updateController else { return "no controller" }
        switch candidate {
        case .sparkle:
            return controller.stagedBuilds.state.isInstalling && pendingQuit == nil ? "staged install running" : nil
        case .staged:
            return controller.sparkleArmed ? "OTA update armed" : nil
        }
    }

    func conditions(for candidate: IdleRestart.Candidate, scanTabs: Bool = true) -> IdleRestart.Conditions {
        let settings = self.settings
        var conditions = IdleRestart.Conditions(
            enabled: settings.enabled, idleMinutes: settings.minutes,
            inputIdle: Self.inputIdleSeconds(), uiBusy: uiBusyReason(), blockers: [],
            installerConflict: installerConflict(candidate))
        if scanTabs, let config = config() {
            conditions.blockers = IdleRestartTabGuard.blockers(config: config)
        }
        return conditions
    }

    private var currentCandidate: IdleRestart.Candidate? {
        guard let model = viewModel else { return nil }
        return IdleRestart.candidate(sparkle: model.sparkleState, staged: model.stagedState)
    }

    // MARK: Status

    /// Updates the popover's status line. A tab scan costs one process snapshot plus a
    /// clarc-ipc round trip per `ag` tab, so it only runs when asked (the popover opening)
    /// or when the idle restart would otherwise fire.
    func refreshStatus(scanTabs: Bool, blockers known: [IdleRestartTabGuard.Blocker]? = nil) {
        guard let model = viewModel else { return }
        if let simulated = model.simulatedIdleStatus {
            model.idleStatus = simulated
            return
        }
        let settings = self.settings
        var ineligibility: String?
        if !model.sparkleArmed, case .ready(let offer, _) = model.stagedState {
            ineligibility = offer.idleIneligibility?.label
        }
        var blockers = known ?? model.idleStatus?.pausedBlockers ?? []
        if scanTabs, settings.enabled, let config = config() {
            blockers = IdleRestartTabGuard.blockers(config: config)
        }
        model.idleStatus = IdleRestart.status(enabled: settings.enabled, idleMinutes: settings.minutes,
                                              ineligibility: ineligibility, blockers: blockers)
    }

    // MARK: Check

    func check() {
        guard pendingQuit == nil, updateController != nil else { return }
        guard let candidate = currentCandidate else {
            releaseLock()
            refreshStatus(scanTabs: false, blockers: [])
            return
        }
        let settings = self.settings
        guard settings.enabled else {
            refreshStatus(scanTabs: false)
            return
        }
        if let lastDeferral, Date().timeIntervalSince(lastDeferral) < IdleRestart.retryCooldown { return }
        // Cheap checks first; the process scan only runs once everything else passes.
        var conditions = conditions(for: candidate, scanTabs: false)
        guard conditions.vetoReason == nil else {
            refreshStatus(scanTabs: false)
            return
        }
        guard let config = config() else { return }
        conditions.blockers = IdleRestartTabGuard.blockers(config: config)
        refreshStatus(scanTabs: false, blockers: conditions.blockers)
        guard conditions.vetoReason == nil else { return }
        fire(candidate)
    }

    private func fire(_ candidate: IdleRestart.Candidate) {
        guard let controller = updateController else { return }
        switch candidate {
        case .sparkle(let version):
            guard case .installing(let installing) = controller.viewModel.sparkleState,
                  installing.appcastItem != nil else { return }
            // A local install holding the lock would race Sparkle's swap.
            guard let hold = InstallLockHold.tryShared() else { return }
            lockHold = hold
            pendingQuit = (.sparkle(version: version), Date())
            AppDelegate.logger.info("idle restart: asking Sparkle to install \(version ?? "?", privacy: .public)")
            // Sparkle terminates the app; `gateTermination` decides. `appcastItem` stays, so
            // a veto leaves the "Restart to Update" offer in place.
            installing.retryTerminatingApplication()
            expirePendingQuitLater()
        case .staged(let offer):
            AppDelegate.logger.info("idle restart: installing staged \(offer.key, privacy: .public)")
            controller.stagedBuilds.install(offer, idle: true)
        }
    }

    /// The installer holds the install lock and has pinned the build: try to quit.
    private func stagedReady(_ offer: StagedBuildOffer) {
        pendingQuit = (.staged(offer), Date())
        expirePendingQuitLater()
        NSApp.terminate(nil)
    }

    private func stagedIdleOutcome(_ outcome: StagedBuildController.IdleOutcome) {
        if case .staged = pendingQuit?.kind { pendingQuit = nil }
        if outcome == .deferred { lastDeferral = Date() }
    }

    private func expirePendingQuitLater() {
        let started = pendingQuit?.at
        DispatchQueue.main.asyncAfter(deadline: .now() + IdleRestart.pendingQuitLifetime) { [weak self] in
            guard let self, let pending = pendingQuit, pending.at == started else { return }
            vetoed(pending.kind, reason: "timeout")
        }
    }

    private func releaseLock() {
        lockHold?.release()
        lockHold = nil
    }

    // MARK: Gate

    /// Called first in `applicationShouldTerminate`. Nil when this quit isn't an idle
    /// restart we started; otherwise rechecks every condition now and either commits
    /// (`.terminateNow`) or vetoes (`.terminateCancel`).
    func gateTermination() -> NSApplication.TerminateReply? {
        guard let pending = pendingQuit else { return nil }
        guard Date().timeIntervalSince(pending.at) < IdleRestart.pendingQuitLifetime else {
            vetoed(pending.kind, reason: "expired")
            return nil
        }
        // The user quit (⌘Q, the menu) while our quit was pending: theirs, ungated.
        if Self.quitIsUserInitiated(NSApp.currentEvent) {
            vetoed(pending.kind, reason: "user quit")
            return nil
        }
        let candidate: IdleRestart.Candidate
        switch pending.kind {
        case .sparkle(let version): candidate = .sparkle(version: version)
        case .staged(let offer): candidate = .staged(offer)
        }
        let decision = IdleRestart.gate(
            conditions(for: candidate),
            resample: { (Self.inputIdleSeconds(), uiBusyReason()) },
            stillCurrent: { stillCurrent(pending.kind) },
            saveSnapshot: {
                guard let config = config() else { return false }
                return WindowSnapshot.shared.saveForIdleQuit(windowSaveState: config.windowSaveState)
            },
            revertSnapshot: { WindowSnapshot.shared.revertIdleQuitSave() },
            commit: {
                guard case .staged = pending.kind else { return true }
                return updateController?.stagedBuilds.commitIdleInstall() ?? false
            })
        switch decision {
        case .veto(let reason, let conditions):
            AppDelegate.logger.info("idle restart vetoed: \(reason, privacy: .public)")
            vetoed(pending.kind, reason: reason)
            refreshStatus(scanTabs: false, blockers: conditions.blockers)
            return .terminateCancel
        case .commit(let conditions):
            record(pending.kind, conditions: conditions)
            pendingQuit = nil
            return .terminateNow
        }
    }

    /// The user pressed ⌘Q for this quit (the event being handled right now). Only an
    /// explicit Quit counts: any other fresh input means they're back, and the gate vetoes.
    /// A Quit menu click during the pending window is vetoed once; the next one goes
    /// through, since a veto clears the pending quit.
    nonisolated static func quitIsUserInitiated(_ event: NSEvent?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let event, event.type == .keyDown, now - event.timestamp < 2 else { return false }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return mods.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "q"
    }

    /// The candidate the quit was started for must still be the one on offer.
    private func stillCurrent(_ kind: PendingQuit) -> String? {
        guard let controller = updateController else { return "no controller" }
        switch kind {
        case .sparkle:
            return controller.sparkleArmed ? nil : "OTA update gone"
        case .staged(let offer):
            guard case .installing(let current, true) = controller.viewModel.stagedState,
                  current.key == offer.key else { return "staged build changed" }
            return nil
        }
    }

    private func vetoed(_ kind: PendingQuit, reason: String) {
        pendingQuit = nil
        releaseLock()
        lastDeferral = Date()
        if case .staged = kind { updateController?.stagedBuilds.deferIdleInstall(reason: reason) }
    }

    private func record(_ kind: PendingQuit, conditions: IdleRestart.Conditions) {
        let running = RunningBuildIdentity.current
        var entry = AutoRestartLog.Entry(
            at: Date(), source: "sparkle", fromVersion: running.bundleVersion, fromRevision: running.revision,
            fromArtifactID: running.artifactID, toVersion: nil, toRevision: nil, toArtifactID: nil,
            inputIdleSeconds: (conditions.inputIdle * 10).rounded() / 10,
            idleThresholdMinutes: conditions.idleMinutes)
        switch kind {
        case .sparkle(let version):
            entry.toVersion = version
        case .staged(let offer):
            entry.source = "staged"
            entry.toRevision = offer.manifest.revision
            entry.toArtifactID = offer.manifest.artifactID
        }
        do { try AutoRestartLog.setPending(entry) } catch {
            AppDelegate.logger.warning("couldn't note the auto-restart: \(error, privacy: .public)")
        }
    }
}

extension IdleRestart.Status {
    var pausedBlockers: [IdleRestartTabGuard.Blocker]? {
        if case .paused(let blockers) = self { return blockers }
        return nil
    }
}
