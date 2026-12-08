import Foundation
import SwiftUI
import Sparkle

/// What the update pill and popover show: one of the two update channels, or nothing.
enum PresentedUpdate: Equatable {
    case hidden
    case sparkle(UpdateState)
    case staged(StagedBuildState)
}

/// The update UI's model. Sparkle (OTA) and staged local builds are independent inputs;
/// `presented` combines them, so neither channel's callbacks can clobber the other's state.
class UpdateViewModel: ObservableObject {
    /// Sparkle's state, written by `UpdateDriver`.
    @Published var sparkleState: UpdateState = .idle
    /// The local staged build's state, written by `StagedBuildController`.
    @Published var stagedState: StagedBuildState = .none
    var stagedActions: StagedBuildActions?
    /// The idle auto-restart line, kept current by `IdleRestarter`.
    @Published var idleStatus: IdleRestart.Status?
    /// Debug UpdateSimulator: pins `idleStatus` against `IdleRestarter`'s refreshes.
    var simulatedIdleStatus: IdleRestart.Status?
    /// Asks `IdleRestarter` to rescan tabs (the popover opening).
    var refreshIdleStatus: (() -> Void)?
    /// The update popover is open: the idle restart waits.
    @Published var isPopoverOpen = false

    /// Sparkle has an update installing or armed to install on quit (even after Later).
    /// Staged installs stay off then, so the two installers never race on quit.
    var sparkleArmed: Bool {
        if case .installing = sparkleState { return true }
        return false
    }

    var presented: PresentedUpdate {
        Self.present(sparkle: sparkleState, staged: stagedState)
    }

    var isHidden: Bool { presented == .hidden }

    /// The pure priority combiner. A staged install under way (or failed) shows first:
    /// the user or the idle restart acted on it. Then any visible Sparkle state, then a
    /// staged offer unless Sparkle has an update armed.
    static func present(sparkle: UpdateState, staged: StagedBuildState) -> PresentedUpdate {
        switch staged {
        case .installing, .failed: return .staged(staged)
        default: break
        }
        if !sparkle.isHidden { return .sparkle(sparkle) }
        if case .installing = sparkle { return .hidden }
        if !staged.isHidden { return .staged(staged) }
        return .hidden
    }

    /// The staged build on offer when it can be acted on (not while Sparkle is armed).
    var stagedOffer: StagedBuildOffer? {
        guard !sparkleArmed else { return nil }
        return stagedState.offer
    }

    // MARK: Presented values

    /// The pill's text. Empty when hidden.
    var text: String {
        switch presented {
        case .hidden: return ""
        case .sparkle(let state): return Self.sparkleText(state)
        case .staged(let staged): return Self.stagedText(staged)
        }
    }

    /// The widest text for states that show progress, so the pill doesn't resize.
    var maxWidthText: String {
        if case .sparkle(let state) = presented { return Self.sparkleMaxWidthText(state) }
        return text
    }

    var iconName: String? {
        switch presented {
        case .hidden: return nil
        case .sparkle(let state): return Self.sparkleIconName(state)
        case .staged(let staged): return Self.stagedIcon(staged)
        }
    }

    /// A longer description, for the command palette.
    var description: String {
        switch presented {
        case .hidden: return ""
        case .sparkle(let state): return Self.sparkleDescription(state)
        case .staged(let staged): return Self.stagedDescription(staged)
        }
    }

    var badge: String? {
        if case .sparkle(let state) = presented { return Self.sparkleBadge(state) }
        return nil
    }

    var iconColor: Color {
        switch presented {
        case .hidden: return .secondary
        case .sparkle(let state): return Self.sparkleIconColor(state)
        case .staged(.failed): return .orange
        case .staged(.ready): return .accentColor
        case .staged: return .secondary
        }
    }

    var backgroundColor: Color {
        switch presented {
        case .sparkle(let state): return Self.sparkleBackgroundColor(state)
        case .staged(.failed): return .orange.opacity(0.2)
        default: return Color(nsColor: .controlBackgroundColor)
        }
    }

    var foregroundColor: Color {
        switch presented {
        case .sparkle(let state): return Self.sparkleForegroundColor(state)
        case .staged(.failed): return .orange
        default: return .primary
        }
    }

    // MARK: Staged presentation

    private static func stagedText(_ staged: StagedBuildState) -> String {
        switch staged {
        case .none: return ""
        case .ready: return "Restart to Update"
        case .installing: return "Installing…"
        case .failed: return "Install Failed"
        }
    }

