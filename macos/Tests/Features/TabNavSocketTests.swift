import Darwin
import Foundation
import Testing
@testable import Ghostty

struct TabNavSocketTests {
    @Test(arguments: [
        ("next tap", TabNav.Command.step(.next, repeating: false)),
        ("prev tap", .step(.previous, repeating: false)),
        ("next repeat", .step(.next, repeating: true)),
        ("prev repeat", .step(.previous, repeating: true)),
        ("next", .step(.next, repeating: false)),
        ("prev", .step(.previous, repeating: false)),
        ("previous repeat", .step(.previous, repeating: true)),
        ("commit", .commit),
        ("  NEXT Repeat\n", .step(.next, repeating: true)),
        ("commit\n", .commit),
    ])
    func parses(text: String, command: TabNav.Command) {
        #expect(TabNav.parse(text) == command)
    }

    @Test(arguments: ["", "nxt", "next hold", "next tap now", "commit now", "tap", "prev\u{0}"])
    func rejects(text: String) {
        #expect(TabNav.parse(text) == nil)
    }

    @Test func rejectsOversizedAndBinaryDatagrams() {
        #expect(TabNav.parse(Data(repeating: 0x20, count: 65)) == nil)
        #expect(TabNav.parse(Data([0xff, 0xfe])) == nil)
        #expect(TabNav.parse(Data("next".utf8)) == .step(.next, repeating: false))
    }

    // MARK: Socket

    /// A short private directory: `sun_path` holds 104 bytes.
    private func makeDirectory() -> String {
        let dir = "/tmp/gnav-\(getpid())-\(UInt32.random(in: 0...UInt32.max))"
        return dir + "/nav"
    }

