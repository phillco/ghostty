import AppKit
import Darwin

/// Watches `ghostty-rebuild`'s staged build and installs it on request.
///
/// Local builds only: published OTA builds (`UpdateController.isSupported`) update through
/// Sparkle alone, so a leftover staged build can never downgrade an OTA install or strip
/// its `SUFeedURL`. Only the production bundle at `~/Applications/Ghostty Phil.app` watches;
/// Test/Debug bundles and unit tests stay inert.
@MainActor
final class StagedBuildController {
    struct Paths {
        var stateDirectory: URL
        var home: URL

        static let `default` = Paths(
            stateDirectory: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/share/ghostty-rebuild"),
            home: FileManager.default.homeDirectoryForCurrentUser)

        var manifest: URL { stateDirectory.appendingPathComponent("staged/build.json") }
        var app: URL { stateDirectory.appendingPathComponent("staged/Ghostty Phil.app") }
        var failedList: URL { stateDirectory.appendingPathComponent("failed-staged-installs") }
        var resultFile: URL { stateDirectory.appendingPathComponent("staged-install-result.json") }
        /// The last install failure already shown (`InstallResult.seenToken`).
        var lastSeenResult: URL { stateDirectory.appendingPathComponent("last-seen-staged-result") }
        var log: URL { home.appendingPathComponent("Library/Logs/GhosttyPhil-staged-install.log") }
        var installedApp: URL { home.appendingPathComponent("Applications/Ghostty Phil.app") }
    }

    /// How an install ended, from its exit status (or result file).
    enum Outcome: Equatable {
        case succeeded
        /// Exit 4: deferred (busy, lock contention, `defer`, timeout).
        case deferred
        /// Exit 10: restaged mid-flight; refresh the offer, don't blocklist.
        case restaged
        case failed(String)
    }

    enum IdleOutcome: Equatable { case succeeded, deferred, restaged, failed }

    /// `staged-install-result.json`, written by the installer on every exit path.
    struct InstallResult: Decodable, Equatable {
        var artifactID: String?
        var revision: String?
        var builtAt: String?
        var status: Int32
        var reason: String?
        var at: Double?

        init(artifactID: String?, revision: String? = nil, builtAt: String? = nil, status: Int32,
             reason: String?, at: Double?) {
            self.artifactID = artifactID
            self.revision = revision
            self.builtAt = builtAt
            self.status = status
            self.reason = reason
            self.at = at
        }

        enum CodingKeys: String, CodingKey {
            case artifactID = "artifact_id"
            case revision
            case builtAt = "built_at"
            case status, reason, at
        }

        /// The install was for `manifest`: by artifact ID when both have one, else revision and time.
        func matches(_ manifest: StagedBuildManifest) -> Bool {
            if let artifactID, let other = manifest.artifactID { return artifactID == other }
            return revision == manifest.revision && builtAt == manifest.builtAt
        }

        /// A real failure, not success, a deferral (4) or a restage (10).
        var isFailure: Bool { ![0, 4, 10].contains(status) }

        /// Identifies this attempt: a retry of the same build fails with a newer `at`.
        func seenToken(key: String) -> String {
            "\(key) \(at.map { String($0) } ?? "-") \(status)"
        }
    }

    /// A failure the installer recorded after Ghostty had already quit (post-commit, before
    /// the swap), which this process never saw as a child exit. Returns the failure reason
    /// when `result` failed `manifest` and that attempt hasn't been shown yet. Whether the
    /// build is blocklisted doesn't matter: a clicked Retry of a blocklisted build that
    /// fails again is a new attempt to report.
    nonisolated static func unseenFailure(_ result: InstallResult?, manifest: StagedBuildManifest?,
                                          lastSeen: String?) -> String? {
        guard let result, let manifest, result.isFailure, result.matches(manifest),
              result.seenToken(key: StagedBuildRules.failureKey(manifest)) != lastSeen else { return nil }
        return result.reason ?? "exit \(result.status)"
    }

    let paths: Paths
    let isActive: Bool
    var running: RunningBuildIdentity
    weak var viewModel: UpdateViewModel? {
        didSet { publish() }
    }

