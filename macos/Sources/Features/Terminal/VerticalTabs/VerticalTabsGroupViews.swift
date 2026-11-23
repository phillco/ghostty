import AppKit
import SwiftUI

/// One entry in a draggable section: a loose row or a group's card.
enum VerticalTabsSidebarItem: Identifiable {
    case tab(VerticalTabRow)
    case group(VerticalTabGroupInfo, [VerticalTabRow])

    var id: AnyHashable {
        switch self {
        case .tab(let row): return AnyHashable(row.id)
        case .group(let info, _): return AnyHashable(info.id)
        }
    }

    /// Runs of rows in the same group become one card (groups are contiguous).
    static func items(_ rows: [VerticalTabRow], groups: [UUID: VerticalTabGroupInfo]) -> [Self] {
        var items: [Self] = []
        for row in rows {
            guard let id = row.groupID, let info = groups[id] else {
                items.append(.tab(row))
                continue
            }
            if case .group(let last, var members) = items.last, last.id == id {
                members.append(row)
                items[items.count - 1] = .group(last, members)
            } else {
                items.append(.group(info, [row]))
            }
        }
        return items
    }
}

/// Group tints, muted and adapted to dark and light sidebars.
enum VerticalTabsGroupStyle {
    static let cornerRadius: CGFloat = 10
    static let innerPadding: CGFloat = 5
    /// Between a card and its neighbors.
    static let gap: CGFloat = 7
    static let fillOpacity = 0.09
    static let borderOpacity = 0.3

