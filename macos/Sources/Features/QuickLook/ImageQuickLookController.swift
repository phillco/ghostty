import AppKit
import GhosttyKit
import Quartz
import UniformTypeIdentifiers

/// An owned copy of a Kitty image's decoded pixels, from the core's
/// `ghostty_action_kitty_image_s` (which is only valid during a callback).
struct KittyImageSnapshot: Equatable, Sendable {
    enum Format: Sendable {
        case gray, grayAlpha, rgb, rgba

        var bytesPerPixel: Int {
            switch self {
            case .gray: 1
            case .grayAlpha: 2
            case .rgb: 3
            case .rgba: 4
            }
        }
    }

    let imageID: UInt32
    let transmission: UInt64
    /// Changes with the displayed pixels (animation frames), unlike `transmission`.
    let generation: UInt64
    let width: Int
    let height: Int
    let format: Format
    let pixels: Data

    init?(
        imageID: UInt32, transmission: UInt64, generation: UInt64 = 0,
        width: Int, height: Int, format: Format, pixels: Data
    ) {
        guard width > 0, height > 0, pixels.count == width * height * format.bytesPerPixel else { return nil }
        self.imageID = imageID
        self.transmission = transmission
        self.generation = generation
        self.width = width
        self.height = height
        self.format = format
        self.pixels = pixels
    }

    init?(c: ghostty_action_kitty_image_s) {
        guard let data = c.data else { return nil }
        let format: Format
        switch c.format {
        case GHOSTTY_KITTY_IMAGE_FORMAT_GRAY: format = .gray
        case GHOSTTY_KITTY_IMAGE_FORMAT_GRAY_ALPHA: format = .grayAlpha
        case GHOSTTY_KITTY_IMAGE_FORMAT_RGB: format = .rgb
        case GHOSTTY_KITTY_IMAGE_FORMAT_RGBA: format = .rgba
        default: return nil
        }
        self.init(
            imageID: c.image_id,
            transmission: c.transmission,
            generation: c.generation,
            width: Int(c.width),
            height: Int(c.height),
            format: format,
            pixels: Data(bytes: data, count: Int(c.len)))
    }

    /// Identifies these exact pixels: a retransmitted ID or another animation
    /// frame is a new file.
    var fileName: String { "kitty-\(imageID)-\(transmission)-\(generation).png" }

    /// Encodes the pixels as a PNG at `url`. Gray+alpha is widened to RGBA,
    /// which every encoder accepts.
    func writePNG(to url: URL) throws {
        let pixels: Data
        let space: CGColorSpace
        let components: Int
        let alpha: CGImageAlphaInfo
        switch format {
        case .gray:
            (pixels, space, components, alpha) = (self.pixels, CGColorSpaceCreateDeviceGray(), 1, .none)
        case .rgb:
            (pixels, space, components, alpha) = (self.pixels, CGColorSpace(name: CGColorSpace.sRGB)!, 3, .none)
        case .rgba:
            (pixels, space, components, alpha) = (self.pixels, CGColorSpace(name: CGColorSpace.sRGB)!, 4, .last)
        case .grayAlpha:
            var rgba = Data(count: width * height * 4)
            rgba.withUnsafeMutableBytes { out in
                self.pixels.withUnsafeBytes { src in
                    for i in 0..<(width * height) {
                        let v = src[i * 2], a = src[i * 2 + 1]
                        out[i * 4] = v
                        out[i * 4 + 1] = v
                        out[i * 4 + 2] = v
                        out[i * 4 + 3] = a
                    }
                }
            }
            (pixels, space, components, alpha) = (rgba, CGColorSpace(name: CGColorSpace.sRGB)!, 4, .last)
        }

        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 8 * components,
                bytesPerRow: width * components,
                space: space,
                bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}

/// How a click on a linked Kitty image cell is handled.
enum KittyImageLinkRoute: Equatable {
    /// Preview the full-resolution original.
    case quickLookFile(URL)
    /// The file is gone: preview the image's decoded pixels instead.
    case quickLookSnapshot
    /// The file is gone and so is the image.
    case beep
    /// Not a local image file: open it like any other link.
    case passthrough

    static func route(_ value: String, hasSnapshot: Bool) -> Self {
        if let link = LocalFileLink(value, pwd: nil) {
            let values = try? link.url.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey])
            guard values?.isRegularFile == true,
                  let type = values?.contentType, type.conforms(to: .image)
            else { return .passthrough }
            return .quickLookFile(link.url)
        }
        // Only file URLs can have gone missing; other links open normally.
        guard let url = URL(string: value), url.scheme?.lowercased() == "file" else { return .passthrough }
        return hasSnapshot ? .quickLookSnapshot : .beep
    }
}

