import SwiftUI

/// The sidebar's `agentd` indicators: a status mark before the title and a
/// note/child-job badge after it. All static: no animation, so a busy agent
/// costs WindowServer nothing between refreshes.
enum VerticalTabsAgentBadges {
    static let amber = Color(red: 1.0, green: 0.72, blue: 0.0)
    static let working = Color(red: 1.0, green: 0.55, blue: 0.2)
    static let done = Color(red: 0.3, green: 0.78, blue: 0.4)
    static let error = Color(nsColor: .systemRed)

    /// How much of a badge a row has room for.
    enum Detail: Equatable {
        case none
        /// The kind glyph only.
        case glyph
        /// Glyph plus progress and job count.
        case full
    }

    /// The tooltip's status line, nil for idle and plain shells.
    static func statusText(_ row: VerticalTabRow) -> String? {
        switch row.status {
        case .awaiting?:
            return awaitingText(detail: awaitingDetail(kind: row.awaitingKind, noteText: row.badge.primaryNoteText))
        case .working?: return "Working"
        case .waiting?:
            let line = waitingLine(row.badge)
            return line.lead ? waitingText(detail: line.detail) : "Waiting"
        case .error?: return row.errorDetail.isEmpty ? "Error" : "Error: \(row.errorDetail)"
        case .unread?, .idle?, nil: return nil
        }
    }

    /// `Awaiting you` alone; with a detail, `Awaiting · Approval`.
    static func awaitingLead(hasDetail: Bool) -> String { hasDetail ? "Awaiting" : "Awaiting you" }

    static func awaitingText(detail: String?) -> String {
        detail.map { "\(awaitingLead(hasDetail: true)) · \($0)" } ?? awaitingLead(hasDetail: false)
    }

    static func waitingText(detail: String?) -> String { detail.map { "Waiting · \($0)" } ?? "Waiting" }

    /// Whether a row (or a collapsed group) gets the leading `StatusDot`:
    /// working, a failed turn, or waiting on you.
    static func showsStatusDot(_ status: VerticalTabs.Agent.Display?) -> Bool {
        status.map { $0 >= .working } ?? false
    }

    /// A collapsed group's dot: its loudest hidden row's, if that one gets a dot.
    static func rollupDotStatus(_ statuses: [VerticalTabs.Agent.Display?]) -> VerticalTabs.Agent.Display? {
        let status = statuses.compactMap { $0 }.max()
        return showsStatusDot(status) ? status : nil
    }

    /// What a compact row draws in its platform glyph's place.
    enum CompactGlyph: Equatable {
        case awaiting
        case error
        case platform

        init(_ status: VerticalTabs.Agent.Display?) {
            switch status {
            case .awaiting?: self = .awaiting
            case .error?: self = .error
            default: self = .platform
            }
        }
    }

    /// The tooltip's unread/activity line.
    static func edgeText(_ edge: VerticalTabs.Agent.EdgeMark?) -> String? {
        switch edge {
        case .unread?: return "Unread reply"
        case .activity?: return "New activity"
        case nil: return nil
        }
    }

    /// A Clarc-style capsule down the row's leading edge: bright blue for an
    /// unread reply, dim for new activity. It sits in the sidebar's outer
    /// gutter, left of the row, so it costs the row no width and never meets
    /// the status dot or platform icon. A group card's rows reach past the
    /// card's border to the same column, so every bar lines up in one rail.
    struct EdgeBar: View {
        let edge: VerticalTabs.Agent.EdgeMark
        let metrics: VerticalTabsMetrics
        /// Space left above and below the bar; nil for the compact row's.
        var inset: CGFloat?
        /// The row sits inside a group card, `innerPadding` further in.
        var inCard = false

        static let width: CGFloat = 3.5
        /// Between the bar and a loose row (or a card's border).
        static let clearance: CGFloat = 1.5

        /// Its leading offset from the row: into the sidebar's gutter, past a
        /// card's padding and border for a row in a group.
        static func offset(inCard: Bool) -> CGFloat {
            -(width + clearance) - (inCard ? VerticalTabsGroupStyle.innerPadding : 0)
        }

        static func opacity(_ edge: VerticalTabs.Agent.EdgeMark) -> Double {
            edge == .unread ? 1 : 0.4
        }

        var body: some View {
            Capsule()
                .fill(Color(nsColor: .systemBlue).opacity(Self.opacity(edge)))
                .frame(width: Self.width)
                .padding(.vertical, inset ?? (metrics.minRowHeight * 0.18).rounded())
                .offset(x: Self.offset(inCard: inCard))
                .accessibilityLabel(edge == .unread ? "Unread" : "New activity")
        }
    }

    /// The leading-gutter dot: amber awaiting, red error, orange working. Unread is the
    /// `EdgeBar`, so a tab can show both.
    struct StatusDot: View {
        let status: VerticalTabs.Agent.Display
        let metrics: VerticalTabsMetrics

        var body: some View {
            let size = Self.diameter(status: status, metrics: metrics)
            Circle()
                .fill(color)
                .frame(width: size, height: size)
                .accessibilityLabel(Self.label(status))
        }

