import Darwin
import Foundation

// Previous/next tab from a voice/hotkey tool (Talon), without the Window menu's AX round
// trip. AppKit-free so it runs in hostless tests.
//
// Contract, for senders:
// - Each Ghostty process binds an `AF_UNIX` `SOCK_DGRAM` socket at
//   `~/.local/state/ghostty-nav/<pid>.sock` (directory 0700, socket 0600).
// - Send one short ASCII datagram per event, non-blocking (`sendto`):
//   `next tap` / `prev tap`  a single press (bare `next` / `prev` too);
//   `next repeat` / `prev repeat`  a held key's repeats;
//   `commit`  the key was released: land on the highlighted tab now.
// - `ENOENT` / `ECONNREFUSED` means an older build (or none): fall back to the menu.
// Datagrams are handled strictly in order, none coalesced, only while Ghostty is the
// active app.

enum TabNav {
    enum Direction: Equatable {
        case next, previous
    }

    enum Command: Equatable {
        /// `repeating`: a held key's repeat rather than a press.
        case step(Direction, repeating: Bool)
        case commit
    }

    /// One datagram's command; nil for anything else. Case and surrounding
    /// whitespace (a trailing newline from `echo`) don't matter.
    static func parse(_ text: String) -> Command? {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        guard let verb = words.first, words.count <= 2 else { return nil }
        let modifier = words.count == 2 ? String(words[1]) : "tap"
        if verb == "commit" { return words.count == 1 ? .commit : nil }
        let direction: Direction
        switch verb {
        case "next": direction = .next
        case "prev", "previous": direction = .previous
        default: return nil
        }
        switch modifier {
        case "tap": return .step(direction, repeating: false)
        case "repeat": return .step(direction, repeating: true)
        default: return nil
        }
    }

    static func parse(_ data: Data) -> Command? {
        guard data.count <= 64, let text = String(data: data, encoding: .utf8) else { return nil }
        return parse(text)
    }
}

/// The per-process socket. A private serial queue reads each datagram as it arrives and
/// stamps it then (`ProcessInfo.systemUptime` seconds; Darwin's `AF_UNIX` sockets carry
/// no kernel timestamps), then hands it to the main run loop in arrival order, so
/// a press made while the main thread was busy still reads as early.
final class TabNavSocket {
    /// `~/.local/state/ghostty-nav`; tests point it elsewhere.
    static var defaultDirectory: String { NSHomeDirectory() + "/.local/state/ghostty-nav" }

    let path: String
    /// Where commands are handled; nil: the main run loop (see `onMainRunLoop`).
    private let queue: DispatchQueue?
    private let reader = DispatchQueue(label: "ghostty.tab-nav.reader", qos: .userInteractive)
    private let handler: (TabNav.Command, TimeInterval) -> Void
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?

    enum SocketError: Error {
        case io(String)
    }

    init(
        directory: String = TabNavSocket.defaultDirectory, pid: Int32 = getpid(), queue: DispatchQueue? = nil,
        handler: @escaping (TabNav.Command, TimeInterval) -> Void
    ) {
        path = "\(directory)/\(pid).sock"
        self.queue = queue
        self.handler = handler
    }

    deinit { stop() }

    func start() throws {
        guard fd < 0 else { return }
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(directory, 0o700)

        var addr = sockaddr_un()
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < capacity else { throw SocketError.io("path too long") }
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
        }

        let fd = socket(AF_UNIX, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw SocketError.io("socket \(errno)") }
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // A held key at 50 ms queues a few datagrams behind a slow switch; never drop them.
        var size: Int32 = 64 * 1024
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))

        // A stale socket from a crashed run with our (reused) pid.
        unlink(path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let error = errno
            close(fd)
            throw SocketError.io("bind \(error)")
        }
        chmod(path, 0o600)
        self.fd = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: reader)
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    /// Unbinds and removes the socket file.
    func stop() {
        guard fd >= 0 else { return }
        if let source {
            source.cancel()
        } else {
            close(fd)
        }
        source = nil
        fd = -1
        unlink(path)
    }

    /// Runs `block` on the main thread the way an input event's handler runs: as a run
    /// loop block, not a main-queue one. A tab switch's own follow-ups (AppKit and Ghostty
    /// queue the terminal's focus with `DispatchQueue.main.async` once a window becomes
    /// key) then run before the frame commits, as they do after a key or menu press;
    /// from inside a main-queue block they'd wait out the commit (~30 ms at 40 tabs).
    /// Blocks run in the order they were added.
    static func onMainRunLoop(_ block: @escaping () -> Void) {
        let loop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(loop)
    }

    /// Reads every queued datagram, in order, stamping each as it's read; runs on `reader`.
    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 128)
        while true {
            let count = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            guard count >= 0 else { return }
            let time = ProcessInfo.processInfo.systemUptime
            guard let command = TabNav.parse(Data(buffer.prefix(count))) else { continue }
            // Serial reader to one target queue: handled in arrival order.
            let block = { [handler] in handler(command, time) }
            if let queue { queue.async(execute: block) } else { Self.onMainRunLoop(block) }
        }
    }
}
