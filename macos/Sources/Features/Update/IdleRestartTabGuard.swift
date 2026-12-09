import AppKit
import Darwin

/// Decides whether quitting Ghostty now would lose anything in a tab. An unattended
/// restart only goes ahead when every live surface is safe:
///
/// - its process exited;
/// - an idle shell: one known interactive shell and nothing else on its tty, at a prompt
///   whose line editor OSC 133 proves empty (a shell without integration can't prove it,
///   so it blocks);
/// - an idle `ag` session that resumes after the restart: login shell plus `ag` alone on
///   the tty, window restoration on and this surface's window in the snapshot, a resume
///   record that runs `ag`, and `ag` itself reporting no open dialog. Unless `ag` says
///   `ag -r` will resume this session (`persistsDrafts`), its draft, attachments and
///   queued steers must be empty and no turn may be running; when it does, a turn that's
///   thinking or running a tool also passes, since its detached host survives the
///   SIGHUP and `ag -r` reattaches to it.
///
/// Anything else (ssh, tmux, editors, direct claude/codex, unreadable state) blocks, so a
/// failed probe fails closed.
enum IdleRestartTabGuard {
    static let knownShells: Set<String> = ["fish", "zsh", "bash", "sh", "dash", "nu", "elvish"]

    // MARK: Process snapshot

    struct Proc: Equatable {
        var pid: Int32
        var ppid: Int32
        var pgid: Int32
        /// Controlling tty device, or nil.
        var tdev: UInt32?
        var comm: String
        var isStopped = false
        var isZombie = false
    }

    struct Snapshot {
        var byPID: [Int32: Proc]
        var children: [Int32: [Int32]]

        init(_ procs: [Proc]) {
            var byPID: [Int32: Proc] = [:]
            var children: [Int32: [Int32]] = [:]
            for proc in procs {
                byPID[proc.pid] = proc
                children[proc.ppid, default: []].append(proc.pid)
            }
            self.byPID = byPID
            self.children = children
        }

        /// Live processes on `tdev` plus all their descendants (which may have dropped the
        /// tty), zombies excluded.
        func processes(onTTY tdev: UInt32) -> [Proc] {
            var seen = Set<Int32>()
            var queue = byPID.values.filter { $0.tdev == tdev }.map(\.pid)
            var result: [Proc] = []
            while let pid = queue.popLast() {
                guard seen.insert(pid).inserted, let proc = byPID[pid] else { continue }
                if !proc.isZombie { result.append(proc) }
                queue.append(contentsOf: children[pid] ?? [])
            }
            return result.sorted { $0.pid < $1.pid }
        }
    }

    /// Reads processes and tty devices; injectable for tests.
    protocol ProcessProbe {
        func snapshot() -> Snapshot?
        func deviceNumber(ofTTY path: String) -> UInt32?
    }

    /// One `sysctl(KERN_PROC_ALL)`: unlike `proc_pidinfo`, it also sees root-owned
    /// processes (`login`, `sudo`), so they can't hide from the guard.
    struct DarwinProcessProbe: ProcessProbe {
        func snapshot() -> Snapshot? {
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
            var size = 0
            guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
            size += size / 8
            var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
            guard sysctl(&mib, 3, &procs, &size, nil, 0) == 0 else { return nil }
            let count = size / MemoryLayout<kinfo_proc>.stride
            return Snapshot(procs.prefix(count).map { info in
                var p = info.kp_proc
                let tdev = info.kp_eproc.e_tdev
                let comm = withUnsafeBytes(of: &p.p_comm) { raw in
                    String(bytes: raw.prefix { $0 != 0 }, encoding: .utf8) ?? ""
                }
                return Proc(
                    pid: p.p_pid, ppid: info.kp_eproc.e_ppid, pgid: info.kp_eproc.e_pgid,
                    tdev: tdev == -1 || tdev == 0 ? nil : UInt32(bitPattern: tdev),
                    comm: comm, isStopped: p.p_stat == SSTOP, isZombie: p.p_stat == SZOMB)
            })
        }

        func deviceNumber(ofTTY path: String) -> UInt32? {
            let full = path.hasPrefix("/dev/") ? path : "/dev/" + path
            var st = stat()
            guard stat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFCHR else { return nil }
            return UInt32(bitPattern: st.st_rdev)
        }
    }

    // MARK: ag

    /// What `ag` reports over clarc-ipc (`state` and `getDraft`).
    struct AgSessionState: Equatable {
        var ready: Bool
        var hostPid: Int
        var status: String?
        var steerText: String
        var othersCount: Int
        var dialog: String?
        var draftText: String
        var hasAttachments: Bool
        /// `ag` saves its draft, attachments and queued steers and restores them on resume,
        /// and has confirmed `ag -r` will resume this session. Its backend runs in a
        /// detached host that ignores SIGHUP, so a running turn survives too. Absent
        /// (older `ag`): false.
        var persistsDrafts = false
        /// The session's title, for naming it in the popover.
        var title: String?

