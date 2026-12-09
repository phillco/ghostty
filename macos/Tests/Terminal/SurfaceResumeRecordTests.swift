import AppKit
import Foundation
import Testing
@testable import Ghostty

struct SurfaceResumeRecordTests {
    typealias Record = SurfaceResumeRecord

    // MARK: Parsing

    @Test func parsesLineOneAndAgMetadata() {
        let old = Record.parse("/Users/x/src\tif ag --resumable agy 'a8'\n")
        #expect(old == Record(cwd: "/Users/x/src", command: "if ag --resumable agy 'a8'", hasAgMetadata: false))
        #expect(old?.isAg == true)

        let new = Record.parse("/Users/x/src\tag -r s1\n" + #"{"v":1,"cwd":"/Users/x/src","backend":"claude","sid":"s1"}"# + "\n")
        #expect(new?.hasAgMetadata == true)
        #expect(new?.cwd == "/Users/x/src")

        // Line 2 decides alone: a v1 record is `ag`'s even if line 1 doesn't name it.
        #expect(Record.parse("/x\tresume-it\n" + #"{"v":1,"sid":"s1"}"#)?.isAg == true)
        // …but only when it names a session.
        #expect(Record.parse("/x\tresume-it\n" + #"{"v":1}"#)?.isAg == false)
        #expect(Record.parse("/x\tresume-it\n" + #"{"v":1,"sid":""}"#)?.isAg == false)
        #expect(Record.parse("/x\tresume-it\n" + #"{"v":2}"#)?.isAg == false)
        #expect(Record.parse("/x\tresume-it\nnot json\n")?.isAg == false)
        #expect(Record.parse("/x\tclaude --resume abc\r\n")?.command == "claude --resume abc")
    }

    @Test func malformedRecordsAreNotMarkers() {
        #expect(Record.parse("") == nil)
        #expect(Record.parse("garbage") == nil)
        #expect(Record.parse("/Users/x\t\n") == nil)
        #expect(Record.parse("\tag\n") == nil)
        #expect(Record.parse("/tmp\t\nresume-agent\n") == nil)
    }

    @Test func strictAgCommandDetection() {
        for command in [
            "ag", "ag -r abc", "if ag --resumable agy 'a8'", "/Users/x/bin/pc/ag resume", "cd x; ag",
            "cd x && ag -r s", "and ag", "command ag --resume-surface X", "FOO=1 ag", "env FOO=1 ag",
            "begin; ag; end", "'ag' -r s", "test -d x; or ag", "exec /opt/bin/ag",
        ] {
            #expect(Record.commandInvokesAg(command), "\(command)")
        }
        for command in [
            "sid -q -k claude abc", "agy --resume x", "codex resume ag-thing", "echo ag", "sid ag",
            "claude --resume ag", "echo 'x; ag'", "printf \"ag\"", "agent", "cd ag", "/x/rag go",
            "claude --resume=/x/ag",
        ] {
            #expect(!Record.commandInvokesAg(command), "\(command)")
        }
    }

    // MARK: Location

    @Test func directoryHonorsEnvironment() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(Record.directory(environment: [:]).path == home.appendingPathComponent(".local/state/ghostty-resume").path)
        #expect(Record.directory(environment: ["GHOSTTY_RESUME_DIR": ""]).path ==
                home.appendingPathComponent(".local/state/ghostty-resume").path)
        #expect(Record.directory(environment: ["GHOSTTY_RESUME_DIR": "/tmp/r"]).path == "/tmp/r")
        #expect(Record.directory(environment: ["GHOSTTY_RESUME_DIR": "~/r"]).path == home.appendingPathComponent("r").path)
        #expect(Record.directory(environment: ["GHOSTTY_RESUME_DIR": "rel/dir"]).path ==
                home.appendingPathComponent(".local/state/ghostty-resume").path)
    }

    @Test func loadReadsOnlyRegularFiles() throws {
        let dir = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        #expect(Record.load(id, in: dir) == nil)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(id.uuidString), withIntermediateDirectories: false)
        #expect(Record.load(id, in: dir) == nil)

        let other = UUID()
        try Data("/tmp\tag -r s\n".utf8).write(to: dir.appendingPathComponent(other.uuidString))
        #expect(Record.load(other, in: dir)?.isAg == true)
    }

    // MARK: Restored surface configuration

    @MainActor
    @Test func restoredSurfaceGetsNativeResume() throws {
        let dir = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cwd = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: cwd) }
        let id = UUID()
        try Data("\(cwd.path)\tag -r s\n".utf8).write(to: dir.appendingPathComponent(id.uuidString))
        let launch = SurfaceResumeLaunch(directory: dir, disabled: false)

        // Terminal restoration: the record's cwd wins over the saved pwd.
        let restored = SurfaceResumeLaunch.$current.withValue(launch) {
            Ghostty.SurfaceView.restoredConfiguration(pwd: "/tmp", uuid: id)
        }
        #expect(restored.workingDirectory == cwd.path)
        #expect(restored.environmentVariables["GHOSTTY_PHIL_RESUME_SURFACE"] == id.uuidString)
        // The launcher that actually runs (hook or `fish -C`) claims the resume.
        #expect(restored.environmentVariables["__GHOSTTY_RESUME_DONE"] == nil)

        // Quick Terminal and fresh surfaces decode without the context.
        let quick = Ghostty.SurfaceView.restoredConfiguration(pwd: "/tmp", uuid: id)
        #expect(quick.workingDirectory == "/tmp")
        #expect(quick.environmentVariables.isEmpty)
        #expect(SurfaceResumeLaunch.current == nil)
    }

    @Test func restoredSurfaceFallsBackToSavedPwd() throws {
        let dir = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let launch = SurfaceResumeLaunch(directory: dir, disabled: false)

        // The record's cwd is gone: still resume, from the saved pwd.
        let gone = UUID()
        try Data("/nonexistent/\(UUID().uuidString)\tag -r s\n".utf8).write(to: dir.appendingPathComponent(gone.uuidString))
        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = "/tmp"
        launch.apply(to: &config, id: gone)
        #expect(config.workingDirectory == "/tmp")
        #expect(config.environmentVariables["GHOSTTY_PHIL_RESUME_SURFACE"] == gone.uuidString)

        // Not an `ag` record (stale claude marker), or none at all: untouched.
        let claude = UUID()
        try Data("/\tclaude --resume x\n".utf8).write(to: dir.appendingPathComponent(claude.uuidString))
        for id in [claude, UUID()] {
            var plain = Ghostty.SurfaceConfiguration()
            plain.workingDirectory = "/tmp"
            launch.apply(to: &plain, id: id)
            #expect(plain.workingDirectory == "/tmp")
            #expect(plain.environmentVariables.isEmpty)
        }
    }

    @Test func disabledSuppressesNativeAndHookResume() throws {
        let dir = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        try Data("/\tag -r s\n".utf8).write(to: dir.appendingPathComponent(id.uuidString))
        let launch = SurfaceResumeLaunch(environment: ["GHOSTTY_RESUME_DIR": dir.path, "GHOSTTY_RESUME_DISABLED": "1"])
        #expect(launch.disabled)
        #expect(launch.directory.path == dir.path)

        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = "/tmp"
        launch.apply(to: &config, id: id)
        #expect(config.workingDirectory == "/tmp")
        #expect(config.environmentVariables["GHOSTTY_PHIL_RESUME_SURFACE"] == nil)
        #expect(config.environmentVariables["__GHOSTTY_RESUME_DONE"] == id.uuidString)

        #expect(!SurfaceResumeLaunch(environment: ["GHOSTTY_RESUME_DISABLED": ""]).disabled)
    }

    // MARK: WindowSnapshot dedup

    @MainActor
    @Test func snapshotNeverRecreatesALiveOrRecreatedUUID() {
        let (a, b, c, d) = ("A", "B", "C", "D")
        var live: [String: Int] = [a: 0]
        var made: [Int] = []
        var anchors: [Int?] = []
        var next = 1
        // Saved tabs: [B], [A], [B, C], [C], [D], [D]. [B, C] shares B with the recreated
        // [B] and is skipped whole, so [C] alone still needs its PTY; the second [D] doesn't.
        WindowSnapshot.restoreTabs([[b], [a], [b, c], [c], [d], [d]], live: &live) { t, anchor, _ in
            made.append(t)
            anchors.append(anchor)
            defer { next += 1 }
            return next
        }
        #expect(made == [0, 3, 4])
        #expect(anchors == [0, 1, 2])
        #expect(live == [a: 0, b: 1, c: 2, d: 3])

        // A second saved window sharing a recreated UUID adds nothing.
        var again: [Int] = []
        WindowSnapshot.restoreTabs([[d], [c]], live: &live) { t, _, _ in
            again.append(t)
            return 9
        }
        #expect(again == [])
    }

    @MainActor
    @Test func snapshotKeepsSavedOrderAroundSurvivors() {
        var live: [String: String] = ["S": "survivor"]
        var calls: [String] = []
        WindowSnapshot.restoreTabs([["1"], ["2"], ["S"], ["3"]], live: &live) { t, anchor, ordered in
            calls.append("\(t)@\(anchor ?? "nil")\(ordered == .below ? "<" : ">")")
            return "w\(t)"
        }
        #expect(calls == ["1@survivor<", "0@w1<", "3@survivor>"])

        // A failed recreate keeps the previous anchor.
        var none: [String: String] = [:]
        calls = []
        WindowSnapshot.restoreTabs([["1"], ["2"], ["3"]], live: &none) { t, anchor, _ in
            calls.append("\(t)@\(anchor ?? "nil")")
            return t == 1 ? nil : "w\(t)"
        }
        #expect(calls == ["0@nil", "1@w0", "2@w0"])
        #expect(none["2"] == nil)
    }

    @Test func idleGuardProbeHonorsDisable() throws {
        let dir = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        try Data("/\tag -r s\n".utf8).write(to: dir.appendingPathComponent(id.uuidString))
        var probe = IdleRestartTabGuard.LiveAgProbe()
        probe.resumeLaunch = SurfaceResumeLaunch(directory: dir, disabled: false)
        #expect(probe.resumeRecord(surfaceID: id)?.isAg == true)
        probe.resumeLaunch = SurfaceResumeLaunch(directory: dir, disabled: true)
        #expect(probe.resumeRecord(surfaceID: id) == nil)
    }

    // MARK: WindowRestorePolicy

    @Test func restorePolicyKeepsAnyAgentMarker() throws {
        let dir = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (claude, ag, shell) = (UUID().uuidString, UUID().uuidString, UUID().uuidString)
        // Markers aren't `ag`-only: a claude tab is kept even though `ag` won't resume it.
        try Data("/tmp\tclaude --resume x\n".utf8).write(to: dir.appendingPathComponent(claude))
        try Data("/tmp\tx\n{\"v\":1}\n".utf8).write(to: dir.appendingPathComponent(ag))
        var policy = WindowRestorePolicy(allowedTabs: nil, closedSurfaces: [], pinnedSurfaces: [],
                                         resumeDirectory: dir)
        #expect(policy.allowsTab([claude], fromAppKit: false) == true)
        #expect(policy.allowsTab([ag], fromAppKit: false) == true)
        #expect(policy.allowsTab([shell], fromAppKit: false) == false)
        policy.didRestoreTab([ag])
        #expect(policy.allowsTab([ag], fromAppKit: true) == false)
    }

    private static func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir.resolvingSymlinksInPath()
    }
}
