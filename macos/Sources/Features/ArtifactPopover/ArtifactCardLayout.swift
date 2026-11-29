import CoreGraphics

/// Where an artifact card sits in its split. Stored as a size plus insets from the split's
/// trailing and bottom edges, so a card docked bottom-right stays docked as the split resizes.
/// Every read clamps to the current split, so the header is always reachable.
struct ArtifactCardLayout: Equatable {
    static let dockInset: CGFloat = 16
    /// Closest a card may get to the split's edges once moved or resized.
    static let edge: CGFloat = 4
    static let minSize = CGSize(width: 240, height: 150)
    static let headerHeight: CGFloat = 30

    var size: CGSize
    var trailing: CGFloat
    var bottom: CGFloat

    /// The docked default: bottom-right, `min(580, 78%)` × `min(440, 68%)` of the split,
    /// shortened to the content's aspect when the producer gave one.
    static func docked(in container: CGSize, aspect: Double? = nil) -> ArtifactCardLayout {
        let width = min(580, container.width * 0.78)
        var height = min(440, container.height * 0.68)
        if let aspect, aspect > 0 {
            height = min(height, width / CGFloat(aspect) + headerHeight)
        }
        let layout = ArtifactCardLayout(size: CGSize(width: width, height: height), trailing: dockInset, bottom: dockInset)
        return layout.clamped(to: container)
    }

    /// The card's frame in a split of `container` size, top-left origin (SwiftUI space).
    func frame(in container: CGSize) -> CGRect {
        let c = clamped(to: container)
        return CGRect(x: container.width - c.trailing - c.size.width,
                      y: container.height - c.bottom - c.size.height,
                      width: c.size.width, height: c.size.height)
    }

    /// Fits the card inside the split: size within `[min(minSize, available), available]`,
    /// then position inside the edges.
    func clamped(to container: CGSize) -> ArtifactCardLayout {
        let maxW = max(container.width - 2 * Self.edge, 1)
        let maxH = max(container.height - 2 * Self.edge, 1)
        let w = Self.clamp(size.width, min(Self.minSize.width, maxW), maxW)
        let h = Self.clamp(size.height, min(Self.minSize.height, maxH), maxH)
        let t = Self.clamp(trailing, Self.edge, max(container.width - Self.edge - w, Self.edge))
        let b = Self.clamp(bottom, Self.edge, max(container.height - Self.edge - h, Self.edge))
        return ArtifactCardLayout(size: CGSize(width: w, height: h), trailing: t, bottom: b)
    }

    /// Moved by a header drag of `translation` (SwiftUI: +y is down).
    func moved(by translation: CGSize, in container: CGSize) -> ArtifactCardLayout {
        var next = clamped(to: container)
        next.trailing -= translation.width
        next.bottom -= translation.height
        return next.clamped(to: container)
    }

    /// Resized by the bottom-right corner handle: the top-left corner stays put.
    func resized(by translation: CGSize, in container: CGSize) -> ArtifactCardLayout {
        let start = frame(in: container)
        let maxW = container.width - Self.edge - start.minX
        let maxH = container.height - Self.edge - start.minY
        let w = Self.clamp(start.width + translation.width, min(Self.minSize.width, maxW), maxW)
        let h = Self.clamp(start.height + translation.height, min(Self.minSize.height, maxH), maxH)
        let next = ArtifactCardLayout(size: CGSize(width: w, height: h),
                                      trailing: container.width - start.minX - w,
                                      bottom: container.height - start.minY - h)
        return next.clamped(to: container)
    }

    private static func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
        min(max(v, lo), max(lo, hi))
    }
}
