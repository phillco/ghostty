import AppKit
import OSLog

/// Runs the nav socket (`TabNavSocket`) and applies its commands to the
/// active terminal window's tabs: vertical tabs' scrub when they're on,
/// else the native previous/next.
final class TabNavController {
    static let shared = TabNavController()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "io.phillip.ghostty-phil", category: "tab-nav")

    private var socket: TabNavSocket?

    func start() {
        guard socket == nil else { return }
        let socket = TabNavSocket { [weak self] command, time in
            self?.handle(command, at: time)
        }
        do {
            try socket.start()
            self.socket = socket
        } catch {
            Self.logger.error("nav socket unavailable: \(String(describing: error), privacy: .public)")
        }
    }

    func stop() {
        socket?.stop()
        socket = nil
    }

    func handle(_ command: TabNav.Command, at time: TimeInterval) {
        // Only while we're frontmost: a late datagram never pulls a window forward.
        guard NSApp.isActive else { return }
        let manager = VerticalTabsManager.shared
        // Steps and commits go to the terminal that has focus. With a panel (or any
        // other window) key they're ignored: never re-arm a scrub behind it, or land
        // one over it.
        guard let window = NSApp.keyWindow as? TerminalWindow else { return }
        switch command {
        case .commit:
            guard let host = manager.scrubHost, window.tabGroup === host.tabGroup else { return }
            manager.commitScrub()
        case let .step(direction, repeating):
            let shortcut: VerticalTabs.Shortcut = direction == .next ? .next : .previous
            if let tabGroup = window.tabGroup,
               manager.step(shortcut, kind: repeating ? .hold : .tap, in: tabGroup, at: time) {
                return
            }
            // Vertical tabs off: AppKit's own order, one switch per datagram.
            if direction == .next {
                window.selectNextTab(nil)
            } else {
                window.selectPreviousTab(nil)
            }
        }
    }
}
