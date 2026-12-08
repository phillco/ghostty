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
    static let fillOpacity = 0.09
    static let borderOpacity = 0.3

    /// How loudly a group draws. The group holding the selected tab keeps
    /// its full tint; the others step back, desaturated and fainter, so the
    /// selection's group leads. Hover or a drop brings one partway back, so
    /// its buttons and drop border stay crisp.
    struct Emphasis: Equatable {
        /// Scales the tint's saturation.
        let saturation: CGFloat
        /// Scales the card's fill and border opacity.
        let surface: Double
        /// Scales the header's (or pill's) dot and chevron.
        let label: Double
        /// The name's opacity. Names and counts keep the full-saturation tint
        /// and step back less than the marks, so they stay legible on a light
        /// sidebar.
        let nameOpacity: Double

        let strength: Double

        /// The header's count: never fainter than an inactive name, the
        /// legibility floor for small tinted text.
        static let countOpacity = 0.85
        var pillCountOpacity: Double { max(nameOpacity, 0.7 + 0.3 * strength) }

        static func of(
            containsSelection: Bool, lit: Bool, intensity: Double, inactiveIntensity: Double
        ) -> Self {
            let strength = containsSelection ? 1 : inactiveIntensity
            let surfaceStrength = lit ? (1 + strength) / 2 : strength
            let saturationStrength = lit ? 0.6 + 0.4 * strength : strength
            let label = lit ? 0.8 + 0.2 * strength : 0.44 + 0.56 * strength
            return Self(
                saturation: saturationStrength * intensity,
                surface: surfaceStrength * intensity,
                label: label, nameOpacity: 0.75 + 0.2 * surfaceStrength,
                strength: strength)
        }

        var fillOpacity: Double { VerticalTabsGroupStyle.fillOpacity * surface }
        var borderOpacity: Double { VerticalTabsGroupStyle.borderOpacity * surface }
        /// A collapsed pill's fill, louder still when it holds the selection.
        var pillFillOpacity: Double { (0.04 + 0.16 * strength) * surface }
    }

    static func nsColor(_ color: VerticalTabs.GroupColor, saturationScale: CGFloat = 1) -> NSColor {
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
                ? NSColor(hue: hue, saturation: min(1, saturation * saturationScale), brightness: 0.92, alpha: 1)
                : NSColor(
                    hue: hue, saturation: min(1, (saturation + 0.15) * saturationScale), brightness: 0.58, alpha: 1)
        }
    }

    static func color(_ color: VerticalTabs.GroupColor, saturationScale: CGFloat = 1) -> Color {
        Color(nsColor: nsColor(color, saturationScale: saturationScale))
    }

    /// The `⋯` glyph's box: the symbol alone is only as tall as its dots.
    static func menuGlyphHeight(_ size: CGFloat) -> CGFloat { (size * 1.25).rounded() }
    static let menuCapsulePadding: CGFloat = 1
    /// The headerless card's `+ ⋯` capsule, centered on the card's border.
    static func menuCapsuleHeight(_ size: CGFloat) -> CGFloat { menuGlyphHeight(size) + 2 * menuCapsulePadding }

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
/// Not an observer of `store` (like the rows): a selection elsewhere
/// re-renders only the cards whose rows changed.
struct VerticalTabsGroupCard<Row: View>: View {
    let info: VerticalTabGroupInfo
    let rows: [VerticalTabRow]
    let store: VerticalTabsStore
    let metrics: VerticalTabsMetrics
    let secondarySize: CGFloat
    let gap: CGFloat
    let intensity: Double
    let inactiveIntensity: Double
    /// Its name is being edited (`store.renamingGroupID`).
    let isRenaming: Bool
    /// Builds a member row (the card takes its drops).
    @ViewBuilder let row: (VerticalTabRow) -> Row

    @State private var hovering = false
    /// Where the header and rows sit, for the card's one drop target.
    @State private var frames: [VerticalTabsCardFrames.Part: CGRect] = [:]
    @State private var menuOpen = false
    /// The headerless capsule pokes out of the card's hover shape.
    @State private var capsuleHovered = false
    @State private var renameText = ""
    @FocusState private var renameFocused: Bool