    private func send(_ text: String, to path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_DGRAM, 0)
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8) }
        let sent = text.withCString { ptr in
            withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, ptr, strlen(ptr), 0, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
        }
        return sent < 0 ? errno : 0
    }

    private final class Received: @unchecked Sendable {
        let lock = NSLock()
        var items: [(TabNav.Command, TimeInterval)] = []
        func append(_ item: (TabNav.Command, TimeInterval)) {
            lock.lock()
            items.append(item)
            lock.unlock()
        }
        var snapshot: [(TabNav.Command, TimeInterval)] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }
    }

    private func wait(for count: Int, in received: Received) {
        for _ in 0..<200 where received.snapshot.count < count { usleep(10_000) }
    }

    @Test func deliversInOrderWithArrivalTimes() throws {
        let dir = makeDirectory()
        let received = Received()
        let socket = TabNavSocket(directory: dir, pid: 4242, queue: DispatchQueue(label: "nav-test")) {
            received.append(($0, $1))
        }
        try socket.start()
        defer { socket.stop() }

        let before = ProcessInfo.processInfo.systemUptime
        let script = ["next tap", "next repeat", "bogus", "next repeat", "prev repeat", "commit"]
        for text in script { #expect(send(text, to: socket.path) == 0) }
        wait(for: 5, in: received)
        let after = ProcessInfo.processInfo.systemUptime

        let items = received.snapshot
        #expect(items.map(\.0) == [
            .step(.next, repeating: false), .step(.next, repeating: true), .step(.next, repeating: true),
            .step(.previous, repeating: true), .commit,
        ])
        // Arrival times, on the same clock as `systemUptime` and in order.
        for (_, time) in items { #expect(time >= before - 0.001 && time <= after + 0.001) }
        #expect(zip(items, items.dropFirst()).allSatisfy { $0.1 <= $1.1 })
    }

    @Test func stampsArrivalWhileTheHandlerQueueIsBusy() throws {
        let dir = makeDirectory()
        let received = Received()
        let queue = DispatchQueue(label: "nav-busy")
        let socket = TabNavSocket(directory: dir, pid: 4246, queue: queue) { received.append(($0, $1)) }
        try socket.start()
        defer { socket.stop() }
        // The main thread is busy switching tabs: the press must still read as early.
        queue.suspend()
        let sent = ProcessInfo.processInfo.systemUptime
        #expect(send("next tap", to: socket.path) == 0)
        usleep(200_000)
        let resumed = ProcessInfo.processInfo.systemUptime
        queue.resume()
        wait(for: 1, in: received)
        let time = try #require(received.snapshot.first?.1)
        #expect(time >= sent - 0.001)
        #expect(time < resumed - 0.1)
    }

    @Test func deliversOnTheMainRunLoopInOrder() throws {
        let dir = makeDirectory()
        let received = Received()
        let onMain = Received()
        let socket = TabNavSocket(directory: dir, pid: 4247) { command, time in
            received.append((command, time))
            if Thread.isMainThread { onMain.append((command, time)) }
        }
        try socket.start()
        defer { socket.stop() }
        let script = ["next tap", "prev repeat", "next repeat", "commit"]
        for text in script { #expect(send(text, to: socket.path) == 0) }
        wait(for: 4, in: received)
        #expect(received.snapshot.map(\.0) == script.compactMap(TabNav.parse))
        #expect(onMain.snapshot.count == 4)
    }

    @Test func manyQueuedDatagramsAllArrive() throws {
        let dir = makeDirectory()
        let received = Received()
        let queue = DispatchQueue(label: "nav-burst")
        let socket = TabNavSocket(directory: dir, pid: 4243, queue: queue) { received.append(($0, $1)) }
        try socket.start()
        defer { socket.stop() }
        // The reader is blocked (a slow tab switch) while the sender keeps going.
        queue.suspend()
        for n in 0..<40 { #expect(send(n % 2 == 0 ? "next repeat" : "prev repeat", to: socket.path) == 0) }
        queue.resume()
        wait(for: 40, in: received)
        let items = received.snapshot.map(\.0)
        #expect(items.count == 40)
        #expect(items == (0..<40).map { .step($0 % 2 == 0 ? .next : .previous, repeating: true) })
    }

    @Test func socketIsPrivateAndCleanedUp() throws {
        let dir = makeDirectory()
        let socket = TabNavSocket(directory: dir, pid: 4244, queue: DispatchQueue(label: "nav-perm")) { _, _ in }
        // A stale file from a crashed run is replaced.
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: socket.path, contents: Data("stale".utf8))
        try socket.start()

        var st = stat()
        #expect(lstat(socket.path, &st) == 0)
        #expect(st.st_mode & S_IFMT == S_IFSOCK)
        #expect(st.st_mode & 0o777 == 0o600)
        #expect(stat(dir, &st) == 0)
        #expect(st.st_mode & 0o777 == 0o700)

        socket.stop()
        #expect(!FileManager.default.fileExists(atPath: socket.path))
        // Senders then see ENOENT and fall back to the menu.
        #expect(send("next", to: socket.path) == ENOENT)
        try? FileManager.default.removeItem(atPath: (dir as NSString).deletingLastPathComponent)
    }

    @Test func aBoundButClosedSocketRefuses() throws {
        let dir = makeDirectory()
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // A socket file left with no listener (crash): ECONNREFUSED, also a fallback.
        let socket = TabNavSocket(directory: dir, pid: 4245, queue: DispatchQueue(label: "nav-refused")) { _, _ in }
        try socket.start()
        let path = socket.path
        // Simulate a crash: the fd closes but the file stays.
        let copy = path + ".keep"
        #expect(link(path, copy) == 0 || rename(path, copy) == 0)
        socket.stop()
        // The reader closes the socket asynchronously; refusal follows once it has.
        var result: Int32 = 0
        for _ in 0..<100 {
            result = send("next", to: copy)
            if result != 0 { break }
            usleep(10_000)
        }
        #expect(result == ECONNREFUSED || result == ENOENT)
        unlink(copy)
    }
}