        /// Statuses a SIGHUP loses nothing in. With `persistsDrafts`, a turn mid-flight
        /// (`thinking`, `tool`) carries on in the host; `awaiting` (a question for the user)
        /// and anything unknown still block.
        static let settledStatuses: Set<String> = ["idle", "error", "interrupted"]
        static let resumableStatuses: Set<String> = settledStatuses.union(["thinking", "tool"])

        /// Nil when a SIGHUP loses nothing; otherwise why it would (`"queued"`).
        var blockingReason: String? {
            if !ready || hostPid <= 0 { return "not ready" }
            if let dialog, !dialog.isEmpty { return "dialog open" }
            if status == "awaiting" { return "dialog open" }
            if !persistsDrafts {
                if !steerText.isEmpty || othersCount > 0 { return "queued" }
                if !draftText.isEmpty || hasAttachments { return "unsent draft" }
            }
            let passing = persistsDrafts ? Self.resumableStatuses : Self.settledStatuses
            if let status, !passing.contains(status) { return "running" }
            return nil
        }

        /// Parses the `state` reply alone; nil unless it's `ok`. The draft fields start
        /// empty: `parse(state:draft:)` fills them unless `persistsDrafts`.
        static func parse(state: Data) -> AgSessionState? {
            guard let stateReply = try? JSONSerialization.jsonObject(with: state) as? [String: Any],
                  stateReply["ok"] as? Bool == true,
                  let s = stateReply["state"] as? [String: Any] else { return nil }
            let steer = s["steer"] as? [String: Any]
            return AgSessionState(
                ready: s["ready"] as? Bool ?? false,
                hostPid: (s["hostPid"] as? NSNumber)?.intValue ?? 0,
                status: s["status"] as? String,
                steerText: steer?["text"] as? String ?? "",
                othersCount: (s["others"] as? [Any])?.count ?? 0,
                dialog: s["dialog"] as? String,
                draftText: "",
                hasAttachments: false,
                persistsDrafts: s["persistsDrafts"] as? Bool ?? false,
                title: s["title"] as? String)
        }

        /// Parses both replies. The `getDraft` reply is ignored when `ag` persists drafts;
        /// otherwise nil if it's missing or not `ok`, and a missing `hasAttachments` counts
        /// as attachments (fail closed).
        static func parse(state: Data, draft: Data?) -> AgSessionState? {
            guard var parsed = parse(state: state) else { return nil }
            if parsed.persistsDrafts { return parsed }
            guard let draft,
                  let draftReply = try? JSONSerialization.jsonObject(with: draft) as? [String: Any],
                  draftReply["ok"] as? Bool == true else { return nil }
            parsed.draftText = draftReply["text"] as? String ?? ""
            parsed.hasAttachments = draftReply["hasAttachments"] as? Bool ?? true
            return parsed
        }
    }

    /// Reads resume records and asks `ag` for its state; injectable for tests.
    protocol AgProbe {
        /// The command field of `~/.local/state/ghostty-resume/<surface>`, if any.
        func resumeCommand(surfaceID: UUID) -> String?
        /// Nil when `ag` can't be reached or trusted in time.
        func sessionState(agPID: Int32, tty: String) -> AgSessionState?
    }

    struct LiveAgProbe: AgProbe {
        var resumeDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/state/ghostty-resume")
        var timeout: TimeInterval = 0.2

        func resumeCommand(surfaceID: UUID) -> String? {
            let url = resumeDirectory.appendingPathComponent(surfaceID.uuidString)
            guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return IdleRestartTabGuard.resumeCommand(fromRecord: contents)
        }

        func sessionState(agPID: Int32, tty: String) -> AgSessionState? {
            guard let endpoint = try? ClarcReady.verify(pid: agPID, tty: tty) else { return nil }
            let deadline = Date(timeIntervalSinceNow: timeout)
            func ask(_ op: String) -> Data? {
                let id = "idle-restart-\(op)"
                let line = Data("{\"id\":\"\(id)\",\"op\":\"\(op)\"}\n".utf8)
                return try? ClarcSocket.request(path: endpoint.socketPath, line: line, id: id, deadline: deadline)
            }
            guard let state = ask("state"), let parsed = AgSessionState.parse(state: state) else { return nil }
            // A draft `ag` persists can't be lost, so don't spend the deadline asking.
            if parsed.persistsDrafts { return parsed }
            return AgSessionState.parse(state: state, draft: ask("getDraft"))
        }
    }

    /// `<cwd>\t<command>` (first line).
    static func resumeCommand(fromRecord contents: String) -> String? {
        let line = contents.prefix { !$0.isNewline }
        let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        guard fields.count == 2 else { return nil }
        let command = fields[1].trimmingCharacters(in: .whitespaces)
        return command.isEmpty ? nil : command
    }