    private var containsSelection: Bool { rows.contains(where: \.isSelected) }
    private var emphasis: VerticalTabsGroupStyle.Emphasis {
        .of(
            containsSelection: containsSelection, lit: hovering || menuOpen || capsuleHovered,
            intensity: intensity, inactiveIntensity: inactiveIntensity)
    }
    private var tint: Color { VerticalTabsGroupStyle.color(info.color, saturationScale: emphasis.saturation) }
    /// The header's (or pill's) dot and chevron.
    private func labelTint(_ opacity: Double) -> Color { tint.opacity(opacity * emphasis.label) }
    /// The name and count: the full tint, only slightly faded.
    private func textTint(_ opacity: Double) -> Color {
        VerticalTabsGroupStyle.color(info.color, saturationScale: intensity).opacity(opacity)
    }
    private var showsHeader: Bool { !info.name.isEmpty || isRenaming }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: VerticalTabsGroupStyle.cornerRadius, style: .continuous)
    }

    var body: some View {
        VStack(spacing: 0) {
            edgeZone
            Group {
                if info.isCollapsed { pill } else { card }
            }
            .overlay {
                VerticalTabsGroupDropOverlay(
                    drag: store.drag, group: info.id,
                    tint: VerticalTabsGroupStyle.color(info.color, saturationScale: intensity), gap: gap)
            }
            edgeZone
        }
        // One drop target for the whole card and the half gaps around it,
        // zoned from measured frames: crossing from its header to a row or
        // its padding never passes between two targets.
        .coordinateSpace(name: frameSpace)
        .modifier(VerticalTabsCardFrames.Reporter(part: .whole, space: frameSpace))
        .onPreferenceChange(VerticalTabsCardFrames.self) { if frames != $0 { frames = $0 } }
        .contentShape(Rectangle())
        .onDrop(of: [VerticalTabsDrop.type], delegate: VerticalTabsDrop(
            target: .card(info.id), card: layout, cardRows: rows, store: store))
    }

    private var frameSpace: AnyHashable { AnyHashable("VerticalTabsCard-\(info.id)") }

    private var layout: VerticalTabs.CardLayout {
        func span(_ rect: CGRect) -> VerticalTabs.CardLayout.Span { .init(top: rect.minY, bottom: rect.maxY) }
        return VerticalTabs.CardLayout(
            height: frames[.whole].map { Double($0.height) } ?? 0, edge: gap / 2, gap: gap, isCollapsed: info.isCollapsed,
            header: showsHeader ? frames[.header].map(span) : nil,
            rows: info.isCollapsed ? [] : rows.map { frames[.row($0.id)].map(span) ?? .init(top: 0, bottom: 0) })
    }

    // MARK: Card

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader { header }
            ForEach(rows) { member in
                row(member).modifier(VerticalTabsCardFrames.Reporter(part: .row(member.id), space: frameSpace))
            }
        }
        .padding(VerticalTabsGroupStyle.innerPadding)
        .background(shape.fill(tint.opacity(emphasis.fillOpacity)))
        .overlay(shape.strokeBorder(tint.opacity(emphasis.borderOpacity), lineWidth: 1))
        .contentShape(shape)
        .onHover { hovering = $0 }
        .contextMenu { menuItems }
        .onDrag { dragGroup() }
        // Headerless: the buttons straddle the card's top edge, over the gap;
        // outside the card's content shape, which would clip their upper half.
        .overlay(alignment: .topTrailing) {
            if !showsHeader, showsMenuButton {
                // Keep the capsule clear of the preceding card, even with a zero gap.
                let halfHeight = VerticalTabsGroupStyle.menuCapsuleHeight(menuSize(capsule: true)) / 2
                capsule
                    .offset(x: -8, y: -min(halfHeight, gap / 2 + VerticalTabsGroupStyle.innerPadding))
                    .onHover { capsuleHovered = $0 }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(info.name.isEmpty ? "Tab group" : "Tab group \(info.name)")
    }

    private var header: some View {
        HStack(spacing: 5) {
            chevron
            Circle().fill(labelTint(1)).frame(width: 6, height: 6)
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
                    .foregroundStyle(textTint(emphasis.nameOpacity))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .onTapGesture(count: 2) { store.renamingGroupID = info.id }
            }
            Spacer(minLength: 4)
            if showsMenuButton, !isRenaming { buttons(capsule: false) }
            count
        }
        .padding(.leading, max(2, metrics.rowPadding - VerticalTabsGroupStyle.innerPadding))
        .padding(.trailing, max(2, metrics.rowPadding - VerticalTabsGroupStyle.innerPadding - 1))
        .padding(.top, 1)
        .padding(.bottom, 3)
        .contentShape(Rectangle())
        .onDrag { dragGroup() }
        .modifier(VerticalTabsCardFrames.Reporter(part: .header, space: frameSpace))
    }

    private var chevron: some View {
        Button {
            store.host?.setGroupCollapsed(info.id, !info.isCollapsed)
        } label: {
            Image(systemName: info.isCollapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: max(8, secondarySize - 3), weight: .bold))
                .foregroundStyle(labelTint(0.85))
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
            .foregroundStyle(textTint(VerticalTabsGroupStyle.Emphasis.countOpacity))
    }

    // MARK: Collapsed

    private var pill: some View {
        let horizontal = max(4, metrics.rowPadding - 1)
        // The buttons sit outside the expanding tap, which would otherwise win their clicks.
        return HStack(spacing: 5) {
            pillLabel
                .padding(.leading, horizontal)
                .padding(.vertical, max(4, (metrics.fontSize * 0.36).rounded()))
                .contentShape(Rectangle())
                .onTapGesture { store.host?.setGroupCollapsed(info.id, false) }
                // On the label only: the buttons keep their own tooltips.
                .help(rollupHelp)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Collapsed tab group \(info.name.isEmpty ? "" : info.name), \(info.count) tabs")
            // Always laid out, so the rollup doesn't shift when they show.
            buttons(capsule: false)
                .padding(.trailing, horizontal)
                .opacity(showsMenuButton ? 1 : 0)
                .allowsHitTesting(showsMenuButton)
                .accessibilityHidden(!showsMenuButton)
        }
        // The gaps around the buttons hit the background, which expands too.
        .background(shape.fill(tint.opacity(emphasis.pillFillOpacity))
            .onTapGesture { store.host?.setGroupCollapsed(info.id, false) })
        .overlay(shape.strokeBorder(tint.opacity(emphasis.borderOpacity), lineWidth: 1))
        .contentShape(shape)
        .onHover { hovering = $0 }
        .contextMenu { menuItems }
        .onDrag { dragGroup() }
        // The label is the expand button; `+` and `⋯` stay their own.
        .accessibilityElement(children: .contain)
    }

    private var pillLabel: some View {
        HStack(spacing: 5) {
            chevron
            Circle().fill(labelTint(1)).frame(width: 6, height: 6)
            Text(info.name.isEmpty ? "Group" : info.name)
                .font(.system(size: secondarySize + 0.5, weight: .semibold))
                .foregroundStyle(textTint(emphasis.nameOpacity))
                .lineLimit(1)
                .truncationMode(.tail)
            Text("\(info.count)")
                .font(.system(size: max(9, secondarySize - 1), weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(textTint(emphasis.pillCountOpacity))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(tint.opacity(0.18 * emphasis.surface)))
            Spacer(minLength: 4)
            rollup
        }
    }

    /// The loudest state among the hidden tabs: awaiting, then error, then
    /// working, then an unread reply, then a bell.
    @ViewBuilder
    private var rollup: some View {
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

    private var rollupHelp: String {
        rows.map(\.title).joined(separator: "\n")
    }

    // MARK: Menu

    /// Stays up while its menu is open, even with the pointer in the menu.
    private var showsMenuButton: Bool { hovering || (capsuleHovered && !showsHeader) || menuOpen }

    /// The capsule straddles a 12pt gap; capped, it doesn't cover rows at large text.
    private func menuSize(capsule: Bool) -> CGFloat {
        let size = max(9, secondarySize - 1)
        return capsule ? min(10, size) : size
    }

    /// `+` then `⋯`.
    private func buttons(capsule: Bool) -> some View {
        HStack(spacing: capsule ? 0 : 2) {
            VerticalTabsGroupNewTabButton(
                capsule: capsule, tint: tint, size: menuSize(capsule: capsule), help: newTabHelp
            ) { store.host?.newTab(inGroup: info.id, repeatClicks: true) }
            VerticalTabsGroupMenuButton(
                capsule: capsule,
                tint: tint,
                size: menuSize(capsule: capsule),
                isOpen: $menuOpen
            ) { menuItems }
        }
    }

    /// The headerless card's buttons, in one opaque capsule.
    private var capsule: some View {
        let lit = capsuleHovered || menuOpen
        return buttons(capsule: true)
            .background {
                Capsule().fill(Color(nsColor: .windowBackgroundColor))
                Capsule().fill(tint.opacity(0.18))
            }
            .overlay(Capsule().strokeBorder(tint.opacity(lit ? 0.8 : 0.45), lineWidth: 1).allowsHitTesting(false))
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.1), value: lit)
    }

    /// Names the folder the new tab opens in. Only looked up while the
    /// buttons show: it reads the file system.
    private var newTabHelp: String {
        guard showsMenuButton, let directory = store.host?.newTabDirectory(inGroup: info.id),
              let folder = VerticalTabs.folderName(forPath: directory) else { return "New Tab in Group" }
        return "New Tab in Group (\(folder))"
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("New Tab in Group") { store.host?.newTab(inGroup: info.id) }
        Divider()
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
        store.drag.dragGroup(info.id)
    }

    /// The half gap above or below the card: drops there land just outside it.
    private var edgeZone: some View {
        Color.clear
            .frame(height: gap / 2)
            .contentShape(Rectangle())
    }

    private func finishRename(commit: Bool) {
        if commit { store.host?.renameGroup(info.id, to: renameText) }
        store.renamingGroupID = nil
        store.host?.focusTerminal()
    }
}

