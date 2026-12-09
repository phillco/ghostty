import Cocoa
import Sparkle

/// Simulates various update scenarios for testing the update UI.
///
/// The expected usage is by overriding the `checkForUpdates` function in AppDelegate and
/// calling one of these instead. This will allow us to test the update flows without having to use
/// real updates.
enum UpdateSimulator {
    /// Complete successful update flow: checking → available → download → extract → ready → install → idle
    case happyPath

    /// No updates available: checking (2s) → "No Updates Available" (3s) → idle
    case notFound

    /// Error during check: checking (2s) → error with retry callback
    case error

    /// Slower download for testing progress UI: checking → available → download (20 steps, ~10s) → extract → install
    case slowDownload

    /// Initial permission request flow: shows permission dialog → proceeds with happy path if accepted
    case permissionRequest

    /// User cancels during download: checking → available → download (5 steps) → cancels → idle
    case cancelDuringDownload

    /// User cancels while checking: checking (1s) → cancels → idle
    case cancelDuringChecking

    /// Shows the installing state with restart button: installing (stays until dismissed)
    case installing

    /// Simulates auto-update flow: goes directly to installing state without showing intermediate UI
    case autoUpdate

    /// A downloaded OTA update with the idle auto-restart paused by active tabs.
    case autoUpdatePaused

    /// A clean, newer staged local build waiting for a 10m idle restart.
    case staged

    /// A staged build whose idle restart is paused by active non-`ag` tabs.
    case stagedPaused

    /// A dirty, older staged build: click-only, never idle-installed.
    case stagedDirty

    /// A staged install that failed (View Log / Retry).
    case stagedFailed

    init?(name: String) {
        let all: [Self] = [
            .happyPath, .notFound, .error, .slowDownload, .permissionRequest,
            .cancelDuringDownload, .cancelDuringChecking, .installing, .autoUpdate,
            .autoUpdatePaused, .staged, .stagedPaused, .stagedDirty, .stagedFailed,
        ]
        guard let match = all.first(where: { "\($0)" == name }) else { return nil }
        self = match
    }

    func simulate(with viewModel: UpdateViewModel) {
        switch self {
        case .happyPath:
            simulateHappyPath(viewModel)
        case .notFound:
            simulateNotFound(viewModel)
        case .error:
            simulateError(viewModel)
        case .slowDownload:
            simulateSlowDownload(viewModel)
        case .permissionRequest:
            simulatePermissionRequest(viewModel)
        case .cancelDuringDownload:
            simulateCancelDuringDownload(viewModel)
        case .cancelDuringChecking:
            simulateCancelDuringChecking(viewModel)
        case .installing:
            simulateInstalling(viewModel)
        case .autoUpdate:
            simulateAutoUpdate(viewModel)
        case .autoUpdatePaused:
            viewModel.simulatedIdleStatus = .paused(blockers: [.init("ssh"), .init("SpeechLab Rework (dialog open)", isAg: true)])
            viewModel.idleStatus = viewModel.simulatedIdleStatus
            simulateAutoUpdate(viewModel)
        case .staged:
            simulateStaged(viewModel, offer: Self.stagedOffer(dirty: false), status: .waiting(minutes: 10))
        case .stagedPaused:
            simulateStaged(viewModel, offer: Self.stagedOffer(dirty: false),
                           status: .paused(blockers: [.init("ssh"), .init("npm")]))
        case .stagedDirty:
            simulateStaged(viewModel, offer: Self.stagedOffer(dirty: true), status: .ineligible("dirty build"))
        case .stagedFailed:
            let offer = Self.stagedOffer(dirty: false)
            simulateStaged(viewModel, offer: offer, status: .waiting(minutes: 10))
            viewModel.stagedState = .failed(offer, reason: "Signature check failed (exit 1)")
        }
    }

