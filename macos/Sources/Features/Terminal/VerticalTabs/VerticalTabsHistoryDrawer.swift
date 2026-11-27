import SwiftUI

/// The History drawer docked under the tab list: `TabHistory` newest first,
/// with Back/Forward in its header. Folds down to the header bar.
struct VerticalTabsHistoryDrawer: View {
    @ObservedObject var store: VerticalTabsStore
    @ObservedObject var settings: VerticalTabsSettings
    /// The most the rows may take; they scroll past `vertical-tabs-recents-limit` or this.
    var maxListHeight: CGFloat = .infinity
    @Environment(\.colorScheme) private var colorScheme

    /// The share of the sidebar's height the rows may take.
    static let maxHeightShare: CGFloat = 0.35

    private var history: VerticalTabs.HistoryState { store.history }
    private var metrics: Metrics { Metrics(sidebarFontSize: settings.fontSize) }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !settings.historyCollapsed, !history.rows.isEmpty {
                list
            }
        }
        .background(Color.black.opacity(colorScheme == .dark ? 0.14 : 0.035))
        .overlay(alignment: .top) {
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
        }
        // Rows come and go in one frame, like the tab list.
        .transaction { $0.animation = nil }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 4) {
            Button {
                settings.historyCollapsed.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: settings.historyCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: metrics.fontSize - 2.5, weight: .bold))
                        .frame(width: metrics.markerWidth)
                    Text("History")
                        .font(.system(size: metrics.fontSize + 0.5, weight: .semibold))
                    if let position = history.position {
                        Text("\(position.current)/\(position.count)")
                            .font(.system(size: metrics.fontSize - 0.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 2)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(settings.historyCollapsed ? "Show History" : "Hide History")

            stepButton("chevron.left", enabled: history.canGoBack, help: "Back (⌘[ or Mouse Back)") {
                store.host?.historyBack()
            }
            stepButton("chevron.right", enabled: history.canGoForward, help: "Forward (⌘] or Mouse Forward)") {
                store.host?.historyForward()
            }
        }
        .foregroundStyle(.secondary)
        .padding(.leading, VerticalTabsMetrics.sidebarGutter + metrics.rowPadding)
        .padding(.trailing, VerticalTabsMetrics.sidebarGutter + 2)
        .frame(height: metrics.headerHeight)
    }

    private func stepButton(
        _ symbol: String, enabled: Bool, help: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: metrics.fontSize - 1, weight: .semibold))
                .frame(width: metrics.stepButtonWidth, height: metrics.headerHeight - 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
        .help(help)
    }

    // MARK: List

    private var list: some View {
        let visible = min(history.rows.count, max(1, settings.config.recentsLimit))
        let height = Self.listHeight(rows: visible, metrics: metrics, max: maxListHeight)
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(history.rows) { row in
                        HistoryRowView(row: row, metrics: metrics) {
                            store.host?.jumpHistory(to: row.id)
                        }
                        .id(row.id)
                    }
                }
                .padding(.horizontal, VerticalTabsMetrics.sidebarGutter)
            }
            .frame(height: height, alignment: .top)
            .onAppear { scrollToCurrent(proxy, anchor: .center) }
            // Both: a promotion moves the current tab's row; a visit puts a new tab in row 0.
            .onChange(of: history.currentRow) { _ in scrollToCurrent(proxy, anchor: nil) }
            .onChange(of: history.currentID) { _ in scrollToCurrent(proxy, anchor: nil) }
            // A shorter window shrinks the rows' viewport under the current one.
            .onChange(of: height) { _ in scrollToCurrent(proxy, anchor: nil) }
        }
    }

    /// `rows` rows tall, but never over `max` (at least one row shows).
    static func listHeight(rows: Int, metrics: Metrics, max: CGFloat) -> CGFloat {
        let full = CGFloat(rows) * metrics.rowHeight + metrics.listBottomPadding
        return Swift.max(metrics.rowHeight, Swift.min(full, max))
    }

    private func scrollToCurrent(_ proxy: ScrollViewProxy, anchor: UnitPoint?) {
        guard let id = history.currentID else { return }
        proxy.scrollTo(id, anchor: anchor)
    }

    /// Sizes in proportion to the sidebar's font, staying well below it.
    struct Metrics: Equatable {
        let fontSize: CGFloat

        init(sidebarFontSize: CGFloat) {
            fontSize = min(11, max(10, (sidebarFontSize * 0.7 * 2).rounded() / 2))
        }

        var rowHeight: CGFloat { (fontSize * 1.8).rounded() }
        var headerHeight: CGFloat { (fontSize * 2.3).rounded() }
        var markerWidth: CGFloat { (fontSize * 0.9).rounded() }
        var dotSize: CGFloat { max(5, (fontSize * 0.55).rounded()) }
        var rowPadding: CGFloat { (fontSize * 0.5).rounded() }
        var stepButtonWidth: CGFloat { (fontSize * 1.8).rounded() }
        var listBottomPadding: CGFloat { 4 }
    }
}

