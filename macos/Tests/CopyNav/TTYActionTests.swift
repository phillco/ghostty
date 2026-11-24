import Darwin
import Foundation
import Testing
@testable import Ghostty

private let schemes: Set<String> = ["ghostty-phil", "ghostty-phil-test"]

struct TTYActionLinkTests {
    @Test func parsesValidLinks() {
        #expect(TTYActionLink.parse("ghostty-phil://tty-action?pid=4242&token=tok-accept-1", schemes: schemes)
            == TTYActionLink(pid: 4242, token: "tok-accept-1"))
        #expect(TTYActionLink.parse("Ghostty-Phil-Test://TTY-Action?token=a.b_c:D-9&pid=1", schemes: schemes)
            == TTYActionLink(pid: 1, token: "a.b_c:D-9"))
        let long = String(repeating: "x", count: TTYActionLink.maxTokenLength)
        #expect(TTYActionLink.parse("ghostty-phil://tty-action?pid=7&token=\(long)", schemes: schemes)?.token == long)
    }

    @Test(arguments: [
        "ghostty-phil://tty-action?pid=0&token=t",
        "ghostty-phil://tty-action?pid=-5&token=t",
        "ghostty-phil://tty-action?pid=+5&token=t",
        "ghostty-phil://tty-action?pid=5x&token=t",
        "ghostty-phil://tty-action?pid=99999999999&token=t",
        "ghostty-phil://tty-action?pid=&token=t",
        "ghostty-phil://tty-action?token=t",
        "ghostty-phil://tty-action?pid=5",
        "ghostty-phil://tty-action?pid=5&token=",
        "ghostty-phil://tty-action?pid=5&token=a%20b",
        "ghostty-phil://tty-action?pid=5&token=a%0Ab",
        "ghostty-phil://tty-action?pid=5&token=a%22b",
        "ghostty-phil://tty-action?pid=5&token=a/b",
        "ghostty-phil://tty-action?pid=5&token=%C3%A9",
        "ghostty-phil://tty-action?pid=5&token=t&pid=6",
        "ghostty-phil://tty-action?pid=5&token=t&token=u",
        "ghostty-phil://tty-action?pid=5&token=t&cmd=rm",
        "ghostty-phil://tty-action/extra?pid=5&token=t",
        "ghostty-phil://tty-action?pid=5&token=t#frag",
        "ghostty-phil://user@tty-action?pid=5&token=t",
        "ghostty-phil://tty-action:80?pid=5&token=t",
        "ghostty-phil://tty-action:?pid=5&token=t",
        "ghostty-phil://tty-action:/?pid=5&token=t",
        "ghostty-phil://@tty-action?pid=5&token=t",
        "ghostty-phil://tty%2Daction?pid=5&token=t",
        "ghostty-phil://tty-action.?pid=5&token=t",
        "https://tty-action?pid=5&token=t",
        "ghostty-phil://copy?pid=5&token=t",
    ])
    func rejectsMalformedLinks(_ url: String) {
        #expect(TTYActionLink.parse(url, schemes: schemes) == nil)
    }

    @Test func rejectsOversizedTokens() {
        let long = String(repeating: "x", count: TTYActionLink.maxTokenLength + 1)
        #expect(TTYActionLink.parse("ghostty-phil://tty-action?pid=7&token=\(long)", schemes: schemes) == nil)
    }

    @Test func claimsMalformedLinksOfOurs() {
        #expect(TTYActionLink.isOurs("ghostty-phil://tty-action?pid=0", schemes: schemes))
        #expect(TTYActionLink.isOurs("ghostty-phil-test://tty-action", schemes: schemes))
        for malformed in ["ghostty-phil://tty-action.?pid=5&token=t", "ghostty-phil://tty-action:abc?pid=5&token=t",
                          "ghostty-phil://tty-action:?pid=5&token=t", "ghostty-phil://x@tty-action?pid=5&token=t",
                          "ghostty-phil://tty%2Daction?pid=5&token=t", "GHOSTTY-PHIL://TTY-ACTION:99999999?token=t"] {
            #expect(TTYActionLink.isOurs(malformed, schemes: schemes), "\(malformed)")
            #expect(TTYActionLink.parse(malformed, schemes: schemes) == nil, "\(malformed)")
        }
        #expect(!TTYActionLink.isOurs("ghostty-phil://copy?pid=1&gen=a&seg=1", schemes: schemes))
        #expect(!TTYActionLink.isOurs("https://tty-action?pid=5&token=t", schemes: schemes))
    }

    @Test func deliversOnlyTheToken() {
        #expect(TTYActionLink(pid: 1, token: "tok-accept-1").line == Data(#"{"token":"tok-accept-1"}"#.utf8 + [0x0A]))
    }

    @MainActor
    @Test func externalOpensAreConsumedAndDropped() {
        #expect(MsgLink.handleExternal("ghostty-phil://tty-action?pid=\(getpid())&token=t"))
        #expect(MsgLink.handleExternal("ghostty-phil://tty-action?pid=0"))
        // Without a surface a click is consumed too.
        #expect(MsgLink.handleClick("ghostty-phil://tty-action?pid=\(getpid())&token=t", view: nil))
    }
}

