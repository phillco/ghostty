import AppKit
import Foundation
import GhosttyKit
import ImageIO
import Testing
@testable import Ghostty

@Suite
struct KittyImageLinkRouteTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "kitty-route-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func imageFilePreviewsTheOriginal() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = dir.appending(path: "cat.png")
        try #require(KittyImageSnapshot(
            imageID: 1, transmission: 1, width: 1, height: 1, format: .rgba,
            pixels: Data([1, 2, 3, 4]))).writePNG(to: png)
        let route = KittyImageLinkRoute.route(png.absoluteString, hasSnapshot: true)
        #expect(route == .quickLookFile(png.standardizedFileURL.resolvingSymlinksInPath()))
    }

    @Test func nonImageFilesAndDirectoriesOpenNormally() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let text = dir.appending(path: "notes.txt")
        try Data("hi".utf8).write(to: text)
        #expect(KittyImageLinkRoute.route(text.absoluteString, hasSnapshot: true) == .passthrough)
        #expect(KittyImageLinkRoute.route(dir.absoluteString, hasSnapshot: true) == .passthrough)
        // A directory named like an image is still not a regular file.
        let fake = dir.appending(path: "fake.png")
        try FileManager.default.createDirectory(at: fake, withIntermediateDirectories: false)
        #expect(KittyImageLinkRoute.route(fake.absoluteString, hasSnapshot: true) == .passthrough)
    }

    @Test func missingFilesFallBackToTheSnapshotOrBeep() {
        let missing = "file:///tmp/\(UUID().uuidString)/gone.png"
        #expect(KittyImageLinkRoute.route(missing, hasSnapshot: true) == .quickLookSnapshot)
        #expect(KittyImageLinkRoute.route(missing, hasSnapshot: false) == .beep)
    }

    @Test(arguments: ["https://example.com/cat.png", "ghostty-phil://artifact/abc"])
    func nonFileLinksOpenNormally(_ value: String) {
        #expect(KittyImageLinkRoute.route(value, hasSnapshot: true) == .passthrough)
    }
}

@Suite
struct KittyOpenURLActionTests {
    @Test func openURLCarriesThePlaceholderFlagAndImage() {
        let pixels: [UInt8] = [9, 8, 7]
        pixels.withUnsafeBufferPointer { buf in
            var image = ghostty_action_kitty_image_s()
            image.image_id = 42
            image.width = 1
            image.height = 1
            image.format = GHOSTTY_KITTY_IMAGE_FORMAT_RGB
            image.transmission = 7
            image.generation = 8
            image.data = buf.baseAddress
            image.len = UInt(buf.count)
            withUnsafePointer(to: &image) { ptr in
                "file:///tmp/a.png".withCString { url in
                    var c = ghostty_action_open_url_s()
                    c.kind = GHOSTTY_ACTION_OPEN_URL_KIND_OSC8
                    c.url = url
                    c.len = UInt(strlen(url))
                    c.kitty_placeholder = true
                    c.kitty_image = ptr
                    let action = Ghostty.Action.OpenURL(c: c)
                    #expect(action.kind == .osc8)
                    #expect(action.kittyPlaceholder)
                    let snapshot = action.kittyImage.flatMap { KittyImageSnapshot(c: $0) }
                    #expect(snapshot?.imageID == 42)
                    #expect(snapshot?.transmission == 7)
                    #expect(snapshot?.generation == 8)
                    #expect(snapshot?.pixels == Data(pixels))
                }
            }
        }
    }

    @Test func textCellOpenURLHasNoImage() {
        "file:///tmp/a.png".withCString { url in
            var c = ghostty_action_open_url_s()
            c.kind = GHOSTTY_ACTION_OPEN_URL_KIND_OSC8
            c.url = url
            c.len = UInt(strlen(url))
            let action = Ghostty.Action.OpenURL(c: c)
            #expect(!action.kittyPlaceholder)
            #expect(action.kittyImage == nil)
        }
    }
}

@Suite
struct KittyImageSnapshotTests {
    @Test func rejectsMismatchedPixelData() {
        #expect(KittyImageSnapshot(
            imageID: 1, transmission: 1, width: 2, height: 2, format: .rgba, pixels: Data(count: 15)) == nil)
        #expect(KittyImageSnapshot(
            imageID: 1, transmission: 1, width: 0, height: 2, format: .rgb, pixels: Data()) == nil)
    }

    @Test(arguments: [
        (KittyImageSnapshot.Format.gray, [UInt8]([10, 20])),
        (.grayAlpha, [10, 255, 20, 0]),
        (.rgb, [1, 2, 3, 4, 5, 6]),
        (.rgba, [1, 2, 3, 255, 4, 5, 6, 0]),
    ])
    func encodesEveryFormatAsPNG(format: KittyImageSnapshot.Format, bytes: [UInt8]) throws {
        let snapshot = try #require(KittyImageSnapshot(
            imageID: 3, transmission: 9, width: 2, height: 1, format: format, pixels: Data(bytes)))
        let url = FileManager.default.temporaryDirectory.appending(path: "kitty-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try snapshot.writePNG(to: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 2)
        #expect(image.height == 1)
        #expect(CGImageSourceGetType(source) as String? == "public.png")
    }

    @Test func tempFilesArePrivateReusedAndRemoved() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "kitty-tmp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        // A directory left by a process that no longer exists is swept.
        let stale = root.appending(path: "999999")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        let files = KittyImageTempFiles(root: root)
        let snapshot = try #require(KittyImageSnapshot(
            imageID: 5, transmission: 11, width: 1, height: 1, format: .rgba, pixels: Data([0, 0, 0, 0])))
        let url = try files.write(snapshot)
        #expect(url.lastPathComponent == "kitty-5-11-0.png")
        #expect(try files.write(snapshot) == url)
        // Another animation frame of the same image is a new file.
        let frame = try #require(KittyImageSnapshot(
            imageID: 5, transmission: 11, generation: 12, width: 1, height: 1, format: .rgba,
            pixels: Data([9, 9, 9, 9])))
        #expect(try files.write(frame).lastPathComponent == "kitty-5-11-12.png")
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        for dir in [root, files.directory] {
            let perms = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
            #expect(perms == 0o700)
        }
        files.removeAll()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}

@Suite
struct ImageQuickLookDecisionTests {
    typealias QL = ImageQuickLookController
    let a = NSObject()
    let b = NSObject()
    let cat = QL.Key.file(URL(filePath: "/tmp/cat.png"))
    let dog = QL.Key.kittyImage(id: 2, transmission: 1)

    @Test func sameImageFromSameSurfaceTogglesClosed() {
        #expect(QL.decide(visible: true, current: cat, currentOrigin: a, new: cat, newOrigin: a) == .close)
    }

    @Test func hiddenPanelAlwaysShows() {
        #expect(QL.decide(visible: false, current: cat, currentOrigin: a, new: cat, newOrigin: a) == .show)
    }

    @Test func differentImageSwitches() {
        #expect(QL.decide(visible: true, current: cat, currentOrigin: a, new: dog, newOrigin: a) == .show)
    }

    @Test func sameImageFromAnotherSurfaceTransfers() {
        #expect(QL.decide(visible: true, current: cat, currentOrigin: a, new: cat, newOrigin: b) == .show)
        #expect(QL.decide(visible: true, current: cat, currentOrigin: nil, new: cat, newOrigin: b) == .show)
    }

    @Test func retransmittedImageIsANewImage() {
        let again = QL.Key.kittyImage(id: 2, transmission: 2)
        #expect(QL.decide(visible: true, current: dog, currentOrigin: a, new: again, newOrigin: a) == .show)
    }
}
