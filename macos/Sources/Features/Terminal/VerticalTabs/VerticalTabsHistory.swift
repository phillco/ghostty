import CoreGraphics
import Foundation

/// The sidebar's History drawer: `TabHistory` (what Mouse Back/Forward walk),
/// newest first, so one row down is one Back and one row up is one Forward.
extension VerticalTabs {
    /// A `TabHistory` entry as the drawer labels it.
    struct HistoryEntry: Equatable {
        /// The tab's window.
        let id: ObjectIdentifier
        var title: String
        /// A provisional `agentd` auto-title, or an unstarted session: italics.
        var isProvisionalTitle = false
        /// Its tab group's color; nil when loose.
        var groupColor: GroupColor?
        /// In another window than the sidebar showing it.
        var inOtherWindow = false
        var platform: Platform = .terminal
        var projectIcon: ProjectIcon?
        var folder: String?
        /// The idle (or turn) age, as the sidebar shows it.
        var age: String?
        var status: Agent.Display?
        var edge: Agent.EdgeMark?
        var bell = false
        /// History rows only (never Inbox or Sent, so a reply never diffs
        /// them): the agent's last message, see `historyReply`.
        var reply: HistoryReply?
    }

    /// The beginning of a tab's newest agent message, for its History row.
    struct HistoryReply: Equatable {
        /// As sent; the card wraps it.
        var text: String
        /// On one line, after the row's title.
        var preview: String
        var date: Date
        var platform: Platform
    }

    /// Each tab's `historyReply`, by its window.
    static func historyReplies(_ tabs: [TabAttention]) -> [ObjectIdentifier: HistoryReply] {
        Dictionary(tabs.compactMap { tab in historyReply(tab).map { (tab.windowID, $0) } },
                   uniquingKeysWith: { a, _ in a })
    }

    /// The newest `lastReply` among `tab`'s splits with any text, the
    /// earlier split in tree order on a tie; nil when none has one.
    static func historyReply(_ tab: TabAttention) -> HistoryReply? {
        var best: (split: SplitAttention, date: Date, preview: String)?
        for split in tab.splits {
            guard let date = split.replyTextDate, let preview = split.replyText.flatMap(Agent.oneLine) else { continue }
            if let current = best?.date, current >= date { continue }
            best = (split, date, preview)
        }
        guard let best, let text = best.split.replyText else { return nil }
        return .init(text: text, preview: best.preview, date: best.date,
                     platform: platform(.terminal, provider: best.split.provider))
    }

    struct HistoryRow: Identifiable, Equatable {
        enum Role: Equatable {
            /// Newer than the current entry: Forward reaches it.
            case forward
            case current
            /// Older: Back reaches it.
            case back
        }

        var entry: HistoryEntry
        /// Its index in `TabHistory.tabs`, for `jump(to:)`.
        let entryIndex: Int
        let role: Role

        /// Entries are unique per tab, so the tab names the row.
        var id: ObjectIdentifier { entry.id }
    }

    struct HistoryState: Equatable {
        /// Newest first. Closed tabs not yet pruned are skipped.
        var rows: [HistoryRow] = []
        /// `3/6`: the current entry's place counting from the oldest, of all entries.
        var position: (current: Int, count: Int)? {
            guard let current = rows.first(where: { $0.role == .current }) else { return nil }
            return (rows.count - (rows.firstIndex { $0.id == current.id } ?? 0), rows.count)
        }
        var canGoBack = false
        var canGoForward = false
        /// The focused tab isn't recorded yet (`tab-history-visit-dwell`): the
        /// current row is the tab glanced away from, and clicking it returns there.
        var hasPendingVisit = false

        init() {}

        init(
            entries: [HistoryEntry?], current: Int, canGoBack: Bool, canGoForward: Bool,
            hasPendingVisit: Bool = false
        ) {
            rows = entries.enumerated().reversed().compactMap { index, entry in
                guard let entry else { return nil }
                let role: HistoryRow.Role = index > current ? .forward : index == current ? .current : .back
                return HistoryRow(entry: entry, entryIndex: index, role: role)
            }
            self.canGoBack = canGoBack
            self.canGoForward = canGoForward
            self.hasPendingVisit = hasPendingVisit
        }

