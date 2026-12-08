import Testing
import Foundation
import Sparkle
@testable import Ghostty

struct UpdateControllerTests {
    private static let feed: [String: Any] = ["SUFeedURL": "https://apps.phillip.io/ghostty-phil/appcast.xml"]

    @Test func testPublishedBuildIsSupported() {
        #expect(UpdateController.isSupported(bundleIdentifier: "io.phillip.ghostty-phil", infoDictionary: Self.feed))
    }

    /// Local ghostty-rebuild builds share the bundle ID but carry no feed.
    @Test func testLocalBuildWithoutFeedIsUnsupported() {
        #expect(!UpdateController.isSupported(bundleIdentifier: "io.phillip.ghostty-phil", infoDictionary: [:]))
        #expect(!UpdateController.isSupported(bundleIdentifier: "io.phillip.ghostty-phil", infoDictionary: nil))
        #expect(!UpdateController.isSupported(
            bundleIdentifier: "io.phillip.ghostty-phil", infoDictionary: ["SUFeedURL": "  "]))
    }

    @Test(arguments: [
        "io.phillip.ghostty-phil.debug",
        "io.phillip.ghostty-phil.link-test.debug",
        "com.mitchellh.ghostty",
    ])
    func testOtherBundlesNeverUpdate(_ bundleID: String) {
        #expect(!UpdateController.isSupported(bundleIdentifier: bundleID, infoDictionary: Self.feed))
    }

    @Test func testNilBundleIsUnsupported() {
        #expect(!UpdateController.isSupported(bundleIdentifier: nil, infoDictionary: Self.feed))
    }

    @Test func testFeedURLIsTrimmed() {
        #expect(UpdateController.feedURLString(infoDictionary: ["SUFeedURL": " https://x/appcast.xml\n"])
            == "https://x/appcast.xml")
    }

    /// The test host is a Debug build: Sparkle must stay inert there.
    @Test func testTestHostIsUnsupported() {
        #expect(!UpdateController.isSupported)
    }
}

@MainActor
struct UpdateDriverTests {
    @Test func testLostWindowKeepsStagedInstall() {
        let driver = UpdateDriver(viewModel: .init(), hostBundle: .main)
        driver.viewModel.sparkleState = .installing(.init(appcastItem: .empty(), retryTerminatingApplication: {}))
        driver.resetForLostUnobtrusiveTarget()
        if case .installing(let installing) = driver.viewModel.sparkleState {
            #expect(installing.appcastItem != nil)
        } else {
            Issue.record("Staged install was dropped")
        }
        #expect(driver.viewModel.sparkleState.isHidden == false)
    }

    @Test func testLostWindowCancelsTransientStates() {
        var cancelled = false
        let driver = UpdateDriver(viewModel: .init(), hostBundle: .main)
        driver.viewModel.sparkleState = .checking(.init(cancel: { cancelled = true }))
        driver.resetForLostUnobtrusiveTarget()
        #expect(cancelled)
        #expect(driver.viewModel.sparkleState == .idle)
    }
}