private struct HistoryRowView: View {
    let row: VerticalTabs.HistoryRow
    let metrics: VerticalTabsHistoryDrawer.Metrics
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    private var isCurrent: Bool { row.role == .current }

    var body: some View {
        HStack(spacing: 5) {
            marker
                .frame(width: metrics.markerWidth)
            Circle()
                .fill(dotColor)
                .frame(width: metrics.dotSize, height: metrics.dotSize)
            Text(row.entry.title)
                .font(.system(size: metrics.fontSize, weight: isCurrent ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if row.entry.inOtherWindow {
                Image(systemName: "macwindow")
                    .font(.system(size: metrics.fontSize - 2))
                    .foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(Color.primary.opacity(textOpacity))
        .padding(.horizontal, metrics.rowPadding)
        .frame(maxWidth: .infinity, minHeight: metrics.rowHeight, maxHeight: metrics.rowHeight, alignment: .leading)
        .background { highlight }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if !isCurrent { action() } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if !isCurrent { action() } }
        .help(tooltip)
    }

    @ViewBuilder
    private var marker: some View {
        switch row.role {
        case .current:
            Text("▸")
                .font(.system(size: metrics.fontSize + 1.5, weight: .bold))
        case .forward:
            Image(systemName: "arrow.up")
                .font(.system(size: metrics.fontSize - 3, weight: .semibold))
        case .back:
            Color.clear.frame(width: 1, height: 1)
        }
    }

    private var textOpacity: Double {
        switch row.role {
        case .forward: return 0.5
        case .current: return 1
        case .back: return 0.78
        }
    }

    private var dotColor: Color {
        guard let color = row.entry.groupColor else { return Color.primary.opacity(0.22) }
        return VerticalTabsGroupStyle.color(color).opacity(row.role == .forward ? 0.6 : 1)
    }

    @ViewBuilder
    private var highlight: some View {
        let shape = RoundedRectangle(cornerRadius: (metrics.fontSize * 0.45).rounded(), style: .continuous)
        let dark = colorScheme == .dark
        if isCurrent {
            shape.fill(Color.white.opacity(VerticalTabsRowHighlight.selectedFill(dark: dark) * (dark ? 0.8 : 0.9)))
                .overlay(shape.strokeBorder(
                    Color.primary.opacity(VerticalTabsRowHighlight.selectedRim(dark: dark) * 0.8), lineWidth: 1))
        } else {
            shape.fill(Color.primary.opacity(hovering ? VerticalTabsRowHighlight.hoverFill * 1.4 : 0))
        }
    }

    private var tooltip: String {
        var lines = [row.entry.title]
        if row.entry.inOtherWindow { lines.append("In another window") }
        return lines.joined(separator: "\n")
    }
}
