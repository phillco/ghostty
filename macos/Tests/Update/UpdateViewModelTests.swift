import Testing
import AppKit
import Foundation
import SwiftUI
import Sparkle
@testable import Ghostty

struct UpdateViewModelTests {
    // MARK: - Text Formatting Tests

    @Test func testIdleText() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .idle
        #expect(viewModel.text == "")
    }

    @Test func testPermissionRequestText() {
        let viewModel = UpdateViewModel()
        let request = SPUUpdatePermissionRequest(systemProfile: [])
        viewModel.sparkleState = .permissionRequest(.init(request: request, reply: { _ in }))
        #expect(viewModel.text == "Enable Automatic Updates?")
    }

    @Test func testCheckingText() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .checking(.init(cancel: {}))
        #expect(viewModel.text == "Checking for Updates…")
    }

    @Test func testDownloadingTextWithKnownLength() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .downloading(.init(cancel: {}, expectedLength: 1000, progress: 500))
        #expect(viewModel.text == "Downloading: 50%")
    }

    @Test func testDownloadingTextWithUnknownLength() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .downloading(.init(cancel: {}, expectedLength: nil, progress: 500))
        #expect(viewModel.text == "Downloading…")
    }

    @Test func testDownloadingTextWithZeroExpectedLength() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .downloading(.init(cancel: {}, expectedLength: 0, progress: 500))
        #expect(viewModel.text == "Downloading…")
    }

    @Test func testExtractingText() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .extracting(.init(progress: 0.75))
        #expect(viewModel.text == "Preparing: 75%")
    }

    @Test func testInstallingText() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .installing(.init(retryTerminatingApplication: {}))
        #expect(viewModel.text == "Installing…")
        viewModel.sparkleState = .installing(.init(appcastItem: .empty(), retryTerminatingApplication: {}))
        #expect(viewModel.text == "Restart to Update")
    }

    @Test func testNotFoundText() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .notFound(.init(acknowledgement: {}))
        #expect(viewModel.text == "No Updates Available")
    }

    @Test func testErrorText() {
        let viewModel = UpdateViewModel()
        let error = NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Network error"])
        viewModel.sparkleState = .error(.init(error: error, retry: {}, dismiss: {}))
        #expect(viewModel.text == "Network error")
    }

    // MARK: - Max Width Text Tests

    @Test func testMaxWidthTextForDownloading() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .downloading(.init(cancel: {}, expectedLength: 1000, progress: 50))
        #expect(viewModel.maxWidthText == "Downloading: 100%")
    }

    @Test func testMaxWidthTextForExtracting() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .extracting(.init(progress: 0.5))
        #expect(viewModel.maxWidthText == "Preparing: 100%")
    }

    @Test func testMaxWidthTextForNonProgressState() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .checking(.init(cancel: {}))
        #expect(viewModel.maxWidthText == viewModel.text)
    }

    // MARK: - Pill Color Tests

    private func expectVivid(_ viewModel: UpdateViewModel, _ fill: Color) {
        #expect(viewModel.backgroundColor == fill)
        #expect(viewModel.foregroundColor == .white)
        #expect(viewModel.iconColor == .white)
    }

    @Test func testSparkleReadyToInstallIsTeal() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .installing(.init(appcastItem: .empty(), retryTerminatingApplication: {}))
        expectVivid(viewModel, UpdateViewModel.otaColor)
        #expect(viewModel.offerIdentity != nil)
    }

    @Test func testSparkleUpdateAvailableIsTeal() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .updateAvailable(.init(appcastItem: .empty(), reply: { _ in }))
        expectVivid(viewModel, UpdateViewModel.otaColor)
    }

    @Test func testSparkleDownloadingIsTeal() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .downloading(.init(cancel: {}, expectedLength: 1000, progress: 50))
        expectVivid(viewModel, UpdateViewModel.otaColor)
        #expect(viewModel.offerIdentity == nil)
    }

    @Test func testSparkleErrorIsRed() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .error(.init(
            error: NSError(domain: "Test", code: 1), retry: {}, dismiss: {}))
        expectVivid(viewModel, UpdateViewModel.errorColor)
    }

    @Test func testStagedReadyIsBlue() {
        let viewModel = UpdateViewModel()
        viewModel.stagedState = .ready(IdleRestartTests.offer, dismissed: false)
        expectVivid(viewModel, UpdateViewModel.stagedColor)
        #expect(viewModel.offerIdentity == "staged:\(IdleRestartTests.offer.key)")
    }

    @Test func testStagedInstallingIsBlue() {
        let viewModel = UpdateViewModel()
        viewModel.stagedState = .installing(IdleRestartTests.offer, idle: false)
        expectVivid(viewModel, UpdateViewModel.stagedColor)
    }

    @Test func testStagedFailedIsRed() {
        let viewModel = UpdateViewModel()
        viewModel.stagedState = .failed(IdleRestartTests.offer, reason: "boom")
        expectVivid(viewModel, UpdateViewModel.errorColor)
    }

    /// WCAG 2.x contrast of white text on `fill`, from its sRGB components.
    private func contrastAgainstWhite(_ fill: Color) throws -> Double {
        let srgb = try #require(NSColor(fill).usingColorSpace(.sRGB))
        func linear(_ c: CGFloat) -> Double {
            let c = Double(c)
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(srgb.redComponent)
            + 0.7152 * linear(srgb.greenComponent)
            + 0.0722 * linear(srgb.blueComponent)
        return 1.05 / (luminance + 0.05)
    }

    @Test(arguments: [
        ("ota", UpdateViewModel.otaColor),
        ("staged", UpdateViewModel.stagedColor),
        ("error", UpdateViewModel.errorColor),
    ])
    func testVividFillsMeetWCAGAAAgainstWhite(name: String, fill: Color) throws {
        let ratio = try contrastAgainstWhite(fill)
        #expect(ratio >= 4.5, "\(name) fill is only \(ratio):1 against white")
    }

    @Test func testCheckingStaysNeutral() {
        let viewModel = UpdateViewModel()
        viewModel.sparkleState = .checking(.init(cancel: {}))
        #expect(viewModel.backgroundColor == Color(nsColor: .controlBackgroundColor))
        #expect(viewModel.foregroundColor == .primary)
        #expect(viewModel.offerIdentity == nil)
    }
}