    var onIdleReady: ((StagedBuildOffer) -> Void)?
    var onIdleOutcome: ((IdleOutcome) -> Void)?

    private(set) var state: StagedBuildState = .none {
        didSet { if state != oldValue { publish() } }
    }

    private var failedKeys: Set<String> = []
    private var dismissedKey: String?
    private var lastStamp: Stamp?
    private var manifest: StagedBuildManifest?
    private var timer: Timer?
    private var child: Child?

    private struct Stamp: Equatable {
        var mtime: timespec?
        var size: off_t?
        var appExists: Bool
        var failedMtime: timespec?
        var resultMtime: timespec?

        static func == (a: Stamp, b: Stamp) -> Bool {
            a.mtime?.tv_sec == b.mtime?.tv_sec && a.mtime?.tv_nsec == b.mtime?.tv_nsec && a.size == b.size
                && a.appExists == b.appExists
                && a.failedMtime?.tv_sec == b.failedMtime?.tv_sec && a.failedMtime?.tv_nsec == b.failedMtime?.tv_nsec
                && a.resultMtime?.tv_sec == b.resultMtime?.tv_sec && a.resultMtime?.tv_nsec == b.resultMtime?.tv_nsec
        }
    }

    private struct Child {
        var pid: pid_t
        var offer: StagedBuildOffer
        var idle: Bool
        var startedAt: Date
        var confirmFD: Int32?
        var confirmSource: DispatchSourceRead?
        var buffer = Data()
    }

    init(paths: Paths = .default, running: RunningBuildIdentity = .current, isActive: Bool) {
        self.paths = paths
        self.running = running
        self.isActive = isActive
    }

    /// The production watcher for this process.
    static func live() -> StagedBuildController {
        let paths = Paths.default
        let active = StagedBuildRules.watcherIsActive(
            sparkleSupported: UpdateController.isSupported,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            bundlePath: Bundle.main.bundlePath,
            expectedPath: paths.installedApp.path,
            isTesting: StagedBuildRules.isRunningUnitTests)
        return StagedBuildController(paths: paths, isActive: active)
    }

