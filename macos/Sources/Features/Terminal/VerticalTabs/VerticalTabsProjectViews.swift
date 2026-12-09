import AppKit
import SwiftUI

/// A Group by Project section: a divider header, then its rows unless collapsed.
struct VerticalTabsProjectSection<Row: View>: View {
    let info: VerticalTabProjectInfo
    let store: VerticalTabsStore
    let metrics: VerticalTabsMetrics
    let secondarySize: CGFloat
    /// `vertical-tabs-show-project-icons`.
    var showsIcon = true
    /// The sidebar's `+` and `⋯`, on the first header.
    var trailing: AnyView?
    /// Builds a member row.
    @ViewBuilder let row: (VerticalTabRow) -> Row

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VerticalTabsProjectHeader(
                info: info, store: store, metrics: metrics, secondarySize: secondarySize,
                showsIcon: showsIcon, trailing: trailing)
            if !info.isCollapsed {
                ForEach(info.rows) { member in row(member) }
            }
        }
        // Where a dragged project or group would land.
        .overlay { VerticalTabsProjectEdgeDropOverlay(drag: store.drag, project: info.id) }
    }
}

/// A project's divider: chevron, icon, name and count over a hairline rule,
/// with a `+` on hover. Clicking it (anywhere but its buttons) collapses or
/// expands the project; dragging it reorders projects.
struct VerticalTabsProjectHeader: View {
    let info: VerticalTabProjectInfo
    let store: VerticalTabsStore
    let metrics: VerticalTabsMetrics
    let secondarySize: CGFloat
    /// `vertical-tabs-show-project-icons`.
    var showsIcon = true
    /// The sidebar's `+` and `⋯`, when this is the sidebar's first row.
    var trailing: AnyView?

    @State private var hovering = false

    static let iconSize: CGFloat = 15

    /// Rows, which are splits once a tab has several.
    private var countLabel: String {
        let count = info.rows.count
        return count == info.tabCount ? "\(count) tabs" : "\(count) panes"
    }

    /// Other has no folder to open a tab in.
    private var canAddTab: Bool { !info.id.isEmpty }