/// Owns the shared `QLPreviewPanel` for inline images: which image it shows,
/// which surface asked, and where focus goes when it closes.
///
/// The panel finds its controller through the responder chain, so
/// ``BaseTerminalController`` forwards `acceptsPreviewPanelControl` and
/// friends here; only the controller whose surface made the current request
/// accepts.
@MainActor
final class ImageQuickLookController: NSObject {
    static let shared = ImageQuickLookController()

    /// What a click asks to preview. Files are keyed by path, snapshots by
    /// image and transmission, so the same image toggles and a new one swaps.
    enum Key: Hashable, Sendable {
        case file(URL)
        case kittyImage(id: UInt32, transmission: UInt64)
    }

    enum Decision: Equatable {
        /// Same image from the same surface while showing: close it.
        case close
        /// Show (or switch to) the new request.
        case show
    }

    /// Pure toggle/transfer rule, separate from the panel for testing.
    nonisolated static func decide(
        visible: Bool,
        current: Key?,
        currentOrigin: AnyObject?,
        new: Key,
        newOrigin: AnyObject
    ) -> Decision {
        visible && current == new && currentOrigin === newOrigin ? .close : .show
    }

    private final class Item: NSObject, QLPreviewItem {
        let url: URL
        let title: String
        init(url: URL, title: String) {
            self.url = url
            self.title = title
        }
        var previewItemURL: URL? { url }
        var previewItemTitle: String? { title }
    }

    private(set) var key: Key?
    private var item: Item?

    /// The surface that asked, for toggling and for returning focus.
    private(set) weak var originSurface: Ghostty.SurfaceView?

    /// The controller that should own the panel: the origin's controller.
    private weak var originController: BaseTerminalController?

    /// The controller currently driving the panel, if any.
    private weak var activeController: BaseTerminalController?

    /// Panel level before we raised it over a floating origin window.
    private var savedLevel: NSWindow.Level?

    /// Latest snapshot request, so a slow encode can't replace a newer click.
    private var pendingKey: Key?
    private weak var pendingSurface: Ghostty.SurfaceView?

    /// True while our preview is on screen (for Quick Terminal autohide).
    var isShowing: Bool {
        guard item != nil, QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared() else { return false }
        return panel.isVisible || panel.isKeyWindow
    }

    // MARK: Requests

    /// Previews a local image file at full resolution.
    func preview(fileURL: URL, from surface: Ghostty.SurfaceView) {
        pendingKey = nil
        request(.file(fileURL), item: Item(url: fileURL, title: fileURL.lastPathComponent), from: surface)
    }

    /// Previews decoded Kitty pixels, encoded off the main thread to a private
    /// temp PNG that outlives the panel (for "Open with Preview").
    func preview(snapshot: KittyImageSnapshot, from surface: Ghostty.SurfaceView) {
        let key = Key.kittyImage(id: snapshot.imageID, transmission: snapshot.transmission)
        let title = "Image \(snapshot.width)×\(snapshot.height)"

        // Toggle closed without re-encoding.
        if Self.decide(
            visible: isPanelVisible, current: self.key, currentOrigin: originSurface,
            new: key, newOrigin: surface) == .close {
            pendingKey = nil
            close(QLPreviewPanel.shared())
            return
        }

        pendingKey = key
        pendingSurface = surface
        Task.detached(priority: .userInitiated) {
            let result = Result { try KittyImageTempFiles.shared.write(snapshot) }
            await MainActor.run {
                ImageQuickLookController.shared.finishSnapshot(key, title: title, result: result)
            }
        }
    }

    private func finishSnapshot(_ key: Key, title: String, result: Result<URL, any Error>) {
        // A newer click (or a file preview) superseded this one.
        guard pendingKey == key else { return }
        pendingKey = nil
        let surface = pendingSurface
        pendingSurface = nil
        switch result {
        case .success(let url):
            guard let surface else { return }
            request(key, item: Item(url: url, title: title), from: surface)
        case .failure(let error):
            Ghostty.logger.warning("kitty image preview: encode failed: \(error.localizedDescription, privacy: .public)")
            NSSound.beep()
        }
    }