    func start() {
        guard isActive, timer == nil else { return }
        refresh()
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func publish() {
        viewModel?.stagedState = state
        viewModel?.stagedActions = state == .none ? nil : StagedBuildActions(
            install: { [weak self] in self?.installCurrent() },
            dismiss: { [weak self] in self?.dismiss() },
            viewLog: { [weak self] in self?.viewLog() })
    }

    // MARK: Watching

    private func currentStamp() -> Stamp {
        let manifest = Self.fileStat(paths.manifest)
        return Stamp(mtime: manifest?.st_mtimespec, size: manifest?.st_size,
                     appExists: Self.fileStat(paths.app) != nil,
                     failedMtime: Self.fileStat(paths.failedList)?.st_mtimespec,
                     resultMtime: Self.fileStat(paths.resultFile)?.st_mtimespec)
    }

    private static func fileStat(_ url: URL) -> stat? {
        var st = stat()
        return lstat(url.path, &st) == 0 ? st : nil
    }

    /// Cheap: rereads the manifest only when its mtime/size (or the app's presence) changed.
    func refresh(force: Bool = false) {
        let stamp = currentStamp()
        guard force || stamp != lastStamp else { return }
        lastStamp = stamp
        manifest = (try? Data(contentsOf: paths.manifest)).flatMap(StagedBuildManifest.decode)
        failedKeys = Self.readFailedKeys(paths.failedList)
        // Only the production watcher owns the installer's result: an inactive build (a
        // Debug copy, a Check for Updates click there) must not consume it. Each failed
        // attempt is shown once; the build is blocklisted for idle installs, so a later
        // launch offers it for a click only. It counts as seen only once it's on screen:
        // with no offer (the staged app missing) it waits for a later refresh.
        var unseen: (reason: String, result: InstallResult, key: String)?
        if isActive, child == nil, let manifest, let result = readResult() {
            let lastSeen = try? String(contentsOf: paths.lastSeenResult, encoding: .utf8)
            if let reason = Self.unseenFailure(result, manifest: manifest,
                                               lastSeen: lastSeen?.trimmingCharacters(in: .whitespacesAndNewlines)) {
                let key = StagedBuildRules.failureKey(manifest)
                recordFailure(key)
                unseen = (reason, result, key)
            }
        }
        recompute(appExists: stamp.appExists)
        if let unseen, let offer = currentOffer(appExists: stamp.appExists), !state.isInstalling {
            markSeen(unseen.result, key: unseen.key)
            state = .failed(offer, reason: unseen.reason)
        }
    }

    nonisolated static func readFailedKeys(_ url: URL) -> Set<String> {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty })
    }

    /// The offer for the current manifest, if any.
    func currentOffer(appExists: Bool? = nil) -> StagedBuildOffer? {
        guard let manifest,
              StagedBuildRules.isOffered(manifest, appExists: appExists ?? lastStamp?.appExists ?? false,
                                         running: running) else { return nil }
        return StagedBuildOffer(
            manifest: manifest,
            age: StagedBuildRules.age(manifest, running: running),
            idleIneligibility: StagedBuildRules.idleIneligibility(manifest, running: running, failed: failedKeys))
    }

    private func recompute(appExists: Bool) {
        // Installing keeps its state until the child exits.
        if state.isInstalling { return }
        guard let offer = currentOffer(appExists: appExists) else {
            state = .none
            return
        }
        if case .failed(let failed, let reason) = state, failed.key == offer.key {
            state = .failed(offer, reason: reason)
            return
        }
        if let dismissedKey, dismissedKey != offer.key { self.dismissedKey = nil }
        state = .ready(offer, dismissed: dismissedKey == offer.key)
    }

    var hasOffer: Bool { state != .none }
    var isManualInstalling: Bool {
        if case .installing(_, false) = state { return true }
        return false
    }

    // MARK: Actions

    /// Later: hide this build until a different one is staged.
    func dismiss() {
        guard let offer = state.offer, !state.isInstalling else { return }
        dismissedKey = offer.key
        state = .ready(offer, dismissed: true)
    }

    /// Check for Updates brings a dismissed offer back.
    func undismiss() {
        dismissedKey = nil
        if case .ready(let offer, true) = state { state = .ready(offer, dismissed: false) }
    }

    func viewLog() {
        NSWorkspace.shared.open(paths.log)
    }

    /// Restart Now / Retry.
    func installCurrent() {
        refresh(force: true)
        guard let offer = currentOffer() else { return }
        install(offer, idle: false)
    }

    // MARK: Spawning

    nonisolated static func scriptPath(home: URL, environmentPath: String?) -> String? {
        let fm = FileManager.default
        let pinned = home.appendingPathComponent("bin/pc/ghostty-rebuild").path
        if fm.isExecutableFile(atPath: pinned) { return pinned }
        for dir in augmentedPath(home: home, existing: environmentPath).split(separator: ":") {
            let candidate = "\(dir)/ghostty-rebuild"
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// `/opt/homebrew/bin` and `~/.local/bin` first: `uv run --script` shebangs need them
    /// under LaunchServices' minimal PATH.
    nonisolated static func augmentedPath(home: URL, existing: String?) -> String {
        var parts = ["/opt/homebrew/bin", home.appendingPathComponent(".local/bin").path]
        for part in (existing ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
            where !parts.contains(part) {
            parts.append(part)
        }
        return parts.joined(separator: ":")
    }

    /// Agent markers make `ghostty-rebuild` refuse to install; a click from Ghostty is the user.
    nonisolated static let scrubbedVariables: Set<String> = ["CLAUDECODE", "CODEX_THREAD_ID", "CODEX_SESSION_ID"]

    nonisolated static func environment(base: [String: String], home: URL) -> [String: String] {
        var env = base.filter { !scrubbedVariables.contains($0.key) }
        env["PATH"] = augmentedPath(home: home, existing: base["PATH"])
        return env
    }

    nonisolated static func arguments(offer: StagedBuildOffer, idle: Bool, confirmFD: Int32?, requesterPID: pid_t,
                                      resultFile: URL) -> [String] {
        var args = ["install", "--from-app"]
        if idle { args.append("--idle") }
        if let id = offer.manifest.artifactID { args += ["--expected-artifact-id", id] }
        if let confirmFD { args += ["--confirm-fd", String(confirmFD)] }
        args += ["--requester-pid", String(requesterPID), "--result-file", resultFile.path]
        return args
    }

    nonisolated static func outcome(exitStatus: Int32, result: InstallResult?) -> Outcome {
        let status = result?.status ?? exitStatus
        switch status {
        case 0: return .succeeded
        case 4: return .deferred
        case 10: return .restaged
        default: return .failed(result?.reason ?? "exit \(status)")
        }
    }

    func install(_ offer: StagedBuildOffer, idle: Bool) {
        guard isActive, child == nil, !state.isInstalling else { return }
        if idle && !offer.isIdleEligible { return }
        guard let script = Self.scriptPath(home: paths.home,
                                           environmentPath: ProcessInfo.processInfo.environment["PATH"]) else {
            finish(offer, idle: idle, outcome: .failed("ghostty-rebuild not found"))
            return
        }
        try? FileManager.default.removeItem(at: paths.resultFile)
        try? FileManager.default.createDirectory(at: paths.log.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)

        var pair: [Int32] = [-1, -1]
        if idle {
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
                finish(offer, idle: idle, outcome: .failed("socketpair \(errno)"))
                return
            }
            _ = fcntl(pair[0], F_SETFD, FD_CLOEXEC)
            var on: Int32 = 1
            setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        let childFD: Int32? = idle ? pair[1] : nil
        let args = Self.arguments(offer: offer, idle: idle, confirmFD: childFD,
                                  requesterPID: getpid(), resultFile: paths.resultFile)
        let env = Self.environment(base: ProcessInfo.processInfo.environment, home: paths.home)

        let pid = Self.spawn(path: script, arguments: args, environment: env, logPath: paths.log.path,
                             inheritFD: childFD)
        if let childFD { close(childFD) }
        guard let pid else {
            if idle { close(pair[0]) }
            finish(offer, idle: idle, outcome: .failed("couldn't launch ghostty-rebuild"))
            return
        }
        AppDelegate.logger.info("staged install started pid=\(pid) idle=\(idle)")
        child = Child(pid: pid, offer: offer, idle: idle, startedAt: Date(), confirmFD: idle ? pair[0] : nil)
        state = .installing(offer, idle: idle)
        if idle { watchConfirm(fd: pair[0]) }
        Thread.detachNewThread { [weak self] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.childExited(pid: pid, status: code) }
            }
        }
    }

    /// Detached (`setsid`) so it outlives Ghostty's quit; only `inheritFD` and stdio cross.
    nonisolated static func spawn(path: String, arguments: [String], environment: [String: String],
                                  logPath: String, inheritFD: Int32?) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, logPath, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        if let inheritFD { posix_spawn_file_actions_addinherit_np(&actions, inheritFD) }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attr, &noSignals)
        var defaults = sigset_t()
        sigfillset(&defaults)
        posix_spawnattr_setsigdefault(&attr, &defaults)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))

        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, path, &actions, &attr, argv, envp)
        return rc == 0 ? pid : nil
    }

    private func watchConfirm(fd: Int32) {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.confirmReadable(fd: fd) }
        }
        source.setCancelHandler { close(fd) }
        child?.confirmSource = source
        source.resume()
    }

    private func confirmReadable(fd: Int32) {
        var chunk = [UInt8](repeating: 0, count: 256)
        let n = read(fd, &chunk, chunk.count)
        guard n > 0, var child else {
            // EOF: the installer exited or closed its end; childExited cleans up.
            self.child?.confirmSource?.cancel()
            self.child?.confirmSource = nil
            self.child?.confirmFD = nil
            return
        }
        child.buffer.append(contentsOf: chunk[0..<n])
        self.child = child
        while let newline = child.buffer.firstIndex(of: 0x0A) {
            let line = String(bytes: child.buffer[child.buffer.startIndex..<newline], encoding: .utf8) ?? ""
            child.buffer = Data(child.buffer[(newline + 1)...])
            self.child = child
            if line == "ready", child.idle {
                onIdleReady?(child.offer)
            }
        }
    }

    /// Writes `line` and a newline in full. False on any error, including a peer that
    /// hung up (the socket has `SO_NOSIGPIPE`, so that's `EPIPE`, not a signal).
    nonisolated static func writeLine(_ line: String, to fd: Int32) -> Bool {
        let data = Array((line + "\n").utf8)
        var offset = 0
        while offset < data.count {
            let n = data.withUnsafeBytes { write(fd, $0.baseAddress! + offset, $0.count - offset) }
            if n > 0 {
                offset += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }

    @discardableResult
    private func sendConfirm(_ line: String) -> Bool {
        guard let fd = child?.confirmFD else { return false }
        return Self.writeLine(line, to: fd)
    }

    /// The idle gate passed: the installer waits for this process to exit, then swaps.
    /// False when it couldn't be told; our end is then closed, so an installer still
    /// waiting reads EOF and stands down (exit 4), and its exit clears the install state.
    func commitIdleInstall() -> Bool {
        if sendConfirm("commit") { return true }
        child?.confirmSource?.cancel()
        child?.confirmSource = nil
        child?.confirmFD = nil
        return false
    }

    /// The idle gate vetoed the quit: the installer exits 4 without touching anything.
    func deferIdleInstall(reason: String) {
        let safe = reason.replacingOccurrences(of: "\n", with: " ")
        sendConfirm("defer:\(safe)")
    }

    private func childExited(pid: pid_t, status: Int32) {
        guard let child, child.pid == pid else { return }
        child.confirmSource?.cancel()
        self.child = nil
        var result: InstallResult?
        if let data = try? Data(contentsOf: paths.resultFile),
           let decoded = try? JSONDecoder().decode(InstallResult.self, from: data),
           decoded.at.map({ $0 >= child.startedAt.timeIntervalSince1970 - 1 }) ?? true,
           decoded.artifactID == nil || child.offer.manifest.artifactID == nil
            || decoded.artifactID == child.offer.manifest.artifactID {
            result = decoded
        }
        let outcome = Self.outcome(exitStatus: status, result: result)
        if case .failed = outcome, let result, result.isFailure { markSeen(result, key: child.offer.key) }
        AppDelegate.logger.info("staged install exited status=\(status) outcome=\(String(describing: outcome), privacy: .public)")
        finish(child.offer, idle: child.idle, outcome: outcome)
    }

    private func finish(_ offer: StagedBuildOffer, idle: Bool, outcome: Outcome) {
        switch outcome {
        case .succeeded, .deferred, .restaged:
            state = .none
            refresh(force: true)
        case .failed(let reason):
            recordFailure(offer.key)
            state = .failed(offer, reason: reason)
            refresh(force: true)
        }
        if idle {
            let idleOutcome: IdleOutcome
            switch outcome {
            case .succeeded: idleOutcome = .succeeded
            case .deferred: idleOutcome = .deferred
            case .restaged: idleOutcome = .restaged
            case .failed: idleOutcome = .failed
            }
            onIdleOutcome?(idleOutcome)
        }
    }

    private func readResult() -> InstallResult? {
        (try? Data(contentsOf: paths.resultFile)).flatMap { try? JSONDecoder().decode(InstallResult.self, from: $0) }
    }

    /// This failed attempt has been shown (or seen as a child exit): don't show it again.
    private func markSeen(_ result: InstallResult, key: String) {
        try? FileManager.default.createDirectory(at: paths.stateDirectory, withIntermediateDirectories: true)
        try? Data((result.seenToken(key: key) + "\n").utf8).write(to: paths.lastSeenResult, options: .atomic)
    }

    private func recordFailure(_ key: String) {
        guard failedKeys.insert(key).inserted else { return }
        let line = Data((key + "\n").utf8)
        let url = paths.failedList
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: url)
        }
    }
}