    var body: some View {
        HStack(spacing: 4) {
            collapsible(label)
                .help(info.path.map { "\(info.label) — \($0)" } ?? info.label)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Project \(info.label), \(countLabel), \(info.isCollapsed ? "collapsed" : "expanded")")
                .accessibilityAction { store.host?.setProjectCollapsed(info.id, !info.isCollapsed) }
            if canAddTab {
                // Its place always held, so the count doesn't shift when it
                // shows; a button only on hover, so AppKit's key view loop
                // doesn't walk one per project on every tab switch.
                if hovering {
                    VerticalTabsProjectNewTabButton(size: max(9, secondarySize - 1), help: newTabHelp) {
                        store.host?.newTab(inProject: info.id, repeatClicks: true)
                    }
                    .fixedSize()
                } else {
                    VerticalTabsProjectNewTabButton.label(size: max(9, secondarySize - 1), hovered: false)
                        .fixedSize()
                        .hidden()
                }
            }
            Spacer(minLength: 4)
            if info.isCollapsed { rollup }
            if let trailing { trailing }
        }
        .padding(.leading, max(2, metrics.rowPadding - 3))
        // The sidebar's controls line up with its standalone bar's.
        .padding(.trailing, trailing == nil
                 ? max(2, metrics.rowPadding - 4)
                 : VerticalTabsSidebar.controlsTrailingInset - VerticalTabsMetrics.sidebarGutter)
        .padding(.top, topGap)
        .padding(.bottom, 3)
        // Behind the row, so the rest of it (spacer and padding included)
        // collapses and drags too; the buttons on top keep their clicks.
        .background { collapsible(Color.clear).accessibilityHidden(true) }
        .background { VerticalTabsProjectHeaderDropOverlay(drag: store.drag, project: info.id) }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.primary.opacity(0.18)).frame(height: 0.5).allowsHitTesting(false)
        }
        .padding(.bottom, max(2, metrics.rowGap))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            if canAddTab {
                Button("New Tab in Project") { store.host?.newTab(inProject: info.id) }
                Divider()
            }
            Button(info.isCollapsed ? "Expand Project" : "Collapse Project") {
                store.host?.setProjectCollapsed(info.id, !info.isCollapsed)
            }
            if info.canRegenerateIcon {
                Divider()
                Button("Regenerate Icon") {
                    VerticalTabsProjectIconStore.shared.regenerateIcon(forProject: info.id, showing: info.icon)
                }
            }
        }
        // Its top gap drops a tab before the project; the rest, into it.
        .modifier(VerticalTabsDropTarget(target: .project(info.id), store: store, edgeGap: topGap))
    }

    /// Above the divider: a gap from the previous item, or the controls' inset.
    private var topGap: CGFloat {
        trailing == nil ? max(4, (metrics.fontSize * 0.6).rounded()) : VerticalTabsSidebar.controlsTopInset
    }

    private var label: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.system(size: max(8, secondarySize - 3), weight: .bold))
                .rotationEffect(.degrees(info.isCollapsed ? 0 : 90))
                .foregroundStyle(.secondary)
                .frame(width: 10)
            icon
            Text(info.label)
                .font(.system(size: secondarySize + 0.5, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
            Text("\(info.rows.count)")
                .font(.system(size: max(9, secondarySize - 1), weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .fixedSize()
        }
    }

    /// Clicking toggles the project; dragging reorders it. Not a Button:
    /// a button's press would swallow the drag.
    private func collapsible<Content: View>(_ content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture { store.host?.setProjectCollapsed(info.id, !info.isCollapsed) }
            .onDrag { store.drag.dragProject(info.id) }
    }

    @ViewBuilder
    private var icon: some View {
        if !showsIcon {
            EmptyView()
        } else if let icon = info.icon {
            VerticalTabsProjectIconView(icon: icon, size: Self.iconSize)
                .frame(width: Self.iconSize, height: Self.iconSize)
        } else if info.id.isEmpty {
            Image(systemName: "questionmark.folder")
                .font(.system(size: secondarySize))
                .foregroundStyle(.tertiary)
                .frame(width: Self.iconSize, height: Self.iconSize)
        } else {
            Image(systemName: "folder.fill")
                .font(.system(size: secondarySize))
                .foregroundStyle(Color(hue: VerticalTabs.hue(for: info.label), saturation: 0.45, brightness: 0.85))
                .frame(width: Self.iconSize, height: Self.iconSize)
        }
    }

    /// The loudest state among the hidden tabs: awaiting, then error, then
    /// working, then an unread reply, then a bell.
    @ViewBuilder
    private var rollup: some View {
        let rows = info.rows
        if let status = VerticalTabsAgentBadges.rollupDotStatus(rows.map(\.status)) {
            VerticalTabsAgentBadges.StatusDot(status: status, metrics: metrics)
        } else if rows.contains(where: { $0.edge == .unread || $0.status == .unread }) {
            Circle().fill(Color(nsColor: .systemBlue)).frame(width: 6, height: 6)
                .accessibilityLabel("Unread")
        } else if rows.contains(where: \.bell) {
            Image(systemName: "bell.fill")
                .font(.system(size: secondarySize - 1))
                .foregroundStyle(.orange)
        }
    }

    /// Names the folder the new tab opens in. Only looked up on hover: it
    /// reads the file system.
    private var newTabHelp: String {
        guard hovering, let directory = store.host?.newTabDirectory(inProject: info.id),
              let path = VerticalTabs.abbreviatedPath(directory) else { return "New Tab in \(info.label)" }
        return "New Tab in \(info.label) (\(path))"
    }
}

/// A project header's `+`.
struct VerticalTabsProjectNewTabButton: View {
    let size: CGFloat
    let help: String
    let action: () -> Void

    @State private var hovered = false

    static func label(size: CGFloat, hovered: Bool) -> some View {
        Image(systemName: "plus")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(hovered ? Color.primary : Color.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(hovered ? 0.12 : 0)))
            .contentShape(Rectangle())
    }

    var body: some View {
        Button(action: action) { Self.label(size: size, hovered: hovered) }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
