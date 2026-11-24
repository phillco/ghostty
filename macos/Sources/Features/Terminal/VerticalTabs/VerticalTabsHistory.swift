import Foundation

/// The sidebar's History drawer: `TabHistory` (what Mouse Back/Forward walk),
/// newest first, so one row down is one Back and one row up is one Forward.
extension VerticalTabs {
    /// A `TabHistory` entry as the drawer labels it.
    struct HistoryEntry: Equatable {
        /// The tab's window.
        let id: ObjectIdentifier
        var title: String
        /// Its tab group's color; nil when loose.
        var groupColor: GroupColor?
        /// In another window than the sidebar showing it.
        var inOtherWindow = false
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

        init() {}

        init(entries: [HistoryEntry?], current: Int, canGoBack: Bool, canGoForward: Bool) {
            rows = entries.enumerated().reversed().compactMap { index, entry in
                guard let entry else { return nil }
                let role: HistoryRow.Role = index > current ? .forward : index == current ? .current : .back
                return HistoryRow(entry: entry, entryIndex: index, role: role)
            }
            self.canGoBack = canGoBack
            self.canGoForward = canGoForward
        }

        var currentID: ObjectIdentifier? { rows.first { $0.role == .current }?.id }
        /// Where the current entry's row is, counting from the top.
        var currentRow: Int? { rows.firstIndex { $0.role == .current } }
    }
}
