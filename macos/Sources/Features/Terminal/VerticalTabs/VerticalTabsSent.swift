import CoreGraphics
import Foundation

/// The drawer's Sent mode: open agent tabs by the last message Phil sent
/// them, newest first, each with that message's text. Built in the same
/// per-split pass as the Inbox (`TabAttention`).
extension VerticalTabs {
    /// A tab's place in Sent, from the split that holds its newest prompt.
    struct SentItem: Equatable, Identifiable {
        let id: ObjectIdentifier
        /// The split a click focuses, and whose state the row shows.
        var surfaceID: UUID
        var sentDate: Date
        /// The prompt's text, as sent; nil when `agentd` hasn't indexed it.
        var text: String?
        var display: Agent.Display?
        var unread = false
        var hasNewActivity = false
        var bell = false
        var provider = ""
        var hostOrder: Int
        var tabOrder: Int
    }

    /// One item per tab with a prompt, newest first (ties in window then
    /// sidebar order); plain shells and unprompted sessions are left out.
    static func sentItems(_ tabs: [TabAttention]) -> [SentItem] {
        let items: [SentItem] = tabs.compactMap { tab in
            // The newest prompt; a tie goes to the earlier split in tree order.
            var best: SplitAttention?
            for split in tab.splits {
                guard let date = split.sentDate else { continue }
                if let current = best?.sentDate, current >= date { continue }
                best = split
            }
            guard let split = best, let date = split.sentDate else { return nil }
            return SentItem(
                id: tab.windowID, surfaceID: split.surfaceID, sentDate: date, text: split.sentText,
                display: split.display, unread: split.isUnread, hasNewActivity: split.hasNewActivity,
                bell: split.bell, provider: split.provider, hostOrder: tab.hostOrder, tabOrder: tab.tabOrder)
        }
        return items.sorted { a, b in
            if a.sentDate != b.sentDate { return a.sentDate > b.sentDate }
            if a.hostOrder != b.hostOrder { return a.hostOrder < b.hostOrder }
            return a.tabOrder < b.tabOrder
        }
    }

    /// A Sent row as one sidebar's drawer draws it: History's row content,
    /// marked by the prompting split, aged from the prompt.
    struct SentRow: Equatable, Identifiable {
        var item: SentItem
        var entry: HistoryEntry
        /// The prompt on one line, for the row; the tooltip wraps `item.text`.
        var preview: String?

        var id: ObjectIdentifier { item.id }

        init(item: SentItem, entry: HistoryEntry, now: Date) {
            self.item = item
            self.entry = entry.showing(item)
            self.entry.age = ageText(since: item.sentDate, now: now)
            preview = item.text.flatMap(Agent.oneLine)
        }
    }

    struct SentState: Equatable {
        var rows: [SentRow] = []

        func columns(_ options: HistoryDisplay) -> HistoryColumns {
            var state = HistoryState()
            state.rows = rows.enumerated().map { HistoryRow(entry: $1.entry, entryIndex: $0, role: .back) }
            return state.columns(options)
        }
    }

    /// How wide the preview after a title may draw, or nil to leave it out:
    /// all of it when it fits, else a truncated prefix only when at least
    /// `minPrefix` fits (never a lone `…`).
    static func sentPreviewWidth(available: CGFloat, title: CGFloat, gap: CGFloat, preview: CGFloat,
                                 minPrefix: CGFloat) -> CGFloat? {
        let room = available - title - gap
        guard preview > 0, room > 0 else { return nil }
        if preview <= room { return preview }
        return room >= minPrefix ? room : nil
    }
}

extension VerticalTabs.HistoryEntry {
    /// This tab's entry marked by the split that holds its newest prompt,
    /// not the tab's loudest split.
    func showing(_ item: VerticalTabs.SentItem) -> Self {
        var entry = self
        entry.status = item.display
        entry.edge = item.unread ? .unread : item.hasNewActivity ? .activity : nil
        entry.bell = item.bell
        let platform = VerticalTabs.platform(.terminal, provider: item.provider)
        if platform != .terminal { entry.platform = platform }
        return entry
    }
}

extension VerticalTabs.HistoryDisplay {
    /// Sent keeps its status marks, and gives the folder's room to the prompt.
    var forSent: Self {
        var display = forInbox
        display.showFolders = false
        return display
    }
}
