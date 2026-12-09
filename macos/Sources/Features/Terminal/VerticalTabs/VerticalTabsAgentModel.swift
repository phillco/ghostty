import Foundation

/// Pure logic behind the sidebar's live agent status from `agentd`
/// (`~/src/agentic/agentd`): its NDJSON wire format, matching splits to
/// sessions, per-tab aggregation, the age slot and when to acknowledge a
/// reply. The socket lives in `VerticalTabsAgentClient`.
extension VerticalTabs {
    enum Agent {}
}

// MARK: - Wire format

extension VerticalTabs.Agent {
    /// A session's status as `agentd` reports it. Unknown strings decode as `.unknown`.
    enum Status: String, Equatable {
        /// `waiting`: the turn is over but the session waits on background
        /// work it started (`bgTasks`, child jobs), not on you.
        case working, awaiting, waiting, idle, interrupted, error, unknown
    }

    /// A freeform status an agent sets on its session (`agentd` stage 2).
    struct Note: Decodable, Equatable {
        /// "active" | "waiting" | "needs-you" | "blocked" | "done"
        var state: String
        var text: String
        var progress: String?
        var icon: String?
        var updatedAtMs: Int64?
        var stale: Bool?
        /// Written by `agentd-note-nudger`, not the agent itself.
        var auto: Bool?

        init(state: String, text: String = "", progress: String? = nil, icon: String? = nil,
             updatedAtMs: Int64? = nil, stale: Bool? = nil, auto: Bool? = nil) {
            self.state = state
            self.text = text
            self.progress = progress
            self.icon = icon
            self.updatedAtMs = updatedAtMs
            self.stale = stale
            self.auto = auto
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            state = try c.decodeIfPresent(String.self, forKey: .state) ?? ""
            text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
            progress = try c.decodeIfPresent(String.self, forKey: .progress).flatMap { $0.isEmpty ? nil : $0 }
            icon = try c.decodeIfPresent(String.self, forKey: .icon).flatMap { $0.isEmpty ? nil : $0 }
            updatedAtMs = try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs)
            stale = try c.decodeIfPresent(Bool.self, forKey: .stale)
            auto = try c.decodeIfPresent(Bool.self, forKey: .auto)
        }

