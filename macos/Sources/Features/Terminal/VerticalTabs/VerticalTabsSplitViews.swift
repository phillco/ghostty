import AppKit
import SwiftUI

/// A split row's icon: the tab's splits as a tiny map, this one filled.
/// Lit (accent) while it's on screen in the selected tab, muted otherwise.
struct VerticalTabsSplitGlyph: View {
    let badge: VerticalTabs.SplitBadge
    var hovered = false

    var body: some View {
        Canvas { context, size in
            let colors = Self.colors(lit: badge.isLit, hovered: hovered)
            let geometry = Geometry(size: size)
            let outer = Path(roundedRect: geometry.outline, cornerRadius: Geometry.cornerRadius)
            context.fill(outer, with: .color(colors.background))
            var dividers = Path()
            for line in geometry.dividers(badge.allRects) {
                dividers.move(to: line.0)
                dividers.addLine(to: line.1)
            }
            context.stroke(dividers, with: .color(colors.divider), lineWidth: Geometry.dividerWidth)
            context.fill(Path(roundedRect: geometry.cell(badge.rect), cornerRadius: 1), with: .color(colors.pane))
            context.stroke(outer, with: .color(colors.stroke), lineWidth: 1)
        }
        .frame(width: Geometry.size.width, height: Geometry.size.height)
        .accessibilityHidden(true)
    }

    struct Colors {
        let stroke: Color
        let background: Color
        let pane: Color
        let divider: Color
    }

    static func colors(lit: Bool, hovered: Bool) -> Colors {
        let boost = hovered ? 0.15 : 0
        if lit {
            let blue = Color(nsColor: .systemBlue)
            return .init(
                stroke: blue.opacity(0.85 + boost), background: blue.opacity(0.12 + boost / 2),
                pane: blue.opacity(0.6 + boost), divider: blue.opacity(0.45 + boost))
        }
        return .init(
            stroke: Color.primary.opacity(0.32 + boost), background: .clear,
            pane: Color.primary.opacity(0.26 + boost), divider: Color.primary.opacity(0.2 + boost))
    }

    /// Where things go in the glyph, top-left origin.
    struct Geometry {
        static let size = CGSize(width: 13, height: 10)
        static let cornerRadius: CGFloat = 2
        static let dividerWidth: CGFloat = 0.75
        /// Even a sliver of a split stays visible.
        static let minCell: CGFloat = 3

        let size: CGSize

        /// The 1pt outline, centered on the pixel grid.
        var outline: CGRect { CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5) }
        /// Inside the outline.
        var interior: CGRect { CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1) }

        func map(_ rect: CGRect) -> CGRect {
            let frame = interior
            return CGRect(
                x: frame.minX + rect.minX * frame.width, y: frame.minY + rect.minY * frame.height,
                width: rect.width * frame.width, height: rect.height * frame.height)
        }

        /// A split's filled cell: inset from its dividers, never under `minCell`.
        func cell(_ rect: CGRect) -> CGRect {
            let frame = interior
            let mapped = map(rect)
            // Inset from the dividers, then grown back around the middle if too small.
            let width = max(Self.minCell, mapped.width - 2), height = max(Self.minCell, mapped.height - 2)
            var cell = CGRect(x: mapped.midX - width / 2, y: mapped.midY - height / 2, width: width, height: height)
            cell.origin.x = min(max(cell.minX, frame.minX), frame.maxX - cell.width)
            cell.origin.y = min(max(cell.minY, frame.minY), frame.maxY - cell.height)
            return cell
        }

        /// Every split's inner edges (on the outline they'd double it).
        func dividers(_ rects: [CGRect]) -> [(CGPoint, CGPoint)] {
            var lines: [(CGPoint, CGPoint)] = []
            for rect in rects {
                let r = map(rect)
                if rect.maxX < 0.999 { lines.append((CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY))) }
                if rect.maxY < 0.999 { lines.append((CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY))) }
            }
            return lines
        }
    }

    /// The glyph for a menu item (menus can't host SwiftUI).
    static func image(rect: CGRect, allRects: [CGRect], lit: Bool) -> NSImage {
        let image = NSImage(size: Geometry.size, flipped: true) { bounds in
            let geometry = Geometry(size: bounds.size)
            let tint: NSColor = lit ? .systemBlue : .labelColor
            let outer = NSBezierPath(
                roundedRect: geometry.outline, xRadius: Geometry.cornerRadius, yRadius: Geometry.cornerRadius)
            if lit {
                tint.withAlphaComponent(0.12).setFill()
                outer.fill()
            }
            let dividers = NSBezierPath()
            for line in geometry.dividers(allRects) {
                dividers.move(to: line.0)
                dividers.line(to: line.1)
            }
            dividers.lineWidth = Geometry.dividerWidth
            tint.withAlphaComponent(lit ? 0.45 : 0.3).setStroke()
            dividers.stroke()
            tint.withAlphaComponent(lit ? 0.6 : 0.45).setFill()
            NSBezierPath(roundedRect: geometry.cell(rect), xRadius: 1, yRadius: 1).fill()
            outer.lineWidth = 1
            tint.withAlphaComponent(lit ? 0.85 : 0.5).setStroke()
            outer.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// The clickable split icon in a row's trailing slot: the other split, or
/// (three or more) a menu of them.
struct VerticalTabsSplitButton: View {
    let badge: VerticalTabs.SplitBadge
    let action: (NSView?) -> Void

    @State private var hovered = false
    @State private var anchor = MenuAnchor.Ref()

    static let padding: CGFloat = 3
    static var width: CGFloat { VerticalTabsSplitGlyph.Geometry.size.width + 2 * padding }

    var body: some View {
        Button { action(anchor.view) } label: {
            VerticalTabsSplitGlyph(badge: badge, hovered: hovered)
                .padding(.horizontal, Self.padding)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(hovered ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(MenuAnchor(ref: anchor))
        .fixedSize()
        .onHover { hovered = $0 }
        .help(badge.tooltip)
        .accessibilityLabel(badge.partners.count == 1 ? "Focus Other Split" : "Switch Split")
        .accessibilityHint(badge.tooltip)
    }
}

/// The split icon's menu for a tab of three or more splits.
enum VerticalTabsSplitMenu {
    private final class Handler: NSObject {
        var chosen: UUID?

        @objc func choose(_ item: NSMenuItem) { chosen = item.representedObject as? UUID }
    }

    /// Pops up under `anchor` (at the pointer if it's gone), then calls
    /// `pick` once menu tracking is over.
    static func show(badge: VerticalTabs.SplitBadge, from anchor: NSView?, pick: @escaping (UUID) -> Void) {
        // Next turn: the button's own click finishes first.
        DispatchQueue.main.async {
            let menu = NSMenu()
            menu.autoenablesItems = false
            let handler = Handler()
            for partner in badge.partners {
                // Menus may hide item images: the position tells same-named splits apart.
                let title = partner.title.isEmpty ? "Terminal" : partner.title
                let item = NSMenuItem(
                    title: "\(title) · \(VerticalTabs.positionName(partner.rect))",
                    action: #selector(Handler.choose(_:)), keyEquivalent: "")
                item.target = handler
                item.representedObject = partner.surfaceID
                item.image = VerticalTabsSplitGlyph.image(
                    rect: partner.rect, allRects: badge.allRects, lit: partner.isFocused)
                item.state = partner.isFocused ? .on : .off
                menu.addItem(item)
            }
            if let view = anchor, view.window != nil {
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 2 : -2), in: view)
            } else {
                menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            }
            if let chosen = handler.chosen { DispatchQueue.main.async { pick(chosen) } }
        }
    }
}