        /// Which optional columns any row uses, so every row reserves the same
        /// widths and titles line up, without empty columns when none use them.
        func columns(_ options: HistoryDisplay) -> HistoryColumns {
            var columns = HistoryColumns()
            for row in rows {
                let entry = row.entry
                if options.showGroupDot, entry.groupColor != nil { columns.groupBar = true }
                if entry.statusIndicator(options) != nil { columns.status = true }
                if options.showProjectIcons, entry.projectIcon != nil { columns.projectIcon = true }
                if entry.inOtherWindow { columns.otherWindow = true }
                if options.showFolders, entry.folder != nil { columns.folder = true }
                if options.showIdleTime, entry.age != nil { columns.age = true }
            }
            columns.platform = options.showPlatformIcons && !rows.isEmpty
            return columns
        }

        var currentID: ObjectIdentifier? { rows.first { $0.role == .current }?.id }
        /// Where the current entry's row is, counting from the top.
        var currentRow: Int? { rows.firstIndex { $0.role == .current } }
    }
}

extension VerticalTabs {
    /// The History drawer's `vertical-tabs-history-show-*` choices, plus the
    /// sidebar settings its status indicator follows.
    struct HistoryDisplay: Equatable {
        var showStatus = true
        var showGroupDot = true
        var showProjectIcons = false
        var showPlatformIcons = false
        var showFolders = false
        var showIdleTime = true
        var unreadStyle: VerticalTabsSettings.UnreadStyle = .barAndWash
        var activityIndicator = true
    }

    /// What a History row draws in its status column, loudest first.
    enum HistoryStatusIndicator: Equatable {
        /// Awaiting, working or error: `StatusDot`'s colors.
        case status(Agent.Display)
        /// An unread reply: a blue dot.
        case unread
        case bell
        /// New output short of a reply: a dim blue dot.
        case activity
    }

    /// Optional columns some row in the drawer fills.
    struct HistoryColumns: Equatable {
        var groupBar = false
        var status = false
        var platform = false
        var projectIcon = false
        var otherWindow = false
        var folder = false
        var age = false
    }

    /// How much of a row's trailing detail fits, decided once for the whole
    /// drawer so ages stay in one column: the folder goes first, then the age,
    /// before the title is squeezed below a readable width.
    enum HistoryWidthTier: Int, Comparable {
        case bare, age, full

        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

        /// - Parameters:
        ///   - width: the row's width inside its padding.
        ///   - fixed: leading columns, marker, other-window icon and spacing.
        static func fitting(width: CGFloat, fixed: CGFloat, titleFloor: CGFloat,
                            folder: CGFloat, age: CGFloat) -> Self {
            let room = width - fixed - titleFloor
            if room >= folder + age { return .full }
            if room >= age { return .age }
            return .bare
        }
    }
}

extension VerticalTabs.HistoryEntry {
    /// The status column's mark, or nil to leave it blank.
    func statusIndicator(_ options: VerticalTabs.HistoryDisplay) -> VerticalTabs.HistoryStatusIndicator? {
        guard options.showStatus else { return nil }
        if let status, VerticalTabsAgentBadges.showsStatusDot(status) { return .status(status) }
        if edge == .unread || status == .unread, options.unreadStyle != .none { return .unread }
        if bell { return .bell }
        if edge == .activity, options.activityIndicator { return .activity }
        return nil
    }

    /// An unread reply or a bell: Mark as Read has something to clear.
    var needsRead: Bool { edge == .unread || status == .unread || bell }

    /// A loud status dot hides the unread dot: tint the row instead, like the sidebar's wash.
    func showsUnreadWash(_ options: VerticalTabs.HistoryDisplay) -> Bool {
        guard case .status? = statusIndicator(options) else { return false }
        return edge == .unread && options.unreadStyle.showsWash
    }
}

extension VerticalTabsSettings.ConfigValues {
    var historyDisplay: VerticalTabs.HistoryDisplay {
        .init(
            showStatus: historyShowStatus, showGroupDot: historyShowGroupDot,
            showProjectIcons: historyShowProjectIcons, showPlatformIcons: historyShowPlatformIcons,
            showFolders: historyShowFolders, showIdleTime: historyShowIdleTime,
            unreadStyle: unreadStyle, activityIndicator: activityIndicator)
    }
}