    static func nsColor(_ color: VerticalTabs.GroupColor) -> NSColor {
        let (hue, saturation): (CGFloat, CGFloat) = switch color {
        case .indigo: (0.66, 0.50)
        case .teal: (0.48, 0.55)
        case .amber: (0.11, 0.70)
        case .coral: (0.02, 0.55)
        case .sage: (0.30, 0.32)
        case .violet: (0.78, 0.45)
        case .sky: (0.56, 0.55)
        case .slate: (0.60, 0.16)
        }
        return NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark
                ? NSColor(hue: hue, saturation: saturation, brightness: 0.92, alpha: 1)
                : NSColor(hue: hue, saturation: min(1, saturation + 0.15), brightness: 0.58, alpha: 1)
        }
    }

    static func color(_ color: VerticalTabs.GroupColor) -> Color { Color(nsColor: nsColor(color)) }

    /// A colored dot for menus (which otherwise draw images as templates).
    static func swatch(_ color: VerticalTabs.GroupColor) -> NSImage {
        let tint = nsColor(color)
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            tint.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// A group's tinted card around its rows, or its collapsed pill.
struct VerticalTabsGroupCard: View {
    let info: VerticalTabGroupInfo
    let rows: [VerticalTabRow]
    @ObservedObject var store: VerticalTabsStore
    let metrics: VerticalTabsMetrics
    let secondarySize: CGFloat
    /// Builds a member row: (row, first in group, last in group).
    let row: (VerticalTabRow, Bool, Bool) -> AnyView

    @State private var hovering = false
    @State private var renameText = ""
    @FocusState private var renameFocused: Bool

    private var tint: Color { VerticalTabsGroupStyle.color(info.color) }
    private var isRenaming: Bool { store.renamingGroupID == info.id }
    private var showsHeader: Bool { !info.name.isEmpty || isRenaming }
    private var isDropTarget: Bool { store.drop?.group == info.id }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: VerticalTabsGroupStyle.cornerRadius, style: .continuous)
    }

    var body: some View {
        VStack(spacing: 0) {
            edgeZone(after: false)
            Group {
                if info.isCollapsed { pill } else { card }
            }
            .overlay(alignment: .top) { edgeLine(after: false) }
            .overlay(alignment: .bottom) { edgeLine(after: true) }
            edgeZone(after: true)
        }
    }

    // MARK: Card

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader { header }
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, member in
                row(member, index == 0, index == rows.count - 1)
            }
        }
        .padding(VerticalTabsGroupStyle.innerPadding)
        .background(shape.fill(tint.opacity(VerticalTabsGroupStyle.fillOpacity)))
        .overlay(shape.strokeBorder(
            tint.opacity(isDropTarget ? 0.75 : VerticalTabsGroupStyle.borderOpacity),
            lineWidth: isDropTarget ? 1.5 : 1))
        // Headerless: the menu straddles the card's top edge, over the gap.
        .overlay(alignment: .topTrailing) {
            if !showsHeader, hovering {
                menuButton(capsule: true)
                    .offset(x: -8, y: -VerticalTabsGroupStyle.gap / 2 - 3)
            }
        }
        .contentShape(shape)
        .onHover { hovering = $0 }
        .contextMenu { menuItems }
        .onDrag { dragGroup() }
        // The tinted padding around the rows: a tab joins the group.
        .modifier(VerticalTabsDropTarget(target: .card(info.id), store: store))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(info.name.isEmpty ? "Tab group" : "Tab group \(info.name)")
    }

    private var header: some View {
        HStack(spacing: 5) {
            chevron
            Circle().fill(tint).frame(width: 6, height: 6)
            if isRenaming {
                TextField("Group name", text: $renameText)
                    .textFieldStyle(.plain)
                    .font(.system(size: secondarySize, weight: .semibold))
                    .focused($renameFocused)
                    .onAppear {
                        renameText = store.host?.groupName(info.id) ?? info.name
                        // After this update: the double-click that opened the
                        // editor focuses the sidebar, whose first field (Filter)
                        // would otherwise take the keys.
                        DispatchQueue.main.async { renameFocused = true }
                    }
                    .onSubmit { finishRename(commit: true) }
                    .onExitCommand { finishRename(commit: false) }
                    .onChange(of: renameFocused) { focused in
                        if !focused, isRenaming { finishRename(commit: true) }
                    }
            } else {
                Text(info.name)
                    .font(.system(size: secondarySize, weight: .semibold))
                    .foregroundStyle(tint.opacity(0.95))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .onTapGesture(count: 2) { store.renamingGroupID = info.id }
            }
            Spacer(minLength: 4)
            if hovering, !isRenaming { menuButton(capsule: false) }
            count
        }
        .padding(.leading, max(2, metrics.rowPadding - VerticalTabsGroupStyle.innerPadding))
        .padding(.trailing, max(2, metrics.rowPadding - VerticalTabsGroupStyle.innerPadding - 1))
        .padding(.top, 1)
        .padding(.bottom, 3)
        .contentShape(Rectangle())
        .onDrag { dragGroup() }
        .modifier(VerticalTabsDropTarget(target: .header(info.id), store: store))
    }

    private var chevron: some View {
        Button {
            store.host?.setGroupCollapsed(info.id, !info.isCollapsed)
        } label: {
            Image(systemName: info.isCollapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: max(8, secondarySize - 3), weight: .bold))
                .foregroundStyle(tint.opacity(0.85))
                .frame(width: 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(info.isCollapsed ? "Expand Group" : "Collapse Group")
    }

    private var count: some View {
        Text("\(info.count)")
            .font(.system(size: max(9, secondarySize - 1), weight: .medium))
            .monospacedDigit()
            .foregroundStyle(tint.opacity(0.75))
    }

    // MARK: Collapsed

    private var containsSelection: Bool { rows.contains(where: \.isSelected) }

    private var pill: some View {
        HStack(spacing: 5) {
            chevron
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(info.name.isEmpty ? "Group" : info.name)
                .font(.system(size: secondarySize + 0.5, weight: .semibold))
                .foregroundStyle(tint.opacity(0.95))
                .lineLimit(1)
                .truncationMode(.tail)
            Text("\(info.count)")
                .font(.system(size: max(9, secondarySize - 1), weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(tint.opacity(0.18)))
            Spacer(minLength: 4)
            rollup
            if hovering { menuButton(capsule: false) }
        }
        .padding(.horizontal, max(4, metrics.rowPadding - 1))
        .padding(.vertical, max(4, (metrics.fontSize * 0.36).rounded()))
        .background(shape.fill(tint.opacity(containsSelection ? 0.2 : 0.12)))
        .overlay(shape.strokeBorder(
            tint.opacity(isDropTarget ? 0.75 : VerticalTabsGroupStyle.borderOpacity),
            lineWidth: isDropTarget ? 1.5 : 1))
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture { store.host?.setGroupCollapsed(info.id, false) }
        .contextMenu { menuItems }
        .onDrag { dragGroup() }
        .modifier(VerticalTabsDropTarget(target: .pill(info.id), store: store))
        .help(rollupHelp)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Collapsed tab group \(info.name.isEmpty ? "" : info.name), \(info.count) tabs")
    }

    /// The loudest state among the hidden tabs: awaiting, then working,
    /// then an unread reply, then a bell.
    @ViewBuilder
    private var rollup: some View {
        let status = rows.compactMap(\.status).max()
        if let status, status >= .working {
            VerticalTabsAgentBadges.StatusDot(status: status, metrics: metrics)
        } else if rows.contains(where: { $0.edge == .unread }) || status == .unread {
            Circle().fill(Color(nsColor: .systemBlue)).frame(width: 6, height: 6)
                .accessibilityLabel("Unread")
        } else if rows.contains(where: \.bell) {
            Image(systemName: "bell.fill")
                .font(.system(size: secondarySize - 1))
                .foregroundStyle(.orange)
        }
    }

    private var rollupHelp: String {
        rows.map(\.title).joined(separator: "\n")
    }

    // MARK: Menu

    private func menuButton(capsule: Bool) -> some View {
        Menu { menuItems } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: max(9, secondarySize - 1), weight: .bold))
                .foregroundStyle(tint)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, capsule ? 5 : 0)
        .padding(.vertical, capsule ? 1 : 0)
        .background {
            if capsule {
                Capsule().fill(Color(nsColor: .windowBackgroundColor))
                Capsule().fill(tint.opacity(0.18))
                Capsule().strokeBorder(tint.opacity(0.45), lineWidth: 1)
            }
        }
        .help("Group Options")
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("Rename Group…") {
            // The editor lives in the expanded card's header.
            if info.isCollapsed { store.host?.setGroupCollapsed(info.id, false) }
            store.renamingGroupID = info.id
        }
        Menu("Color") {
            ForEach(VerticalTabs.GroupColor.allCases, id: \.self) { color in
                Toggle(isOn: Binding(
                    get: { info.color == color },
                    set: { if $0 { store.host?.setGroupColor(info.id, color) } }
                )) {
                    Label {
                        Text(color.title)
                    } icon: {
                        Image(nsImage: VerticalTabsGroupStyle.swatch(color))
                    }
                }
            }
        }
        Button(info.isCollapsed ? "Expand Group" : "Collapse Group") {
            store.host?.setGroupCollapsed(info.id, !info.isCollapsed)
        }
        Button(info.isPinned ? "Unpin Group" : "Pin Group") {
            store.host?.setGroupPinned(info.id, !info.isPinned)
        }
        Divider()
        Button("Ungroup") { store.host?.ungroup(info.id) }
        Button("Close Group") { store.host?.closeGroup(info.id) }
    }

    // MARK: Drag and drop

    private func dragGroup() -> NSItemProvider {
        store.draggingGroupID = info.id
        store.draggingID = nil
        store.beginDrag()
        return NSItemProvider(object: store.newDragPayload() as NSString)
    }

    /// The gap above or below the card drops just outside it.
    private func edgeZone(after: Bool) -> some View {
        Color.clear
            .frame(height: VerticalTabsGroupStyle.gap / 2)
            .contentShape(Rectangle())
            .modifier(VerticalTabsDropTarget(target: .edge(info.id, after: after), store: store))
    }

    @ViewBuilder
    private func edgeLine(after: Bool) -> some View {
        if store.drop?.mark == .groupEdge(info.id, after: after) {
            Capsule()
                .fill(Color.accentColor)
                .frame(height: 2)
                .offset(y: (after ? 1 : -1) * (VerticalTabsGroupStyle.gap / 4 + 1))
                .allowsHitTesting(false)
        }
    }

    private func finishRename(commit: Bool) {
        if commit { store.host?.renameGroup(info.id, to: renameText) }
        store.renamingGroupID = nil
        store.host?.focusTerminal()
    }
}
