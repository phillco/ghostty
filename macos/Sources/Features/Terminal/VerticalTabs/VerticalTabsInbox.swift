import CoreGraphics
import Foundation

/// Anything laid out in Inbox slots: an item, or a row drawing one.
protocol VerticalTabsInboxSlotted: Equatable {
    var id: ObjectIdentifier { get }
    /// Where the tab is now: its styling (a working row dims).
    var bucket: VerticalTabs.InboxBucket { get }
    /// The bucket of the frozen slot it's drawn in, while frozen: its dividers.
    var slotBucket: VerticalTabs.InboxBucket? { get set }
}

extension VerticalTabsInboxSlotted {
    /// The bucket its dividers follow.
    var shownBucket: VerticalTabs.InboxBucket { slotBucket ?? bucket }
}

/// The History drawer's Inbox mode and `next_unread_tab`: every open tab
/// that needs you, finished, or is still working, from one per-split pass
/// over every window (never `Agent.summary(of:)`'s aggregate, never the
/// sidebar's rows, which fold splits away under `vertical-tabs-show-splits = false`).
extension VerticalTabs {
    /// Why a split (or a tab, by its loudest split) is in the Inbox, loudest first.
    enum InboxReason: Int, Comparable {
        case working = 0, finished, bell, unread, error, awaiting

        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

        var needsYou: Bool { self >= .bell }
    }

    /// One split's attention, read straight from its own session and bell.
    struct SplitAttention: Equatable {
        let surfaceID: UUID
        var hasSession = false
        var isAwaiting = false
        var isError = false
        var isUnread = false
        var bell = false
        /// Working, waiting, or live background work / child jobs.
        var isBusy = false
        /// `awaiting`/`error`: the turn's start, else its last activity.
        var turnDate: Date?
        /// The unread (or last) reply.
        var replyDate: Date?
        /// The last prompt or reply.
        var activityDate: Date?
        /// The split's last title change or bell.
        var lastActive: Date?
        /// When Phil last sent this split's session a message (`Session.sentPromptMs`), for Sent.
        var sentDate: Date?
        /// That message's text, when `agentd` indexed it.
        var sentText: String?
        /// The beginning of the agent's last message (`Session.lastReply`), for History.
        var replyText: String?
        /// When that message was sent. Not `replyDate` (`lastReplyMs`, which
        /// daemons without `lastReply` still send).
        var replyTextDate: Date?
        /// The session's own row state (nil: unknown), for a Sent row drawn from this split.
        var display: Agent.Display?
        var hasNewActivity = false
        var provider = ""

        init(surfaceID: UUID, session: Agent.Session?, bell: Bool, lastActive: Date?) {
            self.surfaceID = surfaceID
            self.bell = bell
            self.lastActive = lastActive
            guard let session else { return }
            hasSession = true
            isAwaiting = session.status == .awaiting
            isError = session.status == .error
            // `unknown` included: `Display` drops it, but an unread reply stays unread.
            isUnread = session.unread
            isBusy = session.status == .working || session.status == .waiting || Agent.hasLiveWork([session])
            turnDate = Agent.date(ms: session.turnSinceMs ?? session.waitSinceMs) ?? Agent.date(ms: session.lastActivityMs)
            replyDate = Agent.date(ms: session.lastReplyMs)
            activityDate = Agent.date(ms: session.lastActivityMs)
            sentDate = Agent.date(ms: session.sentPromptMs)
            sentText = session.lastPrompt?.text
            replyText = session.lastReply?.text
            replyTextDate = Agent.date(ms: session.lastReply?.atMs)
            display = Agent.Display(session)
            hasNewActivity = session.hasNewActivity
            provider = session.provider
        }

        /// The loudest reason this split needs you, if any.
        var needyReason: InboxReason? {
            if isAwaiting { return .awaiting }
            if isError { return .error }
            if isUnread { return .unread }
            if bell { return .bell }
            return nil
        }

        /// When `reason` happened here.
        func date(for reason: InboxReason) -> Date? {
            switch reason {
            case .awaiting: return turnDate ?? activityDate
            case .error: return activityDate ?? turnDate
            case .unread: return replyDate ?? activityDate
            case .bell: return lastActive
            case .finished: return replyDate ?? activityDate ?? lastActive
            case .working: return turnDate ?? activityDate ?? lastActive
            }
        }
    }