        static func label(_ status: VerticalTabs.Agent.Display) -> String {
            switch status {
            case .awaiting: return "Awaiting"
            case .error: return "Error"
            case .waiting: return "Waiting"
            case .working, .unread, .idle: return "Working"
            }
        }

        /// In proportion to the secondary text, but never wider than the
        /// leading padding it sits in, whatever the two font sizes.
        static func diameter(status: VerticalTabs.Agent.Display, metrics: VerticalTabsMetrics) -> CGFloat {
            let wanted = (metrics.secondarySize * (status == .working ? 0.42 : 0.52)).rounded()
            return max(2, min(wanted, metrics.rowPadding - 2))
        }

        private var color: Color { Self.color(status) }

        static func color(_ status: VerticalTabs.Agent.Display) -> Color {
            switch status {
            case .awaiting: return amber
            case .error: return error
            case .working: return working
            case .waiting, .unread, .idle: return .clear
            }
        }
    }

    /// Takes the platform glyph's place while a session waits on you.
    struct AwaitingMark: View {
        let awaitingKind: String

        var body: some View {
            Image(systemName: awaitingKind == "question" ? "questionmark.circle.fill" : "exclamationmark.circle.fill")
                .fontWeight(.semibold)
                .foregroundStyle(amber)
        }
    }

    /// Takes the platform glyph's place while a session's last turn failed.
    struct ErrorMark: View {
        static let symbol = "exclamationmark.triangle.fill"

        var body: some View {
            Image(systemName: Self.symbol)
                .fontWeight(.semibold)
                .foregroundStyle(error)
        }
    }

    // MARK: Two-line rows

    /// The awaiting line's lead word, then a detail: the note, else the kind
    /// of request (`approval` → `Approval`).
    static func awaitingDetail(kind: String, noteText: String?) -> String? {
        if let noteText { return noteText }
        switch kind {
        case "": return nil
        case "question": return "Question"
        default: return kind.prefix(1).uppercased() + kind.dropFirst()
        }
    }

    /// An error row's line-2 detail and chip after its red `Error`: a request
    /// for you (`needs-you`/`blocked`, maybe a sibling split's) stays visible
    /// with its own progress; else the failure, else the errored split's note.
    static func errorLine(errorDetail: String, badge: VerticalTabs.Agent.Badge) -> (detail: String?, progress: String?) {
        if LineStatusMark.attentionSymbol(badge.noteState) != nil, let request = badge.noteText {
            return (request, badge.progress)
        }
        return (errorDetail.isEmpty ? badge.primaryNoteText : errorDetail, badge.primaryProgress)
    }

    /// A waiting row's line 2 (two-line rows) when nothing outranks it.
    struct WaitingLine: Equatable {
        /// Lead with a quiet `Waiting`; false when line 2 is a note.
        var lead: Bool
        var detail: String?
        var progress: String?
        /// `detail` already names the child jobs: the `⚙N` pill would repeat it.
        var namesJobs = false
    }

    /// A waiting row's line 2: a request for you (`needs-you`/`blocked`,
    /// maybe a sibling split's), else the waiting split's own live note
    /// (its own, or the nudger's `waiting` echo), else `Waiting · <task>` /
    /// `Waiting · N tasks`, else `Waiting · <job>` / `Waiting · N jobs`, else `Waiting`.
    static func waitingLine(_ badge: VerticalTabs.Agent.Badge) -> WaitingLine {
        if LineStatusMark.attentionSymbol(badge.noteState) != nil, let request = badge.noteText {
            return .init(lead: false, detail: request, progress: badge.progress)
        }
        if let own = badge.primaryNoteText {
            return .init(lead: false, detail: own, progress: badge.primaryProgress)
        }
        switch badge.tasks.count {
        case 0: break
        case 1: return .init(lead: true, detail: badge.tasks[0])
        case let n: return .init(lead: true, detail: "\(n) tasks")
        }
        switch badge.jobNames.count {
        case 0: return .init(lead: true)
        case 1: return .init(lead: true, detail: badge.jobNames[0], namesJobs: true)
        case let n: return .init(lead: true, detail: "\(n) jobs", namesJobs: true)
        }
    }

    /// Whether a row drops its `⚙N` pill: only a waiting line that already
    /// names the jobs, and never while one is blocked (the amber warning stays).
    static func hidesJobsPill(_ status: VerticalTabs.Agent.Display, badge: VerticalTabs.Agent.Badge) -> Bool {
        status == .waiting && !badge.hasBlockedJob && waitingLine(badge).namesJobs
    }

    /// Line 2's status mark, in the leading rail or just after a project
    /// icon: awaiting, error, working, waiting's clock, the note's state, else a quiet idle dot.
    struct LineStatusMark: View {
        let status: VerticalTabs.Agent.Display
        let awaitingKind: String
        let badge: VerticalTabs.Agent.Badge
        let metrics: VerticalTabsMetrics

