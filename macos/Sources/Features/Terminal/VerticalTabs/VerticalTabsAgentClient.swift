import Darwin
import Foundation

/// Streams `agentd`'s NDJSON `snapshot`/`delta` frames from its Unix socket
/// and hands the main thread a fresh `Snapshot` whenever it changes.
///
/// All socket work runs on one private serial queue with a non-blocking fd,
/// so nothing here blocks the UI. With no daemon (missing socket, refused,
/// disconnected) the snapshot is empty and the sidebar shows what it did
/// before `agentd`; reconnects back off from 0.5s to 5s, silently.
final class VerticalTabsAgentClient {
    /// `GHOSTTY_AGENTD_SOCKET`, else `~/.local/state/agentd.sock`.
    static var defaultSocketPath: String {
        if let path = ProcessInfo.processInfo.environment["GHOSTTY_AGENTD_SOCKET"], !path.isEmpty { return path }
        return FileManager.default.homeDirectoryForCurrentUser.path + "/.local/state/agentd.sock"
    }

    static let minBackoff: TimeInterval = 0.5
    static let maxBackoff: TimeInterval = 5
    /// A line longer than this drops the connection (a broken peer, not a snapshot).
    static let maxLineBytes = 32 << 20
    /// Unsent bytes past this drop the connection (a peer that stopped reading).
    static let maxOutboxBytes = 8 << 20

    let socketPath: String
    private let queue = DispatchQueue(label: "com.mitchellh.ghostty.vertical-tabs.agentd", qos: .utility)
    /// Called on the main queue with the latest snapshot, coalesced.
    private let onUpdate: (VerticalTabs.Agent.Snapshot) -> Void

    // Queue-confined state.
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    /// Armed only while `outbox` waits for the socket to drain.
    private var writeSource: DispatchSourceWrite?
    /// The connection's sources; the fd closes once every one is cancelled.
    private var fdSources: DispatchGroup?
    /// Whole lines not yet written: a large `setTabGroups` overflows the
    /// socket buffer (8 KB by default), so writes resume on writability.
    private var outbox = Data()
    private var buffer = Data()
    private var state = VerticalTabs.Agent.Snapshot()
    private var published = VerticalTabs.Agent.Snapshot()
    /// The snapshot waiting for the main queue; guarded by `mailboxLock`.
    private var mailbox: VerticalTabs.Agent.Snapshot?
    private let mailboxLock = NSLock()
    private var backoff = minBackoff
    private var running = false
    /// The latest `setTabGroups` map, and what this connection last sent
    /// (nil: nothing yet, so a new connection starts empty like agentd's view).
    private var tabGroups: [String: VerticalTabs.Agent.TabGroup] = [:]
    private var sentTabGroups: [String: VerticalTabs.Agent.TabGroup]?
    private var reconnectScheduled = false

    init(socketPath: String = VerticalTabsAgentClient.defaultSocketPath,
         onUpdate: @escaping (VerticalTabs.Agent.Snapshot) -> Void) {
        self.socketPath = socketPath
        self.onUpdate = onUpdate
    }

    deinit {
        // Cancelling every source closes the fd.
        writeSource?.cancel()
        readSource?.cancel()
    }

