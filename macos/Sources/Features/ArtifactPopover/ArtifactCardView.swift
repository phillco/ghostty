import AppKit
import SwiftUI

/// The split's artifact card, if any, positioned inside the split. Mounted in
/// `SurfaceWrapper`'s `ZStack` above the terminal, so it follows the split's bounds rather
/// than the scrollback.
struct ArtifactCardOverlay: View {
    @ObservedObject var card: ArtifactCardController

    var body: some View {
        if let presented = card.presented {
            GeometryReader { geo in
                ArtifactCardPlacement(card: card, presented: presented, container: geo.size)
            }
            .coordinateSpace(name: ArtifactCardPlacement.space)
        }
    }
}

private struct ArtifactCardPlacement: View {
    static let space = "ghostty.artifactSplit"

    @ObservedObject var card: ArtifactCardController
    let presented: ArtifactCardController.Presented
    let container: CGSize

    /// The layout when the current drag began.
    @State private var dragBase: ArtifactCardLayout?

    private var current: ArtifactCardLayout {
        card.layout ?? .docked(in: container, aspect: presented.meta.aspect)
    }

    var body: some View {
        let frame = current.frame(in: container)
        VStack(spacing: 0) {
            ArtifactCardHeader(meta: presented.meta, onCopy: card.copySource, onClose: card.close)
                .contentShape(Rectangle())
                .gesture(drag { $0.moved(by: $1, in: container) })
            ArtifactWebViewHost(webView: presented.webView)
        }
        .background(Color(nsColor: NSColor(calibratedWhite: 0.11, alpha: 1)))
        .overlay(alignment: .bottomTrailing) {
            ArtifactResizeGrip()
                .gesture(drag { $0.resized(by: $1, in: container) })
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
        .frame(width: frame.width, height: frame.height)
        .position(x: frame.midX, y: frame.midY)
        .environment(\.colorScheme, .dark)
    }

    private func drag(_ apply: @escaping (ArtifactCardLayout, CGSize) -> ArtifactCardLayout) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let base = dragBase ?? current.clamped(to: container)
                if dragBase == nil { dragBase = base }
                card.layout = apply(base, value.translation)
            }
            .onEnded { _ in dragBase = nil }
    }
}

private struct ArtifactCardHeader: View {
    let meta: ArtifactMeta
    let onCopy: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(meta.kind.label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.accentColor.opacity(0.55)))
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(title)
            Spacer(minLength: 4)
            Button(action: onCopy) {
                Label("Copy", systemImage: "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(ArtifactHeaderButtonStyle())
            .help("Copy source")
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 12, height: 12)
            }
            .buttonStyle(ArtifactHeaderButtonStyle())
            .help("Close (Esc)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: ArtifactCardLayout.headerHeight)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: NSColor(calibratedWhite: 0.16, alpha: 1)))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var title: String {
        let t = meta.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? meta.kind.label : t
    }
}

private struct ArtifactHeaderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundColor(.white.opacity(configuration.isPressed ? 0.6 : 0.8))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.07))
            )
            .contentShape(Rectangle())
    }
}

/// The bottom-right resize corner.
private struct ArtifactResizeGrip: View {
    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            for i in 1...3 {
                let d = CGFloat(i) * 3.5
                path.move(to: CGPoint(x: size.width - d - 2, y: size.height - 2))
                path.addLine(to: CGPoint(x: size.width - 2, y: size.height - d - 2))
            }
            ctx.stroke(path, with: .color(.white.opacity(0.4)), lineWidth: 1)
        }
        .frame(width: 16, height: 16)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { NSCursor.crosshair.push() } else { NSCursor.pop() }
        }
    }
}

/// Hosts the controller's web view. SwiftUI may rebuild this host when the split tree
/// changes; the web view moves to the newest host instead of being recreated.
private struct ArtifactWebViewHost: NSViewRepresentable {
    let webView: ArtifactWebView

    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        attach(to: host)
        return host
    }

    func updateNSView(_ host: NSView, context: Context) {
        attach(to: host)
    }

    private func attach(to host: NSView) {
        guard webView.superview !== host else { return }
        webView.removeFromSuperview()
        webView.frame = host.bounds
        webView.autoresizingMask = [.width, .height]
        host.addSubview(webView)
    }
}
