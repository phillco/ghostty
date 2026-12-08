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

/// The per-process socket. Datagrams are read on `queue` (main in the app) in arrival
/// order; each comes with when the kernel queued it, in `ProcessInfo.systemUptime`
/// seconds, so a press made while the main thread was busy still reads as early.
final class TabNavSocket {
    /// `~/.local/state/ghostty-nav`; tests point it elsewhere.
    static var defaultDirectory: String { NSHomeDirectory() + "/.local/state/ghostty-nav" }

    let path: String
    private let queue: DispatchQueue
    private let handler: (TabNav.Command, TimeInterval) -> Void
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?

    enum SocketError: Error {
        case io(String)
    }

    init(
        directory: String = TabNavSocket.defaultDirectory, pid: Int32 = getpid(), queue: DispatchQueue = .main,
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
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_TIMESTAMP_MONOTONIC, &on, socklen_t(MemoryLayout<Int32>.size))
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

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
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

    /// Reads every queued datagram, in order.
    private func drain() {
        while let (data, time) = receive() {
            guard let command = TabNav.parse(data) else { continue }
            handler(command, time)
        }
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// One datagram and when the kernel queued it (else now); nil once empty.
    private func receive() -> (Data, TimeInterval)? {
        var buffer = [UInt8](repeating: 0, count: 128)
        // Room for one cmsghdr plus a UInt64, with alignment slack.
        var control = [UInt8](repeating: 0, count: 64)
        var controlLength = 0
        let count = buffer.withUnsafeMutableBytes { bytes in
            control.withUnsafeMutableBytes { controlBytes in
                var iov = iovec(iov_base: bytes.baseAddress, iov_len: bytes.count)
                return withUnsafeMutablePointer(to: &iov) { iovPointer -> Int in
                    var message = msghdr()
                    message.msg_iov = iovPointer
                    message.msg_iovlen = 1
                    message.msg_control = controlBytes.baseAddress
                    message.msg_controllen = socklen_t(controlBytes.count)
                    let n = recvmsg(fd, &message, 0)
                    controlLength = Int(message.msg_controllen)
                    return n
                }
            }
        }
        guard count >= 0 else { return nil }
        let time = Self.kernelTime(control: control, length: controlLength) ?? ProcessInfo.processInfo.systemUptime
        return (Data(buffer.prefix(count)), time)
    }

    /// `SCM_TIMESTAMP_MONOTONIC`'s `mach_absolute_time`, as uptime seconds.
    static func kernelTime(control: [UInt8], length: Int) -> TimeInterval? {
        let headerSize = MemoryLayout<cmsghdr>.size
        var offset = 0
        while offset + headerSize <= min(length, control.count) {
            let header = control.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: cmsghdr.self) }
            let size = Int(header.cmsg_len)
            guard size >= headerSize else { return nil }
            // CMSG_DATA: the header rounded up to 4-byte alignment.
            let dataOffset = offset + ((headerSize + 3) & ~3)
            if header.cmsg_level == SOL_SOCKET, header.cmsg_type == SCM_TIMESTAMP_MONOTONIC,
               dataOffset + 8 <= control.count {
                let ticks = control.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: dataOffset, as: UInt64.self) }
                let nanos = Double(ticks) * Double(timebase.numer) / Double(timebase.denom)
                return nanos / 1e9
            }
            offset += (size + 3) & ~3
        }
        return nil
    }
}
