import AppKit
import Foundation
import Testing
@testable import Ghostty

/// Finding an Xcode project's `AppIcon.appiconset` for its project icon.
struct VerticalTabsAppIconSetsTests {
    typealias Sets = VerticalTabs.ProjectIcons.AppIconSets

    private let fm = FileManager.default

    private func tempDir(_ name: String) throws -> String {
        let dir = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("vtabs-appicon-\(UUID().uuidString)/\(name)")
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A solid PNG, `pixels` square; `transparentCorners` cuts its corners out.
    private func png(_ path: String, pixels: Int, transparentCorners: Bool = false) throws {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemOrange.setFill()
        let rect = NSRect(x: 0, y: 0, width: pixels, height: pixels)
        (transparentCorners ? NSBezierPath(roundedRect: rect, xRadius: CGFloat(pixels) / 4, yRadius: CGFloat(pixels) / 4)
            : NSBezierPath(rect: rect)).fill()
        NSGraphicsContext.restoreGraphicsState()
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }

    /// An `AppIcon`-style set at `set` with `images` (filename, size, scale,
    /// idiom, appearance); `files` get written.
    private func makeSet(
        _ set: String, images: [(String?, String, String, String, String?)], files: [(String, Int)]
    ) throws {
        try fm.createDirectory(atPath: set, withIntermediateDirectories: true)
        let entries: [[String: Any]] = images.map { name, size, scale, idiom, appearance in
            var entry: [String: Any] = ["size": size, "scale": scale, "idiom": idiom]
            if let name { entry["filename"] = name }
            if let appearance { entry["appearances"] = [["appearance": "luminosity", "value": appearance]] }
            return entry
        }
        let json = try JSONSerialization.data(withJSONObject: ["images": entries, "info": ["version": 1]])
        try json.write(to: URL(fileURLWithPath: (set as NSString).appendingPathComponent("Contents.json")))
        for (name, pixels) in files { try png((set as NSString).appendingPathComponent(name), pixels: pixels) }
    }

    @Test func picksTheMainTargetsAppIcon() throws {
        let root = try tempDir("GrooveCast-episode-number-badges")
        defer { try? fm.removeItem(atPath: (root as NSString).deletingLastPathComponent) }
        try fm.createDirectory(atPath: "\(root)/.git", withIntermediateDirectories: true)
        let one = [("icon.png", "1024x1024", "1x", "universal", String?.none)]
        try makeSet("\(root)/GrooveCastWatch/Assets.xcassets/AppIcon.appiconset", images: one, files: [("icon.png", 32)])
        try makeSet("\(root)/GrooveCast/Assets.xcassets/AppIcon.appiconset", images: one, files: [("icon.png", 32)])
        try makeSet("\(root)/GrooveCast/Assets.xcassets/AppIcon-Beta.appiconset", images: one, files: [("icon.png", 32)])
        // Never searched.
        try makeSet("\(root)/build/Assets.xcassets/AppIcon.appiconset", images: one, files: [("icon.png", 32)])
        #expect(Sets.icon(inProject: root) == "\(root)/GrooveCast/Assets.xcassets/AppIcon.appiconset/icon.png")
    }

    @Test func skipsEmptySetsAndDeepFolders() throws {
        let root = try tempDir("App")
        defer { try? fm.removeItem(atPath: (root as NSString).deletingLastPathComponent) }
        try fm.createDirectory(atPath: "\(root)/App.xcodeproj", withIntermediateDirectories: true)
        // A template set with no images on disk.
        try makeSet("\(root)/App/Assets.xcassets/AppIcon.appiconset",
                    images: [(nil, "1024x1024", "1x", "universal", nil), ("missing.png", "60x60", "3x", "iphone", nil)],
                    files: [])
        try makeSet("\(root)/a/b/c/d/e/AppIcon.appiconset",
                    images: [("x.png", "60x60", "2x", "iphone", nil)], files: [("x.png", 16)])
        #expect(Sets.icon(inProject: root) == nil)
        try makeSet("\(root)/Other/Assets.xcassets/Alt.appiconset",
                    images: [("alt.png", "60x60", "2x", "iphone", nil)], files: [("alt.png", 16)])
        #expect(Sets.icon(inProject: root) == "\(root)/Other/Assets.xcassets/Alt.appiconset/alt.png")
    }

    @Test func prefersTheLargestLightImage() throws {
        let set = try tempDir("AppIcon.appiconset")
        defer { try? fm.removeItem(atPath: (set as NSString).deletingLastPathComponent) }
        try makeSet(set, images: [
            ("small.png", "60x60", "2x", "iphone", nil),
            ("big.png", "1024x1024", "1x", "ios-marketing", nil),
            ("universal.png", "1024x1024", "1x", "universal", nil),
            ("dark.png", "1024x1024", "1x", "universal", "dark"),
            ("mac.png", "512x512", "2x", "mac", nil),
        ], files: [("small.png", 8), ("big.png", 8), ("universal.png", 8), ("dark.png", 8), ("mac.png", 8)])
        #expect(Sets.bestImage(inSet: set) == "\(set)/universal.png")
    }

    @Test func fallsBackToTheLargestPNG() throws {
        let set = try tempDir("AppIcon.appiconset")
        defer { try? fm.removeItem(atPath: (set as NSString).deletingLastPathComponent) }
        try png("\(set)/a.png", pixels: 8)
        try png("\(set)/b.png", pixels: 64)
        try "not json".write(toFile: "\(set)/Contents.json", atomically: false, encoding: .utf8)
        #expect(Sets.bestImage(inSet: set) == "\(set)/b.png")
    }

    @Test func opaqueCornersAreDetected() throws {
        let dir = try tempDir("pngs")
        defer { try? fm.removeItem(atPath: (dir as NSString).deletingLastPathComponent) }
        try png("\(dir)/square.png", pixels: 64)
        try png("\(dir)/rounded.png", pixels: 64, transparentCorners: true)
        let square = NSImage(contentsOfFile: "\(dir)/square.png")!
        let rounded = NSImage(contentsOfFile: "\(dir)/rounded.png")!
        #expect(VerticalTabsProjectIconStore.hasOpaqueCorners(square))
        #expect(!VerticalTabsProjectIconStore.hasOpaqueCorners(rounded))
    }

    @Test func imageEntriesParse() throws {
        let config = VerticalTabs.ProjectIcons.parse("""
        [projects."~/src/x"]
        image = "~/art/x.png"
        """, home: "/Users/p")
        #expect(config.entries.first?.icon.source == .image(path: "/Users/p/art/x.png"))
    }

    @Test func aFolderOfProjectsIsntOne() throws {
        let root = try tempDir("projects")
        defer { try? fm.removeItem(atPath: (root as NSString).deletingLastPathComponent) }
        try makeSet("\(root)/GrooveCast/GrooveCast/Assets.xcassets/AppIcon.appiconset",
                    images: [("icon.png", "1024x1024", "1x", "universal", nil)], files: [("icon.png", 16)])
        #expect(Sets.icon(inProject: root) == nil)
        try fm.createDirectory(atPath: "\(root)/GrooveCast/.git", withIntermediateDirectories: true)
        #expect(Sets.icon(inProject: "\(root)/GrooveCast") != nil)
    }
}