    private static func stagedIcon(_ staged: StagedBuildState) -> String? {
        switch staged {
        case .none: return nil
        case .ready: return "power.circle"
        case .installing: return "hourglass"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private static func stagedDescription(_ staged: StagedBuildState) -> String {
        guard let offer = staged.offer else { return "" }
        let build = "Local build \(offer.manifest.shortRevision)"
        switch staged {
        case .none: return ""
        case .ready: return "\(build) is ready. Restart to install it."
        case .installing: return "Installing \(build) and restarting"
        case .failed(_, let reason): return "Installing \(build) failed: \(reason)"
        }
    }

    /// The text to display for the current update state.
    /// Returns an empty string for idle state, progress percentages for downloading/extracting,
    /// or descriptive text for other states.
    private static func sparkleText(_ state: UpdateState) -> String {
        switch state {
        case .idle:
            return ""
        case .permissionRequest:
            return "Enable Automatic Updates?"
        case .checking:
            return "Checking for Updates…"
        case .updateAvailable(let update):
            let version = update.appcastItem.displayVersionString
            if !version.isEmpty {
                return "Update Available: \(version)"
            }
            return "Update Available"
        case .downloading(let download):
            if let expectedLength = download.expectedLength, expectedLength > 0 {
                let progress = Double(download.progress) / Double(expectedLength)
                return String(format: "Downloading: %.0f%%", progress * 100)
            }
            return "Downloading…"
        case .extracting(let extracting):
            return String(format: "Preparing: %.0f%%", extracting.progress * 100)
        case let .installing(install):
            return install.appcastItem != nil ? "Restart to Update" : "Installing…"
        case .notFound:
            return "No Updates Available"
        case .error(let err):
            return err.error.localizedDescription
        }
    }

    /// The maximum width text for states that show progress.
    /// Used to prevent the pill from resizing as percentages change.
    private static func sparkleMaxWidthText(_ state: UpdateState) -> String {
        switch state {
        case .downloading:
            return "Downloading: 100%"
        case .extracting:
            return "Preparing: 100%"
        default:
            return sparkleText(state)
        }
    }

    /// The SF Symbol icon name for the current update state.
    private static func sparkleIconName(_ state: UpdateState) -> String? {
        switch state {
        case .idle:
            return nil
        case .permissionRequest:
            return "questionmark.circle"
        case .checking:
            return "arrow.triangle.2.circlepath"
        case .updateAvailable:
            return "shippingbox.fill"
        case .downloading:
            return "arrow.down.circle"
        case .extracting:
            return "shippingbox"
        case .installing:
            return "power.circle"
        case .notFound:
            return "info.circle"
        case .error:
            return "exclamationmark.triangle.fill"
        }
    }

    /// A longer description for the current update state.
    /// Used in contexts like the command palette where more detail is helpful.
    private static func sparkleDescription(_ state: UpdateState) -> String {
        switch state {
        case .idle:
            return ""
        case .permissionRequest:
            return "Configure automatic update preferences"
        case .checking:
            return "Please wait while we check for available updates"
        case .updateAvailable(let update):
            return update.releaseNotes?.label ?? "Download and install the latest version"
        case .downloading:
            return "Downloading the update package"
        case .extracting:
            return "Extracting and preparing the update"
        case let .installing(install):
            if let item = install.appcastItem {
                return "The update is ready. Version: \(item.displayVersionString)"
            } else {
                return "Installing update and preparing to restart"
            }
        case .notFound:
            return "You are running the latest version"
        case .error:
            return "An error occurred during the update process"
        }
    }

    /// A badge to display for the current update state.
    /// Returns version numbers, progress percentages, or nil.
    private static func sparkleBadge(_ state: UpdateState) -> String? {
        switch state {
        case .updateAvailable(let update):
            let version = update.appcastItem.displayVersionString
            return version.isEmpty ? nil : version
        case .downloading(let download):
            if let expectedLength = download.expectedLength, expectedLength > 0 {
                let percentage = Double(download.progress) / Double(expectedLength) * 100
                return String(format: "%.0f%%", percentage)
            }
            return nil
        case .extracting(let extracting):
            return String(format: "%.0f%%", extracting.progress * 100)
        default:
            return nil
        }
    }

    /// The color to apply to the icon for the current update state.
    private static func sparkleIconColor(_ state: UpdateState) -> Color {
        switch state {
        case .idle:
            return .secondary
        case .permissionRequest:
            return .white
        case .checking:
            return .secondary
        case .updateAvailable:
            return .accentColor
        case .installing(let install):
            // A staged background update: a quiet accent cue, not an alert.
            return install.appcastItem != nil ? .accentColor : .secondary
        case .downloading, .extracting:
            return .secondary
        case .notFound:
            return .secondary
        case .error:
            return .orange
        }
    }

    /// The background color for the update pill.
    private static func sparkleBackgroundColor(_ state: UpdateState) -> Color {
        switch state {
        case .permissionRequest:
            return Color(nsColor: NSColor.systemBlue.blended(withFraction: 0.3, of: .black) ?? .systemBlue)
        case .updateAvailable:
            return .accentColor
        case .notFound:
            return Color(nsColor: NSColor.systemBlue.blended(withFraction: 0.5, of: .black) ?? .systemBlue)
        case .error:
            return .orange.opacity(0.2)
        default:
            return Color(nsColor: .controlBackgroundColor)
        }
    }

    /// The foreground (text) color for the update pill.
    private static func sparkleForegroundColor(_ state: UpdateState) -> Color {
        switch state {
        case .permissionRequest:
            return .white
        case .updateAvailable:
            return .white
        case .notFound:
            return .white
        case .error:
            return .orange
        default:
            return .primary
        }
    }
}

enum UpdateState: Equatable {
    case idle
    case permissionRequest(PermissionRequest)
    case checking(Checking)
    case updateAvailable(UpdateAvailable)
    case notFound(NotFound)
    case error(Error)
    case downloading(Downloading)
    case extracting(Extracting)
    case installing(Installing)

    /// True if we're installing an update triggered manually.
    var shouldTerminateWithoutWarning: Bool {
        if case .installing(let installing) = self {
            return installing.appcastItem == nil
        } else {
            return false
        }
    }

    var isHidden: Bool {
        if case .idle = self { return true }
        if case .installing(let installing) = self {
            // A silently downloaded update stays visible as "Restart to Update"
            // until the user picks Later; Sparkle still installs it on quit.
            return installing.isDismissed
        }
        return false
    }

    /// This is true if we're in a state that can be force installed. 
    var isInstallable: Bool {
        switch self {
        case .checking,
                .updateAvailable,
                .downloading,
                .extracting,
                .installing:
            return true

        default:
            return false
        }
    }

    var isCancellable: Bool {
        cancelAction != nil
    }

    func cancel() {
        cancelAction?()
    }

    private var cancelAction: (() -> Void)? {
        switch self {
        case .idle:
            nil
        case .permissionRequest:
            nil
        case .checking(let checking):
            checking.cancel
        case .updateAvailable(let available):
            { available.reply(.dismiss) }
        case .downloading(let downloading):
            downloading.cancel
        case .notFound(let notFound):
            notFound.acknowledgement
        case .error(let err):
            err.dismiss
        case .extracting:
            nil
        case .installing:
            nil
        }
    }

    /// Hides a staged "Restart to Update" pill. Sparkle keeps the prepared
    /// install and applies it on the next quit; Check for Updates reopens it.
    mutating func dismissStagedInstall() {
        guard case .installing(var installing) = self, installing.appcastItem != nil else { return }
        installing.isDismissed = true
        self = .installing(installing)
    }

    /// Confirms or accepts the current update state.
    /// - For available updates: begins installation
    /// - For ready-to-install: proceeds with installation
    /// - For installing: suppress termination warnings and restart
    mutating func confirm() {
        switch self {
        case .updateAvailable(let available):
            available.reply(.install)
        case .installing(let installing):
            // Remove appcastItem so we can restart without any other alerts.
            var suppressTerminationWarnings = installing
            suppressTerminationWarnings.appcastItem = nil
            suppressTerminationWarnings.isDismissed = false
            self = .installing(suppressTerminationWarnings)
            // Defer: callers mutate a @Published state in place, which isn't
            // written back until this returns. Terminating synchronously would
            // make applicationShouldTerminate read the old state and prompt.
            let retry = installing.retryTerminatingApplication
            DispatchQueue.main.async { retry() }
        default:
            break
        }
    }

    static func == (lhs: UpdateState, rhs: UpdateState) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle):
            return true
        case (.permissionRequest, .permissionRequest):
            return true
        case (.checking, .checking):
            return true
        case (.updateAvailable(let lUpdate), .updateAvailable(let rUpdate)):
            return lUpdate.appcastItem.displayVersionString == rUpdate.appcastItem.displayVersionString
        case (.notFound, .notFound):
            return true
        case (.error(let lErr), .error(let rErr)):
            return lErr.error.localizedDescription == rErr.error.localizedDescription
        case (.downloading(let lDown), .downloading(let rDown)):
            return lDown.progress == rDown.progress && lDown.expectedLength == rDown.expectedLength
        case (.extracting(let lExt), .extracting(let rExt)):
            return lExt.progress == rExt.progress
        case (.installing(let lhs), .installing(let rhs)):
            return lhs.appcastItem?.displayVersionString == rhs.appcastItem?.displayVersionString &&
                lhs.isDismissed == rhs.isDismissed
        default:
            return false
        }
    }

    struct NotFound {
        let acknowledgement: () -> Void
    }

    struct PermissionRequest {
        let request: SPUUpdatePermissionRequest
        let reply: @Sendable (SUUpdatePermissionResponse) -> Void
    }

    struct Checking {
        let cancel: () -> Void
    }

    struct UpdateAvailable {
        let appcastItem: SUAppcastItem
        let reply: @Sendable (SPUUserUpdateChoice) -> Void

        var versionDisplay: UpdateVersionDisplay {
            UpdateVersionDisplay(appcastItem: appcastItem)
        }

        var releaseNotes: ReleaseNotes? {
            let currentCommit = GhosttyPhilSource.currentCommit(infoDictionary: Bundle.main.infoDictionary)
            return ReleaseNotes(displayVersionString: appcastItem.displayVersionString, currentCommit: currentCommit)
        }
    }

    enum ReleaseNotes {
        case commit(URL)
        case compareTip(URL)
        case tagged(URL)

        init?(displayVersionString: String, currentCommit: String?) {
            let version = displayVersionString

            // Check for semantic version (x.y.z)
            if let semver = Self.extractSemanticVersion(from: version) {
                let slug = semver.replacingOccurrences(of: ".", with: "-")
                if let url = URL(string: "https://ghostty.org/docs/install/release-notes/\(slug)") {
                    self = .tagged(url)
                    return
                }
            }

            // Fall back to git hash detection. Fork commits only exist in
            // the fork, so link there rather than upstream.
            guard let newHash = GhosttyPhilSource.gitHash(in: version) else {
                return nil
            }

            if let currentCommit, let currentHash = GhosttyPhilSource.gitHash(in: currentCommit),
               currentHash == currentCommit, currentHash != newHash {
                self = .compareTip(GhosttyPhilSource.compareURL(from: currentHash, to: newHash))
            } else {
                self = .commit(GhosttyPhilSource.commitURL(newHash))
            }
        }

        private static func extractSemanticVersion(from version: String) -> String? {
            let pattern = #"^\d+\.\d+\.\d+$"#
            if version.range(of: pattern, options: .regularExpression) != nil {
                return version
            }
            return nil
        }

        var url: URL {
            switch self {
            case .commit(let url): return url
            case .compareTip(let url): return url
            case .tagged(let url): return url
            }
        }

        var label: String {
            switch self {
            case .commit: return "View GitHub Commit"
            case .compareTip: return "Changes Since This Tip Release"
            case .tagged: return "View Release Notes"
            }
        }
    }

    struct Error {
        let error: any Swift.Error
        let retry: () -> Void
        let dismiss: () -> Void
    }

    struct Downloading {
        let cancel: () -> Void
        let expectedLength: UInt64?
        let progress: UInt64
    }

    struct Extracting {
        let progress: Double
    }

    struct Installing {
        /// Non-nil if this state is triggered by auto update
        var appcastItem: SUAppcastItem?
        let retryTerminatingApplication: () -> Void
        /// The user picked Later on a staged update; hide the pill.
        var isDismissed = false

        var versionDisplay: UpdateVersionDisplay? {
            appcastItem.map(UpdateVersionDisplay.init(appcastItem:))
        }

        var releaseNotes: ReleaseNotes? {
            guard let appcastItem else { return nil }
            let currentCommit = GhosttyPhilSource.currentCommit(infoDictionary: Bundle.main.infoDictionary)
            return ReleaseNotes(displayVersionString: appcastItem.displayVersionString, currentCommit: currentCommit)
        }
    }
}

extension UpdateVersionDisplay {
    init(appcastItem: SUAppcastItem) {
        self.init(displayVersion: appcastItem.displayVersionString, build: appcastItem.versionString)
    }
}
