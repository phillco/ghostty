import AppKit
import Foundation
import GhosttyKit
import Testing
@testable import Ghostty

/// End to end in the test host: a real terminal window runs a tool that prints a
/// `tty-action` OSC 8 link, and ⌘-clicks go through `SurfaceView`'s own mouse handlers,
/// the core's link detection, `open_url` and `MsgLink` to the tool's socket. Opens a
/// window and needs python3, so it runs only with `GHOSTTY_E2E_TTY_ACTION=1`
/// (`TEST_RUNNER_GHOSTTY_E2E_TTY_ACTION=1 xcodebuild test …`).
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["GHOSTTY_E2E_TTY_ACTION"] == "1"))
struct TTYActionSurfaceTests {
    /// Per run: the helper, its logs, and the socket directory (`TTYActionSocket.directory`
    /// points here for the test, not at the real one). Short: sun_path holds 104 bytes.
    private let work = "/private/tmp/gta-\(UUID().uuidString.prefix(8))"
    private var sockets: String { work + "/sock" }
    private var log: String { work + "/helper.ndjson" }
    private var backgroundLog: String { work + "/background.ndjson" }

    /// `helper.py LOG SOCKDIR [bg]`: ten rows of one 60-column link, a row of plain text,
    /// then it waits for Enter. On Enter a background child keeps the listener (same
    /// LOCAL_PEERPID) while the link's pid exits. With `bg` (run as a background job) it
    /// stays alive without reading the terminal, so it isn't stopped by SIGTTIN: a click
    /// on its link can only be refused by the foreground check.
    private static let helper = #"""
    import json, os, socket, sys, threading, time
    LOG, sockdir = sys.argv[1], sys.argv[2]
    background = len(sys.argv) > 3 and sys.argv[3] == "bg"
    os.makedirs(sockdir, mode=0o700, exist_ok=True); os.chmod(sockdir, 0o700)
    pid = os.getpid(); path = f"{sockdir}/{pid}.sock"
    if os.path.exists(path): os.unlink(path)
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); srv.bind(path); os.chmod(path, 0o600); srv.listen(4)
    def log(**kw):
        with open(LOG, "a") as f: f.write(json.dumps(dict(t=time.time(), pid=pid, me=os.getpid(), **kw)) + "\n")
    def serve():
        while True:
            c, _ = srv.accept(); data = b""; c.settimeout(2)
            try:
                while (chunk := c.recv(4096)): data += chunk
            except OSError: pass
            c.close(); log(event="received", data=data.decode(errors="replace"))
    url = f"ghostty-phil://tty-action?pid={pid}&token=tok-accept-1"
    link = f"\x1b]8;;{url}\x1b\\" + "[ ACCEPT tok-accept-1 ]".ljust(60, "=") + "\x1b]8;;\x1b\\"
    sys.stdout.write("\x1b[2J\x1b[H" + "\r\n".join([link] * 10) + "\r\n")
    sys.stdout.write("plain: alpha beta gamma delta epsilon\r\n"); sys.stdout.flush()
    log(event="start", tty=os.ttyname(0))
    threading.Thread(target=serve, daemon=True).start()
    if background:
        while True: time.sleep(60)
    sys.stdin.readline()
    if os.fork() == 0:
        os.setsid()
        for fd in (0, 1, 2): os.close(fd)
        log(event="linger"); serve()
    log(event="exit"); os._exit(0)
    """#

    private func events(_ file: String? = nil) -> [[String: Any]] {
        guard let text = try? String(contentsOfFile: file ?? log, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    private func has(_ event: String, in file: String? = nil) -> Bool {
        events(file).contains { $0["event"] as? String == event }
    }
    private func received(in file: String? = nil) -> [String] {
        events(file).filter { $0["event"] as? String == "received" }.compactMap { $0["data"] as? String }
    }

    private func settle(_ seconds: Double = 0.3) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    }

    private func wait(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            await settle(0.1)
        }
        return condition()
    }

    /// A mouse event at `cell` (column, row from the top; fractions land inside the cell).
    private func event(_ type: NSEvent.EventType, _ view: Ghostty.SurfaceView, cell: (Double, Double),
                       flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let surface = try #require(view.surface)
        let size = ghostty_surface_size(surface)
        let scale = view.window?.backingScaleFactor ?? 2
        let x = Double(size.cell_width_px) / scale * cell.0
        let yFromTop = Double(size.cell_height_px) / scale * cell.1
        let inView = NSPoint(x: x, y: view.frame.height - yFromTop)
        let inWindow = view.convert(inView, to: nil)
        return try #require(NSEvent.mouseEvent(
            with: type, location: inWindow, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func click(_ view: Ghostty.SurfaceView, cell: (Double, Double), flags: NSEvent.ModifierFlags) async throws {
        view.mouseMoved(with: try event(.mouseMoved, view, cell: cell, flags: flags))
        await settle(0.1)
        view.mouseDown(with: try event(.leftMouseDown, view, cell: cell, flags: flags))
        view.mouseUp(with: try event(.leftMouseUp, view, cell: cell, flags: flags))
    }

    @Test func commandClickDeliversOnlyToTheForegroundTool() async throws {
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        try Self.helper.write(toFile: work + "/helper.py", atomically: true, encoding: .utf8)
        let realSockets = TTYActionSocket.directory
        TTYActionSocket.directory = sockets
        defer {
            TTYActionSocket.directory = realSockets
            // The lingering listener and the background tool; the rest exited on their own.
            let survivors = events().filter { $0["event"] as? String == "linger" }
                + events(backgroundLog).filter { $0["event"] as? String == "start" }
            for entry in survivors {
                if let me = entry["me"] as? Int { kill(pid_t(me), SIGKILL) }
            }
            try? FileManager.default.removeItem(atPath: work)
        }

        let ghostty = try #require((NSApp.delegate as? AppDelegate)?.ghostty)
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/bash --noprofile --norc"
        config.environmentVariables = ["PS1": "$ ", "HISTFILE": "/dev/null", "BASH_SILENCE_DEPRECATION_WARNING": "1"]
        let controller = TerminalController.newWindow(ghostty, withBaseConfig: config, background: true)
        let view = try #require(controller.surfaceTree.root?.leaves().first)
        #expect(await wait(5) { view.surface != nil && view.surfaceModel?.ttyName != nil })
        let model = try #require(view.surfaceModel)
        await settle(1)

        model.sendText("python3 \(work)/helper.py \(log) \(sockets)\r")
        #expect(await wait(10) { has("start") }, "helper should start")
        await settle(0.5)

        // A read-only terminal takes no input, tty actions included.
        let action = "toggle_readonly"
        #expect(ghostty_surface_binding_action(try #require(view.surface), action, UInt(action.utf8.count)))
        #expect(await wait(2) { view.readonly })
        try await click(view, cell: (20.5, 4.5), flags: .command)
        await settle(1)
        #expect(received().isEmpty, "read-only must not deliver")
        #expect(ghostty_surface_binding_action(try #require(view.surface), action, UInt(action.utf8.count)))
        #expect(await wait(2) { !view.readonly })

        // ⌘-click: exactly the token line, once.
        let token = "{\"token\":\"tok-accept-1\"}\n"
        try await click(view, cell: (20.5, 4.5), flags: .command)
        #expect(await wait(5) { !received().isEmpty }, "⌘-click should deliver")
        await settle(0.5)
        #expect(received() == [token])

        // This fork opens OSC 8 links on a plain click too (`Surface.zig` `linkAtPos`):
        // still an in-surface click, so it delivers the same way.
        try await click(view, cell: (20.5, 4.5), flags: [])
        #expect(await wait(5) { received().count == 2 }, "a plain in-surface click delivers too")
        #expect(received() == [token, token])

        // Drag-selecting plain text (row 10) still selects.
        view.mouseMoved(with: try event(.mouseMoved, view, cell: (0.2, 10.5)))
        view.mouseDown(with: try event(.leftMouseDown, view, cell: (0.2, 10.5)))
        view.mouseDragged(with: try event(.leftMouseDragged, view, cell: (20.5, 10.5)))
        view.mouseUp(with: try event(.leftMouseUp, view, cell: (20.5, 10.5)))
        await settle(0.3)
        let surface = try #require(view.surface)
        #expect(ghostty_surface_has_selection(surface))
        var selected = ghostty_text_s()
        #expect(ghostty_surface_read_selection(surface, &selected))
        let selection = selected.text.map { String(cString: $0) } ?? ""
        ghostty_surface_free_text(surface, &selected)
        #expect(selection.contains("alpha beta"), "selected: \(selection)")

        // Scrolling the viewport doesn't trigger anything either.
        for delta in [-3.0, 3.0] {
            if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(delta),
                                wheel2: 0, wheel3: 0),
               let scroll = NSEvent(cgEvent: cg) {
                view.scrollWheel(with: scroll)
            }
        }
        await settle(0.3)
        #expect(received().count == 2)

        // Back to the shell; the listener lingers but the tool left the foreground.
        model.sendText("\r")
        #expect(await wait(5) { has("linger") && has("exit") })
        model.sendText("echo READY\r")
        #expect(await wait(5) { view.cachedVisibleContents.get().contains("\nREADY") })
        let before = view.cachedVisibleContents.get()

        try await click(view, cell: (20.5, 4.5), flags: .command)
        await settle(2)
        #expect(received() == [token, token], "no delivery once the tool exited")
        await settle(0.1)
        #expect(view.cachedVisibleContents.get() == before, "nothing may reach the shell")

        // A live tool of ours on this tty, listening, but a background job: refused by the
        // foreground check alone.
        model.sendText("python3 \(work)/helper.py \(backgroundLog) \(sockets) bg &\r")
        #expect(await wait(10) { has("start", in: backgroundLog) }, "background helper should start")
        await settle(0.5)
        let bgPID = try #require(events(backgroundLog).first?["pid"] as? Int)
        #expect(kill(pid_t(bgPID), 0) == 0, "the background tool is alive")
        try await click(view, cell: (20.5, 4.5), flags: .command)
        await settle(2)
        #expect(received(in: backgroundLog).isEmpty, "a background job must not receive")
        #expect(kill(pid_t(bgPID), 0) == 0, "and is still alive, so only the foreground check refused it")

        model.sendText("exit\r")
        await settle(1)
        controller.window?.close()
    }
}
