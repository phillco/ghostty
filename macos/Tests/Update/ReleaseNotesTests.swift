import Testing
import Foundation
@testable import Ghostty

struct ReleaseNotesTests {
    /// Test tagged release (semantic version)
    @Test func testTaggedRelease() async throws {
        let notes = UpdateState.ReleaseNotes(
            displayVersionString: "1.2.3",
            currentCommit: nil
        )

        #expect(notes != nil)
        if case .tagged(let url) = notes {
            #expect(url.absoluteString == "https://ghostty.org/docs/install/release-notes/1-2-3")
            #expect(notes?.label == "View Release Notes")
        } else {
            Issue.record("Expected tagged case")
        }
    }

    /// Test tip release comparison with current commit
    @Test func testTipReleaseComparison() async throws {
        let notes = UpdateState.ReleaseNotes(
            displayVersionString: "tip-abc1234",
            currentCommit: "def5678"
        )

        #expect(notes != nil)
        if case .compareTip(let url) = notes {
            #expect(url.absoluteString == "https://github.com/phillco/ghostty/compare/def5678...abc1234")
            #expect(notes?.label == "Changes Since This Tip Release")
        } else {
            Issue.record("Expected compareTip case")
        }
    }

    /// Test tip release without current commit
    @Test func testTipReleaseWithoutCurrentCommit() async throws {
        let notes = UpdateState.ReleaseNotes(
            displayVersionString: "tip-abc1234",
            currentCommit: nil
        )

        #expect(notes != nil)
        if case .commit(let url) = notes {
            #expect(url.absoluteString == "https://github.com/phillco/ghostty/commit/abc1234")
            #expect(notes?.label == "View GitHub Commit")
        } else {
            Issue.record("Expected commit case")
        }
    }

    /// Test tip release with empty current commit
    @Test func testTipReleaseWithEmptyCurrentCommit() async throws {
        let notes = UpdateState.ReleaseNotes(
            displayVersionString: "tip-abc1234",
            currentCommit: ""
        )

        #expect(notes != nil)
        if case .commit(let url) = notes {
            #expect(url.absoluteString == "https://github.com/phillco/ghostty/commit/abc1234")
        } else {
            Issue.record("Expected commit case")
        }
    }

    /// Test version with full 40-character hash
    @Test func testFullGitHash() async throws {
        let notes = UpdateState.ReleaseNotes(
            displayVersionString: "tip-1234567890abcdef1234567890abcdef12345678",
            currentCommit: nil
        )

        #expect(notes != nil)
        if case .commit(let url) = notes {
            #expect(url.absoluteString == "https://github.com/phillco/ghostty/commit/1234567890abcdef1234567890abcdef12345678")
        } else {
            Issue.record("Expected commit case")
        }
    }

    /// Test version with no recognizable pattern
    @Test func testInvalidVersion() async throws {
        let notes = UpdateState.ReleaseNotes(
            displayVersionString: "unknown-version",
            currentCommit: nil
        )

        #expect(notes == nil)
    }

    /// Test semantic version with prerelease suffix should not match
    @Test func testSemanticVersionWithSuffix() async throws {
        let notes = UpdateState.ReleaseNotes(
            displayVersionString: "1.2.3-beta",
            currentCommit: nil
        )

        // Should not match semantic version pattern, falls back to hash detection
        #expect(notes == nil)
    }

    /// Test semantic version with 4 components should not match
    @Test func testSemanticVersionFourComponents() async throws {
        let notes = UpdateState.ReleaseNotes(
            displayVersionString: "1.2.3.4",
            currentCommit: nil
        )

        // Should not match pattern
        #expect(notes == nil)
    }

    /// Test version string with git hash embedded
    @Test func testVersionWithEmbeddedHash() async throws {
        let notes = UpdateState.ReleaseNotes(
            displayVersionString: "v2024.01.15-abc1234",
            currentCommit: "def5678"
        )

        #expect(notes != nil)
        if case .compareTip(let url) = notes {
            #expect(url.absoluteString == "https://github.com/phillco/ghostty/compare/def5678...abc1234")
        } else {
            Issue.record("Expected compareTip case")
        }
    }

    // MARK: - Fork builds