struct TTYActionProcessTests {
    private let me = getuid()

    private func facts(uid: uid_t? = nil, pgid: Int32 = 50, tpgid: Int32 = 50, tdev: dev_t = 9,
                       stat: Int8 = Int8(SRUN)) -> TTYActionProcess.Facts {
        .init(pid: 51, pgid: pgid, uid: uid ?? getuid(), stat: stat, tdev: tdev, tpgid: tpgid)
    }

    private func check(_ f: TTYActionProcess.Facts?, fg: Int32 = 50, dev: dev_t? = 9) -> TTYActionError? {
        do {
            try TTYActionProcess.check(f, myUID: me, foregroundPGID: fg, ttyDevice: dev)
            return nil
        } catch {
            return error as? TTYActionError
        }
    }

    @Test func acceptsAForegroundProcessOnTheTTY() {
        #expect(check(facts()) == nil)
    }

    @Test func rejectsEverythingElse() {
        #expect(check(nil) != nil)
        #expect(check(facts(uid: me &+ 1)) != nil)
        #expect(check(facts(stat: Int8(SZOMB))) != nil)
        #expect(check(facts(stat: Int8(SSTOP))) != nil)
        // A background group, or one the terminal no longer has in front.
        #expect(check(facts(pgid: 49)) != nil)
        #expect(check(facts(tpgid: 49)) != nil)
        #expect(check(facts(), fg: 0) != nil)
        // Another controlling terminal, or none.
        #expect(check(facts(tdev: 8)) != nil)
        #expect(check(facts(tdev: -1)) != nil)
        #expect(check(facts(), dev: nil) != nil)
    }

    @Test func liveCheckRejectsANonForegroundProcess() {
        // The test runner isn't in the foreground group of a terminal it doesn't have.
        #expect(throws: TTYActionError.self) {
            try TTYActionProcess.verify(pid: getpid(), foregroundPGID: getpgrp() &+ 1, tty: "ttys999")
        }
        #expect(throws: TTYActionError.self) {
            try TTYActionProcess.verify(pid: Int32.max, foregroundPGID: getpgrp(), tty: "ttys000")
        }
    }
}

/// Real `AF_UNIX` sockets: the listener is this process, so `LOCAL_PEERPID` is `getpid()`.
@Suite(.serialized)
final class TTYActionSocketTests {
    private let root: String
    private let saved = TTYActionSocket.directory

    init() throws {
        // Short: sun_path holds 104 bytes.
        root = "/private/tmp/gta-\(UUID().uuidString.prefix(8))"
        try #require(mkdir(root, 0o700) == 0)
        try #require(mkdir(root + "/dir", 0o700) == 0)
        TTYActionSocket.directory = root + "/dir"
    }

    deinit {
        TTYActionSocket.directory = saved
        try? FileManager.default.removeItem(atPath: root)
    }

    private final class Listener: @unchecked Sendable {
        let fd: Int32
        init(path: String) throws {
            fd = socket(AF_UNIX, SOCK_STREAM, 0)
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                raw.copyBytes(from: bytes)
                raw[bytes.count] = 0
            }
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            try #require(bound == 0)
            try #require(listen(fd, 4) == 0)
        }