        private enum CodingKeys: String, CodingKey {
            case state, text, progress, icon, updatedAtMs, stale, auto
        }
    }

    /// A background job a session started (`agent-job`).
    struct ChildJob: Decodable, Equatable {
        var name: String
        var agent: String?
        /// "running" | "finishing" | "blocked"
        var status: String
        var startedAtMs: Int64?
        var working: Bool?

        init(
            name: String, agent: String? = nil, status: String = "running", startedAtMs: Int64? = nil, working: Bool? = nil
        ) {
            self.name = name
            self.agent = agent
            self.status = status
            self.startedAtMs = startedAtMs
            self.working = working
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            agent = try c.decodeIfPresent(String.self, forKey: .agent)
            status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
            startedAtMs = try c.decodeIfPresent(Int64.self, forKey: .startedAtMs)
            working = try c.decodeIfPresent(Bool.self, forKey: .working)
        }

        private enum CodingKeys: String, CodingKey {
            case name, agent, status, startedAtMs, working
        }
    }

    /// Background work a session waits on (`agentd` `BackgroundTask`): a
    /// backgrounded command, a subagent, a timer or a workflow.
    struct BackgroundTask: Decodable, Equatable {
        var id: String
        /// "command" | "agent" | "timer" | "workflow"
        var kind: String
        var label: String
        var startedAtMs: Int64?

        init(id: String, kind: String = "command", label: String = "", startedAtMs: Int64? = nil) {
            self.id = id
            self.kind = kind
            self.label = label
            self.startedAtMs = startedAtMs
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
            kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
            label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
            startedAtMs = try c.decodeIfPresent(Int64.self, forKey: .startedAtMs)
        }

        private enum CodingKeys: String, CodingKey {
            case id, kind, label, startedAtMs
        }

        /// What a row prints for it: the label, else its kind.
        var shownLabel: String { VerticalTabs.Agent.oneLine(label) ?? (kind.isEmpty ? "task" : kind) }
    }

    /// One conversation (`agentd` `model.go` `Session`). Only `key` is required,
    /// so older and newer daemons both decode.
    struct Session: Decodable, Equatable {
        /// `agentd`'s `lastPrompt` (Phil's newest message) or `lastReply` (the
        /// agent's newest message): its text and when it was sent.
        struct PromptExcerpt: Decodable, Equatable {
            var text: String
            var atMs: Int64
        }

        var key: String
        var provider: String = ""
        var nativeId: String = ""
        var peerName: String = ""
        var title: String = ""
        var status: Status = .unknown
        var awaitingKind: String = ""
        /// One-line failure summary while `status` is `error`, else "".
        var errorDetail: String = ""
        var turnSinceMs: Int64?
        var lastPromptMs: Int64?
        /// Phil's last real message (slash commands and turn starts excluded),
        /// from daemons that index it; `lastPromptMs` is the fallback.
        var lastPrompt: PromptExcerpt?
        var lastReplyMs: Int64?
        /// The beginning of the agent's last message, from daemons that index it.
        var lastReply: PromptExcerpt?
        var lastActivityMs: Int64? { [lastPromptMs, lastReplyMs].compactMap { $0 }.max() }
        /// When Phil last sent a message: the paired excerpt's time when there
        /// is one (slash commands and turn starts don't move it), else `lastPromptMs`.
        var sentPromptMs: Int64? { lastPrompt?.atMs ?? lastPromptMs }
        var lastReplyId: String = ""
        var unread: Bool = false
        /// Output since you last looked, short of a finished reply (agentd's
        /// upcoming activity field); false from daemons that don't send it.
        var hasNewActivity: Bool = false
        var note: Note?
        var childJobs: [ChildJob] = []
        /// Background work the session waits on (with `status` `waiting`).
        var bgTasks: [BackgroundTask] = []
        /// When the session started waiting on `bgTasks` or child jobs.
        var waitSinceMs: Int64?
        /// The session was named by hand (Claude `/rename`, a Codex thread
        /// name, `ag /rename`): its own title stands and `autoTitle` never shows.
        var manualTitle: Bool = false
        /// `agentd-note-nudger`'s contrastive 2–4 word title, else "".
        var autoTitle: String = ""
        /// `autoTitle` names an unsent draft (italic); nil from daemons
        /// that predate it, which send only `autoTitleState`.
        var autoTitleProvisional: Bool?
        /// Legacy `provisional` | `locked`, read only without `autoTitleProvisional`.
        var autoTitleState: String = ""
        /// Phil cleared the auto-title (`resolveTitle clear`).
        var autoTitleCleared: Bool = false
        /// A suggested rename after a pivot; only applied on request (`resolveTitle`).
        var suggestedTitle: String = ""
        /// The composer holds unsent text: `hasDraft`, or a turn-0 session's `draft` object.
        var hasDraft: Bool = false

        init(
            key: String, status: Status = .unknown, awaitingKind: String = "", errorDetail: String = "",
            turnSinceMs: Int64? = nil, lastPromptMs: Int64? = nil, lastPrompt: PromptExcerpt? = nil,
            lastReplyMs: Int64? = nil, lastReply: PromptExcerpt? = nil, lastReplyId: String = "", unread: Bool = false, hasNewActivity: Bool = false,
            note: Note? = nil, childJobs: [ChildJob] = [], bgTasks: [BackgroundTask] = [], waitSinceMs: Int64? = nil,
            provider: String = "", peerName: String = "", title: String = "",
            manualTitle: Bool = false, autoTitle: String = "", autoTitleProvisional: Bool? = nil,
            autoTitleState: String = "", autoTitleCleared: Bool = false, suggestedTitle: String = "",
            hasDraft: Bool = false
        ) {
            self.key = key
            self.status = status
            self.awaitingKind = awaitingKind
            self.errorDetail = errorDetail
            self.turnSinceMs = turnSinceMs
            self.lastPromptMs = lastPromptMs
            self.lastPrompt = lastPrompt
            self.lastReplyMs = lastReplyMs
            self.lastReply = lastReply
            self.lastReplyId = lastReplyId
            self.unread = unread
            self.hasNewActivity = hasNewActivity
            self.note = note
            self.childJobs = childJobs
            self.bgTasks = bgTasks
            self.waitSinceMs = waitSinceMs
            self.provider = provider
            self.peerName = peerName
            self.title = title
            self.manualTitle = manualTitle
            self.autoTitle = autoTitle
            self.autoTitleProvisional = autoTitleProvisional
            self.autoTitleState = autoTitleState
            self.autoTitleCleared = autoTitleCleared
            self.suggestedTitle = suggestedTitle
            self.hasDraft = hasDraft
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(String.self, forKey: .key)
            provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? ""
            nativeId = try c.decodeIfPresent(String.self, forKey: .nativeId) ?? ""
            peerName = try c.decodeIfPresent(String.self, forKey: .peerName) ?? ""
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
            status = try (c.decodeIfPresent(String.self, forKey: .status)).flatMap(Status.init(rawValue:)) ?? .unknown
            awaitingKind = try c.decodeIfPresent(String.self, forKey: .awaitingKind) ?? ""
            errorDetail = try c.decodeIfPresent(String.self, forKey: .errorDetail) ?? ""
            turnSinceMs = try c.decodeIfPresent(Int64.self, forKey: .turnSinceMs)
            lastPromptMs = try c.decodeIfPresent(Int64.self, forKey: .lastPromptMs)
            lastPrompt = try? c.decodeIfPresent(PromptExcerpt.self, forKey: .lastPrompt)
            lastReplyMs = try c.decodeIfPresent(Int64.self, forKey: .lastReplyMs)
            lastReply = try? c.decodeIfPresent(PromptExcerpt.self, forKey: .lastReply)
            lastReplyId = try c.decodeIfPresent(String.self, forKey: .lastReplyId) ?? ""
            unread = try c.decodeIfPresent(Bool.self, forKey: .unread) ?? false
            hasNewActivity = try c.decodeIfPresent(Bool.self, forKey: .hasNewActivity) ?? false
            note = try c.decodeIfPresent(Note.self, forKey: .note)
            childJobs = try c.decodeIfPresent([ChildJob].self, forKey: .childJobs) ?? []
            bgTasks = try c.decodeIfPresent([BackgroundTask].self, forKey: .bgTasks) ?? []
            waitSinceMs = try c.decodeIfPresent(Int64.self, forKey: .waitSinceMs)
            manualTitle = try c.decodeIfPresent(Bool.self, forKey: .manualTitle) ?? false
            autoTitle = try c.decodeIfPresent(String.self, forKey: .autoTitle) ?? ""
            autoTitleProvisional = try c.decodeIfPresent(Bool.self, forKey: .autoTitleProvisional)
            autoTitleState = try c.decodeIfPresent(String.self, forKey: .autoTitleState) ?? ""
            autoTitleCleared = try c.decodeIfPresent(Bool.self, forKey: .autoTitleCleared) ?? false
            suggestedTitle = try c.decodeIfPresent(String.self, forKey: .suggestedTitle) ?? ""
            let draftObject = try c.contains(.draft) && !c.decodeNil(forKey: .draft)
            hasDraft = try c.decodeIfPresent(Bool.self, forKey: .hasDraft) == true || draftObject
        }

        private enum CodingKeys: String, CodingKey {
            case key, provider, nativeId, peerName, title, status, awaitingKind, errorDetail, turnSinceMs, lastPromptMs
            case lastPrompt, lastReplyMs, lastReply, lastReplyId, unread, hasNewActivity, note, childJobs, bgTasks, waitSinceMs
            case manualTitle, autoTitle, autoTitleProvisional, autoTitleState, autoTitleCleared, suggestedTitle
            case hasDraft, draft
        }

        /// Whether `autoTitle` is a draft title (italic): `autoTitleProvisional`,
        /// else the legacy `autoTitleState`. Never for a named session or an empty title.
        var isAutoTitleProvisional: Bool {
            guard !manualTitle, VerticalTabs.Agent.oneLine(autoTitle) != nil else { return false }
            return autoTitleProvisional ?? (autoTitleState == "provisional")
        }
    }

    /// One terminal frontend showing a session (`agentd` `Attachment`).
    struct Attachment: Decodable, Equatable {
        var sessionKey: String
        var frontend: String = ""
        var surfaceId: String?
        var pids: [Int32] = []
        var ttys: [String] = []

        init(sessionKey: String, surfaceId: String? = nil, pids: [Int32] = [], ttys: [String] = []) {
            self.sessionKey = sessionKey
            self.surfaceId = surfaceId
            self.pids = pids
            self.ttys = ttys
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            sessionKey = try c.decode(String.self, forKey: .sessionKey)
            frontend = try c.decodeIfPresent(String.self, forKey: .frontend) ?? ""
            surfaceId = try c.decodeIfPresent(String.self, forKey: .surfaceId).flatMap { $0.isEmpty ? nil : $0 }
            pids = try c.decodeIfPresent([Int32].self, forKey: .pids) ?? []
            ttys = try c.decodeIfPresent([String].self, forKey: .ttys) ?? []
        }

        private enum CodingKeys: String, CodingKey {
            case sessionKey, frontend, surfaceId, pids, ttys
        }
    }

    /// One server line: a `snapshot`, a `delta`, or something we skip.
    struct Frame: Decodable {
        var type: String
        var sessions: [Session]?
        var attachments: [Attachment]?
        var sessionsUpsert: [Session]?
        var sessionsRemove: [String]?

        static func decode(_ line: Data) -> Frame? {
            try? JSONDecoder().decode(Frame.self, from: line)
        }
    }

    /// `{"type":"ackReply",...}` as one NDJSON line, newline included.
    static func ackReplyLine(id: String, key: String, replyId: String) -> Data {
        let object = ["type": "ackReply", "id": id, "key": key, "replyId": replyId]
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        data.append(0x0A)
        return data
    }

    /// What `resolveTitle` does with a session's `suggestedTitle`.
    enum TitleAction: String {
        /// Rename to the suggestion.
        case accept
        /// Drop this suggestion.
        case dismiss
        /// Drop the auto-title state.
        case clear
    }

    /// `{"type":"resolveTitle",...}` as one NDJSON line, newline included.
    static func resolveTitleLine(id: String, key: String, action: TitleAction) -> Data {
        let object = ["type": "resolveTitle", "id": id, "key": key, "action": action.rawValue]
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        data.append(0x0A)
        return data
    }

    /// A sidebar tab group a session is shown in (`setTabGroups`). An empty
    /// name is a headerless group.
    struct TabGroup: Equatable {
        var id: String
        var name: String
    }

    /// agentd refuses a report of more groups than this (`maxGroups`).
    static let maxTabGroups = 4096
    /// agentd keeps this much of a name (`maxTitleRunes`).
    static let maxTabGroupNameLength = 60
    /// agentd drops a connection whose line passes 1 MiB; a report stays well under it.
    static let maxTabGroupsBytes = 768 << 10

    /// `groups` as agentd will take it: names cut to what it keeps, then, past its
    /// limits, the sessions whose keys sort first (so the cut is stable between reports).
    /// An oversized report would make agentd drop the connection, and the reconnect would
    /// replay it forever.
    static func boundedTabGroups(_ groups: [String: TabGroup]) -> [String: TabGroup] {
        var bytes = 0
        var bounded: [String: TabGroup] = [:]
        for key in groups.keys.sorted() {
            guard var group = groups[key] else { continue }
            group.name = String(group.name.prefix(maxTabGroupNameLength))
            // `"key":{"id":"…","name":"…"},` with each string as JSON escapes it.
            let cost = jsonLength(key) + jsonLength(group.id) + jsonLength(group.name) + 24
            guard bounded.count < maxTabGroups, bytes + cost <= maxTabGroupsBytes else { break }
            bytes += cost
            bounded[key] = group
        }
        return bounded
    }

    /// Bytes `s` takes as a JSON string body: `"`, `\\` and `/` (which JSONSerialization
    /// escapes) take 2, other control characters up to 6 (`\u001f`), the rest their UTF-8.
    static func jsonLength(_ s: String) -> Int {
        s.unicodeScalars.reduce(0) { total, scalar in
            switch scalar.value {
            case 0x22, 0x5C, 0x2F: return total + 2
            case 0..<0x20: return total + 6
            default: return total + String(scalar).utf8.count
            }
        }
    }

    /// `{"type":"setTabGroups",...}` as one NDJSON line, newline included: every
    /// grouped session this connection reports, replacing the last report.
    static func setTabGroupsLine(id: String, groups: [String: TabGroup]) -> Data {
        let map = groups.mapValues { ["id": $0.id, "name": $0.name] }
        let object: [String: Any] = ["type": "setTabGroups", "id": id, "groups": map]
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        data.append(0x0A)
        return data
    }

    /// Merges per-window reports into one: a session in two windows' groups
    /// (it can't be, short of a stale match) goes to the lowest group ID, so
    /// the merge doesn't depend on dictionary order. `names` (group ID → its
    /// current name) wins over a report's, which may predate a rename.
    static func mergeTabGroups<S: Sequence>(_ reports: S, names: [String: String] = [:]) -> [String: TabGroup]
    where S.Element == [String: TabGroup] {
        var merged: [String: TabGroup] = [:]
        for report in reports {
            for (key, group) in report {
                if let existing = merged[key], existing.id <= group.id { continue }
                merged[key] = group
            }
        }
        for (key, group) in merged {
            if let name = names[group.id] { merged[key]?.name = name }
        }
        return merged
    }

    /// `ttys004` for `/dev/ttys004` or `ttys004` (as `agentd`'s `normTTY`); nil for none.
    static func normalizeTTY(_ tty: String?) -> String? {
        guard var tty = tty?.trimmingCharacters(in: .whitespaces), !tty.isEmpty else { return nil }
        if tty.hasPrefix("/dev/") { tty.removeFirst(5) }
        if tty.hasPrefix("s"), !tty.hasPrefix("tty"), tty.dropFirst().allSatisfy(\.isNumber) { tty = "tty" + tty }
        return tty.isEmpty || tty == "??" ? nil : tty
    }
}

