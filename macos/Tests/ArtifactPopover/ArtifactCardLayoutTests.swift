import CoreGraphics
import Testing
@testable import Ghostty

struct ArtifactCardLayoutTests {
    private func inside(_ r: CGRect, _ c: CGSize) -> Bool {
        r.minX >= 0 && r.minY >= 0 && r.maxX <= c.width && r.maxY <= c.height
    }

    @Test func docksBottomRightOnWideSplit() {
        let c = CGSize(width: 1200, height: 800)
        let f = ArtifactCardLayout.docked(in: c).frame(in: c)
        #expect(f.size == CGSize(width: 580, height: 440))
        #expect(f.maxX == 1200 - 16 && f.maxY == 800 - 16)
    }

    @Test func dockedSizeScalesWithSmallerSplits() {
        let c = CGSize(width: 500, height: 400)
        let f = ArtifactCardLayout.docked(in: c).frame(in: c)
        #expect(abs(f.width - 390) < 0.01 && abs(f.height - 272) < 0.01)
        #expect(inside(f, c))
    }

    @Test func aspectShortensTheCard() {
        let c = CGSize(width: 1200, height: 800)
        let f = ArtifactCardLayout.docked(in: c, aspect: 2).frame(in: c)
        #expect(f.width == 580 && f.height == 290 + ArtifactCardLayout.headerHeight)
    }

    @Test(arguments: [CGSize(width: 200, height: 120), CGSize(width: 90, height: 60), CGSize(width: 260, height: 900)])
    func narrowSplitsStayInside(_ c: CGSize) {
        let f = ArtifactCardLayout.docked(in: c).frame(in: c)
        #expect(inside(f, c))
        #expect(f.width > 0 && f.height > 0)
    }

    @Test func shrinkingSplitReclampsSoHeaderStaysReachable() {
        let big = CGSize(width: 1400, height: 900)
        // Moved to the top-left corner, then the split shrinks.
        let moved = ArtifactCardLayout.docked(in: big).moved(by: CGSize(width: -5000, height: -5000), in: big)
        let top = moved.frame(in: big)
        #expect(top.minX == ArtifactCardLayout.edge && top.minY == ArtifactCardLayout.edge)
        for c in [CGSize(width: 700, height: 500), CGSize(width: 300, height: 200), CGSize(width: 120, height: 80)] {
            let f = moved.frame(in: c)
            #expect(inside(f, c))
            #expect(f.minY >= 0 && f.minY + ArtifactCardLayout.headerHeight <= c.height || f.height < ArtifactCardLayout.headerHeight)
        }
    }

    @Test func dragIsClampedToSplit() {
        let c = CGSize(width: 1000, height: 700)
        let l = ArtifactCardLayout.docked(in: c)
        let left = l.moved(by: CGSize(width: -100, height: -50), in: c).frame(in: c)
        #expect(left.minX == l.frame(in: c).minX - 100 && left.minY == l.frame(in: c).minY - 50)
        let pushed = l.moved(by: CGSize(width: 400, height: 400), in: c).frame(in: c)
        #expect(pushed.maxX == c.width - ArtifactCardLayout.edge && pushed.maxY == c.height - ArtifactCardLayout.edge)
    }

    @Test func resizeKeepsTopLeftAndClamps() {
        let c = CGSize(width: 1000, height: 700)
        let l = ArtifactCardLayout.docked(in: c).moved(by: CGSize(width: -200, height: -200), in: c)
        let start = l.frame(in: c)
        let grown = l.resized(by: CGSize(width: 50, height: 30), in: c).frame(in: c)
        #expect(grown.origin == start.origin && grown.width == start.width + 50 && grown.height == start.height + 30)
        let huge = l.resized(by: CGSize(width: 5000, height: 5000), in: c).frame(in: c)
        #expect(huge.origin == start.origin && huge.maxX == c.width - ArtifactCardLayout.edge)
        let tiny = l.resized(by: CGSize(width: -5000, height: -5000), in: c).frame(in: c)
        #expect(tiny.size == ArtifactCardLayout.minSize && tiny.origin == start.origin)
    }
}