    private static func stagedOffer(dirty: Bool) -> StagedBuildOffer {
        let builtAt = Date().addingTimeInterval(dirty ? -26 * 3600 : -12 * 60)
        let iso = ISO8601DateFormatter()
        let manifest = StagedBuildManifest(
            artifactID: "4f1c2a9e0b7d4c3a8e6f5d2c1b0a9f8e", revision: "5acc26b72eedf4c0c5baa11ce648cb0f114a93a7",
            dirty: dirty, branch: "main", source: nil, builtAt: iso.string(from: builtAt),
            buildHost: "studio", swift: "release",
            summary: "macos: relabel native tabs after a mouse drag reorder")
        let running = RunningBuildIdentity(builtAt: Date().addingTimeInterval(dirty ? -3600 : -86400))
        return StagedBuildOffer(
            manifest: manifest, age: StagedBuildRules.age(manifest, running: running),
            idleIneligibility: StagedBuildRules.idleIneligibility(manifest, running: running, failed: []))
    }

    private func simulateStaged(_ viewModel: UpdateViewModel, offer: StagedBuildOffer, status: IdleRestart.Status) {
        viewModel.simulatedIdleStatus = status
        viewModel.idleStatus = status
        viewModel.stagedState = .ready(offer, dismissed: false)
        viewModel.stagedActions = StagedBuildActions(
            install: { viewModel.stagedState = .installing(offer, idle: false) },
            dismiss: { viewModel.stagedState = .ready(offer, dismissed: true) },
            viewLog: {})
    }