// MARK: - State

extension VerticalTabs.Agent {
    /// Everything `agentd` told us, with lookup indexes for matching splits.
    /// Value-typed so the client hands the main actor immutable copies.
    struct Snapshot: Equatable {
        private(set) var sessions: [String: Session] = [:]
        private(set) var attachments: [Attachment] = []
        private(set) var bySurfaceID: [String: String] = [:]
        private(set) var byPID: [Int32: String] = [:]
        private(set) var byTTY: [String: String] = [:]

        var isEmpty: Bool { sessions.isEmpty }

        init(sessions: [Session] = [], attachments: [Attachment] = []) {
            self.sessions = Dictionary(sessions.map { ($0.key, $0) }, uniquingKeysWith: { _, b in b })
            self.attachments = attachments
            reindex()
        }

        /// Applies one frame; returns whether anything changed.
        @discardableResult
        mutating func apply(_ frame: Frame) -> Bool {
            let before = self
            switch frame.type {
            case "snapshot":
                sessions = Dictionary((frame.sessions ?? []).map { ($0.key, $0) }, uniquingKeysWith: { _, b in b })
                attachments = frame.attachments ?? []
            case "delta":
                for session in frame.sessionsUpsert ?? [] { sessions[session.key] = session }
                for key in frame.sessionsRemove ?? [] { sessions[key] = nil }
                // Present means the full list, `[]` included.
                if let attachments = frame.attachments { self.attachments = attachments }
            default:
                return false
            }
            reindex()
            return self != before
        }

