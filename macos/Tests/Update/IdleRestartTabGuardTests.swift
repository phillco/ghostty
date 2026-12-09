import Testing
import Foundation
@testable import Ghostty

struct IdleRestartTabGuardTests {
    typealias TabGuard = IdleRestartTabGuard
    static let tty: UInt32 = 0x1000005

    static func proc(_ pid: Int32, _ ppid: Int32, _ comm: String, pgid: Int32 = 100, tty: UInt32? = tty,
                     stopped: Bool = false, zombie: Bool = false) -> TabGuard.Proc {
        TabGuard.Proc(pid: pid, ppid: ppid, pgid: pgid, tdev: tty, comm: comm, isStopped: stopped, isZombie: zombie)
    }

    /// root `login` (100) → `fish` (101), the usual session.
    static let login = proc(100, 1, "login")
    static let fish = proc(101, 100, "fish")

    static func surface(prompt: Ghostty.Surface.PromptState = .atPrompt, restorable: Bool = true,
                        exited: Bool = false, tty: String? = "/dev/ttys005", fg: Int32? = 100,
                        title: String? = nil) -> TabGuard.SurfaceFacts {
        TabGuard.SurfaceFacts(id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, processExited: exited,
                       ttyName: tty, foregroundPGID: fg, promptState: prompt, windowRestorable: restorable,
                       title: title)
    }

    struct FakeAg: TabGuard.AgProbe {
        var command: String? = "if ag --resumable agy 'abc'"
        var metadata: String?
        var state: TabGuard.AgSessionState? = .init(ready: true, hostPid: 9, status: "idle", steerText: "", othersCount: 0,
                                             dialog: nil, draftText: "", hasAttachments: false)
        func resumeRecord(surfaceID: UUID) -> SurfaceResumeRecord? {
            command.flatMap { SurfaceResumeRecord.parse("/x\t\($0)\n" + (metadata.map { $0 + "\n" } ?? "")) }
        }
        func sessionState(agPID: Int32, tty: String) -> TabGuard.AgSessionState? { state }
    }

    static func classify(_ procs: [TabGuard.Proc]?, surface: TabGuard.SurfaceFacts = surface(), restoration: Bool = true,
                         ag: FakeAg = FakeAg()) -> TabGuard.Verdict {
        TabGuard.classify(surface, processes: procs, restorationEnabled: restoration, agProbe: ag)
    }

    // MARK: Shells

    @Test func idleShellAtPromptIsSafe() {
        #expect(Self.classify([Self.login, Self.fish]) == .safe)
        for shell in ["zsh", "bash", "sh", "dash", "nu", "elvish"] {
            #expect(Self.classify([Self.login, Self.proc(101, 100, shell)]) == .safe)
        }
    }

    @Test func busyShellBlocks() {
        #expect(Self.classify([Self.login, Self.fish], surface: Self.surface(prompt: .busy)) == .blocking("fish (busy)"))
    }

    @Test func unsubmittedInputBlocks() {
        // Typed but not submitted (or no OSC 133;B to prove the prompt empty).
        #expect(Self.classify([Self.login, Self.fish], surface: Self.surface(prompt: .input)) == .blocking("fish (input)"))
    }