    private func simulateHappyPath(_ viewModel: UpdateViewModel) {
        viewModel.sparkleState = .checking(.init(cancel: {
            viewModel.sparkleState = .idle
        }))

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            viewModel.sparkleState = .updateAvailable(.init(
                appcastItem: SUAppcastItem.empty(),
                reply: { choice in
                    if choice == .install {
                        simulateDownload(viewModel)
                    } else {
                        viewModel.sparkleState = .idle
                    }
                }
            ))
        }
    }

    private func simulateNotFound(_ viewModel: UpdateViewModel) {
        viewModel.sparkleState = .checking(.init(cancel: {
            viewModel.sparkleState = .idle
        }))

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            viewModel.sparkleState = .notFound(.init(acknowledgement: {
                // Acknowledgement called when dismissed
            }))

            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                viewModel.sparkleState = .idle
            }
        }
    }

    private func simulateError(_ viewModel: UpdateViewModel) {
        viewModel.sparkleState = .checking(.init(cancel: {
            viewModel.sparkleState = .idle
        }))

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            viewModel.sparkleState = .error(.init(
                error: NSError(domain: "UpdateError", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Failed to check for updates"
                ]),
                retry: {
                    simulateHappyPath(viewModel)
                },
                dismiss: {
                    viewModel.sparkleState = .idle
                }
            ))
        }
    }

    private func simulateSlowDownload(_ viewModel: UpdateViewModel) {
        viewModel.sparkleState = .checking(.init(cancel: {
            viewModel.sparkleState = .idle
        }))

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            viewModel.sparkleState = .updateAvailable(.init(
                appcastItem: SUAppcastItem.empty(),
                reply: { choice in
                    if choice == .install {
                        simulateSlowDownloadProgress(viewModel)
                    } else {
                        viewModel.sparkleState = .idle
                    }
                }
            ))
        }
    }

    private func simulateSlowDownloadProgress(_ viewModel: UpdateViewModel) {
        let download = UpdateState.Downloading(
            cancel: {
                viewModel.sparkleState = .idle
            },
            expectedLength: nil,
            progress: 0
        )
        viewModel.sparkleState = .downloading(download)

        for i in 1...20 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.5) {
                let updatedDownload = UpdateState.Downloading(
                    cancel: download.cancel,
                    expectedLength: 2000,
                    progress: UInt64(i * 100)
                )
                viewModel.sparkleState = .downloading(updatedDownload)

                if i == 20 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        simulateExtract(viewModel)
                    }
                }
            }
        }
    }

    private func simulatePermissionRequest(_ viewModel: UpdateViewModel) {
        let request = SPUUpdatePermissionRequest(systemProfile: [])
        viewModel.sparkleState = .permissionRequest(.init(
            request: request,
            reply: { response in
                if response.automaticUpdateChecks {
                    simulateHappyPath(viewModel)
                } else {
                    viewModel.sparkleState = .idle
                }
            }
        ))
    }

    private func simulateCancelDuringDownload(_ viewModel: UpdateViewModel) {
        viewModel.sparkleState = .checking(.init(cancel: {
            viewModel.sparkleState = .idle
        }))

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            viewModel.sparkleState = .updateAvailable(.init(
                appcastItem: SUAppcastItem.empty(),
                reply: { choice in
                    if choice == .install {
                        simulateDownloadThenCancel(viewModel)
                    } else {
                        viewModel.sparkleState = .idle
                    }
                }
            ))
        }
    }

    private func simulateDownloadThenCancel(_ viewModel: UpdateViewModel) {
        let download = UpdateState.Downloading(
            cancel: {
                viewModel.sparkleState = .idle
            },
            expectedLength: nil,
            progress: 0
        )
        viewModel.sparkleState = .downloading(download)

        for i in 1...5 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.3) {
                let updatedDownload = UpdateState.Downloading(
                    cancel: download.cancel,
                    expectedLength: 1000,
                    progress: UInt64(i * 100)
                )
                viewModel.sparkleState = .downloading(updatedDownload)

                if i == 5 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        viewModel.sparkleState = .idle
                    }
                }
            }
        }
    }

    private func simulateCancelDuringChecking(_ viewModel: UpdateViewModel) {
        viewModel.sparkleState = .checking(.init(cancel: {
            viewModel.sparkleState = .idle
        }))

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            viewModel.sparkleState = .idle
        }
    }

    private func simulateDownload(_ viewModel: UpdateViewModel) {
        let download = UpdateState.Downloading(
            cancel: {
                viewModel.sparkleState = .idle
            },
            expectedLength: nil,
            progress: 0
        )
        viewModel.sparkleState = .downloading(download)

        for i in 1...10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.3) {
                let updatedDownload = UpdateState.Downloading(
                    cancel: download.cancel,
                    expectedLength: 1000,
                    progress: UInt64(i * 100)
                )
                viewModel.sparkleState = .downloading(updatedDownload)

                if i == 10 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        simulateExtract(viewModel)
                    }
                }
            }
        }
    }

    private func simulateExtract(_ viewModel: UpdateViewModel) {
        viewModel.sparkleState = .extracting(.init(progress: 0.0))

        for j in 1...5 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(j) * 0.3) {
                viewModel.sparkleState = .extracting(.init(progress: Double(j) / 5.0))

                if j == 5 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        simulateInstalling(viewModel)
                    }
                }
            }
        }
    }

    private func simulateInstalling(_ viewModel: UpdateViewModel, appcastItem: SUAppcastItem? = nil) {
        viewModel.sparkleState = .installing(.init(
            appcastItem: appcastItem,
            retryTerminatingApplication: {
                print("Restart button clicked in simulator - resetting to idle")
                viewModel.sparkleState = .idle
            },
        ))
    }

    private func simulateAutoUpdate(_ viewModel: UpdateViewModel) {
        let item = SUAppcastItem.empty()
        item.setValue("1.4.1-dev", forKey: "_displayVersionString")
        item.setValue("20261206183000", forKey: "_versionString")
        // Like Sparkle's immediate-install block: quit through the normal
        // terminate path (no relaunch, since nothing was really staged).
        viewModel.sparkleState = .installing(.init(
            appcastItem: item,
            retryTerminatingApplication: { NSApp.terminate(nil) }))
    }
}