        /// This snapshot with the replies in `reads` (`ackToken`s) shown as read,
        /// before agentd confirms an ack. Indexes are unchanged.
        func markingRead(_ reads: Set<String>) -> Snapshot {
            guard !reads.isEmpty else { return self }
            var copy = self
            for (key, session) in sessions where session.unread
                && reads.contains(VerticalTabs.Agent.ackToken(key: key, replyId: session.lastReplyId)) {
                copy.sessions[key]?.unread = false
            }
            return copy
        }

        /// Whether this reply is still unread here, i.e. an ack is unconfirmed.
        func isUnread(token: String) -> Bool {
            sessions.values.contains {
                $0.unread && VerticalTabs.Agent.ackToken(key: $0.key, replyId: $0.lastReplyId) == token
            }
        }

        /// First attachment wins each index slot, like agentd's sorted order.
        private mutating func reindex() {
            bySurfaceID = [:]
            byPID = [:]
            byTTY = [:]
            for attachment in attachments where sessions[attachment.sessionKey] != nil {
                let key = attachment.sessionKey
                if let surface = attachment.surfaceId?.uppercased(), bySurfaceID[surface] == nil {
                    bySurfaceID[surface] = key
                }
                for pid in attachment.pids where pid > 0 && byPID[pid] == nil { byPID[pid] = key }
                for tty in attachment.ttys {
                    if let tty = VerticalTabs.Agent.normalizeTTY(tty), byTTY[tty] == nil { byTTY[tty] = key }
                }
            }
        }

