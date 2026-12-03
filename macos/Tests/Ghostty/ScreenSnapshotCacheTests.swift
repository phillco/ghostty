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
}