    @Test func noIntegrationShellBlocks() {
        // Without OSC 133 nothing proves the line editor is empty.
        #expect(Self.classify([Self.login, Self.proc(101, 100, "sh")], surface: Self.surface(prompt: .noIntegration)) ==
                .blocking("sh (no integration)"))
    }

    @Test func shellPromptDoesntNeedRestoration() {
        // A plain shell loses nothing, so a Quick Terminal or non-restorable window is fine.
        #expect(Self.classify([Self.login, Self.fish], surface: Self.surface(restorable: false), restoration: false) ==
                .safe)
    }

    @Test func backgroundAndStoppedJobsBlock() {
        // `sleep &` at the prompt.
        #expect(Self.classify([Self.login, Self.fish, Self.proc(102, 101, "sleep", pgid: 102)]) == .blocking("sleep"))
        // Ctrl-Z'd vim.
        #expect(Self.classify([Self.login, Self.fish, Self.proc(102, 101, "vim", pgid: 102, stopped: true)]) ==
                .blocking("vim"))
        // A pipeline whose leader died: the rest still runs.
        #expect(Self.classify([Self.login, Self.fish, Self.proc(103, 1, "grep", pgid: 102)]) == .blocking("grep"))
    }

    @Test func childThatDroppedTheTTYStillBlocks() {
        let snapshot = TabGuard.Snapshot([Self.login, Self.fish, Self.proc(102, 101, "nohup-thing", tty: nil)])
        let procs = snapshot.processes(onTTY: Self.tty)
        #expect(procs.map(\.pid) == [100, 101, 102])
        #expect(Self.classify(procs) == .blocking("nohup-thing"))
    }

    @Test func zombiesDontCount() {
        let snapshot = TabGuard.Snapshot([Self.login, Self.fish, Self.proc(102, 101, "x", zombie: true)])
        #expect(Self.classify(snapshot.processes(onTTY: Self.tty)) == .safe)
    }

    @Test func otherTTYsIgnored() {
        let snapshot = TabGuard.Snapshot([Self.login, Self.fish, Self.proc(200, 1, "ssh", tty: 99)])
        #expect(snapshot.processes(onTTY: Self.tty).map(\.pid) == [100, 101])
    }

    @Test func foregroundGroupMustBeTheShells() {
        #expect(Self.classify([Self.login, Self.fish], surface: Self.surface(fg: 555)) == .blocking("unknown"))
        #expect(Self.classify([Self.login, Self.fish], surface: Self.surface(fg: nil)) == .blocking("unknown"))
    }

    @Test func namesTheShallowestCommand() {
        let procs = [Self.login, Self.fish, Self.proc(102, 101, "npm", pgid: 102), Self.proc(103, 102, "node", pgid: 102)]
        #expect(Self.classify(procs) == .blocking("npm"))
        #expect(Self.classify([Self.login, Self.fish, Self.proc(102, 101, "ssh", pgid: 102)]) == .blocking("ssh"))
        #expect(Self.classify([Self.login, Self.fish, Self.proc(102, 101, "tmux", pgid: 102)]) == .blocking("tmux"))
        #expect(Self.classify([Self.login, Self.fish, Self.proc(102, 101, "claude")]) == .blocking("claude"))
        #expect(Self.classify([Self.login, Self.fish, Self.proc(102, 101, "codex")]) == .blocking("codex"))
        // Nested shells name the innermost.
        #expect(Self.classify([Self.login, Self.fish, Self.proc(102, 101, "bash", pgid: 102)]) == .blocking("bash"))
    }

    @Test func failsClosed() {
        #expect(Self.classify(nil) == .blocking("unknown"))
        #expect(Self.classify([Self.login, Self.fish], surface: Self.surface(tty: nil)) == .blocking("unknown"))
        #expect(Self.classify([Self.login]) == .blocking("unknown"))
        #expect(Self.classify(nil, surface: Self.surface(exited: true)) == .safe)
    }

    // MARK: ag

    static let ag = proc(102, 101, "ag")

    @Test func idleResumableAgIsSafe() {
        #expect(Self.classify([Self.login, Self.fish, Self.ag], surface: Self.surface(prompt: .busy)) == .safe)
        // `ag` run directly as the tab's command (no shell).
        #expect(Self.classify([Self.login, Self.proc(102, 100, "ag")], surface: Self.surface(prompt: .busy)) == .safe)
    }

    @Test func agNeedsRestoration() {
        #expect(Self.classify([Self.login, Self.fish, Self.ag], restoration: false) ==
                .blockingAg("ag (window restore off)"))
        // Restoration is on, but this window (Quick Terminal, isRestorable off) isn't saved.
        #expect(Self.classify([Self.login, Self.fish, Self.ag], surface: Self.surface(restorable: false)) ==
                .blockingAg("ag (window not restored)"))
    }

    @Test func agNeedsMatchingResumeRecord() {
        #expect(Self.classify([Self.login, Self.fish, Self.ag], ag: FakeAg(command: nil)) ==
                .blockingAg("ag (not resumable)"))
        #expect(Self.classify([Self.login, Self.fish, Self.ag], ag: FakeAg(command: "sid -q -k claude abc")) ==
                .blockingAg("ag (not resumable)"))
    }

    @Test func agWithChildrenBlocks() {
        // An editor or pager `ag` spawned (Ctrl+G).
        #expect(Self.classify([Self.login, Self.fish, Self.ag, Self.proc(103, 102, "nvim")]) == .blockingAg("ag (nvim)"))
        #expect(Self.classify([Self.login, Self.fish, Self.proc(102, 101, "ag", stopped: true)]) ==
                .blockingAg("ag (stopped)"))
    }

    @Test func agUnsentStateBlocks() {
        var probe = FakeAg()
        func with(_ change: (inout TabGuard.AgSessionState) -> Void) -> TabGuard.Verdict {
            var state = FakeAg().state!
            change(&state)
            probe.state = state
            return Self.classify([Self.login, Self.fish, Self.ag], ag: probe)
        }
        #expect(with { $0.draftText = "half a thought" } == .blockingAg("ag (unsent draft)"))
        #expect(with { $0.hasAttachments = true } == .blockingAg("ag (unsent draft)"))
        #expect(with { $0.steerText = "also do x" } == .blockingAg("ag (queued)"))
        #expect(with { $0.othersCount = 1 } == .blockingAg("ag (queued)"))
        #expect(with { $0.dialog = "permission" } == .blockingAg("ag (dialog open)"))
        #expect(with { $0.ready = false } == .blockingAg("ag (not ready)"))
        #expect(with { $0.hostPid = 0 } == .blockingAg("ag (not ready)"))
        #expect(with { $0.status = "thinking" } == .blockingAg("ag (running)"))
        #expect(with { $0.status = "error" } == .safe)
        probe.state = nil
        #expect(Self.classify([Self.login, Self.fish, Self.ag], ag: probe) == .blockingAg("ag (unreachable)"))
    }

    @Test func agPersistingDraftsAllowsUnsentState() {
        var probe = FakeAg()
        func with(_ change: (inout TabGuard.AgSessionState) -> Void) -> TabGuard.Verdict {
            var state = FakeAg().state!
            state.persistsDrafts = true
            change(&state)
            probe.state = state
            return Self.classify([Self.login, Self.fish, Self.ag], ag: probe)
        }
        #expect(with { $0.draftText = "half a thought"; $0.hasAttachments = true } == .safe)
        #expect(with { $0.steerText = "also do x"; $0.othersCount = 2 } == .safe)
        #expect(with { $0.draftText = "x"; $0.dialog = "permission" } == .blockingAg("ag (dialog open)"))
        #expect(with { $0.draftText = "x"; $0.status = "thinking" } == .safe)
        #expect(with { $0.ready = false } == .blockingAg("ag (not ready)"))
    }

    /// `ag`'s host survives the SIGHUP and `ag -r` reattaches, so a resumable turn
    /// mid-flight passes; anything waiting on the user or unrecognised doesn't.
    @Test func agPersistingDraftsAllowsRunningTurn() {
        func verdict(_ change: (inout TabGuard.AgSessionState) -> Void) -> TabGuard.Verdict {
            var state = FakeAg().state!
            state.persistsDrafts = true
            state.title = "SpeechLab Rework"
            change(&state)
            return Self.classify([Self.login, Self.fish, Self.ag], ag: FakeAg(state: state))
        }
        for status in ["thinking", "tool", "idle", "error", "interrupted"] {
            #expect(verdict { $0.status = status } == .safe, "\(status)")
        }
        #expect(verdict { $0.status = nil } == .safe)
        #expect(verdict { $0.status = "awaiting" } == .blockingAg("SpeechLab Rework (dialog open)"))
        #expect(verdict { $0.status = "thinking"; $0.dialog = "permission" } ==
                .blockingAg("SpeechLab Rework (dialog open)"))
        #expect(verdict { $0.status = "compacting" } == .blockingAg("SpeechLab Rework (running)"))
        #expect(verdict { $0.status = "" } == .blockingAg("SpeechLab Rework (running)"))
        #expect(verdict { $0.status = "tool"; $0.hostPid = 0 } == .blockingAg("SpeechLab Rework (not ready)"))
        #expect(verdict { $0.status = "thinking"; $0.ready = false } == .blockingAg("SpeechLab Rework (not ready)"))
    }

    @Test func agNotPersistingDraftsBlocksRunningTurn() {
        for status in ["thinking", "tool", "awaiting", "compacting"] {
            var state = FakeAg().state!
            state.status = status
            state.title = "Fix CI"
            let expected = status == "awaiting" ? "Fix CI (dialog open)" : "Fix CI (running)"
            #expect(Self.classify([Self.login, Self.fish, Self.ag], ag: FakeAg(state: state)) == .blockingAg(expected))
        }
    }

    // MARK: ag names

    @Test func agBlockersNamedBySessionThenTabTitle() {
        var busy = FakeAg().state!
        busy.dialog = "permission"
        let procs = [Self.login, Self.fish, Self.ag]
        let titled = Self.surface(title: "  tab title \n")

        // The session's own title wins.
        busy.title = " SpeechLab Rework "
        #expect(Self.classify(procs, surface: titled, ag: FakeAg(state: busy)) ==
                .blockingAg("SpeechLab Rework (dialog open)"))
        // A blank or missing session title falls back to the tab's.
        for blank in [nil, "", "   "] as [String?] {
            busy.title = blank
            #expect(Self.classify(procs, surface: titled, ag: FakeAg(state: busy)) ==
                    .blockingAg("tab title (dialog open)"))
            #expect(Self.classify(procs, ag: FakeAg(state: busy)) == .blockingAg("ag (dialog open)"))
            #expect(Self.classify(procs, surface: Self.surface(title: " "), ag: FakeAg(state: busy)) ==
                    .blockingAg("ag (dialog open)"))
        }

        // No state to read: the tab's title.
        #expect(Self.classify(procs, surface: titled, ag: FakeAg(state: nil)) == .blockingAg("tab title (unreachable)"))
        #expect(Self.classify(procs, surface: titled, ag: FakeAg(command: nil)) ==
                .blockingAg("tab title (not resumable)"))
        #expect(Self.classify([Self.login, Self.fish, Self.proc(102, 101, "ag", stopped: true)], surface: titled) ==
                .blockingAg("tab title (stopped)"))
        #expect(Self.classify(procs, surface: titled, restoration: false) ==
                .blockingAg("tab title (window restore off)"))
        #expect(Self.classify(procs + [Self.proc(103, 102, "nvim")], surface: titled) ==
                .blockingAg("tab title (nvim)"))
    }

    @Test func longAgNamesAreTruncated() {
        let long = "Refactor the idle restart tab guard for hosts"
        #expect(TabGuard.agLabel("running", sessionTitle: long, surfaceTitle: nil) ==
                "Refactor the idle restart ta… (running)")
        // Exactly the limit isn't cut; trailing space before the cut is dropped.
        let exact = String(repeating: "x", count: TabGuard.maxAgNameLength)
        #expect(TabGuard.agLabel("queued", sessionTitle: exact, surfaceTitle: nil) == "\(exact) (queued)")
        #expect(TabGuard.agLabel("queued", sessionTitle: "Refactor the idle restart   tab guard", surfaceTitle: nil) ==
                "Refactor the idle restart… (queued)")
        #expect(TabGuard.agLabel("stopped", sessionTitle: nil, surfaceTitle: long) ==
                "Refactor the idle restart ta… (stopped)")
    }

    @Test func blockersCarryAgness() {
        #expect(TabGuard.Verdict.safe.blocker == nil)
        #expect(TabGuard.Verdict.blocking("ssh").blocker == TabGuard.Blocker("ssh"))
        #expect(TabGuard.Verdict.blockingAg("SpeechLab (queued)").blocker ==
                TabGuard.Blocker("SpeechLab (queued)", isAg: true))
    }

    @Test func parsesPersistsDrafts() throws {
        func state(_ persists: String) -> Data {
            Data(#"{"id":"s","ok":true,"state":{"ready":true,"hostPid":7,"status":"idle",\#(persists)"steer":{"text":"go"},"others":[1]}}"#.utf8)
        }
        let draft = Data(#"{"id":"d","ok":true,"text":"wip","hasAttachments":true}"#.utf8)
        let failed = Data(#"{"id":"d","ok":false,"error":"rejected"}"#.utf8)

        // Persisting `ag`: the draft reply is ignored, even missing or failed.
        let persisting = state(#""persistsDrafts":true,"#)
        let parsed = try #require(TabGuard.AgSessionState.parse(state: persisting))
        #expect(parsed.persistsDrafts)
        #expect(parsed.blockingReason == nil)
        #expect(TabGuard.AgSessionState.parse(state: persisting, draft: nil)?.blockingReason == nil)
        #expect(TabGuard.AgSessionState.parse(state: persisting, draft: failed)?.blockingReason == nil)
        #expect(TabGuard.AgSessionState.parse(state: persisting, draft: draft)?.blockingReason == nil)

        // Older `ag` (absent) or explicit false keeps the old protection.
        for legacy in [state(""), state(#""persistsDrafts":false,"#)] {
            #expect(TabGuard.AgSessionState.parse(state: legacy)?.persistsDrafts == false)
            #expect(TabGuard.AgSessionState.parse(state: legacy, draft: nil) == nil)
            #expect(TabGuard.AgSessionState.parse(state: legacy, draft: failed) == nil)
            #expect(TabGuard.AgSessionState.parse(state: legacy, draft: draft)?.blockingReason == "queued")
        }
        let noQueue = Data(#"{"id":"s","ok":true,"state":{"ready":true,"hostPid":7,"status":"idle"}}"#.utf8)
        #expect(TabGuard.AgSessionState.parse(state: noQueue, draft: draft)?.blockingReason == "unsent draft")
    }

    @Test func parsesAgReplies() throws {
        let state = Data(#"""
        {"id":"s","ok":true,"state":{"ready":true,"hostPid":4242,"status":"idle","dialog":null,
         "steer":{"version":3,"text":""},"others":[]}}
        """#.utf8)
        let draft = Data(#"{"id":"d","ok":true,"text":"","cursor":0,"mode":"prompt","hasAttachments":false}"#.utf8)
        let parsed = try #require(TabGuard.AgSessionState.parse(state: state, draft: draft))
        #expect(parsed.blockingReason == nil)
        #expect(parsed.hostPid == 4242)
        #expect(parsed.title == nil)
        let titled = Data(#"{"id":"s","ok":true,"state":{"ready":true,"hostPid":1,"status":"tool","title":"Fix CI","persistsDrafts":true}}"#.utf8)
        let resumable = try #require(TabGuard.AgSessionState.parse(state: titled))
        #expect(resumable.title == "Fix CI")
        #expect(resumable.blockingReason == nil)
        let failed = Data(#"{"id":"s","ok":false,"error":"rejected"}"#.utf8)
        #expect(TabGuard.AgSessionState.parse(state: failed, draft: draft) == nil)
        // Missing hasAttachments fails closed.
        let noAtt = Data(#"{"id":"d","ok":true,"text":""}"#.utf8)
        #expect(TabGuard.AgSessionState.parse(state: state, draft: noAtt)?.blockingReason == "unsent draft")
    }

    @Test func resumeRecordsMustBeAgs() {
        let procs = [Self.login, Self.fish, Self.ag]
        // `ag` as another command's argument isn't an `ag` record.
        #expect(Self.classify(procs, ag: FakeAg(command: "echo ag")) == .blockingAg("ag (not resumable)"))
        // New `ag` records carry v1 JSON on line 2, whatever line 1 runs.
        #expect(Self.classify(procs, ag: FakeAg(command: "fish-resume x", metadata: #"{"v":1,"sid":"s"}"#)) == .safe)
        #expect(Self.classify(procs, ag: FakeAg(command: "fish-resume x", metadata: #"{"v":2}"#)) ==
                .blockingAg("ag (not resumable)"))
    }

    // MARK: Scan

    struct FakeProbe: TabGuard.ProcessProbe {
        var procs: [TabGuard.Proc]?
        var devices: [String: UInt32]
        func snapshot() -> TabGuard.Snapshot? { procs.map(TabGuard.Snapshot.init) }
        func deviceNumber(ofTTY path: String) -> UInt32? { devices[path] }
    }

    @Test func scanClassifiesEverySurface() {
        let other: UInt32 = 0x1000006
        let probe = FakeProbe(procs: [Self.login, Self.fish,
                                      Self.proc(200, 1, "login", pgid: 200, tty: other),
                                      Self.proc(201, 200, "zsh", pgid: 200, tty: other),
                                      Self.proc(202, 201, "ssh", pgid: 202, tty: other)],
                              devices: ["/dev/ttys005": Self.tty, "/dev/ttys006": other])
        let surfaces = [Self.surface(),
                        Self.surface(tty: "/dev/ttys006", fg: 202),
                        Self.surface(tty: "/dev/ttys007"),
                        Self.surface(exited: true)]
        let verdicts = TabGuard.scan(surfaces, probe: probe, restorationEnabled: true, agProbe: FakeAg())
        #expect(verdicts == [.safe, .blocking("ssh"), .blocking("unknown"), .safe])
    }

    @Test func scanFailsClosedWithoutSnapshot() {
        let probe = FakeProbe(procs: nil, devices: ["/dev/ttys005": Self.tty])
        #expect(TabGuard.scan([Self.surface()], probe: probe, restorationEnabled: true, agProbe: FakeAg()) ==
                [.blocking("unknown")])
    }

    @Test func liveProbeReadsThisProcess() throws {
        let snapshot = try #require(TabGuard.DarwinProcessProbe().snapshot())
        let me = try #require(snapshot.byPID[getpid()])
        #expect(me.ppid == getppid())
        // Root-owned processes are visible too (launchd).
        #expect(snapshot.byPID[1] != nil)
    }

    @Test func summaries() {
        #expect(TabGuard.summarize(["ssh", "npm", "ssh"]) == "ssh, npm")
        #expect(TabGuard.summarize(["a", "b", "c", "d", "e"]) == "a, b, c +2 more")
    }
}