        /// One split to match: its surface UUID, candidate PIDs (foreground
        /// first) and controlling TTY.
        struct Terminal: Equatable {
            var surfaceID: String
            var pids: [Int32] = []
            var tty: String?
        }

        /// `session(for:)`, reading the PID and TTY only when the surface ID
        /// doesn't match and an index could use them (each is a call into the core).
        func session(surfaceID: String, foregroundPID: () -> Int32?, tty: () -> String?) -> Session? {
            if let key = bySurfaceID[surfaceID.uppercased()], let session = sessions[key] { return session }
            if !byPID.isEmpty, let pid = foregroundPID(), let key = byPID[pid], let session = sessions[key] {
                return session
            }
            if !byTTY.isEmpty, let tty = VerticalTabs.Agent.normalizeTTY(tty()), let key = byTTY[tty],
               let session = sessions[key] {
                return session
            }
            return nil
        }

        /// The session shown in a split: surface ID, then PID, then TTY.
        func session(for terminal: Terminal) -> Session? {
            if let key = bySurfaceID[terminal.surfaceID.uppercased()], let session = sessions[key] { return session }
            for pid in terminal.pids {
                if let key = byPID[pid], let session = sessions[key] { return session }
            }
            if let tty = VerticalTabs.Agent.normalizeTTY(terminal.tty), let key = byTTY[tty], let session = sessions[key] {
                return session
            }
            return nil
        }
    }
}

// MARK: - Tab summary

extension VerticalTabs.Agent {
    /// What a row shows, lowest priority first. A failed turn outranks a
    /// sibling split still working, but a prompt waiting on you outranks it.
    /// Waiting on background work is calmer than a running turn but louder
    /// than a finished one.
    enum Display: Int, Comparable {
        case idle = 0, unread, waiting, working, error, awaiting

        static func < (a: Display, b: Display) -> Bool { a.rawValue < b.rawValue }

        /// A turn is running or waiting on you: the age slot counts it as a
        /// 1 Hz stopwatch and line 2 falls back to `Working`. An error is loud
        /// (`>= .working`) but its turn is over; `waiting`'s turn is over too.
        var isActive: Bool { self == .working || self == .awaiting }

        /// Work is still under way (or wants you): Close Idle Tabs spares it.
        var isBusy: Bool { isActive || self == .waiting }

        /// `nil` for `unknown`: it never overrides a known state.
        init?(_ session: Session) {
            switch session.status {
            case .awaiting: self = .awaiting
            case .working: self = .working
            case .waiting: self = .waiting
            case .error: self = .error
            case .idle, .interrupted: self = session.unread ? .unread : .idle
            case .unknown: return nil
            }
        }
    }

    /// The bar down a row's leading edge, independent of `Display`: a tab
    /// can be working and unread at once.
    enum EdgeMark: Equatable {
        /// A finished turn you haven't read: bright.
        case unread
        /// New output short of a reply: dim, and `vertical-tabs-activity-indicator` can hide it.
        case activity

        /// Any matched split unread, else any with new activity, whatever
        /// their status (`unknown` included: an unread reply stays visible).
        init?(_ sessions: [Session]) {
            if sessions.contains(where: \.unread) {
                self = .unread
            } else if sessions.contains(where: \.hasNewActivity) {
                self = .activity
            } else {
                return nil
            }
        }

        /// What a row draws: the activity bar only while the config allows it.
        static func shown(_ mark: EdgeMark?, activityIndicator: Bool) -> EdgeMark? {
            mark == .activity && !activityIndicator ? nil : mark
        }
    }

    /// A compact badge after the title.
    enum BadgeKind: Equatable {
        case attention   // needs-you, blocked
        case done
        case waiting
        case active
    }