    func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            backoff = Self.minBackoff
            connect()
        }
    }

    func stop() {
        queue.async { [self] in
            running = false
            disconnect()
        }
    }

    /// Best effort: dropped when disconnected. A short write would leave half
    /// a line for the next one to corrupt, so it drops the connection instead.
    func ackReply(key: String, replyId: String) {
        send { VerticalTabs.Agent.ackReplyLine(id: $0, key: key, replyId: replyId) }
    }

    /// Accepts or dismisses a session's `suggestedTitle`; best effort, like `ackReply`.
    func resolveTitle(key: String, action: VerticalTabs.Agent.TitleAction) {
        send { VerticalTabs.Agent.resolveTitleLine(id: $0, key: key, action: action) }
    }

    /// Reports which tab group each session is shown in. agentd keeps it per
    /// connection and drops it on disconnect, so it's sent again on every
    /// connect; an unchanged map isn't resent.
    func setTabGroups(_ groups: [String: VerticalTabs.Agent.TabGroup]) {
        let groups = VerticalTabs.Agent.boundedTabGroups(groups)
        queue.async { [self] in
            tabGroups = groups
            sendTabGroupsIfChanged()
        }
    }

    /// Coalesces: while earlier bytes are still draining, newer reports just
    /// replace `tabGroups`, and the latest goes once the outbox empties.
    private func sendTabGroupsIfChanged() {
        guard fd >= 0, outbox.isEmpty, sentTabGroups != tabGroups else { return }
        // A fresh connection has no groups: an empty report would be a no-op.
        if sentTabGroups == nil, tabGroups.isEmpty { return }
        sentTabGroups = tabGroups
        write(VerticalTabs.Agent.setTabGroupsLine(id: UUID().uuidString, groups: tabGroups))
    }

    /// Writes the line `make` builds from a fresh request ID.
    private func send(_ make: @escaping (String) -> Data) {
        queue.async { [self] in
            guard fd >= 0 else { return }
            write(make(UUID().uuidString))
        }
    }

    /// Queues one whole line and writes what the socket takes now. Queue only.
    private func write(_ line: Data) {
        outbox.append(line)
        guard outbox.count <= Self.maxOutboxBytes else { return lost() }
        flush()
    }

    /// Writes `outbox` until it empties or the socket is full; a full socket
    /// waits for writability, then sends any newer tab groups.
    private func flush() {
        while fd >= 0, !outbox.isEmpty {
            let n = outbox.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                outbox.removeSubrange(outbox.startIndex..<outbox.startIndex + n)
            } else if n < 0, errno == EINTR {
                continue
            } else if n < 0, errno == EAGAIN {
                armWriteSource()
                return
            } else {
                return lost()
            }
        }
        guard fd >= 0 else { return }
        writeSource?.cancel()
        writeSource = nil
        sendTabGroupsIfChanged()
    }

    private func armWriteSource() {
        guard writeSource == nil, let group = fdSources else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        group.enter()
        source.setEventHandler { [weak self] in self?.flush() }
        source.setCancelHandler { group.leave() }
        writeSource = source
        source.resume()
    }

    // MARK: Connection (queue only)

    private func connect() {
        guard running, fd < 0 else { return }
        let sock = Self.openSocket(path: socketPath)
        guard sock >= 0 else { return scheduleReconnect() }
        fd = sock
        buffer.removeAll(keepingCapacity: true)
        outbox.removeAll()
        let group = DispatchGroup()
        fdSources = group
        let source = DispatchSource.makeReadSource(fileDescriptor: sock, queue: queue)
        group.enter()
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.setCancelHandler { group.leave() }
        group.notify(queue: queue) { Darwin.close(sock) }
        readSource = source
        source.resume()
        sentTabGroups = nil
        sendTabGroupsIfChanged()
    }

    /// A connected, non-blocking socket, or -1. Connecting to a local Unix
    /// socket completes (or fails) immediately.
    static func openSocket(path: String) -> Int32 {
        var addr = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return -1 }
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { return -1 }
        // Shells and agents Ghostty spawns must not inherit the connection.
        _ = fcntl(sock, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(sock, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            Darwin.close(sock)
            return -1
        }
        _ = fcntl(sock, F_SETFL, fcntl(sock, F_GETFL) | O_NONBLOCK)
        return sock
    }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: 64 << 10)
        var changed = false
        while fd >= 0 {
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                buffer.append(contentsOf: chunk[0..<n])
                changed = consumeLines() || changed
                if buffer.count > Self.maxLineBytes { return lost() }
            } else if n < 0, errno == EAGAIN || errno == EINTR {
                break
            } else {
                // EOF or a real error.
                if changed { publish() }
                return lost()
            }
        }
        if changed { publish() }
    }

    /// Applies every complete line; a partial line stays buffered.
    private func consumeLines() -> Bool {
        var changed = false
        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: 0x0A) {
            let line = buffer[start..<newline]
            start = buffer.index(after: newline)
            guard !line.isEmpty, let frame = VerticalTabs.Agent.Frame.decode(Data(line)) else { continue }
            if frame.type == "snapshot" { backoff = Self.minBackoff }
            changed = state.apply(frame) || changed
        }
        if start > buffer.startIndex { buffer.removeSubrange(buffer.startIndex..<start) }
        return changed
    }

    private func lost() {
        disconnect()
        scheduleReconnect()
    }

    private func disconnect() {
        writeSource?.cancel()
        writeSource = nil
        readSource?.cancel()
        readSource = nil
        fdSources = nil
        outbox.removeAll()
        fd = -1
        sentTabGroups = nil
        buffer.removeAll()
        if !state.isEmpty || !state.attachments.isEmpty {
            state = .init()
            publish()
        }
    }

    private func scheduleReconnect() {
        guard running, !reconnectScheduled else { return }
        reconnectScheduled = true
        let delay = backoff
        backoff = min(Self.maxBackoff, backoff * 2)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            reconnectScheduled = false
            connect()
        }
    }

    /// Coalesces: at most one main-queue hop in flight, carrying the latest
    /// state, and only when it differs from the last one published.
    private func publish() {
        guard state != published else { return }
        published = state
        mailboxLock.lock()
        let hop = mailbox == nil
        mailbox = state
        mailboxLock.unlock()
        guard hop else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            mailboxLock.lock()
            let snapshot = mailbox
            mailbox = nil
            mailboxLock.unlock()
            if let snapshot { onUpdate(snapshot) }
        }
    }
}