/// A group's `+`: a new tab at the end of the group.
private struct VerticalTabsGroupNewTabButton: View {
    /// In the headerless card's capsule.
    let capsule: Bool
    let tint: Color
    let size: CGFloat
    let help: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: size, weight: .bold))
                .frame(height: VerticalTabsGroupStyle.menuGlyphHeight(size))
        }
        .buttonStyle(VerticalTabsGroupButtonStyle(capsule: capsule, tint: tint, hovered: hovered, open: false))
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel("New Tab in Group")
    }
}

/// A group's `⋯` menu: a plain button, which (unlike SwiftUI's `Menu`, an
/// AppKit view that hides hover, pressed and open) draws all three, popping
/// the group menu below itself.
private struct VerticalTabsGroupMenuButton<Items: View>: View {
    /// In the headerless card's capsule.
    let capsule: Bool
    let tint: Color
    let size: CGFloat
    @Binding var isOpen: Bool
    @ViewBuilder let items: () -> Items

    @State private var hovered = false
    @State private var anchor = MenuAnchor.Ref()

    var body: some View {
        if #available(macOS 14.4, *) {
            Button(action: open) { ellipsis }
                .buttonStyle(VerticalTabsGroupButtonStyle(capsule: capsule, tint: tint, hovered: hovered, open: isOpen))
                .background(MenuAnchor(ref: anchor))
                .onHover { hovered = $0 }
                .help("Group Options")
                .accessibilityLabel("Group Options")
        } else {
            Menu { items() } label: { ellipsis.foregroundStyle(tint) }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.horizontal, capsule ? 6 : 0)
                .padding(.vertical, capsule ? VerticalTabsGroupStyle.menuCapsulePadding : 0)
                .help("Group Options")
        }
    }

    private var ellipsis: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: size, weight: .bold))
            .frame(height: VerticalTabsGroupStyle.menuGlyphHeight(size))
    }

    @available(macOS 14.4, *)
    private func open() {
        guard !isOpen else { return }
        isOpen = true
        // Next turn, so the open state draws first; `popUp` returns once the
        // menu closes. The turn can come inside another menu's tracking, after
        // the card left the window (`popUp` raises on a windowless view).
        DispatchQueue.main.async {
            guard let view = anchor.view, view.window != nil else {
                isOpen = false
                return
            }
            let menu = NSHostingMenu(rootView: items())
            let below = view.isFlipped ? view.bounds.maxY + 3 : -3
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: below), in: view)
            isOpen = false
        }
    }
}

