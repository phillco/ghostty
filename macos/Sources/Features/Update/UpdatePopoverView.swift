import SwiftUI
import Sparkle

/// A popover view that displays detailed update information and action buttons.
///
/// The view adapts its content based on the current update state, showing appropriate
/// UI for checking, downloading, installing, or handling errors.
struct UpdatePopoverView: View {
    /// The update view model that provides the current state and information
    @ObservedObject var model: UpdateViewModel

    /// Environment value for dismissing the popover
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.presented {
            case .hidden:
                EmptyView()
            case .staged(let staged):
                StagedBuildView(model: model, staged: staged, dismiss: dismiss)
            case .sparkle(let sparkle):
                sparkleContent(sparkle)
            }
        }
        .frame(width: 300)
        .onAppear { model.refreshIdleStatus?() }
    }

    @ViewBuilder
    private func sparkleContent(_ state: UpdateState) -> some View {
            switch state {
            case .idle:
                // Shouldn't happen in a well-formed view stack. Higher levels
                // should not call the popover for idles.
                EmptyView()

            case .permissionRequest(let request):
                PermissionRequestView(request: request, dismiss: dismiss)

            case .checking(let checking):
                CheckingView(checking: checking, dismiss: dismiss)

            case .updateAvailable(let update):
                UpdateAvailableView(update: update, dismiss: dismiss)

            case .downloading(let download):
                DownloadingView(download: download, dismiss: dismiss)

            case .extracting(let extracting):
                ExtractingView(extracting: extracting)

            case .installing(let installing):
                if installing.appcastItem != nil {
                    RestartToUpdateView(model: model, installing: installing, dismiss: dismiss)
                } else {
                    EmptyView()
                }

            case .notFound(let notFound):
                NotFoundView(notFound: notFound, dismiss: dismiss)

            case .error(let error):
                UpdateErrorView(error: error, dismiss: dismiss)
            }
    }
}

private struct PermissionRequestView: View {
    let request: UpdateState.PermissionRequest
    let dismiss: DismissAction

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Enable automatic updates?")
                    .font(.system(size: 13, weight: .semibold))

                Text("Ghostty can automatically check for updates in the background.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button("Not Now") {
                    request.reply(SUUpdatePermissionResponse(
                        automaticUpdateChecks: false,
                        sendSystemProfile: false))
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Allow") {
                    request.reply(SUUpdatePermissionResponse(
                        automaticUpdateChecks: true,
                        sendSystemProfile: false))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
    }
}

private struct CheckingView: View {
    let checking: UpdateState.Checking
    let dismiss: DismissAction

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking for updates…")
                    .font(.system(size: 13))
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    checking.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
            }
        }
        .padding(16)
    }
}

private struct UpdateAvailableView: View {
    let update: UpdateState.UpdateAvailable
    let dismiss: DismissAction

    private let labelWidth: CGFloat = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Update Available")
                        .font(.system(size: 13, weight: .semibold))

                    VStack(alignment: .leading, spacing: 4) {
                        UpdateVersionRows(display: update.versionDisplay, labelWidth: labelWidth)

                        if update.appcastItem.contentLength > 0 {
                            HStack(spacing: 6) {
                                Text("Size:")
                                    .foregroundColor(.secondary)
                                    .frame(width: labelWidth, alignment: .trailing)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(update.appcastItem.contentLength), countStyle: .file))
                            }
                            .font(.system(size: 11))
                        }

                        if let date = update.appcastItem.date {
                            HStack(spacing: 6) {
                                Text("Released:")
                                    .foregroundColor(.secondary)
                                    .frame(width: labelWidth, alignment: .trailing)
                                Text(date.formatted(date: .abbreviated, time: .omitted))
                            }
                            .font(.system(size: 11))
                        }
                    }
                    .textSelection(.enabled)
                }

                HStack(spacing: 8) {
                    Button("Skip") {
                        update.reply(.skip)
                        dismiss()
                    }
                    .controlSize(.small)

                    Button("Later") {
                        update.reply(.dismiss)
                        dismiss()
                    }
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)

                    Spacer()

                    Button("Install and Relaunch") {
                        update.reply(.install)
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(16)

            if let notes = update.releaseNotes {
                ReleaseNotesFooter(notes: notes)
            }
        }
    }
}

