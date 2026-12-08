import Sparkle
import Cocoa
import Combine
import SwiftUI

/// Standard controller for managing Sparkle updates in Ghostty.
///
/// This controller wraps SPUStandardUpdaterController to provide a simpler interface
/// for managing updates with Ghostty's custom driver and delegate. It handles
/// initialization, starting the updater, and provides the check for updates action.
class UpdateController {
    /// The bundle ID published Ghostty Phil builds ship with.
    static let otaBundleIdentifier = "io.phillip.ghostty-phil"

    /// True only for published OTA builds.
    ///
    /// Local `ghostty-rebuild` builds share the OTA bundle ID, so the bundle ID
    /// alone isn't enough: publishing stamps `SUFeedURL` into Info.plist, and its
    /// presence is what marks a build as updatable. Debug/Test bundle IDs never
    /// update, even with a feed stamped.
    static let isSupported = isSupported(
        bundleIdentifier: Bundle.main.bundleIdentifier,
        infoDictionary: Bundle.main.infoDictionary)

    static func isSupported(bundleIdentifier: String?, infoDictionary: [String: Any]?) -> Bool {
        guard bundleIdentifier == otaBundleIdentifier else { return false }
        return feedURLString(infoDictionary: infoDictionary) != nil
    }

    /// The stamped `SUFeedURL`, or nil if absent or blank.
    static func feedURLString(infoDictionary: [String: Any]?) -> String? {
        guard let feed = infoDictionary?["SUFeedURL"] as? String else { return nil }
        let trimmed = feed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private(set) var updater: SPUUpdater
    private let userDriver: UpdateDriver

    var viewModel: UpdateViewModel {
        userDriver.viewModel
    }

    /// Local `ghostty-rebuild` staged builds (inert for OTA installs, Test/Debug bundles and tests).
    let stagedBuilds: StagedBuildController

    /// True if we're installing an update triggered manually (Sparkle or a staged build).
    var shouldTerminateWithoutWarning: Bool {
        viewModel.sparkleState.shouldTerminateWithoutWarning
            || MainActor.assumeIsolated { stagedBuilds.isManualInstalling }
    }

    /// Sparkle has an update installing or armed for quit.
    var sparkleArmed: Bool { viewModel.sparkleArmed }

    /// A staged build is on offer (even if dismissed with Later).
    var hasStagedBuildOffer: Bool { MainActor.assumeIsolated { stagedBuilds.hasOffer } && !sparkleArmed }

    /// Whether Check for Updates does anything here.
    var canCheckForUpdates: Bool { Self.isSupported || hasStagedBuildOffer }

    /// Initialize a new update controller.
    init(stagedBuilds: StagedBuildController? = nil) {
        let hostBundle = Bundle.main
        let viewModel = UpdateViewModel()
        self.stagedBuilds = MainActor.assumeIsolated {
            let staged = stagedBuilds ?? .live()
            staged.viewModel = viewModel
            return staged
        }
        self.userDriver = UpdateDriver(
            viewModel: viewModel,
            hostBundle: hostBundle)
        self.updater = SPUUpdater(
            hostBundle: hostBundle,
            applicationBundle: hostBundle,
            userDriver: userDriver,
            delegate: userDriver
        )
    }

    /// Start the updater.
    ///
    /// This must be called before the updater can check for updates. If starting fails,
    /// the error will be shown to the user.
    func startUpdater() {
        MainActor.assumeIsolated { stagedBuilds.start() }
        guard Self.isSupported else { return }
        do {
            try updater.start()
        } catch {
            userDriver.viewModel.sparkleState = .error(.init(
                error: error,
                retry: { [weak self] in
                    self?.userDriver.viewModel.sparkleState = .idle
                    self?.startUpdater()
                },
                dismiss: { [weak self] in
                    self?.userDriver.viewModel.sparkleState = .idle
                }
            ))
        }
    }

    /// Check for updates.
    ///
    /// This is typically connected to a menu item action.
    func checkForUpdates() {
        // Local builds: show the staged offer again (Later hid it).
        if !Self.isSupported {
            MainActor.assumeIsolated {
                stagedBuilds.refresh(force: true)
                stagedBuilds.undismiss()
            }
            return
        }
        // If we're already idle, then just check for updates immediately.
        if viewModel.sparkleState == .idle {
            updater.checkForUpdates()
            return
        }

        if case let .installing(installing) = viewModel.sparkleState {
            // If the update is already installed, we can't actually
            // cancel it, and SPUUpdater.checkForUpdates will simply fail,
            // so we just show an alert to remind the user to restart.
            let alert = NSAlert()
            alert.alertStyle = .informational
            let accessoryView = NSHostingView(
                rootView: InstallingAccessoryView(installing: installing)
                    .frame(width: 228, alignment: .leading)
            )
            accessoryView.frame = .init(origin: .zero, size: accessoryView.fittingSize)
            alert.accessoryView = accessoryView
            alert.addButton(withTitle: "Restart Now")
            alert.addButton(withTitle: "Restart Later")
                .keyEquivalent = .init([KeyboardShortcut(.escape).key.character])
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                viewModel.sparkleState.confirm()
            default:
                break
            }
            return
        }

        // If we're not idle then we need to cancel any prior state.
        viewModel.sparkleState.cancel()

        // The above will take time to settle, so we delay the check for some time.
        // The 100ms is arbitrary and I'd rather not, but we have to wait more than
        // one loop tick it seems.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
            self?.updater.checkForUpdates()
        }
    }
}

private struct InstallingAccessoryView: View {
    let installing: UpdateState.Installing

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Restart Required")
                    .font(.system(size: 13, weight: .semibold))

                Text("The update is ready. Please restart the application to complete the installation.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let item = installing.appcastItem, let display = installing.versionDisplay {
                    VStack(alignment: .leading, spacing: 4) {
                        accessoryRow("Version:", display.version, url: installing.releaseNotes?.url)
                        if let build = display.build {
                            accessoryRow("Build:", build)
                        }
                        if let date = item.date {
                            accessoryRow("Released:", date.formatted(date: .abbreviated, time: .omitted))
                        }
                    }
                    .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private func accessoryRow(_ label: String, _ value: String, url: URL? = nil) -> some View {
        let row = HStack(spacing: 6) {
            Text(label)
                .foregroundColor(.secondary)
                .frame(width: 60, alignment: .trailing)
            Text(value)
        }
        .font(.system(size: 11))

        if let url {
            Link(destination: url) { row }
        } else {
            row
        }
    }
}