    struct Badge: Equatable {
        var kind: BadgeKind?
        /// The note's own glyph, which replaces the kind's.
        var icon: String?
        /// Note progress (`1/3`), else nil.
        var progress: String?
        /// Active child jobs.
        var jobs: Int = 0
        /// The shown note's text (two-line rows print it), else nil.
        var noteText: String?
        /// The shown note's state as agentd sent it: `needs-you`, `blocked`,
        /// `done`, `waiting`, `active` (or a newer one).
        var noteState: String?
        /// Whether any active child job is `blocked`: its `⚙N` turns amber.
        var hasBlockedJob = false
        /// The status split's own note text (an awaiting row's detail must be
        /// about that split's request, not a sibling's note).
        var primaryNoteText: String?
        /// And its progress, for the awaiting row's chip.
        var primaryProgress: String?
        /// Live background tasks' labels, over every split (a waiting row names them).
        var tasks: [String] = []
        /// Active child jobs' names, as `jobs` counts them.
        var jobNames: [String] = []
        /// Any split's composer holds an unsent draft (a pencil beside `⚙N`).
        var hasDraft = false

        /// An `active` note draws nothing on its own; the tooltip has its text.
        var isEmpty: Bool { (kind == nil || kind == .active) && icon == nil && progress == nil && jobs == 0 }

        /// A waiting row's task count beside its clock, unless a note's progress has the slot.
        private var taskCount: String? {
            kind == .waiting && progress == nil && tasks.count > 1 ? "\(tasks.count)" : nil
        }

        /// `⚙2`, `1/3`, or both; a bare waiting badge's task count.
        var text: String? {
            let parts = [progress ?? taskCount, jobs > 0 ? "⚙\(jobs)" : nil].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
    }

    /// A tab's agent state, aggregated over its matched splits.
    struct Summary: Equatable {
        var display: Display
        var awaitingKind: String
        /// The age slot's anchor and whether it counts an active turn.
        var turnSince: Date?
        var inactiveSince: Date?
        var badge: Badge
        /// Full note and job details for the tooltip.
        var details: [String]
        /// The highest-priority split's session.
        var primaryKey: String
        /// The primary split's failure summary while `display` is `.error`, else "".
        var errorDetail: String = ""
        /// Any split is working, awaiting or waiting, or has live background
        /// tasks or active child jobs, whatever `display` shows (an error
        /// outranks a working sibling): Close Idle Tabs spares it.
        var hasActiveSplit = false
        /// Live background tasks over every split, deduped per session.
        var bgTasks: [BackgroundTask] = []
        /// While `display` is `.waiting`: when the earliest waiting split began.
        var waitSince: Date?

        /// When the age slot next changes: each second of an active turn's
        /// stopwatch, each minute of a wait (`now`, `1m`, `2m`), else never
        /// (idle ages ride other refreshes).
        func nextTick(now: Date) -> TimeInterval? {
            if display.isActive, let turnSince { return VerticalTabs.Agent.nextElapsedTick(since: turnSince, now: now) }
            if display == .waiting, let waitSince { return VerticalTabs.Agent.nextAgeTick(since: waitSince, now: now) }
            return nil
        }
    }

