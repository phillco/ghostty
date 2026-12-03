import Testing
@testable import Ghostty

@MainActor
struct ScreenSnapshotCacheTests {
    @Test func busyRefreshPreservesLastSnapshotAndRetries() {
        var screen: String?
        let cache = CachedValue(duration: .zero, fallback: "") { screen }

        #expect(cache.get() == "")
        #expect(cache.getFresh() == nil)

        screen = "first"
        #expect(cache.getFresh() == "first")

        screen = nil
        #expect(cache.get() == "first")
        #expect(cache.getFresh() == nil)

        screen = "next"
        #expect(cache.get() == "next")
    }

    @Test func reusesSnapshotWithinFrame() {
        var screen = "first"
        let cache = CachedValue(duration: .seconds(60), fallback: "") { screen }

        #expect(cache.get() == "first")
        screen = "next"
        #expect(cache.getFresh() == "first")
    }

    @Test func releasesSnapshotAfterRetentionPeriod() async throws {
        final class Snapshot {}
        var screen: Snapshot? = Snapshot()
        weak var retained = screen
        let fallback = Snapshot()
        let cache = CachedValue(duration: .zero, retention: .milliseconds(10), fallback: fallback) { screen }

        #expect(cache.get() === screen)
        screen = nil
        #expect(retained != nil)

        let deadline = ContinuousClock.now + .seconds(2)
        while retained != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(retained == nil)
        #expect(cache.get() === fallback)
    }
}