    private var isPanelVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    private func request(_ key: Key, item: Item, from surface: Ghostty.SurfaceView) {
        guard let controller = surface.window?.windowController as? BaseTerminalController else {
            NSSound.beep()
            return
        }
        guard let panel = QLPreviewPanel.shared() else { return }

        if Self.decide(
            visible: panel.isVisible, current: self.key, currentOrigin: originSurface,
            new: key, newOrigin: surface) == .close {
            close(panel)
            return
        }

        self.key = key
        self.item = item
        originSurface = surface
        originController = controller

        if panel.isVisible, activeController === controller {
            panel.reloadData()
            panel.currentPreviewItemIndex = 0
            raiseLevel(of: panel, over: controller.window)
        } else if panel.isVisible {
            // Another window or split owns it: hand it to the new one.
            panel.updateController()
            panel.reloadData()
            raiseLevel(of: panel, over: controller.window)
        } else {
            panel.updateController()
            raiseLevel(of: panel, over: controller.window)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: Panel control (forwarded from BaseTerminalController)

    func acceptsControl(from controller: BaseTerminalController) -> Bool {
        item != nil && originController === controller
    }

    func beginControl(_ panel: QLPreviewPanel, from controller: BaseTerminalController) {
        activeController = controller
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
    }

    func endControl(_ panel: QLPreviewPanel, from controller: BaseTerminalController) {
        guard activeController === controller else { return }
        activeController = nil
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
    }

    /// The Quick Terminal floats; the panel must float above it.
    private func raiseLevel(of panel: QLPreviewPanel, over window: NSWindow?) {
        guard let window else { return }
        if let savedLevel {
            panel.level = savedLevel
            self.savedLevel = nil
        }
        guard window.level.rawValue >= panel.level.rawValue else { return }
        savedLevel = panel.level
        panel.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
    }

    /// Hides the panel. `orderOut` sends no `windowWillClose`, so finish
    /// the close here.
    func close(_ panel: QLPreviewPanel) {
        panel.orderOut(nil)
        panelDidClose(panel)
    }

    /// The panel closed: forget the request and refocus the origin surface.
    private func panelDidClose(_ panel: QLPreviewPanel) {
        // Dismissing also cancels an image still being encoded, so it can't
        // reopen the panel when it finishes.
        pendingKey = nil
        pendingSurface = nil
        guard item != nil else { return }
        if let savedLevel {
            panel.level = savedLevel
            self.savedLevel = nil
        }
        key = nil
        item = nil
        originController = nil
        // Only refocus a surface that is still attached to a visible window
        // (a Quick Terminal may have animated out meanwhile).
        guard let surface = originSurface, let window = surface.window, window.isVisible else { return }
        originSurface = nil
        if NSApp.isActive { window.makeKeyAndOrderFront(nil) }
        window.makeFirstResponder(surface)
    }
}

extension ImageQuickLookController: QLPreviewPanelDataSource {
    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { item == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { item }
    }
}

extension ImageQuickLookController: QLPreviewPanelDelegate {
    /// Space and Esc close the panel and never reach the terminal.
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown,
              event.keyCode == 49 || event.keyCode == 53 else { return false }
        MainActor.assumeIsolated {
            guard let panel else { return }
            close(panel)
        }
        return true
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            guard let panel = notification.object as? QLPreviewPanel else { return }
            panelDidClose(panel)
        }
    }
}

/// Private temp PNGs for previewed Kitty images. They live in a `0700`
/// directory for this process and are removed when the app quits, so
/// QuickLook's "Open with Preview" can still read them while the app runs.
final class KittyImageTempFiles: @unchecked Sendable {
    static let shared = KittyImageTempFiles(
        root: FileManager.default.temporaryDirectory.appending(path: "ghostty-quicklook", directoryHint: .isDirectory))

    let root: URL
    let directory: URL
    private let lock = NSLock()
    private var observer: NSObjectProtocol?

    init(root: URL, pid: Int32 = ProcessInfo.processInfo.processIdentifier) {
        self.root = root
        self.directory = root.appending(path: "\(pid)", directoryHint: .isDirectory)
    }

    /// Writes (or reuses) the PNG for a snapshot and returns its URL.
    func write(_ snapshot: KittyImageSnapshot) throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        try prepareDirectory()
        let url = directory.appending(path: snapshot.fileName)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let partial = directory.appending(path: ".\(UUID().uuidString).png")
        try snapshot.writePNG(to: partial)
        try FileManager.default.moveItem(at: partial, to: url)
        return url
    }

    /// Removes this process's files.
    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: directory)
    }

    private func prepareDirectory() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            sweepDeadProcesses()
            if observer == nil {
                observer = NotificationCenter.default.addObserver(
                    forName: NSApplication.willTerminateNotification, object: nil, queue: nil
                ) { [weak self] _ in self?.removeAll() }
            }
        }
        // Never write into a directory someone else could read.
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    /// Removes directories left by processes that crashed before cleaning up.
    private func sweepDeadProcesses() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        let me = directory.lastPathComponent
        for name in names where name != me {
            guard let pid = Int32(name), kill(pid, 0) != 0, errno == ESRCH else { continue }
            try? fm.removeItem(at: root.appending(path: name))
        }
    }
}

// MARK: QLPreviewPanelController

/// The panel walks the responder chain for a controller; terminal window
/// controllers sit right after their window and forward to the shared
/// controller. Only the window that made the current request accepts.
extension BaseTerminalController {
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        ImageQuickLookController.shared.acceptsControl(from: self)
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        ImageQuickLookController.shared.beginControl(panel, from: self)
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        ImageQuickLookController.shared.endControl(panel, from: self)
    }
}