/// `+` and `⋯`: inline, or a segment of the headerless card's capsule.
private struct VerticalTabsGroupButtonStyle: ButtonStyle {
    let capsule: Bool
    let tint: Color
    let hovered: Bool
    let open: Bool

    func makeBody(configuration: Configuration) -> some View {
        let active = open || configuration.isPressed
        let fill = active ? 0.32 : hovered ? 0.18 : 0
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return configuration.label
            .foregroundStyle(tint.opacity(active || hovered ? 1 : 0.7))
            .padding(.horizontal, capsule ? 6 : 4)
            .padding(.vertical, capsule ? VerticalTabsGroupStyle.menuCapsulePadding : 2)
            .background {
                // The capsule draws its own opaque fill and border.
                if capsule {
                    Capsule().fill(tint.opacity(fill))
                    if active { Capsule().strokeBorder(tint.opacity(0.9), lineWidth: 1) }
                } else {
                    shape.fill(tint.opacity(fill))
                    if active { shape.strokeBorder(tint.opacity(0.45), lineWidth: 1) }
                }
            }
            // Segments tile the capsule, leaving no dead notch between them.
            .contentShape(capsule ? AnyShape(Rectangle()) : AnyShape(shape))
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            // The inline button's taller hit target doesn't grow the header.
            .padding(.vertical, capsule ? 0 : -2)
            .animation(.easeOut(duration: 0.1), value: hovered)
            .animation(.easeOut(duration: 0.08), value: active)
    }
}

/// The view a menu pops up from.
struct MenuAnchor: NSViewRepresentable {
    final class Ref {
        weak var view: NSView?
    }

    /// Leaves the pointer to the button above.
    final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    let ref: Ref

    func makeNSView(context: Context) -> NSView {
        let view = AnchorView()
        ref.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { ref.view = view }
}