    /// `text` on one line (runs of whitespace and newlines become a space), nil if blank.
    static func oneLine(_ text: String) -> String? {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    static func date(ms: Int64?) -> Date? {
        ms.map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }

    static func badgeKind(noteState: String) -> BadgeKind? {
        switch noteState {
        case "needs-you", "blocked": return .attention
        case "done": return .done
        case "waiting": return .waiting
        case "active": return .active
        default: return nil
        }
    }

    /// Badge priority: needs-you/blocked, waiting, done, active, then
    /// anything else (a progress-only note outranks nothing).
    static func noteRank(_ note: Note) -> Int {
        switch badgeKind(noteState: note.state) {
        case .attention?: return 4
        case .waiting?: return 3
        case .done?: return 2
        case .active?: return 1
        case nil: return 0
        }
    }

    private static func isActiveJob(_ job: ChildJob) -> Bool {
        // A job can stay warm in "finishing" after its turn ends.
        job.status == "running" || job.status == "blocked" || (job.status == "finishing" && job.working == true)
    }

    /// Any session busy (working, awaiting, waiting) or with live background
    /// tasks or active child jobs, whatever its status (`unknown` included):
    /// Close Idle Tabs spares its tab.
    static func hasLiveWork(_ sessions: [Session]) -> Bool {
        sessions.contains { session in
            (Display(session)?.isBusy ?? false) || !session.bgTasks.isEmpty
                || session.childJobs.contains(where: isActiveJob)
        }
    }

    /// The tooltip line for an unsent draft.
    static let draftDetail = "Unsent draft"

    /// Any session's composer holds an unsent draft, whatever its status
    /// (`unknown` included: a session with no turn sample yet still has one).
    static func hasDraft(_ sessions: [Session]) -> Bool {
        sessions.contains(where: \.hasDraft)
    }

    /// A row's badge and tooltip lines: its summary's, or for splits whose
    /// status is all `unknown` (no summary), just their draft.
    static func rowBadge(summary: Summary?, hasDraft: Bool) -> (badge: Badge, details: [String]) {
        if let summary { return (summary.badge, summary.details) }
        return (Badge(hasDraft: hasDraft), hasDraft ? [draftDetail] : [])
    }

    /// A session's note, unless it's stale, or a nudger note a wait has made
    /// obsolete (agentd marks those stale; this guards older daemons).
    static func liveNote(_ session: Session) -> Note? {
        guard let note = session.note, note.stale != true else { return nil }
        if session.status == .waiting, note.auto == true, note.state == "done" || note.state == "needs-you" {
            return nil
        }
        return note
    }

    /// Aggregates `sessions` (matched splits, focused first; duplicates
    /// allowed). `awaiting` > `error` > `working` > `waiting` > `unread` >
    /// `idle`, ties to the earlier split; `unknown` is ignored, and all-unknown is `nil`.
    static func summary(of sessions: [Session]) -> Summary? {
        var seen = Set<String>()
        let unique = sessions.filter { seen.insert($0.key).inserted }
        var best: (session: Session, display: Display)?
        for session in unique {
            guard let display = Display(session) else { continue }
            if best == nil || display > best!.display { best = (session, display) }
        }
        guard let (primary, display) = best else { return nil }

        // Every live note goes in the tooltip; the badge shows the one that
        // matters most (a request for you), ties to the earlier split.
        let notes = unique.compactMap(liveNote)
        let note = notes.enumerated().max { a, b in
            let (ra, rb) = (noteRank(a.element), noteRank(b.element))
            return ra != rb ? ra < rb : a.offset > b.offset
        }?.element
        let jobs = unique.flatMap(\.childJobs).filter(isActiveJob)
        var seenTasks = Set<String>()
        let tasks = unique.flatMap { session in
            session.bgTasks.filter { seenTasks.insert(session.key + "\u{0}" + $0.id).inserted }
        }

        var details: [String] = []
        for note in notes {
            var line = note.icon.map { "\($0) " } ?? ""
            line += note.state
            if !note.text.isEmpty { line += ": \(note.text)" }
            if let progress = note.progress { line += " (\(progress))" }
            details.append(line)
        }
        for task in tasks {
            details.append("🕒 \(task.shownLabel)" + (task.kind.isEmpty ? "" : " [\(task.kind)]"))
        }
        for job in jobs {
            details.append("⚙ \(job.name)" + (job.agent.map { " [\($0)]" } ?? "") + " — \(job.status)")
        }
        let hasDraft = hasDraft(unique)
        if hasDraft { details.append(draftDetail) }

        let primaryNote = liveNote(primary)
        // The earliest wait among waiting splits; without one, the last activity.
        let waitSince = display == .waiting
            ? date(ms: unique.filter { $0.status == .waiting }.compactMap(\.waitSinceMs).min())
            : nil
        var kind = note.flatMap { badgeKind(noteState: $0.state) }
        var icon = note?.icon
        // A wait draws its clock (compact rows), whatever note it has; only a
        // request for you outranks it.
        if display == .waiting, kind != .attention, kind != .waiting {
            kind = .waiting
            icon = nil
        }
        return Summary(
            display: display,
            awaitingKind: primary.awaitingKind,
            turnSince: display.isActive ? date(ms: primary.turnSinceMs) : nil,
            inactiveSince: display.isActive ? nil : waitSince ?? date(ms: primary.lastActivityMs),
            badge: Badge(
                kind: kind,
                icon: icon,
                progress: note?.progress,
                jobs: jobs.count,
                noteText: note.flatMap { oneLine($0.text) },
                noteState: note.flatMap { $0.state.isEmpty ? nil : $0.state },
                hasBlockedJob: jobs.contains { $0.status == "blocked" },
                primaryNoteText: primaryNote.flatMap { oneLine($0.text) },
                primaryProgress: primaryNote?.progress,
                tasks: tasks.map(\.shownLabel),
                jobNames: jobs.map(\.name),
                hasDraft: hasDraft),
            details: details,
            primaryKey: primary.key,
            errorDetail: display == .error ? oneLine(primary.errorDetail) ?? "" : "",
            hasActiveSplit: hasLiveWork(unique),
            bgTasks: tasks,
            waitSince: waitSince)
    }

    /// Elapsed time for an active turn: `28s`, `2m`, `1h`, `3d`.
    static func elapsedText(since date: Date, now: Date) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(date)))
        switch seconds {
        case ..<60: return "\(seconds)s"
        case ..<3600: return "\(seconds / 60)m"
        case ..<86_400: return "\(seconds / 3600)h"
        default: return "\(seconds / 86_400)d"
        }
    }

    /// Seconds until `elapsedText` next changes: each second under a minute,
    /// then at each minute (or hour) boundary.
    static func nextElapsedTick(since date: Date, now: Date) -> TimeInterval {
        let elapsed = max(0, now.timeIntervalSince(date))
        let unit: TimeInterval = elapsed < 60 ? 1 : elapsed < 3600 ? 60 : 3600
        let next = (elapsed / unit).rounded(.down) * unit + unit
        return max(0.05, next - elapsed)
    }

    /// Seconds until `VerticalTabs.ageText` next changes: at each minute
    /// boundary (`now` turns `1m` at 60s), then each hour, then each day.
    static func nextAgeTick(since date: Date, now: Date) -> TimeInterval {
        let elapsed = max(0, now.timeIntervalSince(date))
        let unit: TimeInterval = elapsed < 3600 ? 60 : elapsed < 86_400 ? 3600 : 86_400
        let next = (elapsed / unit).rounded(.down) * unit + unit
        return max(0.05, next - elapsed)
    }

    /// The age slot. Working/awaiting: elapsed since the turn began (none
    /// without `turnSinceMs`). Waiting: since the wait began, at idle's calm
    /// minute granularity. Idle or error: since the last prompt or reply, else
    /// `fallback` (Ghostty's own `shownActive`). No summary: `fallback`.
    /// The selected tab shows its age too.
    static func ageText(summary: Summary?, fallback: Date?, now: Date) -> String? {
        guard let summary else { return VerticalTabs.ageText(since: fallback, now: now) }
        if summary.display.isActive {
            return summary.turnSince.map { elapsedText(since: $0, now: now) }
        }
        return VerticalTabs.ageText(since: summary.inactiveSince ?? fallback, now: now)
    }
}

