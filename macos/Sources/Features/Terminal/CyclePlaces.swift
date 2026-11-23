import AppKit

/// Reports the focused tab to the cycle-apps daemon (Phil's system-wide window history behind
/// the Razer trigger and its hold menu). Hidden tabs aren't AX windows the daemon can raise, so
/// each tab is a "place" whose URL (`<scheme>://tab?id=<tab id>`) brings it back.
/// Protocol (shared with Clarc-observer): one line per change over ~/.local/state/cycle-apps.sock,
/// "place\t<window>\t<key>\t<title>\t<url>\n", then a 1-byte ack. A missing daemon is a no-op.
@MainActor
final class CyclePlaces: NSObject {
    static let shared = CyclePlaces()

    private let queue = DispatchQueue(label: "ghostty.cycle-places", qos: .utility)
    private let socketPath = NSHomeDirectory() + "/.local/state/cycle-apps.sock"
    private var lastSent = ""
    private var titleObservation: NSKeyValueObservation?

    private var scheme: String? {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        return (types?.first?["CFBundleURLSchemes"] as? [String])?.first
    }

    /// Handles `<scheme>://` URLs. An Apple Event handler, not `application(_:open:)`, which
    /// would stop AppKit calling `application(_:openFile:)`.
    func install() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL))
    }

    /// A tab became key: report it now and whenever its title changes while it stays key.
    func focused(_ controller: TerminalController) {
        guard let window = controller.window else { return }
        report(controller)
        titleObservation = window.observe(\.title) { [weak self, weak controller] window, _ in
            MainActor.assumeIsolated {
                guard let self, let controller, window.isKeyWindow else { return }
                self.report(controller)
            }
        }
    }

    private func report(_ controller: TerminalController) {
        guard let window = controller.window, let scheme else { return }
        let id = ScriptTab.stableID(controller: controller)
        var c = URLComponents()
        c.scheme = scheme
        c.host = "tab"
        c.queryItems = [URLQueryItem(name: "id", value: id)]
        guard let url = c.url?.absoluteString else { return }
        let title = window.title
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let line = "place\t\(window.windowNumber)\t\(id)\t\(title)\t\(url)\n"
        guard line != lastSent else { return }
        lastSent = line
        let path = socketPath
        queue.async { Self.send(line, to: path) }
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        if let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
           FocusLink.handle(string) {
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let c = URLComponents(string: string),
              c.scheme == scheme, c.host == "tab",
              let id = c.queryItems?.first(where: { $0.name == "id" })?.value,
              let controller = TerminalController.all.first(where: { ScriptTab.stableID(controller: $0) == id }),
              let window = controller.window else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private nonisolated static func send(_ line: String, to socketPath: String) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        // A daemon that goes away mid-write gives EPIPE, not a SIGPIPE that kills the app.
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socketPath.utf8CString)
        guard path.count <= MemoryLayout.size(ofValue: addr.sun_path) else { return }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            path.withUnsafeBytes { buf.copyMemory(from: $0) }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard ok == 0 else { return }
        let bytes = Array(line.utf8)
        guard write(fd, bytes, bytes.count) == bytes.count else { return }
        var ack: UInt8 = 0
        _ = read(fd, &ack, 1)
    }
}
