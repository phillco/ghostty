import Foundation
import Testing
@testable import Ghostty

struct WindowSnapshotTests {
    @MainActor
    @Test func preservesPreQuitSnapshotAndRotatesHistory() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshot = directory.appendingPathComponent("window-snapshot.json")
        let start = Date(timeIntervalSince1970: 1_750_000_000)

        for i in 0..<13 {
            let data = Data("\(i)".utf8)
            try data.write(to: snapshot)
            try WindowSnapshot.archive(data, beside: snapshot, at: start.addingTimeInterval(Double(i)))
        }
        try Data("post-launch".utf8).write(to: snapshot)

        let history = directory.appendingPathComponent("window-snapshots")
        let archives = try FileManager.default.contentsOfDirectory(at: history, includingPropertiesForKeys: nil)
        let contents = try archives.map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(archives.count == 10)
        #expect(Set(contents) == Set((3..<13).map(String.init)))
    }

    @MainActor
    @Test func lockedHistoryFileDoesNotFailAnArchive() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = directory.appendingPathComponent("window-snapshots")
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
        var locked = history.appendingPathComponent("window-snapshot-2000-01-01.json")
        try Data("locked".utf8).write(to: locked)
        var values = URLResourceValues()
        values.isUserImmutable = true
        try locked.setResourceValues(values)
        defer {
            values.isUserImmutable = false
            try? locked.setResourceValues(values)
        }
        let snapshot = directory.appendingPathComponent("window-snapshot.json")
        let start = Date(timeIntervalSince1970: 1_750_000_000)

        for i in 0..<12 {
            try WindowSnapshot.archive(Data("\(i)".utf8), beside: snapshot, at: start.addingTimeInterval(Double(i)))
        }

        let archives = try FileManager.default.contentsOfDirectory(at: history, includingPropertiesForKeys: nil)
        let contents = try archives.map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(archives.count == 11)
        #expect(Set(contents) == Set((2..<12).map(String.init) + ["locked"]))
    }

    @Test func rejectsClosedStaleAndDuplicateAppKitTabs() {
        let closed = UUID().uuidString
        let open = UUID().uuidString
        let split = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory
        var policy = WindowRestorePolicy(
            allowedTabs: [[open, split]], closedSurfaces: [closed],
            pinnedSurfaces: nil, resumeDirectory: directory)

        #expect(policy.allowsTab([closed], fromAppKit: true) == false)
        #expect(policy.allowsTab([closed], fromAppKit: false) == false)
        #expect(policy.allowsTab([open], fromAppKit: true) == false)
        #expect(policy.allowsTab([open, split, closed], fromAppKit: true) == false)
        #expect(policy.allowsTab([open, split], fromAppKit: true) == true)
        policy.didRestoreAppKitTab([open, split])
        #expect(policy.allowsTab([open, split], fromAppKit: true) == false)

        // Periodic snapshots can predate an open tab, but their explicit closes still apply.
        var periodic = WindowRestorePolicy(
            allowedTabs: nil, closedSurfaces: [closed], pinnedSurfaces: nil, resumeDirectory: directory)
        #expect(periodic.allowsTab([open], fromAppKit: true) == true)
        #expect(periodic.allowsTab([closed], fromAppKit: true) == false)

        var empty = WindowRestorePolicy(
            allowedTabs: [], closedSurfaces: [], pinnedSurfaces: nil, resumeDirectory: directory)
        #expect(empty.allowsTab([open], fromAppKit: true) == false)
    }

    @Test func resumableOnlyKeepsPinnedTabsAndWholeMixedSplits() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let agent = UUID().uuidString
        let shell = UUID().uuidString
        let pinned = UUID().uuidString
        let empty = UUID().uuidString
        let malformed = UUID().uuidString
        try Data("/tmp\tresume-agent\n".utf8).write(to: directory.appendingPathComponent(agent))
        try Data().write(to: directory.appendingPathComponent(empty))
        try Data("/tmp\t\nresume-agent\n".utf8).write(to: directory.appendingPathComponent(malformed))
        var policy = WindowRestorePolicy(
            allowedTabs: [[agent, shell], [pinned], [shell], [empty], [malformed]], closedSurfaces: [],
            pinnedSurfaces: [pinned], resumeDirectory: directory)

        for fromAppKit in [true, false] {
            #expect(policy.allowsTab([agent, shell], fromAppKit: fromAppKit) == true)
            #expect(policy.allowsTab([pinned], fromAppKit: fromAppKit) == true)
            #expect(policy.allowsTab([shell], fromAppKit: fromAppKit) == false)
            #expect(policy.allowsTab([empty], fromAppKit: fromAppKit) == false)
            #expect(policy.allowsTab([malformed], fromAppKit: fromAppKit) == false)
        }
        #expect(policy.skippedUnmarkedTab)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }
}
