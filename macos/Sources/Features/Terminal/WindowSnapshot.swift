import AppKit
import OSLog

/// Records the open tabs and their surface UUIDs for AppKit and snapshot restoration.
@MainActor
final class WindowSnapshot {
    static let shared = WindowSnapshot()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.mitchellh.ghostty",
        category: "WindowSnapshot")
    private static let interval: TimeInterval = 5

    private struct Snapshot: Codable {
        var version = 1
        var cleanQuit: Bool
        var closedSurfaces: [String]
        var windows: [Window]
    }

    private struct Window: Codable {
        /// Top-left of the window frame, for windows we have to recreate.
        var origin: [Double]?
        var tabs: [Tab]
    }

    private struct Tab: Codable {
        var surfaces: [String]
        var state: TerminalRestorableState
    }

    /// Decodes only the surface UUIDs. Decoding `state` creates live surfaces.
    private struct Summary: Decodable {
        struct Window: Decodable {
            struct Tab: Decodable { var surfaces: [String] }
            var origin: [Double]?
            var tabs: [Tab]
        }
        var version: Int
        var cleanQuit: Bool?
        var closedSurfaces: [String]?
        var windows: [Window]
    }

    private var timer: Timer?
    private var lastWritten: Data?
    private var archivePending = false
    private(set) var isQuitting = false

    /// AppKit can ask to restore windows before applicationDidFinishLaunching.
    private lazy var previousData = enabled ? url.flatMap { try? Data(contentsOf: $0) } : nil
    private lazy var previousSummary: Summary? = {
        guard let data = previousData else { return nil }
        guard let summary = try? JSONDecoder().decode(Summary.self, from: data), summary.version == 1 else {
            Self.logger.error("window snapshot unreadable; not restoring from it")
            return nil
        }
        return summary
    }()
    private lazy var closedSurfaces = Set(previousSummary?.closedSurfaces ?? [])
    private var restorePolicy: WindowRestorePolicy?

    private let urlOverride: URL?
    private let enabledOverride: Bool?

    /// Tests pass a snapshot location and force persistence on.
    init(url: URL? = nil, enabled: Bool? = nil) {
        urlOverride = url
        enabledOverride = enabled
    }

    private var url: URL? {
        if let urlOverride { return urlOverride }
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier else { return nil }
        return dir.appendingPathComponent(bundleID).appendingPathComponent("window-snapshot.json")
    }

    /// Debug builds opt in to snapshot persistence for restoration testing.
    private var enabled: Bool {
        if let enabledOverride { return enabledOverride }
        #if DEBUG
        return ProcessInfo.processInfo.environment["GHOSTTY_WINDOW_SNAPSHOT"] == "1"
        #else
        return true
        #endif
    }

    /// Call after AppKit restoration to recover missing tabs and start saving.
    func start(_ ghostty: Ghostty.App) {
        guard ghostty.config.windowSaveState != "never" else { return }
        preparePolicy(ghostty.config)
        if enabled {
            archivePending = previousData != nil
            restoreMissing(ghostty)
        }
        if restorePolicy?.skippedUnmarkedTab == true, TerminalController.all.isEmpty {
            _ = TerminalController.newWindow(ghostty, background: !NSApp.isActive)
        }
        guard enabled else { return }
        // A crash after startup must not use the previous quit's allowlist for new tabs.
        save()
        startTimer()
    }

    func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        }
    }

    /// Before an unattended quit is committed: write the clean-quit snapshot now, so a
    /// failed write (or a snapshot that isn't running) vetoes the quit instead of leaving
    /// an older snapshot to judge the restored tabs. Keeps saving: the quit can still fail.
    func saveForIdleQuit(windowSaveState: String) -> Bool {
        guard enabled, windowSaveState != "never" else { return true }
        guard timer != nil, !isQuitting else {
            Self.logger.error("window snapshot not running; can't save before an idle quit")
            return false
        }
        return save(cleanQuit: true)
    }

    /// The idle quit was called off after `saveForIdleQuit`: this session isn't quitting.
    func revertIdleQuitSave() {
        guard timer != nil, !isQuitting else { return }
        save()
    }

    /// Saves after quit is confirmed, while all surviving windows are still open.
    func willQuit() {
        isQuitting = true
        guard timer != nil else { return }
        save(cleanQuit: true)
        stop()
    }

    func recordClosedTab(_ surfaces: [String]) {
        guard timer != nil, !isQuitting else { return }
        closedSurfaces.formUnion(surfaces)
    }

    func didCloseTab() {
        guard timer != nil, !isQuitting else { return }
        save()
    }

    /// Stops saving, so windows torn down while quitting don't overwrite the snapshot.
    func stop() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: Save

    /// Whether the snapshot on disk now matches the current windows.
    @discardableResult
    private func save(cleanQuit: Bool = false) -> Bool {
        guard let url, archivePrevious() else { return false }
        let windows = groups().map { group in
            let origin = group.first?.window.map { [Double($0.frame.minX), Double($0.frame.maxY)] }
            return Window(origin: origin, tabs: group.map { controller in
                Tab(surfaces: controller.surfaceTree.map { $0.id.uuidString },
                    state: TerminalRestorableState(from: controller))
            })
        }
        // Reopening a tab through Undo restores its original surface UUIDs.
        for window in windows {
            for tab in window.tabs { closedSurfaces.subtract(tab.surfaces) }
        }
        let snapshot = Snapshot(cleanQuit: cleanQuit, closedSurfaces: closedSurfaces.sorted(), windows: windows)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return false }
        guard data != lastWritten else { return true }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            lastWritten = data
            return true
        } catch {
            Self.logger.error("window snapshot save failed: \(error, privacy: .public)")
            return false
        }
    }

    /// Whether `controller`'s window is saved in the snapshot (and so comes back after
    /// a restart). The Quick Terminal and windows with `isRestorable` off aren't.
    static func includes(_ controller: BaseTerminalController) -> Bool {
        guard let controller = controller as? TerminalController else { return false }
        return controller.window?.isRestorable == true && !controller.isClosed && !controller.surfaceTree.isEmpty
    }

    /// Restorable terminal windows grouped by tab group, each group in tab order.
    private func groups() -> [[TerminalController]] {
        var seen = Set<ObjectIdentifier>()
        var result: [[TerminalController]] = []
        for controller in TerminalController.all {
            guard Self.includes(controller), let window = controller.window,
                  !seen.contains(ObjectIdentifier(window)) else { continue }
            let windows = window.tabGroup?.windows ?? [window]
            let group = windows.compactMap { $0.windowController as? TerminalController }
                .filter { Self.includes($0) }
            windows.forEach { seen.insert(ObjectIdentifier($0)) }
            if !group.isEmpty { result.append(group) }
        }
        return result
    }

    private func archivePrevious() -> Bool {
        guard archivePending, let url, let previousData else { return true }
        do {
            try Self.archive(previousData, beside: url)
            archivePending = false
            return true
        } catch {
            Self.logger.error("window snapshot archive failed: \(error, privacy: .public)")
            return false
        }
    }

    static func archive(_ data: Data, beside snapshot: URL, at date: Date = .now) throws {
        let fm = FileManager.default
        let directory = snapshot.deletingLastPathComponent().appendingPathComponent("window-snapshots")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = date.ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))
            .replacingOccurrences(of: ":", with: "-")
        let name = "window-snapshot-\(stamp)-\(UUID().uuidString).json"
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        pruneArchives(in: directory)
    }

    private static func pruneArchives(in directory: URL) {
        let fm = FileManager.default
        let archives: [URL]
        do {
            archives = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("window-snapshot-") && $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
        } catch {
            logger.warning("window snapshot history listing failed: \(error, privacy: .public)")
            return
        }
        for archive in archives.dropFirst(10) {
            do {
                try fm.removeItem(at: archive)
            } catch {
                logger.warning("window snapshot history pruning failed: \(error, privacy: .public)")
            }
        }
    }

    // MARK: Restore

    private func preparePolicy(_ config: Ghostty.Config) {
        guard restorePolicy == nil else { return }
        let allowedTabs: Set<Set<String>>?
        if let summary = previousSummary, summary.cleanQuit == true {
            allowedTabs = Set(summary.windows.flatMap { $0.tabs.map { Set($0.surfaces) } })
        } else {
            // A periodic or older snapshot is useful for recovery but may predate a live tab.
            allowedTabs = nil
        }
        let resumableOnly = config.macosRestoreResumableOnly ||
            ProcessInfo.processInfo.environment["GHOSTTY_RESTORE_RESUMABLE_ONLY"] == "1"
        restorePolicy = WindowRestorePolicy(
            allowedTabs: allowedTabs, closedSurfaces: closedSurfaces,
            pinnedSurfaces: resumableOnly ? Set(VerticalTabsSettings.shared.pins.keys) : nil,
            resumeDirectory: SurfaceResumeRecord.directory())
    }

    func allowsAppKitTab(_ surfaces: Set<String>, config: Ghostty.Config) -> Bool {
        preparePolicy(config)
        return restorePolicy?.allowsTab(surfaces, fromAppKit: true) == true
    }

    func didRestoreAppKitTab(_ surfaces: Set<String>) {
        restorePolicy?.didRestoreTab(surfaces)
    }

    private func restoreMissing(_ ghostty: Ghostty.App) {
        guard let data = previousData, let summary = previousSummary else { return }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawWindows = json["windows"] as? [[String: Any]],
              rawWindows.count == summary.windows.count else {
            Self.logger.error("window snapshot unreadable; not restoring from it")
            return
        }

        // Surface UUID -> window of every live tab.
        var live: [String: NSWindow] = [:]
        for controller in TerminalController.all {
            guard let window = controller.window else { continue }
            for surface in controller.surfaceTree { live[surface.id.uuidString] = window }
        }

        var restored = 0
        for (w, window) in summary.windows.enumerated() {
            let rawTabs = rawWindows[w]["tabs"] as? [[String: Any]] ?? []
            guard rawTabs.count == window.tabs.count else { continue }
            Self.restoreTabs(window.tabs.map(\.surfaces), live: &live) { t, anchor, ordered in
                let surfaces = Set(window.tabs[t].surfaces)
                guard restorePolicy?.allowsTab(surfaces, fromAppKit: false) == true,
                      let state = decodeState(rawTabs[t]["state"]) else { return nil }
                let controller: TerminalController?
                if let anchor {
                    controller = TerminalController.newTab(
                        ghostty, from: anchor, withSurfaceTree: state.surfaceTree,
                        registerUndo: false, ordered: ordered)
                } else {
                    let origin = window.origin.flatMap { $0.count == 2 ? NSPoint(x: $0[0], y: $0[1]) : nil }
                    controller = TerminalController.newWindow(
                        ghostty, tree: state.surfaceTree, position: origin, registerUndo: false)
                }
                guard let controller else { return nil }
                if let tabColor = state.tabColor {
                    (controller.window as? TerminalWindow)?.tabColor = tabColor
                }
                controller.titleOverride = state.titleOverride
                restorePolicy?.didRestoreTab(surfaces)
                restored += 1
                return controller.window
            }
        }
        if restored > 0 {
            Self.logger.notice("restored \(restored, privacy: .public) tabs missing from AppKit state restoration")
        }
    }

    /// Recreates one saved window's tabs that AppKit didn't restore, in saved order.
    /// `live` maps each running surface UUID to its window and gains every recreated
    /// tab's surfaces, so a tab sharing a UUID with a live or already-recreated tab is
    /// never recreated (two PTYs with one UUID would both claim its resume record).
    /// `recreate(t, anchor, ordered)` builds tab `t` beside `anchor` (a new window when nil).
    static func restoreTabs<W>(_ tabs: [[String]], live: inout [String: W],
                               recreate: (Int, W?, NSWindow.OrderingMode) -> W?) {
        func liveWindow(_ t: Int) -> W? { tabs[t].first { live[$0] != nil }.flatMap { live[$0] } }
        func make(_ t: Int, next anchor: W?, ordered: NSWindow.OrderingMode) -> W? {
            guard liveWindow(t) == nil, let made = recreate(t, anchor, ordered) else { return nil }
            for surface in tabs[t] { live[surface] = made }
            return made
        }

        // Tabs before the first survivor go in front of it, nearest first; the rest
        // follow the tab before them. Saved order wins over window-new-tab-position.
        let first = tabs.indices.first { liveWindow($0) != nil }
        var previous = first.flatMap { liveWindow($0) }
        if let first {
            var next = previous
            for t in (0..<first).reversed() {
                next = make(t, next: next, ordered: .below) ?? next
            }
        }
        for t in (first ?? -1) + 1 ..< tabs.count {
            if let existing = liveWindow(t) {
                previous = existing
            } else {
                previous = make(t, next: previous, ordered: .above) ?? previous
            }
        }
    }

    private func decodeState(_ raw: Any?) -> TerminalRestorableState? {
        guard let raw, let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
        do {
            return try SurfaceResumeLaunch.restoring {
                try JSONDecoder().decode(TerminalRestorableState.self, from: data)
            }
        } catch {
            Self.logger.error("window snapshot tab decode failed: \(error, privacy: .public)")
            return nil
        }
    }
}
