import Darwin
import Foundation

// `<scheme>://tty-action?pid=<pid>&token=<opaque>`: a click on an OSC 8 link a local TUI
// printed (ag, agent-feed, commit-scout, any tool) hands its opaque token back to that
// process, and nothing else. AppKit-free so it runs in hostless tests.
//
// Contract, for tool authors:
// - Listen on `~/.local/state/ghostty-action/<own pid>.sock` (directory 0700, yours).
// - Print `ghostty-phil://tty-action?pid=<own pid>&token=<token>` as an OSC 8 link.
//   Tokens are 1–256 of `[A-Za-z0-9._:-]`; map them to actions yourself.
// - A click on it (this fork opens OSC 8 links with or without ⌘) delivers one line,
//   `{"token":"<token>"}\n`, then closes.
//
// Ghostty delivers only for in-surface clicks in a terminal that isn't read-only, only while
// `pid` is ours, live, in the clicked terminal's foreground process group and on its tty,
// and only to a socket whose connected peer is `pid` (LOCAL_PEERPID, getpeereid). External
// opens and every failure drop silently.

/// A parsed tty-action link.
struct TTYActionLink: Equatable {
    var pid: Int32
    var token: String

    static let host = "tty-action"
    static let maxTokenLength = 256

    /// A `tty-action` link in one of our schemes, valid or not, so malformed ones are claimed
    /// and dropped rather than offered to other openers. Read from the raw text, since
    /// URLComponents rejects some malformed forms (`tty-action:abc`) outright.
    static func isOurs(_ string: String, schemes: Set<String>) -> Bool {
        guard let sep = string.range(of: "://") else { return false }
        let scheme = string[..<sep.lowerBound].lowercased()
        guard schemes.contains(scheme), let authority = rawAuthority(string) else { return false }
        let decoded = (authority.removingPercentEncoding ?? String(authority)).lowercased()
        return decoded.contains(host)
    }

    /// Nil unless `string` is exactly `<scheme>://tty-action?pid=<n>&token=<t>`: one of
    /// each, a positive decimal pid, a token of safe characters, nothing else.
    static func parse(_ string: String, schemes: Set<String>) -> TTYActionLink? {
        guard let c = URLComponents(string: string), let scheme = c.scheme?.lowercased(),
              schemes.contains(scheme), c.host?.lowercased() == host,
              c.path.isEmpty || c.path == "/", c.user == nil, c.port == nil, c.fragment == nil,
              let items = c.queryItems, items.count == 2,
              rawAuthority(string)?.lowercased() == host else { return nil }
        func one(_ name: String) -> String? {
            let matches = items.filter { $0.name == name }
            return matches.count == 1 ? matches[0].value : nil
        }
        guard let rawPID = one("pid"), !rawPID.isEmpty, rawPID.count <= 10,
              rawPID.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
              let pid = Int32(rawPID), pid > 0,
              let token = one("token"), isValidToken(token) else { return nil }
        return TTYActionLink(pid: pid, token: token)
    }

    /// The authority exactly as written: URLComponents reads `tty-action:` (an empty port)
    /// and `tty%2Daction` as host `tty-action`, so the parser also checks the raw text.
    private static func rawAuthority(_ string: String) -> Substring? {
        guard let sep = string.range(of: "://") else { return nil }
        return string[sep.upperBound...].prefix { $0 != "?" && $0 != "/" && $0 != "#" }
    }

    static func isValidToken(_ token: String) -> Bool {
        (1...maxTokenLength).contains(token.utf8.count) && token.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
                || b == 0x2E || b == 0x5F || b == 0x3A || b == 0x2D  // . _ : -
        }
    }

    /// The one line delivered: `{"token":"…"}\n`. Tokens need no escaping.
    var line: Data { Data("{\"token\":\"\(token)\"}\n".utf8) }
}

enum TTYActionError: Error, Equatable {
    case notForeground(String)
    case untrusted(String)
    case notListening(String)
    case timeout
    case io(String)
}

/// Process checks: `pid` is ours, live, in the terminal's foreground group, and that terminal
/// is its controlling tty. Its stdio isn't checked: a TUI may redirect it and open
/// `/dev/tty` (whose fd shows that generic path), and the kernel's foreground group on the
/// controlling tty is already what "the job in front on this terminal" means.
enum TTYActionProcess {
    struct Facts: Equatable {
        var pid: Int32
        var pgid: Int32
        var uid: uid_t
        var stat: Int8
        /// The controlling terminal's device (`NODEV` without one).
        var tdev: dev_t
        /// Its foreground process group, as the kernel reports it now.
        var tpgid: Int32
    }