    /// One tab's splits, in tree order, with where it sits among every window's tabs.
    struct TabAttention: Equatable {
        let windowID: ObjectIdentifier
        /// The window's stable rank (`VerticalTabsGroupHost.serial`), then the
        /// tab's sidebar position: ties never depend on dictionary order.
        var hostOrder: Int
        var tabOrder: Int
        var splits: [SplitAttention]
        /// The tab's own idle anchor, for a split without a date of its own.
        var lastActive: Date?

        init(windowID: ObjectIdentifier, hostOrder: Int, tabOrder: Int, splits: [SplitAttention],
             lastActive: Date? = nil) {
            self.windowID = windowID
            self.hostOrder = hostOrder
            self.tabOrder = tabOrder
            self.splits = splits
            self.lastActive = lastActive
        }

        /// Needy splits, loudest first, then tree order.
        var needySplits: [SplitAttention] {
            splits.enumerated()
                .compactMap { index, split in split.needyReason.map { (index, split, $0) } }
                .sorted { $0.2 != $1.2 ? $0.2 > $1.2 : $0.0 < $1.0 }
                .map(\.1)
        }
    }

    enum InboxBucket: Int, Comparable {
        case needsYou = 0, finished, working

        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// A tab's place in the Inbox.
    struct InboxItem: VerticalTabsInboxSlotted, Identifiable {
        let id: ObjectIdentifier
        var bucket: InboxBucket
        var reason: InboxReason
        /// The reason's time: what sorts the row and what its age shows.
        var sortDate: Date?
        /// The split a click focuses: the loudest needy one, else the first with a session.
        var surfaceID: UUID?
        var hostOrder: Int
        var tabOrder: Int
        var slotBucket: InboxBucket?
        /// That split's last prompt (`SplitAttention.sentText`) and when it was
        /// sent; nil for a bell, which no prompt explains.
        var promptText: String?
        var sentDate: Date?

        init(id: ObjectIdentifier, bucket: InboxBucket, reason: InboxReason, sortDate: Date?, surfaceID: UUID?,
             hostOrder: Int, tabOrder: Int, slotBucket: InboxBucket? = nil, prompt split: SplitAttention? = nil) {
            self.id = id
            self.bucket = bucket
            self.reason = reason
            self.sortDate = sortDate
            self.surfaceID = surfaceID
            self.hostOrder = hostOrder
            self.tabOrder = tabOrder
            self.slotBucket = slotBucket
            if let split, reason != .bell, split.sentText.flatMap(Agent.oneLine) != nil {
                promptText = split.sentText
                sentDate = split.sentDate
            }
        }
    }

    /// Buckets and sorts `tabs`: needs you, then finished, then working,
    /// newest first in each; plain shells without a bell are left out.
    static func inboxItems(_ tabs: [TabAttention]) -> [InboxItem] {
        let items: [InboxItem] = tabs.compactMap { tab in
            let needy = tab.needySplits
            if let split = needy.first, let reason = split.needyReason {
                // The newest moment any split needed you for the shown reason.
                let date = needy.filter { $0.needyReason == reason }.compactMap { $0.date(for: reason) }.max()
                return InboxItem(
                    id: tab.windowID, bucket: .needsYou, reason: reason,
                    sortDate: date ?? tab.lastActive, surfaceID: split.surfaceID,
                    hostOrder: tab.hostOrder, tabOrder: tab.tabOrder, prompt: split)
            }
            let sessions = tab.splits.filter { $0.hasSession }
            guard !sessions.isEmpty else { return nil }
            let busy = sessions.filter(\.isBusy)
            if !busy.isEmpty {
                return InboxItem(
                    id: tab.windowID, bucket: .working, reason: .working,
                    sortDate: busy.compactMap { $0.date(for: .working) }.max() ?? tab.lastActive,
                    surfaceID: busy[0].surfaceID, hostOrder: tab.hostOrder, tabOrder: tab.tabOrder, prompt: busy[0])
            }
            return InboxItem(
                id: tab.windowID, bucket: .finished, reason: .finished,
                sortDate: sessions.compactMap { $0.date(for: .finished) }.max() ?? tab.lastActive,
                surfaceID: sessions[0].surfaceID, hostOrder: tab.hostOrder, tabOrder: tab.tabOrder,
                prompt: sessions[0])
        }
        return items.sorted(by: inboxOrder)
    }