// MARK: - Titles

extension VerticalTabs.Agent {
    /// A rename `agentd` suggests for a tab's session.
    struct TitleSuggestion: Equatable {
        var sessionKey: String
        var title: String
    }

    /// What a tab's title row shows.
    struct TabTitle: Equatable {
        var text: String
        /// A live draft auto-title: drawn in italics.
        var isProvisional = false
        /// The rename to offer in the context menu, if any.
        var suggestion: TitleSuggestion?
    }

    /// The title for a tab whose terminal title is `terminalTitle`, given
    /// `session` (the focused split's, else the first matched split's).
    /// Highest first: Ghostty's own rename (`hasCustomTitle`), a session
    /// Phil named (`manualTitle`), `autoTitle` (italic while provisional),
    /// then the terminal title, italic when `ag` marked it a placeholder
    /// (`isTerminalPlaceholder`; frame 0, before `agentd` knows the session).
    static func tabTitle(
        terminalTitle: String, hasCustomTitle: Bool, session: Session?, isTerminalPlaceholder: Bool = false
    ) -> TabTitle {
        guard !hasCustomTitle, session?.manualTitle != true else { return .init(text: terminalTitle) }
        let suggestion = session.flatMap { session in
            oneLine(session.suggestedTitle).map { TitleSuggestion(sessionKey: session.key, title: $0) }
        }
        guard let session, let auto = oneLine(session.autoTitle) else {
            return .init(text: terminalTitle, isProvisional: isTerminalPlaceholder, suggestion: suggestion)
        }
        return .init(
            text: auto,
            isProvisional: session.isAutoTitleProvisional,
            suggestion: suggestion)
    }
}

// MARK: - Acknowledging replies

extension VerticalTabs.Agent {
    /// The split that is visibly focused: the focused split of the selected
    /// tab of the key window, while the app is active.
    struct Focus: Equatable {
        var surfaceID: String
        /// When this split became visibly focused.
        var since: Date
    }

    enum AckDecision: Equatable {
        case none
        /// Check again at this time (the dwell hasn't passed yet).
        case wait(until: Date)
        case send(key: String, replyId: String)
    }

    /// Acks sent for one reply. agentd answers a failed save with `ok:false`
    /// and the reply stays unread, so a reply still unread `ackRetryAfter`
    /// later is sent again, at most `ackMaxAttempts` times.
    struct AckAttempt: Equatable {
        var count: Int
        var last: Date
    }

    static let ackRetryAfter: TimeInterval = 5
    static let ackMaxAttempts = 3

    /// Whether to acknowledge the reply shown in the visibly focused split.
    /// Only an unread reply, only after the split has been focused for
    /// `dwell` (see `ackDwell`: stepping past a tab keeps its bar), and each reply once unless
    /// it stays unread (bounded retries). A reply arriving after the dwell
    /// sends right away.
    static func ackDecision(
        focus: Focus?, session: Session?, now: Date, dwell: TimeInterval, sent: [String: AckAttempt]
    ) -> AckDecision {
        guard let focus, let session, session.unread, !session.lastReplyId.isEmpty else { return .none }
        var due = focus.since.addingTimeInterval(dwell)
        if let attempt = sent[ackToken(key: session.key, replyId: session.lastReplyId)] {
            guard attempt.count < ackMaxAttempts else { return .none }
            due = max(due, attempt.last.addingTimeInterval(ackRetryAfter))
        }
        if now < due { return .wait(until: due) }
        return .send(key: session.key, replyId: session.lastReplyId)
    }

    static func ackToken(key: String, replyId: String) -> String { key + "\u{0}" + replyId }

    /// How long a split must stay focused before its reply is acknowledged:
    /// the dwell (`vertical-tabs-recents-dwell`) only when previous/next stepping landed on its tab,
    /// so a walk past tabs keeps their bars; any other arrival (a sidebar
    /// click, Cmd+1…9) acks at once.
    static func ackDwell(enteredDirectionally: Bool, recentsDwell: TimeInterval) -> TimeInterval {
        enteredDirectionally ? recentsDwell : 0
    }
}