/// A staged background update: Sparkle has downloaded and prepared it and
/// will install it on quit. Restarting now applies it immediately.
private struct RestartToUpdateView: View {
    @ObservedObject var model: UpdateViewModel
    let installing: UpdateState.Installing
    let dismiss: DismissAction

    private let labelWidth: CGFloat = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Update Ready")
                        .font(.system(size: 13, weight: .semibold))

                    Text("Downloaded and ready. Restart to finish updating.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let display = installing.versionDisplay {
                        VStack(alignment: .leading, spacing: 4) {
                            UpdateVersionRows(display: display, labelWidth: labelWidth)
                        }
                        .textSelection(.enabled)
                    }

                    if let status = model.idleStatus {
                        IdleRestartStatusLine(status: status)
                    }
                }

                HStack(spacing: 8) {
                    Button("Later") {
                        dismiss()
                        model.sparkleState.dismissStagedInstall()
                    }
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                    .help("Hide until next time; the update installs when you quit")

                    Spacer()

                    Button("Restart Now") {
                        dismiss()
                        model.sparkleState.confirm()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(16)

            if let notes = installing.releaseNotes {
                ReleaseNotesFooter(notes: notes)
            }
        }
    }
}

/// Version (and build, when it differs) rows for an update.
private struct UpdateVersionRows: View {
    let display: UpdateVersionDisplay
    let labelWidth: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            Text("Version:")
                .foregroundColor(.secondary)
                .frame(width: labelWidth, alignment: .trailing)
            Text(display.version)
        }
        .font(.system(size: 11))

        if let build = display.build {
            HStack(spacing: 6) {
                Text("Build:")
                    .foregroundColor(.secondary)
                    .frame(width: labelWidth, alignment: .trailing)
                Text(build)
            }
            .font(.system(size: 11))
        }
    }
}

private struct ReleaseNotesFooter: View {
    let notes: UpdateState.ReleaseNotes

    var body: some View {
        Divider()

        Link(destination: notes.url) {
            HStack {
                Image(systemName: "doc.text")
                    .font(.system(size: 11))
                Text(notes.label)
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10))
            }
            .foregroundColor(.primary)
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .controlBackgroundColor))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct DownloadingView: View {
    let download: UpdateState.Downloading
    let dismiss: DismissAction

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Downloading Update")
                    .font(.system(size: 13, weight: .semibold))

                if let expectedLength = download.expectedLength, expectedLength > 0 {
                    let progress = min(1, max(0, Double(download.progress) / Double(expectedLength)))
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progress)
                        Text(String(format: "%.0f%%", progress * 100))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    download.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
            }
        }
        .padding(16)
    }
}

private struct ExtractingView: View {
    let extracting: UpdateState.Extracting

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Preparing Update")
                .font(.system(size: 13, weight: .semibold))

            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: min(1, max(0, extracting.progress)), total: 1.0)
                Text(String(format: "%.0f%%", min(1, max(0, extracting.progress)) * 100))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
        .padding(16)
    }
}

private struct NotFoundView: View {
    let notFound: UpdateState.NotFound
    let dismiss: DismissAction

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("No Updates Found")
                    .font(.system(size: 13, weight: .semibold))

                Text("You're already running the latest version.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("OK") {
                    notFound.acknowledgement()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.small)
            }
        }
        .padding(16)
    }
}

private struct UpdateErrorView: View {
    let error: UpdateState.Error
    let dismiss: DismissAction

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .font(.system(size: 13))
                    Text("Update Failed")
                        .font(.system(size: 13, weight: .semibold))
                }

                Text(error.error.localizedDescription)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button("OK") {
                    error.dismiss()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)

                Spacer()

                Button("Retry") {
                    error.retry()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.small)
            }
        }
        .padding(16)
    }
}

/// The idle auto-restart line: off, waiting, or paused by active tabs.
private struct IdleRestartStatusLine: View {
    let status: IdleRestart.Status

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: status.isPaused ? "pause.circle" : "moon.zzz")
            Text(status.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11))
        .foregroundColor(status.isPaused ? .orange : .secondary)
        .help(status.text)
    }
}