    static func inboxOrder(_ a: InboxItem, _ b: InboxItem) -> Bool {
        if a.bucket != b.bucket { return a.bucket < b.bucket }
        switch (a.sortDate, b.sortDate) {
        case let (x?, y?) where x != y: return x > y
        case (.some, nil): return true
        case (nil, .some): return false
        default: break
        }
        if a.hostOrder != b.hostOrder { return a.hostOrder < b.hostOrder }
        return a.tabOrder < b.tabOrder
    }

    /// The age a row shows: a working turn's stopwatch, else how long ago its reason happened.
    static func inboxAge(_ item: InboxItem, now: Date) -> String? {
        guard let date = item.sortDate else { return nil }
        return item.bucket == .working ? Agent.elapsedText(since: date, now: now) : ageText(since: date, now: now)
    }

    /// Why a row is listed, for its tooltip: `Awaiting you for 3m`, `Replied 2m ago`.
    static func inboxReasonText(_ reason: InboxReason, age: String) -> String {
        let ago = age == "now" ? "just now" : "\(age) ago"
        switch reason {
        case .awaiting: return "Awaiting you for \(age)"
        case .working: return "Working for \(age)"
        case .error: return "Failed \(ago)"
        case .unread: return "Replied \(ago)"
        case .bell: return "Rang \(ago)"
        case .finished: return "Finished \(ago)"
        }
    }

    /// The Inbox header's count: tabs that need you.
    static func needsYouCount(_ items: [InboxItem]) -> Int {
        items.lazy.filter { $0.bucket == .needsYou }.count
    }

    /// `Inbox 3`'s badge text, capped.
    static func inboxBadge(_ count: Int) -> String? {
        count <= 0 ? nil : count > 99 ? "99+" : "\(count)"
    }
}

// MARK: - Drawer rows

extension VerticalTabs {
    /// An Inbox row as one sidebar's drawer draws it: History's row content
    /// (title, group, icons, status) with the Inbox's bucket and age.
    struct InboxRow: VerticalTabsInboxSlotted, Identifiable {
        var item: InboxItem
        var entry: HistoryEntry
        /// The clicked split's prompt on one line, after the title; the card wraps `item.promptText`.
        var preview: String?

        init(item: InboxItem, entry: HistoryEntry) {
            self.item = item
            self.entry = entry
            preview = item.promptText.flatMap(Agent.oneLine)
        }

        var id: ObjectIdentifier { item.id }
        var bucket: InboxBucket { item.bucket }
        var slotBucket: InboxBucket? {
            get { item.slotBucket }
            set { item.slotBucket = newValue }
        }
    }

    struct InboxState: Equatable {
        var rows: [InboxRow] = []
        var needsYouCount = 0

        /// Optional columns any row fills, as History's; the status column always shows.
        func columns(_ options: HistoryDisplay) -> HistoryColumns {
            var state = HistoryState()
            state.rows = rows.enumerated().map { HistoryRow(entry: $1.entry, entryIndex: $0, role: .back) }
            return state.columns(options)
        }
    }
}

extension VerticalTabs.HistoryEntry {
    /// This entry marked for why the Inbox lists it, not the tab's loudest
    /// split: a working split beside a belled or unread sibling shows the
    /// bell or unread dot the row is ranked by.
    func showing(_ reason: VerticalTabs.InboxReason) -> Self {
        var entry = self
        switch reason {
        case .awaiting:
            entry.status = .awaiting
        case .error:
            entry.status = .error
        case .working:
            entry.status = .working
        case .unread:
            entry.status = nil
            entry.edge = .unread
            entry.bell = false
        case .bell:
            entry.status = nil
            entry.edge = nil
            entry.bell = true
        case .finished:
            if let status = entry.status, VerticalTabsAgentBadges.showsStatusDot(status) { entry.status = nil }
        }
        return entry
    }
}

extension VerticalTabs.HistoryDisplay {
    /// Inbox triage keeps its status and unread marks whatever History hides.
    var forInbox: Self {
        var display = self
        display.showStatus = true
        if display.unreadStyle == .none { display.unreadStyle = .bar }
        return display
    }
}

// MARK: - next_unread_tab

extension VerticalTabs {
    /// A tab, at one of its splits (nil: its focused split).
    struct InboxTarget: Hashable {
        let windowID: ObjectIdentifier
        let surfaceID: UUID?
    }

