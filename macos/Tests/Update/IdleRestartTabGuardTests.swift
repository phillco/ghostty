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
                        exited: Bool = false, tty: String? = "/dev/ttys005", fg: Int32? = 100) -> TabGuard.SurfaceFacts {
        TabGuard.SurfaceFacts(id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, processExited: exited,
                       ttyName: tty, foregroundPGID: fg, promptState: prompt, windowRestorable: restorable)
    }

    struct FakeAg: TabGuard.AgProbe {
        var command: String? = "if ag --resumable agy 'abc'"
        var state: TabGuard.AgSessionState? = .init(ready: true, hostPid: 9, status: "idle", steerText: "", othersCount: 0,
                                             dialog: nil, draftText: "", hasAttachments: false)
        func resumeCommand(surfaceID: UUID) -> String? { command }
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
                .blocking("ag (window restore off)"))
        // Restoration is on, but this window (Quick Terminal, isRestorable off) isn't saved.
        #expect(Self.classify([Self.login, Self.fish, Self.ag], surface: Self.surface(restorable: false)) ==
                .blocking("ag (window not restored)"))
    }

    @Test func agNeedsMatchingResumeRecord() {
        #expect(Self.classify([Self.login, Self.fish, Self.ag], ag: FakeAg(command: nil)) ==
                .blocking("ag (not resumable)"))
        #expect(Self.classify([Self.login, Self.fish, Self.ag], ag: FakeAg(command: "sid -q -k claude abc")) ==
                .blocking("ag (not resumable)"))
    }

    @Test func agWithChildrenBlocks() {
        // An editor or pager `ag` spawned (Ctrl+G).
        #expect(Self.classify([Self.login, Self.fish, Self.ag, Self.proc(103, 102, "nvim")]) == .blocking("ag"))
        #expect(Self.classify([Self.login, Self.fish, Self.proc(102, 101, "ag", stopped: true)]) ==
                .blocking("ag (stopped)"))
    }

    @Test func agUnsentStateBlocks() {
        var probe = FakeAg()
        func with(_ change: (inout TabGuard.AgSessionState) -> Void) -> TabGuard.Verdict {
            var state = FakeAg().state!
            change(&state)
            probe.state = state
            return Self.classify([Self.login, Self.fish, Self.ag], ag: probe)
        }
        #expect(with { $0.draftText = "half a thought" } == .blocking("ag (unsent draft)"))
        #expect(with { $0.hasAttachments = true } == .blocking("ag (unsent draft)"))
        #expect(with { $0.steerText = "also do x" } == .blocking("ag (queued)"))
        #expect(with { $0.othersCount = 1 } == .blocking("ag (queued)"))
        #expect(with { $0.dialog = "permission" } == .blocking("ag (dialog open)"))
        #expect(with { $0.ready = false } == .blocking("ag (not ready)"))
        #expect(with { $0.hostPid = 0 } == .blocking("ag (not ready)"))
        #expect(with { $0.status = "thinking" } == .blocking("ag (running)"))
        #expect(with { $0.status = "error" } == .safe)
        probe.state = nil
        #expect(Self.classify([Self.login, Self.fish, Self.ag], ag: probe) == .blocking("ag (unreachable)"))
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
        #expect(with { $0.draftText = "x"; $0.dialog = "permission" } == .blocking("ag (dialog open)"))
        #expect(with { $0.draftText = "x"; $0.status = "thinking" } == .blocking("ag (running)"))
        #expect(with { $0.ready = false } == .blocking("ag (not ready)"))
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
        #expect(parsed.blockingLabel == nil)
        #expect(TabGuard.AgSessionState.parse(state: persisting, draft: nil)?.blockingLabel == nil)
        #expect(TabGuard.AgSessionState.parse(state: persisting, draft: failed)?.blockingLabel == nil)
        #expect(TabGuard.AgSessionState.parse(state: persisting, draft: draft)?.blockingLabel == nil)

        // Older `ag` (absent) or explicit false keeps the old protection.
        for legacy in [state(""), state(#""persistsDrafts":false,"#)] {
            #expect(TabGuard.AgSessionState.parse(state: legacy)?.persistsDrafts == false)
            #expect(TabGuard.AgSessionState.parse(state: legacy, draft: nil) == nil)
            #expect(TabGuard.AgSessionState.parse(state: legacy, draft: failed) == nil)
            #expect(TabGuard.AgSessionState.parse(state: legacy, draft: draft)?.blockingLabel == "ag (queued)")
        }
        let noQueue = Data(#"{"id":"s","ok":true,"state":{"ready":true,"hostPid":7,"status":"idle"}}"#.utf8)
        #expect(TabGuard.AgSessionState.parse(state: noQueue, draft: draft)?.blockingLabel == "ag (unsent draft)")
    }

    @Test func parsesAgReplies() throws {
        let state = Data(#"""
        {"id":"s","ok":true,"state":{"ready":true,"hostPid":4242,"status":"idle","dialog":null,
         "steer":{"version":3,"text":""},"others":[]}}
        """#.utf8)
        let draft = Data(#"{"id":"d","ok":true,"text":"","cursor":0,"mode":"prompt","hasAttachments":false}"#.utf8)
        let parsed = try #require(TabGuard.AgSessionState.parse(state: state, draft: draft))
        #expect(parsed.blockingLabel == nil)
        #expect(parsed.hostPid == 4242)
        let failed = Data(#"{"id":"s","ok":false,"error":"rejected"}"#.utf8)
        #expect(TabGuard.AgSessionState.parse(state: failed, draft: draft) == nil)
        // Missing hasAttachments fails closed.
        let noAtt = Data(#"{"id":"d","ok":true,"text":""}"#.utf8)
        #expect(TabGuard.AgSessionState.parse(state: state, draft: noAtt)?.blockingLabel == "ag (unsent draft)")
    }

    @Test func resumeRecords() {
        #expect(TabGuard.resumeCommand(fromRecord: "/Users/x/src\tif ag --resumable agy 'a8'\n") == "if ag --resumable agy 'a8'")
        #expect(TabGuard.resumeCommand(fromRecord: "/Users/x\t\n") == nil)
        #expect(TabGuard.resumeCommand(fromRecord: "garbage") == nil)
        #expect(TabGuard.invokesAg("if ag --resumable agy 'a8'"))
        #expect(TabGuard.invokesAg("/Users/x/bin/pc/ag resume"))
        #expect(TabGuard.invokesAg("cd x; ag"))
        #expect(!TabGuard.invokesAg("sid -q -k claude abc"))
        #expect(!TabGuard.invokesAg("agy --resume x"))
        #expect(!TabGuard.invokesAg("codex resume ag-thing"))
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