/// A local build staged by `ghostty-rebuild`: offer, progress, or failure.
private struct StagedBuildView: View {
    @ObservedObject var model: UpdateViewModel
    let staged: StagedBuildState
    let dismiss: DismissAction

    private let labelWidth: CGFloat = 60

    private var title: String {
        switch staged {
        case .failed: return "Install Failed"
        case .installing: return "Installing Local Build"
        default: return "Local Build Ready"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if case .failed = staged {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                    }
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if staged.offer?.manifest.dirty == true {
                        Badge(text: "dirty", color: .orange)
                    }
                    if staged.offer?.age == .older {
                        Badge(text: "older", color: .orange)
                    }
                }

                if case .failed(_, let reason) = staged {
                    Text(reason)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let offer = staged.offer {
                    details(offer)
                }

                if case .ready = staged, let status = model.idleStatus {
                    IdleRestartStatusLine(status: status)
                }
            }

            buttons
        }
        .padding(16)
    }

    @ViewBuilder
    private func details(_ offer: StagedBuildOffer) -> some View {
        let manifest = offer.manifest
        VStack(alignment: .leading, spacing: 4) {
            if let summary = manifest.summary, !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 11))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 2)
            }
            row("Commit:") {
                Link(manifest.shortRevision, destination: StagedBuildView.commitLink(manifest))
                    .help(manifest.revision)
            }
            if let branch = manifest.branch, !branch.isEmpty {
                row("Branch:") { Text(branch) }
            }
            if let date = manifest.builtAtDate {
                row("Built:") {
                    Text(UpdateTimestamp.format(date))
                        .help(date.formatted(date: .abbreviated, time: .standard))
                }
            }
        }
        .textSelection(.enabled)
    }

    /// Changes since the running build when both are clean commits; the commit otherwise.
    static func commitLink(_ manifest: StagedBuildManifest) -> URL {
        let current = GhosttyPhilSource.currentCommit(infoDictionary: Bundle.main.infoDictionary)
        if !manifest.dirty, let current, current != manifest.revision {
            return GhosttyPhilSource.compareURL(from: current, to: manifest.revision)
        }
        return GhosttyPhilSource.commitURL(manifest.revision)
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .foregroundColor(.secondary)
                .frame(width: labelWidth, alignment: .trailing)
            content()
        }
        .font(.system(size: 11))
    }

    @ViewBuilder
    private var buttons: some View {
        let actions = model.stagedActions
        switch staged {
        case .installing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Installing…").font(.system(size: 11)).foregroundColor(.secondary)
                Spacer()
                Button("View Log") { actions?.viewLog() }
                    .controlSize(.small)
            }
        case .failed:
            HStack(spacing: 8) {
                Button("View Log") { actions?.viewLog() }
                    .controlSize(.small)
                Button("Later") {
                    dismiss()
                    actions?.dismiss()
                }
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Retry") {
                    dismiss()
                    actions?.install()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        default:
            HStack(spacing: 8) {
                Button("Later") {
                    dismiss()
                    actions?.dismiss()
                }
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
                .help("Hide this build until a newer one is staged")
                Spacer()
                Button("Restart Now") {
                    dismiss()
                    actions?.install()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(model.stagedOffer == nil)
            }
        }
    }

    private struct Badge: View {
        let text: String
        let color: Color

        var body: some View {
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .foregroundColor(color)
                .background(Capsule().fill(color.opacity(0.18)))
        }
    }
}

/// Finder-style relative timestamps: `now`, `5m ago`, `Today 3:10am`, `Yesterday 4:44pm`,
/// `Nov 27, 4:44pm`.
enum UpdateTimestamp {
    static func format(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds >= 0 && seconds < 60 { return "now" }
        if seconds >= 0 && seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.calendar = calendar
        time.timeZone = calendar.timeZone
        time.dateFormat = "h:mma"
        time.amSymbol = "am"
        time.pmSymbol = "pm"
        let clock = time.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(clock)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday \(clock)" }
        time.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "MMM d, h:mma" : "MMM d yyyy, h:mma"
        return time.string(from: date)
    }
}