    /// Fork dev versions aren't upstream tags and carry no hash: no link.
    @Test func testForkDevVersionHasNoLink() {
        #expect(UpdateState.ReleaseNotes(displayVersionString: "1.4.1-dev", currentCommit: "abc1234") == nil)
    }

    /// Timestamp build numbers are all digits; they must not pass as commit hashes.
    @Test func testTimestampIsNotAHash() {
        #expect(UpdateState.ReleaseNotes(displayVersionString: "20261206183000", currentCommit: nil) == nil)
        #expect(UpdateState.ReleaseNotes(displayVersionString: "1.4.1-dev+20261206183000", currentCommit: nil) == nil)
    }

    /// A non-hash current commit (e.g. a stamped build number) never builds a compare link.
    @Test func testCompareRequiresHashCurrentCommit() {
        let notes = UpdateState.ReleaseNotes(displayVersionString: "tip-abc1234", currentCommit: "20261206183000")
        if case .commit(let url) = notes {
            #expect(url.absoluteString == "https://github.com/phillco/ghostty/commit/abc1234")
        } else {
            Issue.record("Expected commit case")
        }
    }

    /// Comparing a commit with itself is meaningless; link the commit.
    @Test func testSameCommitLinksCommit() {
        let notes = UpdateState.ReleaseNotes(displayVersionString: "tip-abc1234", currentCommit: "abc1234")
        if case .commit = notes {} else { Issue.record("Expected commit case") }
    }

    @Test func testGitHashExtraction() {
        #expect(GhosttyPhilSource.gitHash(in: "1.4.1-dev") == nil)
        #expect(GhosttyPhilSource.gitHash(in: "20261206183000") == nil)
        #expect(GhosttyPhilSource.gitHash(in: "20261206183000 abc1234") == "abc1234")
        #expect(GhosttyPhilSource.gitHash(in: "xabc1234") == nil)
        #expect(GhosttyPhilSource.gitHash(in: "9617255b76f3") == "9617255b76f3")
    }

    @Test func testCurrentCommitPrefersReleaseStamp() {
        #expect(GhosttyPhilSource.currentCommit(infoDictionary: [
            "GhosttyCommit": "abc1234",
            "GhosttyPhilSourceRevision": "def5678",
        ]) == "abc1234")
    }

    @Test func testCurrentCommitFallsBackToCleanRebuildRevision() {
        #expect(GhosttyPhilSource.currentCommit(infoDictionary: [
            "GhosttyCommit": "",
            "GhosttyPhilSourceRevision": "def5678",
            "GhosttyPhilSourceDirty": false,
        ]) == "def5678")
        #expect(GhosttyPhilSource.currentCommit(infoDictionary: [
            "GhosttyCommit": "",
            "GhosttyPhilSourceRevision": "def5678",
            "GhosttyPhilSourceDirty": true,
        ]) == nil)
        #expect(GhosttyPhilSource.currentCommit(infoDictionary: ["GhosttyCommit": ""]) == nil)
        #expect(GhosttyPhilSource.currentCommit(infoDictionary: nil) == nil)
    }

    @Test func testCommitURLsPointAtFork() {
        #expect(GhosttyPhilSource.commitURL("abc1234").absoluteString == "https://github.com/phillco/ghostty/commit/abc1234")
        #expect(GhosttyPhilSource.compareURL(from: "abc1234", to: "def5678").absoluteString
            == "https://github.com/phillco/ghostty/compare/abc1234...def5678")
    }

    // MARK: - Version display

    @Test func testVersionDisplayForkBuild() {
        let display = UpdateVersionDisplay(displayVersion: "1.4.1-dev", build: "20261206183000")
        #expect(display.version == "1.4.1-dev")
        #expect(display.build == "2026-12-06 18:30")
    }

    @Test func testVersionDisplayCollapsesDuplicates() {
        #expect(UpdateVersionDisplay(displayVersion: "1.2.3", build: "1.2.3").build == nil)
        #expect(UpdateVersionDisplay(displayVersion: "1.2.3", build: "").build == nil)
        let buildOnly = UpdateVersionDisplay(displayVersion: "", build: "12345")
        #expect(buildOnly.version == "12345")
        #expect(buildOnly.build == nil)
    }

    @Test func testVersionDisplayKeepsUnknownBuilds() {
        #expect(UpdateVersionDisplay(displayVersion: "1.4.1-dev", build: "4242").build == "4242")
    }
}