    /// True when the command runs `ag` (`ag …`, `if ag --resumable …`, `/path/to/ag …`),
    /// not a stale `claude`/`codex`/`agy` record.
    static func invokesAg(_ command: String) -> Bool {
        command.split(whereSeparator: { $0.isWhitespace || $0 == ";" || $0 == "&" || $0 == "|" || $0 == "(" })
            .contains { token in
                let bare = token.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                return bare == "ag" || bare.hasSuffix("/ag")
            }
    }

    // MARK: Classification

    /// One live surface, as read on the main thread.
    struct SurfaceFacts {
        var id: UUID
        var processExited: Bool
        var ttyName: String?
        /// The tty's foreground process group.
        var foregroundPGID: Int32?
        var promptState: Ghostty.Surface.PromptState
        /// The surface's window is saved for restoration (`WindowSnapshot.includes`).
        var windowRestorable: Bool
        /// The tab's title, naming an `ag` tab whose own title can't be read.
        var title: String?
    }

    /// One blocking tab for the popover. `isAg` is structural: a named `ag` label
    /// (`"SpeechLab Rework (dialog open)"`) needn't mention `ag`.
    struct Blocker: Equatable {
        var label: String
        var isAg: Bool

        init(_ label: String, isAg: Bool = false) {
            self.label = label
            self.isAg = isAg
        }
    }

    enum Verdict: Equatable {
        case safe
        case blocking(String)
        /// An `ag` tab, labelled `"<name> (<reason>)"`.
        case blockingAg(String)

        var blocker: Blocker? {
            switch self {
            case .safe: return nil
            case .blocking(let label): return Blocker(label)
            case .blockingAg(let label): return Blocker(label, isAg: true)
            }
        }
    }

    static let maxAgNameLength = 28

    /// `"<name> (<reason>)"`: the session's title, else the tab's, else `ag`; long names
    /// are cut to `maxAgNameLength` plus `…`.
    static func agLabel(_ reason: String, sessionTitle: String?, surfaceTitle: String?) -> String {
        let name = [sessionTitle, surfaceTitle]
            .lazy
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "ag"
        guard name.count > maxAgNameLength else { return "\(name) (\(reason))" }
        let cut = name.prefix(maxAgNameLength).trimmingCharacters(in: .whitespaces)
        return "\(cut)… (\(reason))"
    }

    /// Classifies one surface given its tty's processes (nil: the probe failed).
    static func classify(_ surface: SurfaceFacts, processes: [Proc]?, restorationEnabled: Bool,
                         agProbe: AgProbe) -> Verdict {
        if surface.processExited { return .safe }
        guard let processes, let tty = surface.ttyName, let foreground = surface.foregroundPGID else {
            return .blocking("unknown")
        }

        // The session's `login` wrapper (parent outside the tty) isn't the user's work.
        let pids = Set(processes.map(\.pid))
        let work = processes.filter { !($0.comm == "login" && !pids.contains($0.ppid)) }
        guard !work.isEmpty else { return .blocking("unknown") }
        let allowedGroups = Set(processes.map(\.pgid))
        guard allowedGroups.contains(foreground) else { return .blocking("unknown") }

        let shells = work.filter { knownShells.contains($0.comm) }
        if work.count == 1, let shell = shells.first {
            guard !shell.isStopped, shell.pgid == foreground else { return .blocking(shell.comm) }
            switch surface.promptState {
            case .atPrompt:
                return .safe
            case .input:
                return .blocking("\(shell.comm) (input)")
            case .noIntegration:
                return .blocking("\(shell.comm) (no integration)")
            case .busy:
                return .blocking("\(shell.comm) (busy)")
            }
        }

        if let ag = work.first(where: { $0.comm == "ag" }) {
            func blocked(_ reason: String, _ state: AgSessionState? = nil) -> Verdict {
                .blockingAg(agLabel(reason, sessionTitle: state?.title, surfaceTitle: surface.title))
            }
            // An editor or pager it spawned (Ctrl+G), or anything beside it.
            guard isLoneAg(ag, in: work) else {
                let others = work.filter { $0.pid != ag.pid && !knownShells.contains($0.comm) }
                return blocked(others.isEmpty ? "busy" : blockingName(others))
            }
            if ag.isStopped { return blocked("stopped") }
            guard restorationEnabled else { return blocked("window restore off") }
            guard surface.windowRestorable else { return blocked("window not restored") }
            guard let command = agProbe.resumeCommand(surfaceID: surface.id), invokesAg(command) else {
                return blocked("not resumable")
            }
            guard let state = agProbe.sessionState(agPID: ag.pid, tty: tty) else {
                return blocked("unreachable")
            }
            return state.blockingReason.map { blocked($0, state) } ?? .safe
        }

        return .blocking(blockingName(work))
    }