    static func facts(_ pid: Int32) -> Facts? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        return Facts(
            pid: pid, pgid: info.kp_eproc.e_pgid, uid: info.kp_eproc.e_ucred.cr_uid,
            stat: info.kp_proc.p_stat, tdev: info.kp_eproc.e_tdev, tpgid: info.kp_eproc.e_tpgid)
    }

    /// The device number of `/dev/<tty>`, or nil.
    static func device(tty: String) -> dev_t? {
        let path = "/dev/" + ClarcReady.bareTTY(tty)
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFCHR else { return nil }
        return st.st_rdev
    }

    /// The trust decision on gathered facts, separated for tests.
    static func check(_ facts: Facts?, myUID: uid_t, foregroundPGID: Int32, ttyDevice: dev_t?) throws {
        guard let facts else { throw TTYActionError.notForeground("no such process") }
        guard facts.uid == myUID else { throw TTYActionError.untrusted("uid \(facts.uid)") }
        guard facts.stat != Int8(SZOMB), facts.stat != Int8(SSTOP) else {
            throw TTYActionError.notForeground("not running")
        }
        guard foregroundPGID > 0, facts.pgid == foregroundPGID, facts.tpgid == foregroundPGID else {
            throw TTYActionError.notForeground("pgid \(facts.pgid), terminal's \(foregroundPGID)")
        }
        guard let ttyDevice, facts.tdev == ttyDevice else {
            throw TTYActionError.notForeground("not on the clicked tty")
        }
    }

    /// `pid` against the clicked terminal's foreground group and tty, from live facts.
    static func verify(pid: Int32, foregroundPGID: Int32, tty: String) throws {
        try check(facts(pid), myUID: getuid(), foregroundPGID: foregroundPGID, ttyDevice: device(tty: tty))
    }
}

/// Delivering the token to `pid`'s private socket.
enum TTYActionSocket {
    /// `~/.local/state/ghostty-action`; tests point it elsewhere.
    static var directory = NSHomeDirectory() + "/.local/state/ghostty-action"

    static let budget: TimeInterval = 0.5

    static func socketPath(pid: Int32) -> String { "\(directory)/\(pid).sock" }

    /// The directory must be a real directory (not a symlink) of ours that no one else can
    /// write; the socket, a socket of ours.
    static func checkPaths(pid: Int32) throws -> String {
        var st = stat()
        guard lstat(directory, &st) == 0 else { throw TTYActionError.notListening("no directory") }
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid(), st.st_mode & (S_IWGRP | S_IWOTH) == 0 else {
            throw TTYActionError.untrusted("directory type, owner or mode")
        }
        let path = socketPath(pid: pid)
        guard lstat(path, &st) == 0 else { throw TTYActionError.notListening("no socket") }
        guard (st.st_mode & S_IFMT) == S_IFSOCK, st.st_uid == getuid() else {
            throw TTYActionError.untrusted("socket type or owner")
        }
        return path
    }

    /// Connects to `pid`'s socket, proves the peer is `pid` (and ours), runs `recheck`, then
    /// writes `link.line` and closes. Blocking, bounded by `deadline`, never retried; call off
    /// the main thread.
    static func deliver(_ link: TTYActionLink, deadline: Date, recheck: () throws -> Void = {}) throws {
        let path = try checkPaths(pid: link.pid)
        let fd = try connect(path: path, deadline: deadline)
        defer { close(fd) }

        var euid: uid_t = 0, egid: gid_t = 0
        guard getpeereid(fd, &euid, &egid) == 0 else { throw TTYActionError.io("getpeereid \(errno)") }
        guard euid == getuid() else { throw TTYActionError.untrusted("peer uid \(euid)") }
        var peerPID: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peerPID, &len) == 0 else {
            throw TTYActionError.io("LOCAL_PEERPID \(errno)")
        }
        guard peerPID == link.pid else { throw TTYActionError.untrusted("peer pid \(peerPID)") }

        try recheck()

        let line = link.line
        var sent = 0
        while sent < line.count {
            let n = line.withUnsafeBytes { write(fd, $0.baseAddress! + sent, line.count - sent) }
            if n > 0 { sent += n; continue }
            guard n < 0, errno == EAGAIN || errno == EINTR else { throw TTYActionError.io("write \(errno)") }
            try wait(fd, POLLOUT, deadline)
        }
    }

    private static func connect(path: String, deadline: Date) throws -> Int32 {
        var addr = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw TTYActionError.io("path length") }
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TTYActionError.io("socket \(errno)") }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if rc != 0 {
            let err = errno
            guard err == EINPROGRESS || err == EAGAIN else {
                close(fd)
                throw TTYActionError.notListening("connect \(err)")
            }
            do {
                try wait(fd, POLLOUT, deadline)
            } catch {
                close(fd)
                throw error
            }
            var soErr: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len)
            guard soErr == 0 else {
                close(fd)
                throw TTYActionError.notListening("connect \(soErr)")
            }
        }
        return fd
    }

    private static func wait(_ fd: Int32, _ events: Int32, _ deadline: Date) throws {
        let ms = Int32((deadline.timeIntervalSinceNow * 1000).rounded(.up))
        guard ms > 0 else { throw TTYActionError.timeout }
        var p = pollfd(fd: fd, events: Int16(events), revents: 0)
        let r = poll(&p, 1, ms)
        if r == 0 { throw TTYActionError.timeout }
        guard r > 0 else { throw TTYActionError.io("poll \(errno)") }
    }
}

enum TTYAction {
    /// Verifies `link.pid` against the clicked terminal, delivers its token, and re-checks the
    /// foreground group between connecting and writing. Blocking; off the main thread.
    static func run(_ link: TTYActionLink, foregroundPGID: Int32, tty: String,
                    deadline: Date = Date(timeIntervalSinceNow: TTYActionSocket.budget)) throws {
        try TTYActionProcess.verify(pid: link.pid, foregroundPGID: foregroundPGID, tty: tty)
        try TTYActionSocket.deliver(link, deadline: deadline) {
            try TTYActionProcess.verify(pid: link.pid, foregroundPGID: foregroundPGID, tty: tty)
        }
    }
}