        /// Everything one connection sends, until it closes; nil without one.
        func receive(timeoutMs: Int32 = 3000) -> Data? {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, timeoutMs) == 1 else { return nil }
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return nil }
            defer { Darwin.close(c) }
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var out = Data()
            var chunk = [UInt8](repeating: 0, count: 512)
            while true {
                let n = read(c, &chunk, chunk.count)
                if n <= 0 { return out }
                out.append(contentsOf: chunk[0..<n])
            }
        }

        private var closed = false
        private let lock = NSLock()

        func close() {
            lock.lock()
            defer { lock.unlock() }
            guard !closed else { return }
            closed = true
            Darwin.close(fd)
        }

        deinit { close() }
    }

    private func deadline() -> Date { Date(timeIntervalSinceNow: TTYActionSocket.budget) }

    @Test func deliversTheTokenToTheVerifiedPeer() async throws {
        let pid = getpid()
        let listener = try Listener(path: TTYActionSocket.socketPath(pid: pid))
        let received = Task.detached { listener.receive() }
        try TTYActionSocket.deliver(TTYActionLink(pid: pid, token: "tok-accept-1"), deadline: deadline())
        #expect(await received.value == Data(#"{"token":"tok-accept-1"}"#.utf8 + [0x0A]))
    }

    @Test func refusesAPeerThatIsntThePID() async throws {
        // A live pid of ours, but the socket is served by this process.
        let other = getppid()
        let listener = try Listener(path: TTYActionSocket.socketPath(pid: other))
        let received = Task.detached { listener.receive() }
        #expect(throws: TTYActionError.untrusted("peer pid \(getpid())")) {
            try TTYActionSocket.deliver(TTYActionLink(pid: other, token: "t"), deadline: self.deadline())
        }
        #expect(await received.value == Data())
    }

    @Test func aFailedRecheckWritesNothing() async throws {
        let pid = getpid()
        let listener = try Listener(path: TTYActionSocket.socketPath(pid: pid))
        let received = Task.detached { listener.receive() }
        #expect(throws: TTYActionError.notForeground("moved on")) {
            try TTYActionSocket.deliver(TTYActionLink(pid: pid, token: "t"), deadline: self.deadline()) {
                throw TTYActionError.notForeground("moved on")
            }
        }
        #expect(await received.value == Data())
    }

    @Test func refusesASymlinkedDirectory() throws {
        let real = TTYActionSocket.directory
        let link = root + "/link"
        try #require(symlink(real, link) == 0)
        TTYActionSocket.directory = link
        defer { TTYActionSocket.directory = real }
        let listener = try Listener(path: real + "/\(getpid()).sock")
        defer { listener.close() }
        #expect(throws: TTYActionError.untrusted("directory type, owner or mode")) {
            try TTYActionSocket.deliver(TTYActionLink(pid: getpid(), token: "t"), deadline: self.deadline())
        }
    }

    @Test(arguments: [0o720, 0o702, 0o777] as [mode_t])
    func refusesAWritableDirectory(mode: mode_t) throws {
        let dir = TTYActionSocket.directory
        try #require(chmod(dir, mode) == 0)
        defer { chmod(dir, 0o700) }
        let listener = try Listener(path: TTYActionSocket.socketPath(pid: getpid()))
        defer { listener.close() }
        #expect(throws: TTYActionError.untrusted("directory type, owner or mode")) {
            try TTYActionSocket.deliver(TTYActionLink(pid: getpid(), token: "t"), deadline: self.deadline())
        }
    }

    @Test func refusesANonSocket() throws {
        let path = TTYActionSocket.socketPath(pid: getpid())
        try #require(FileManager.default.createFile(atPath: path, contents: Data()))
        #expect(throws: TTYActionError.untrusted("socket type or owner")) {
            try TTYActionSocket.deliver(TTYActionLink(pid: getpid(), token: "t"), deadline: self.deadline())
        }
    }

    @Test func aStaleOrMissingSocketIsAQuietNoOp() throws {
        let link = TTYActionLink(pid: getpid(), token: "t")
        #expect(throws: TTYActionError.notListening("no socket")) {
            try TTYActionSocket.deliver(link, deadline: self.deadline())
        }
        // The tool exited without unlinking: the file is there, nothing listens.
        let listener = try Listener(path: TTYActionSocket.socketPath(pid: getpid()))
        listener.close()
        #expect(throws: TTYActionError.notListening("connect \(ECONNREFUSED)")) {
            try TTYActionSocket.deliver(link, deadline: self.deadline())
        }
        TTYActionSocket.directory = root + "/missing"
        #expect(throws: TTYActionError.notListening("no directory")) {
            try TTYActionSocket.deliver(link, deadline: self.deadline())
        }
    }

    @Test func runRefusesAProcessOutsideTheForeground() throws {
        let pid = getpid()
        let listener = try Listener(path: TTYActionSocket.socketPath(pid: pid))
        defer { listener.close() }
        #expect(throws: TTYActionError.self) {
            try TTYAction.run(TTYActionLink(pid: pid, token: "t"), foregroundPGID: getpgrp() &+ 1, tty: "ttys999")
        }
    }
}