    /// Every needy split as one flat ring, tab-major: tabs in the Inbox's
    /// needs-you order, each tab's splits loudest then tree order. Two
    /// needy splits in one tab come in turn, never ping-ponging past the
    /// other tabs.
    static func unreadRing(_ tabs: [TabAttention]) -> [InboxTarget] {
        let byID = Dictionary(tabs.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
        return inboxItems(tabs).filter { $0.bucket == .needsYou }.flatMap { item in
            (byID[item.id]?.needySplits ?? []).map { InboxTarget(windowID: item.id, surfaceID: $0.surfaceID) }
        }
    }

    /// The target after `current` in `ring`, wrapping only once every
    /// other one is tried; nil when there's none, or only `current`.
    ///
    /// `current` off the ring (just acked, or a quiet split): the next
    /// target after its place in `previous` still on the ring, else its
    /// tab's first needy split, else the ring's first.
    static func nextUnreadTarget(
        ring: [InboxTarget], current: InboxTarget?, previous: [InboxTarget] = []
    ) -> InboxTarget? {
        guard !ring.isEmpty else { return nil }
        guard let current else { return ring[0] }
        if let index = ring.firstIndex(of: current) {
            return ring.count == 1 ? nil : ring[(index + 1) % ring.count]
        }
        if let index = previous.firstIndex(of: current) {
            let after = previous[(index + 1)...] + previous[..<index]
            if let next = after.first(where: { ring.contains($0) }) { return next }
        }
        if let sameTab = ring.first(where: { $0.windowID == current.windowID }) { return sameTab }
        return ring[0]
    }
}

// MARK: - Hover freeze

extension VerticalTabs {
    /// The Inbox as the pointer found it: rows hold their slots (and the
    /// list its layout and height) while it's over them, so a click never
    /// lands on a row that just moved.
    struct InboxFreeze: Equatable {
        /// Displayed rows, top to bottom, with the bucket each slot was drawn in.
        var slots: [Slot]
        var columns: HistoryColumns
        var tier: HistoryWidthTier?
        /// Rows the viewport was sized for.
        var rowCount: Int

        struct Slot: Equatable {
            let id: ObjectIdentifier
            var bucket: InboxBucket
        }

        init<T: VerticalTabsInboxSlotted>(items: [T], columns: HistoryColumns, tier: HistoryWidthTier? = nil) {
            slots = items.map { Slot(id: $0.id, bucket: $0.shownBucket) }
            self.columns = columns
            self.tier = tier
            rowCount = items.count
        }

        /// `live` laid into the frozen slots: rows keep their place and
        /// bucket (dividers don't move) with live content; a row that
        /// stopped qualifying (an acknowledged bell) keeps its last content
        /// while its tab is open (`open`); closed tabs drop out; newly
        /// qualifying tabs append at the end, in the last slot's bucket.
        func apply<T: VerticalTabsInboxSlotted>(live: [T], last: [ObjectIdentifier: T], open: Set<ObjectIdentifier>)
            -> (items: [T], freeze: InboxFreeze) {
            let liveByID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var next = self
            next.slots = slots.filter { open.contains($0.id) && (liveByID[$0.id] != nil || last[$0.id] != nil) }
            let held = Set(next.slots.map(\.id))
            let tailBucket = next.slots.last?.bucket ?? live.first?.shownBucket ?? .needsYou
            for item in live where !held.contains(item.id) {
                next.slots.append(Slot(id: item.id, bucket: tailBucket))
            }
            let items: [T] = next.slots.compactMap { slot in
                guard var item = liveByID[slot.id] ?? last[slot.id] else { return nil }
                item.slotBucket = slot.bucket
                return item
            }
            return (items, next)
        }
    }

    /// Whether a divider goes above row `index`: its bucket differs from the row before.
    static func inboxDivider<T: VerticalTabsInboxSlotted>(above index: Int, in items: [T]) -> Bool {
        index > 0 && index < items.count && items[index].shownBucket != items[index - 1].shownBucket
    }
}

// MARK: - Mark as Read

extension VerticalTabs.Agent {
    /// The unread replies among `sessions`, each once: what Mark as Read acks.
    static func unreadReplies(_ sessions: [Session]) -> [(key: String, replyId: String)] {
        var seen = Set<String>()
        return sessions.compactMap { session in
            guard session.unread, !session.lastReplyId.isEmpty, seen.insert(session.key).inserted else { return nil }
            return (session.key, session.lastReplyId)
        }
    }
}