    /// `ag` alone, under at most one shell: nothing it runs, nothing beside it.
    private static func isLoneAg(_ ag: Proc, in work: [Proc]) -> Bool {
        let others = work.filter { $0.pid != ag.pid }
        switch others.count {
        case 0: return true
        case 1: return knownShells.contains(others[0].comm) && ag.ppid == others[0].pid
            && !others[0].isStopped
        default: return false
        }
    }

    /// The process to name for a blocking tab: the shallowest one that isn't a shell
    /// (`npm`, not the `node` it runs), or the innermost shell for nested shells.
    static func blockingName(_ work: [Proc]) -> String {
        let pids = Set(work.map(\.pid))
        let byPID = Dictionary(work.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        func depth(_ proc: Proc) -> Int {
            var depth = 0
            var cur = proc.ppid
            while pids.contains(cur), depth < 64, let parent = byPID[cur] {
                depth += 1
                cur = parent.ppid
            }
            return depth
        }
        let ranked = work.map { ($0, depth($0)) }
        if let pick = ranked.filter({ !knownShells.contains($0.0.comm) }).min(by: { $0.1 < $1.1 }) {
            return pick.0.comm
        }
        return ranked.max(by: { $0.1 < $1.1 })?.0.comm ?? "unknown"
    }

    /// Classifies every surface with one process snapshot. `ag` sessions are asked in
    /// parallel so a hung one costs one timeout, not one per tab.
    static func scan(_ surfaces: [SurfaceFacts], probe: ProcessProbe, restorationEnabled: Bool,
                     agProbe: AgProbe) -> [Verdict] {
        let snapshot = surfaces.contains { !$0.processExited } ? probe.snapshot() : nil
        let processes: [[Proc]?] = surfaces.map { surface in
            guard !surface.processExited, let snapshot, let tty = surface.ttyName,
                  let tdev = probe.deviceNumber(ofTTY: tty) else { return nil }
            return snapshot.processes(onTTY: tdev)
        }
        var verdicts = [Verdict](repeating: .blocking("unknown"), count: surfaces.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: surfaces.count) { i in
            let verdict = classify(surfaces[i], processes: processes[i],
                                   restorationEnabled: restorationEnabled, agProbe: agProbe)
            lock.lock()
            verdicts[i] = verdict
            lock.unlock()
        }
        return verdicts
    }

    /// `"ssh, npm"`, or `"ssh, npm, vim +2 more"`.
    static func summarize(_ labels: [String], limit: Int = 3) -> String {
        var unique: [String] = []
        for label in labels where !unique.contains(label) { unique.append(label) }
        let shown = unique.prefix(limit).joined(separator: ", ")
        return unique.count > limit ? "\(shown) +\(unique.count - limit) more" : shown
    }
}

// MARK: Live surfaces

extension IdleRestartTabGuard {
    /// Every live surface in every terminal window, the Quick Terminal included even
    /// while hidden.
    @MainActor
    static func liveSurfaceFacts() -> [SurfaceFacts] {
        var controllers: [BaseTerminalController] = TerminalController.all
        if let appDelegate = NSApp.delegate as? AppDelegate,
           let quick = appDelegate.initializedQuickController,
           !controllers.contains(where: { $0 === quick }) {
            controllers.append(quick)
        }
        var seen = Set<UUID>()
        var facts: [SurfaceFacts] = []
        for controller in controllers {
            for view in controller.surfaceTree where seen.insert(view.id).inserted {
                let model = view.surfaceModel
                facts.append(SurfaceFacts(
                    id: view.id,
                    processExited: view.processExited,
                    ttyName: model?.ttyName,
                    foregroundPGID: model?.foregroundPID.flatMap { Int32(exactly: $0) },
                    promptState: model?.promptState ?? .busy,
                    windowRestorable: WindowSnapshot.includes(controller),
                    title: view.title))
            }
        }
        return facts
    }

    /// Window restoration brings `ag` tabs back after the restart.
    @MainActor
    static func restorationEnabled(config: Ghostty.Config) -> Bool {
        guard config.windowSaveState != "never" else { return false }
        return UserDefaults.ghostty.object(forKey: "NSQuitAlwaysKeepsWindows") as? Bool != false
    }

    /// The blocking tabs across all live surfaces (empty: safe to quit).
    @MainActor
    static func blockers(config: Ghostty.Config, probe: ProcessProbe = DarwinProcessProbe(),
                         agProbe: AgProbe = LiveAgProbe()) -> [Blocker] {
        let verdicts = scan(liveSurfaceFacts(), probe: probe,
                            restorationEnabled: restorationEnabled(config: config), agProbe: agProbe)
        return verdicts.compactMap(\.blocker)
    }
}
