import AppKit
import OSLog

/// Our own record of open terminal tabs, as a backstop for AppKit state restoration, which can
/// drop windows (it lost most tabs after a quit-all and reboot on 2026-11-14). Every few seconds
/// it writes each window's tabs, in order, to a JSON file. At launch, after AppKit restores what
/// it can, tabs missing from the result are recreated with their old surface UUIDs, so
/// GHOSTTY_SURFACE_UUID consumers (ghostty-resume) find them again.
@MainActor
final class WindowSnapshot {
    static let shared = WindowSnapshot()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.mitchellh.ghostty",
        category: "WindowSnapshot")
    private static let interval: TimeInterval = 5

    private struct Snapshot: Codable {
        var version = 1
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
        var windows: [Window]
    }

    private var timer: Timer?
    private var lastWritten: Data?

    private var url: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier else { return nil }
        return dir.appendingPathComponent(bundleID).appendingPathComponent("window-snapshot.json")
    }

    /// Debug builds share the release bundle's Application Support folder; leave Phil's tabs alone.
    private var enabled: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["GHOSTTY_WINDOW_SNAPSHOT"] == "1"
        #else
        return true
        #endif
    }

    /// Call after AppKit state restoration (applicationDidFinishLaunching). Recreates missing
    /// tabs, then starts saving.
    func start(_ ghostty: Ghostty.App) {
        guard enabled, ghostty.config.windowSaveState != "never" else { return }
        restoreMissing(ghostty)
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { _ in
            MainActor.assumeIsolated { WindowSnapshot.shared.save() }
        }
    }

    /// Saves while every window is still open (the quit may still be cancelled).
    func willQuit() {
        guard timer != nil else { return }
        save()
    }

    /// Stops saving, so windows torn down while quitting don't overwrite the snapshot.
    func stop() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: Save

    private func save() {
        guard let url else { return }
        let snapshot = Snapshot(windows: groups().map { group in
            let origin = group.first?.window.map { [Double($0.frame.minX), Double($0.frame.maxY)] }
            return Window(origin: origin, tabs: group.map { controller in
                Tab(surfaces: controller.surfaceTree.map { $0.id.uuidString },
                    state: TerminalRestorableState(from: controller))
            })
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot), data != lastWritten else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            lastWritten = data
        } catch {
            Self.logger.error("window snapshot save failed: \(error, privacy: .public)")
        }
    }

    /// Restorable terminal windows grouped by tab group, each group in tab order.
    private func groups() -> [[TerminalController]] {
        var seen = Set<ObjectIdentifier>()
        var result: [[TerminalController]] = []
        for controller in TerminalController.all {
            guard let window = controller.window, window.isRestorable,
                  !seen.contains(ObjectIdentifier(window)) else { continue }
            let windows = window.tabGroup?.windows ?? [window]
            let group = windows.compactMap { $0.windowController as? TerminalController }
                .filter { $0.window?.isRestorable == true }
            windows.forEach { seen.insert(ObjectIdentifier($0)) }
            if !group.isEmpty { result.append(group) }
        }
        return result
    }

    // MARK: Restore

    private func restoreMissing(_ ghostty: Ghostty.App) {
        guard let url, let data = try? Data(contentsOf: url) else { return }
        guard let summary = try? JSONDecoder().decode(Summary.self, from: data), summary.version == 1,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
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
            let liveWindow = { (tab: Summary.Window.Tab) in tab.surfaces.lazy.compactMap { live[$0] }.first }

            // Recreates tab t next to `anchor` (a new window when nil); returns its window.
            func recreate(_ t: Int, next anchor: NSWindow?, ordered: NSWindow.OrderingMode) -> NSWindow? {
                guard let state = decodeState(rawTabs[t]["state"]) else { return nil }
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
                restored += 1
                return controller.window
            }

            // Tabs before the first survivor go in front of it, nearest first; the rest
            // follow the tab before them. Saved order wins over window-new-tab-position.
            let first = window.tabs.firstIndex { liveWindow($0) != nil }
            var previous = first.flatMap { liveWindow(window.tabs[$0]) }
            if let first {
                var next = previous
                for t in (0..<first).reversed() {
                    next = recreate(t, next: next, ordered: .below) ?? next
                }
            }
            for t in (first ?? -1) + 1 ..< window.tabs.count {
                if let existing = liveWindow(window.tabs[t]) {
                    previous = existing
                } else {
                    previous = recreate(t, next: previous, ordered: .above) ?? previous
                }
            }
        }
        if restored > 0 {
            Self.logger.notice("restored \(restored, privacy: .public) tabs missing from AppKit state restoration")
        }
    }

    private func decodeState(_ raw: Any?) -> TerminalRestorableState? {
        guard let raw, let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
        do {
            return try JSONDecoder().decode(TerminalRestorableState.self, from: data)
        } catch {
            Self.logger.error("window snapshot tab decode failed: \(error, privacy: .public)")
            return nil
        }
    }
}