        var body: some View {
            let size = metrics.secondarySize
            Group {
                switch status {
                case .awaiting:
                    AwaitingMark(awaitingKind: awaitingKind).font(.system(size: size - 1))
                case .error:
                    ErrorMark().font(.system(size: size - 1))
                case .working:
                    // A request for you outranks the busy dot.
                    if let symbol = Self.attentionSymbol(badge.noteState) {
                        Image(systemName: symbol.name)
                            .font(.system(size: size - 1, weight: .semibold))
                            .foregroundStyle(symbol.color)
                    } else {
                        dot(working, diameter: (size * 0.55).rounded())
                    }
                case .waiting:
                    // A request for you (maybe a sibling split's) outranks the clock.
                    let symbol = Self.attentionSymbol(badge.noteState) ?? Self.waitingSymbol
                    Image(systemName: symbol.name)
                        .font(.system(size: size - 1, weight: .semibold))
                        .foregroundStyle(symbol.color)
                case .idle, .unread:
                    if let icon = badge.icon {
                        Text(icon).font(.system(size: size - 1))
                    } else if let symbol = Self.noteSymbol(badge.noteState) {
                        Image(systemName: symbol.name)
                            .font(.system(size: size - 1, weight: .semibold))
                            .foregroundStyle(symbol.color)
                    } else if badge.noteState == "active" {
                        dot(Color(nsColor: .systemBlue), diameter: (size * 0.55).rounded())
                    } else {
                        dot(done.opacity(0.55), diameter: (size * 0.45).rounded())
                    }
                }
            }
            .accessibilityHidden(true)
        }

        private func dot(_ color: Color, diameter: CGFloat) -> some View {
            Circle().fill(color).frame(width: diameter, height: diameter)
        }

        /// Waiting on background work: the waiting note's clock.
        static let waitingSymbol = (name: "clock", color: Color.secondary)

        /// `needs-you` and `blocked`: shown even while the agent works.
        static func attentionSymbol(_ state: String?) -> (name: String, color: Color)? {
            state == "needs-you" || state == "blocked" ? noteSymbol(state) : nil
        }

        static func noteSymbol(_ state: String?) -> (name: String, color: Color)? {
            switch state {
            case "needs-you": return ("questionmark.circle.fill", amber)
            case "blocked": return ("exclamationmark.circle.fill", amber)
            case "done": return ("checkmark.circle.fill", done)
            case "waiting": return waitingSymbol
            default: return nil
            }
        }
    }

    /// A note's `2/3`.
    struct ProgressChip: View {
        let text: String
        let metrics: VerticalTabsMetrics

        var body: some View {
            Text(text)
                .font(.system(size: metrics.chipSize, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 4)
                .padding(.vertical, 0.5)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
                .fixedSize()
        }
    }

    /// `⚙N` active child jobs; amber while any is blocked.
    struct JobsPill: View {
        let count: Int
        let blocked: Bool
        let metrics: VerticalTabsMetrics

        var body: some View {
            Text("⚙\(count)")
                .font(.system(size: metrics.chipSize, weight: blocked ? .semibold : .medium))
                .monospacedDigit()
                .foregroundStyle(blocked ? AnyShapeStyle(amber) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 0.5)
                .background(Capsule().fill(blocked ? amber.opacity(0.16) : Color.primary.opacity(0.09)))
                .fixedSize()
        }
    }

    /// An unsent draft in the composer, Slack-style: a quiet pencil that doesn't
    /// compete with the amber and red attention marks.
    struct DraftMark: View {
        let metrics: VerticalTabsMetrics

        var body: some View {
            Image(systemName: "pencil")
                .font(.system(size: metrics.secondarySize, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize()
                .help("Unsent draft")
                .accessibilityLabel("Unsent draft")
        }
    }

    /// A note's state glyph, with its progress and the active job count.
    struct BadgeView: View {
        let badge: VerticalTabs.Agent.Badge
        let detail: Detail
        let metrics: VerticalTabsMetrics

        var body: some View {
            let size = metrics.secondarySize
            HStack(spacing: max(2, (size * 0.25).rounded())) {
                if let icon = badge.icon {
                    Text(icon).font(.system(size: size - 1))
                } else if let glyph {
                    Image(systemName: glyph.name)
                        .font(.system(size: size - 1, weight: .semibold))
                        .foregroundStyle(glyph.color)
                }
                if detail == .full || (glyph == nil && badge.icon == nil), let text = badge.text {
                    Text(text)
                        .font(.system(size: size, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, detail == .full && badge.text != nil ? metrics.pillHorizontalPadding : 0)
            .padding(.vertical, metrics.pillVerticalPadding)
            .background(
                Capsule().fill(Color.primary.opacity(detail == .full && badge.text != nil ? 0.08 : 0))
            )
            .fixedSize()
        }

        private var glyph: (name: String, color: Color)? {
            switch badge.kind {
            case .attention?: return ("exclamationmark.triangle.fill", amber)
            case .done?: return ("checkmark", done)
            case .waiting?: return LineStatusMark.waitingSymbol
            case .active?, nil: return nil
            }
        }
    }
}
