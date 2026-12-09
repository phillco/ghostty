import AppKit
import Combine
import Foundation
import SwiftUI
import Testing
@testable import Ghostty

struct VerticalTabsModelTests {
    /// Distinct objects give us stable `ObjectIdentifier`s for fake tabs.
    private final class Token {}
    private let tokens = (0..<12).map { _ in Token() }

    private func tab(
        _ index: Int,
        title: String = "",
        folder: String? = nil,
        selected: Bool = false,
        surfaces: [String]? = nil
    ) -> VerticalTabs.Tab {
        VerticalTabs.Tab(
            id: ObjectIdentifier(tokens[index]),
            surfaceIDs: surfaces ?? ["s\(index)"],
            title: title.isEmpty ? "tab \(index)" : title,
            folder: folder,
            isSelected: selected
        )
    }

    private func ids(_ tabs: [VerticalTabs.Tab]) -> [ObjectIdentifier] { tabs.map(\.id) }
    private func id(_ index: Int) -> ObjectIdentifier { ObjectIdentifier(tokens[index]) }

    // MARK: Title parsing

    @Test(arguments: [
        ("✦ Reviewing Claude Audio Detection Proposal", "Reviewing Claude Audio Detection Proposal", VerticalTabs.Platform.agy),
        ("✳ Fix the build", "Fix the build", .claude),
        ("⠋ ✳ Fix the build", "Fix the build", .claude),
        ("⠹⠸ ✦ Working", "Working", .agy),
        ("\u{2800}plain", "plain", .terminal),
        ("🔔 ✳ Needs input", "Needs input", .claude),
        ("vim README.md", "vim README.md", .terminal),
        ("  ✳  spaced  ", "spaced", .claude),
        ("a ✳ in the middle", "a ✳ in the middle", .terminal),
        ("✧ Text Read", "Text Read", .agy),
        ("◐ Clarc-observer", "Clarc-observer", nil),
        ("◓ moon frame", "moon frame", nil),
        ("🔔 ◑ ambiguous", "ambiguous", nil),
        ("⠋ ◒ Busy Claude", "Busy Claude", .claude),
        ("◥ tri frame", "tri frame", .agy),
        ("◉ halo idle", "halo idle", .agy),
        ("⠂ Busy Claude", "Busy Claude", .claude),
        ("⠐⠂ Busy Claude", "Busy Claude", .claude),
        ("🔔 ⠋ Busy Claude", "Busy Claude", .claude),
        ("⠋ 🔔 ✧ Busy agy", "Busy agy", .agy),
        ("🔔 ◜ Needs input", "Needs input", .agy),
    ])
    func parsesTitles(raw: String, text: String, platform: VerticalTabs.Platform?) {
        let parsed = VerticalTabs.parseTitle(raw)
        #expect(parsed.text == text)
        #expect(parsed.platform == platform)
    }

    @Test func everyAgyGlyphIsAgy() {
        for glyph in VerticalTabs.agyGlyphs {
            #expect(VerticalTabs.parseTitle("\(glyph) t") == .init(text: "t", platform: .agy))
        }
        #expect(VerticalTabs.agyGlyphs.count == 22)
        #expect(VerticalTabs.agyGlyphs.isDisjoint(with: VerticalTabs.ambiguousSpinnerGlyphs))
    }

    @Test func ambiguousSpinnerKeepsLastPlatform() {
        func resolve(_ titles: [String]) -> [VerticalTabs.Platform] {
            var last: VerticalTabs.Platform?
            return titles.map { title in
                let resolved = VerticalTabs.resolvePlatform(VerticalTabs.parseTitle(title).platform, last: last)
                last = resolved.last
                return resolved.shown
            }
        }
        #expect(resolve(["✦ idle", "◐ busy", "◓ busy", "✦ idle"]) == [.agy, .agy, .agy, .agy])
        #expect(resolve(["✳ idle", "◐ busy", "⠋ busy", "◑ busy"]) == [.claude, .claude, .claude, .claude])
        // No history defaults to Claude; a plain title forgets the agent.
        #expect(resolve(["◐ busy"]) == [.claude])
        #expect(resolve(["✦ idle", "zsh", "◐ busy"]) == [.agy, .terminal, .claude])
    }

    @Test func pillText() {
        #expect(VerticalTabs.pillText("ghostty") == "ghostty")
        #expect(VerticalTabs.pillText("Clarc-observer") == "Clarc-obser…")
        #expect(VerticalTabs.pillText("Clarc-observer").count == 12)
        #expect(VerticalTabs.pillText("Clarc-observer", maxChars: 0) == "Clarc-observer")
        #expect(VerticalTabs.pillText("Clarc-observer", maxChars: 6) == "Clarc…")
        #expect(VerticalTabs.pillText("Clarc", maxChars: 6) == "Clarc")
    }

    // MARK: Copy ID

    @Test func defaultPeerNames() {
        let id = "85a92d14-377f-4112-9bb3-614db07e7b4f"
        #expect(VerticalTabs.defaultPeerName(agent: "agy", id: id, cwd: "/Users/p/src/ports/ghostty") == "agy-ghostty-85a9")
        #expect(VerticalTabs.defaultPeerName(agent: "agy", id: id, cwd: "/Users/p/My Repo!") == "agy-my-repo-85a9")
        #expect(VerticalTabs.defaultPeerName(agent: "agy", id: id, cwd: "/Users/p/ghostty.worktrees") == "agy-ghostty.worktrees-85a9")
        #expect(VerticalTabs.defaultPeerName(agent: "agy", id: id, cwd: "") == "agy-85a92d14")
        #expect(VerticalTabs.defaultPeerName(agent: "agy", id: id, cwd: "/") == "agy-85a92d14")
        #expect(VerticalTabs.defaultPeerName(agent: "claude", id: id, cwd: "/x") == "cc-85a92d14")
        let long = VerticalTabs.defaultPeerName(agent: "agy", id: id, cwd: "/" + String(repeating: "abcdefghij", count: 5))
        #expect(long == "agy-abcdefghijabcdefghijabcdefghija-85a9")
        #expect(long.count == 40)
    }

    @Test func peerSlug() {
        #expect(VerticalTabs.peerSlug("--Hello, World..") == "hello-world")
        #expect(VerticalTabs.peerSlug("a_b.c-d") == "a_b.c-d")
        #expect(VerticalTabs.peerSlug("Café") == "caf")
    }

    @Test func claudeSessionFile() throws {
        let named = Data(#"{"pid":79146,"sessionId":"edfb2ff9-6c83-43a8-894e-4922f5a75e20","name":"bin-97","cwd":"/x"}"#.utf8)
        let session = try #require(VerticalTabs.claudeSession(json: named))
        #expect(session.pids == [79146])
        #expect(session.copyText == "edfb2ff9-6c83-43a8-894e-4922f5a75e20 (bin-97)")

        let unnamed = Data(#"{"pid":5,"sessionId":"edfb2ff9-6c83-43a8-894e-4922f5a75e20"}"#.utf8)
        #expect(VerticalTabs.claudeSession(json: unnamed)?.peerId == "cc-edfb2ff9")
        #expect(VerticalTabs.claudeSession(json: Data(#"{"sessionId":"x"}"#.utf8)) == nil)
        #expect(VerticalTabs.claudeSession(json: Data("not json".utf8)) == nil)
        let mailbox = Data(#"{"pid":5,"sessionId":"edfb2ff9","name":"cc-mailbox","ccMailbox":true}"#.utf8)
        #expect(VerticalTabs.claudeSession(json: mailbox) == nil)
        let notMailbox = Data(#"{"pid":5,"sessionId":"edfb2ff9","ccMailbox":false}"#.utf8)
        #expect(VerticalTabs.claudeSession(json: notMailbox) != nil)
    }

    private let noBridge: VerticalTabs.BridgeNameReader = { _ in nil }

    @Test func clarcReadyFile() throws {
        let agy = Data(#"{"agent":"agy","cwd":"/Users/p/src/ports/ghostty","pid":17266,"sessionId":"85a92d14-377f-4112-9bb3-614db07e7b4f"}"#.utf8)
        let session = try #require(VerticalTabs.clarcSession(json: agy, bridgeName: noBridge))
        #expect(session.pids == [17266])
        #expect(session.copyText == "85a92d14-377f-4112-9bb3-614db07e7b4f (agy-ghostty-85a9)")

        let claude = Data(#"{"agent":"claude","cwd":"/x","pid":3,"sessionId":"edfb2ff9-6c83"}"#.utf8)
        #expect(VerticalTabs.clarcSession(json: claude, bridgeName: noBridge)?.peerId == "cc-edfb2ff9")
    }

    @Test func bridgeNameOverridesAgyDefault() throws {
        let id = "125baf20-845c-40f2-86fa-a71852410ef4"
        let bridge: VerticalTabs.BridgeNameReader = { $0 == id ? "Gemini Usage Cost & Caching\n" : nil }
        let ready = Data(#"{"agent":"agy","cwd":"/Users/p/bin","pid":17063,"sessionId":"\#(id)"}"#.utf8)
        let session = try #require(VerticalTabs.clarcSession(json: ready, bridgeName: bridge))
        #expect(session.copyText == "\(id) (gemini-usage-cost-caching)")

        let host = Data(#"{"pid":1,"client":2,"cwd":"/Users/p/bin","sessionId":"\#(id)"}"#.utf8)
        #expect(VerticalTabs.agHostSession(json: host, bridgeName: bridge)?.peerId == "gemini-usage-cost-caching")

        // Blank registrations fall back; Claude never consults the bridge.
        #expect(VerticalTabs.agyPeerName(id: id, cwd: "/Users/p/bin", bridgeName: { _ in " \n" }) == "agy-bin-125b")
        let claude = Data(#"{"agent":"claude","cwd":"/x","pid":3,"sessionId":"\#(id)"}"#.utf8)
        #expect(VerticalTabs.clarcSession(json: claude, bridgeName: bridge)?.peerId == "cc-125baf20")
    }

    @Test func agHostFile() throws {
        let data = Data(#"{"pid":17346,"cwd":"/Users/p/src/PopLab","sessionId":"ebc60ada-ff4b","agyPid":17347,"client":17179,"clients":[17180],"socket":"/tmp/h.sock"}"#.utf8)
        let session = try #require(VerticalTabs.agHostSession(json: data, bridgeName: noBridge))
        #expect(session.pids == [17179, 17180])
        #expect(session.hostPID == 17346)
        #expect(session.processNames == ["ag"])
        #expect(session.peerId == "agy-poplab-ebc6")
    }

    // MARK: Session matching

    private func session(_ pid: Int32, _ peer: String, names: Set<String> = ["ag"],
                         socket: String? = nil, host: Int32? = nil) -> VerticalTabs.AgentSession {
        .init(pids: [pid], sessionId: "s\(pid)", peerId: peer, processNames: names, socketPath: socket, hostPID: host)
    }

    private func match(
        _ terminals: [VerticalTabs.TerminalKey],
        _ candidates: [VerticalTabs.AgentSession],
        processes: [Int32: VerticalTabs.ProcessSnapshot],
        files: Set<String> = []
    ) -> String? {
        VerticalTabs.matchSession(
            terminals: terminals, candidates: candidates,
            process: { processes[$0] }, fileExists: files.contains)?.peerId
    }

    @Test func focusedSplitWinsOverCandidateOrder() {
        let claude = session(100, "bin-97", names: VerticalTabs.claudeProcessNames)
        let agy = session(200, "agy-ghostty-85a9")
        let processes: [Int32: VerticalTabs.ProcessSnapshot] = [
            100: .init(name: "claude.exe", tty: 9),
            200: .init(name: "ag", tty: 8),
        ]
        let agySplit = VerticalTabs.TerminalKey(device: 8, foregroundPID: 50)
        let claudeSplit = VerticalTabs.TerminalKey(device: 9, foregroundPID: 51)
        // Claude files are candidates first, but the focused (first) split decides.
        #expect(match([agySplit, claudeSplit], [claude, agy], processes: processes) == "agy-ghostty-85a9")
        #expect(match([claudeSplit, agySplit], [claude, agy], processes: processes) == "bin-97")
        // The foreground PID matches without a TTY.
        #expect(match([.init(device: nil, foregroundPID: 200)], [claude, agy], processes: processes) == "agy-ghostty-85a9")
        #expect(match([.init(device: 7, foregroundPID: 1)], [claude, agy], processes: processes) == nil)
        // Within one terminal, an exact foreground PID beats an earlier same-TTY candidate.
        let sameTTY: [Int32: VerticalTabs.ProcessSnapshot] = [
            100: .init(name: "claude.exe", tty: 8),
            200: .init(name: "ag", tty: 8),
        ]
        #expect(match([.init(device: 8, foregroundPID: 200)], [claude, agy], processes: sameTTY) == "agy-ghostty-85a9")
    }

    @Test func staleSessionsNeverMatch() {
        let term = VerticalTabs.TerminalKey(device: 8, foregroundPID: 300)
        // A dead agent's PID reused by a shell on this TTY.
        #expect(match([term], [session(300, "dead")], processes: [300: .init(name: "zsh", tty: 8)]) == nil)
        // A dead PID that no longer exists.
        #expect(match([term], [session(300, "dead")], processes: [:]) == nil)
        // A live process whose socket is gone.
        let ag: [Int32: VerticalTabs.ProcessSnapshot] = [300: .init(name: "ag", tty: 8), 400: .init(name: "ag", tty: nil)]
        #expect(match([term], [session(300, "a", socket: "/tmp/x.sock")], processes: ag) == nil)
        #expect(match([term], [session(300, "a", socket: "/tmp/x.sock")], processes: ag, files: ["/tmp/x.sock"]) == "a")
        // ag-host: the host must be alive and an ag process.
        #expect(match([term], [session(300, "h", host: 401)], processes: ag) == nil)
        #expect(match([term], [session(300, "h", host: 400)], processes: ag) == "h")
    }

    @Test func ownerBornAfterTheFileWasWrittenNeverMatches() {
        let term = VerticalTabs.TerminalKey(device: 8, foregroundPID: 300)
        var written = session(300, "a")
        written.fileMtime = 1_000
        func proc(started: Double?) -> [Int32: VerticalTabs.ProcessSnapshot] {
            [300: .init(name: "ag", tty: 8, startTime: started)]
        }
        // Born before the write (a prespawned spare), or within the slack: the writer.
        #expect(match([term], [written], processes: proc(started: 500)) == "a")
        #expect(match([term], [written], processes: proc(started: 1_002)) == "a")
        // Born after the write: a reused PID.
        #expect(match([term], [written], processes: proc(started: 1_002.5)) == nil)
        // Unknown times don't reject.
        #expect(match([term], [written], processes: proc(started: nil)) == "a")
        #expect(match([term], [session(300, "b")], processes: proc(started: 9_999)) == "b")
        // The ag-host process is checked too.
        var hosted = session(300, "h", host: 400)
        hosted.fileMtime = 1_000
        var processes = proc(started: 900)
        processes[400] = .init(name: "ag", tty: nil, startTime: 1_100)
        #expect(match([term], [hosted], processes: processes) == nil)
    }

    @Test func parsedSessionsCarryValidation() throws {
        let claude = try #require(VerticalTabs.claudeSession(json: Data(
            #"{"pid":5,"sessionId":"edfb2ff9","messagingSocketPath":"/tmp/cc-socks/5.sock"}"#.utf8)))
        #expect(claude.socketPath == "/tmp/cc-socks/5.sock")
        #expect(claude.processNames.contains("claude.exe"))
        let ready = try #require(VerticalTabs.clarcSession(json: Data(
            #"{"agent":"agy","pid":6,"sessionId":"125baf20","socket":"/tmp/c.sock"}"#.utf8), bridgeName: noBridge))
        #expect(ready.socketPath == "/tmp/c.sock")
        #expect(ready.processNames == ["ag"])
    }

    // MARK: Settings

    /// Runs `body` against an empty defaults suite, removed afterward.
    private func withFreshDefaults(_ body: (UserDefaults) -> Void) {
        let name = "VerticalTabsModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }

    @Test func settingsDefaults() {
        withFreshDefaults { defaults in
            let settings = VerticalTabsSettings(defaults: defaults)
            #expect(settings.config.rowStyle == .twoLine)
            #expect(settings.fontSize == 13)
            #expect(settings.secondaryFontSize == 11)
            #expect(settings.config == .init())
            #expect(settings.config.showFolders)
            #expect(settings.config.showIdleTime)
            #expect(settings.config.showShortcuts)
            #expect(settings.config.showHistory)
            #expect(settings.historyPinned)
            #expect(settings.config.historyLimit == 6)
        }
    }

    @MainActor @Test func widthLimitKeepsNaturalWidth() {
        func width(_ text: String, max: CGFloat) -> CGFloat {
            let view = VerticalTabsWidthLimit(max: max) { Text(text).lineLimit(1) }
            return NSHostingView(rootView: view).fittingSize.width
        }
        let natural = NSHostingView(rootView: Text("ghostty").lineLimit(1)).fittingSize.width
        #expect(width("ghostty", max: 96) == natural)
        #expect(width(String(repeating: "long-folder-name ", count: 10), max: 96) <= 96)
    }

    @Test func metricsScaleWithFontSize() {
        func metrics(_ size: CGFloat) -> VerticalTabsMetrics {
            VerticalTabsMetrics(fontSize: size, secondarySize: max(9, size - 3.5))
        }
        let sizes: [CGFloat] = [12, 14, 16, 18]
        let all = sizes.map(metrics)
        #expect(all.map(\.minRowHeight) == [23, 27, 30, 34])
        #expect(all.map(\.rowGap) == [2, 3, 3, 3])
        #expect(all.map(\.rowPadding) == [7, 8, 9, 10])
        #expect(all.map(\.itemSpacing) == [5, 6, 7, 8])
        #expect(all.map(\.spacerMin) == [3, 4, 4, 5])
        #expect(all.map(\.cornerRadius) == [6, 7, 8, 9])
        #expect(all.map(\.titleMinWidth) == [30, 35, 40, 45])
        #expect(all.map(\.pillHorizontalPadding) == [4, 5, 6, 7])
        #expect(all.map(\.pillVerticalPadding) == [1, 1, 2, 2])
        // With the rows' half gaps: ~0.55em above a header, ~0.2em below it.
        #expect(all.map { $0.headerTop + $0.rowGap / 2 } == [7, 8, 9, 10])
        #expect(all.map { $0.headerBottom + $0.rowGap / 2 } == [2, 3, 3, 4])
        // Tiny sizes keep a visible gap and pill padding.
        #expect(metrics(7).rowGap == 2)
        #expect(metrics(7).pillVerticalPadding == 1)
    }

    @Test func configPointSizes() {
        #expect(Ghostty.Config.pointSize(0, in: 8...32) == nil)
        #expect(Ghostty.Config.pointSize(-3, in: 8...32) == nil)
        #expect(Ghostty.Config.pointSize(.nan, in: 8...32) == nil)
        #expect(Ghostty.Config.pointSize(.infinity, in: 8...32) == nil)
        #expect(Ghostty.Config.pointSize(nil, in: 8...32) == nil)
        #expect(Ghostty.Config.pointSize(4, in: 8...32) == 8)
        #expect(Ghostty.Config.pointSize(14.5, in: 8...32) == 14.5)
        #expect(Ghostty.Config.pointSize(99, in: 8...32) == 32)
        #expect(Ghostty.Config.recentsDwell(.nan) == 1)
        #expect(Ghostty.Config.recentsDwell(-1) == 1)
        #expect(Ghostty.Config.recentsDwell(0) == 0)
        #expect(Ghostty.Config.recentsDwell(2.5) == 2.5)
        #expect(Ghostty.Config.recentsDwell(100) == 30)
        #expect(Ghostty.Config.tabHistorySettleDelay(.nan) == 4)
        #expect(Ghostty.Config.tabHistorySettleDelay(-1) == 0)
        #expect(Ghostty.Config.tabHistorySettleDelay(0) == 0)
        #expect(Ghostty.Config.tabHistorySettleDelay(2.5) == 2.5)
        #expect(Ghostty.Config.tabHistorySettleDelay(600) == 60)
        #expect(Ghostty.Config.tabHistoryVisitDwell(.nan) == 2)
        #expect(Ghostty.Config.tabHistoryVisitDwell(-1) == 0)
        #expect(Ghostty.Config.tabHistoryVisitDwell(0) == 0)
        #expect(Ghostty.Config.tabHistoryVisitDwell(0.5) == 0.5)
        #expect(Ghostty.Config.tabHistoryVisitDwell(600) == 60)
        #expect(VerticalTabsSettings.ConfigValues() == .init(
            fontSize: nil, secondaryFontSize: nil, historyLimit: 6, recentsDwell: 1, pillMaxChars: 12,
            activityIndicator: true))
    }

    @Test func sidebarKnobDefaultsAndHistoryLimitFallback() throws {
        let defaults = try TemporaryConfig("")
        #expect(defaults.errors.isEmpty)
        #expect(VerticalTabsSettings.ConfigValues(defaults) == .init())

        let legacy = try TemporaryConfig("vertical-tabs-recents-limit = 70")
        #expect(legacy.verticalTabsHistoryLimit == 50)
        let hidden = try TemporaryConfig("""
        vertical-tabs-recents-limit = 9
        vertical-tabs-history-limit = 0
        """)
        #expect(hidden.verticalTabsHistoryLimit == 0)
        let preferred = try TemporaryConfig("""
        vertical-tabs-recents-limit = 0
        vertical-tabs-history-limit = 12
        """)
        #expect(preferred.verticalTabsHistoryLimit == 12)
    }

    @Test func sidebarKnobsParseAndClampAlongsideSlotOptions() throws {
        let config = try TemporaryConfig("""
        vertical-tabs-leading-top = status
        vertical-tabs-leading-bottom = none
        vertical-tabs-trailing-top = age
        vertical-tabs-trailing-bottom = shortcut
        vertical-tabs-show-jobs = false
        vertical-tabs-show-history = false
        vertical-tabs-history-font-size = 100
        vertical-tabs-history-max-height = 2
        vertical-tabs-history-limit = 90
        vertical-tabs-min-width = 200
        vertical-tabs-max-width = 360
        vertical-tabs-width = 410
        vertical-tabs-row-padding = 42
        vertical-tabs-row-gap = 0
        vertical-tabs-group-gap = 50
        vertical-tabs-group-intensity = 3
        vertical-tabs-group-inactive-intensity = -1
        vertical-tabs-unread-style = wash
        vertical-tabs-read-title-opacity = 0.1
        """)
        #expect(config.errors.isEmpty)
        #expect(VerticalTabsSettings.ConfigValues(config) == .init(
            historyLimit: 50, leadingTop: .status, leadingBottom: .none,
            trailingTop: .age, trailingBottom: .shortcut, showJobs: false, showHistory: false,
            historyFontSize: 28, historyMaxHeight: 0.75,
            width: 410, widthRange: 200...360, rowPadding: 24, rowGap: 0,
            groupGap: 32, groupIntensity: 2.5, groupInactiveIntensity: 0,
            unreadStyle: .wash, readTitleOpacity: 0.2))

        let otherEnd = try TemporaryConfig("""
        vertical-tabs-history-font-size = 4
        vertical-tabs-history-max-height = -1
        vertical-tabs-min-width = 280
        vertical-tabs-max-width = 210
        vertical-tabs-row-padding = 0
        vertical-tabs-row-gap = 25
        vertical-tabs-group-gap = 0
        vertical-tabs-group-intensity = -1
        vertical-tabs-group-inactive-intensity = 2
        vertical-tabs-read-title-opacity = 2
        """)
        #expect(otherEnd.errors.isEmpty)
        #expect(VerticalTabsSettings.ConfigValues(otherEnd) == .init(
            historyFontSize: 7, historyMaxHeight: 0.1, widthRange: 280...280,
            rowPadding: 0, rowGap: 24, groupGap: 0, groupIntensity: 0,
            groupInactiveIntensity: 1, readTitleOpacity: 1))
    }

    @Test(arguments: [VerticalTabsSettings.UnreadStyle.barAndWash, .bar, .wash, .none])
    func unreadStyleParses(_ style: VerticalTabsSettings.UnreadStyle) throws {
        let config = try TemporaryConfig("vertical-tabs-unread-style = \(style.rawValue)")
        #expect(config.errors.isEmpty)
        #expect(config.verticalTabsUnreadStyle == style)
        #expect(style.showsBar == [VerticalTabsSettings.UnreadStyle.barAndWash, .bar].contains(style))
        #expect(style.showsWash == [VerticalTabsSettings.UnreadStyle.barAndWash, .wash].contains(style))
    }

    @Test func configuredWidthAndDragOverride() {
        withFreshDefaults { defaults in
            defaults.set(500.0, forKey: "VerticalTabsWidth")
            let settings = VerticalTabsSettings(defaults: defaults)
            #expect(settings.width == 420)
            settings.applyConfig(.init(widthRange: 150...550))
            #expect(settings.width == 500)

            settings.applyConfig(.init(width: 360, widthRange: 150...350))
            #expect(settings.width == 350)
            settings.setWidth(240)
            #expect(settings.width == 240)
            settings.applyConfig(.init(historyLimit: 4, width: 360, widthRange: 260...400))
            #expect(settings.width == 260)

            let relaunched = VerticalTabsSettings(defaults: defaults)
            relaunched.applyConfig(.init(width: 360))
            #expect(relaunched.width == 240)
            relaunched.applyConfig(.init(width: 300))
            #expect(relaunched.width == 300)
            relaunched.applyConfig(.init(width: 360))
            #expect(relaunched.width == 360)
            relaunched.applyConfig(.init())
            #expect(relaunched.width == 240)
        }
    }

    @Test func configuredWidthChangeWhileClosedRetiresTheDragOverride() {
        withFreshDefaults { defaults in
            let first = VerticalTabsSettings(defaults: defaults)
            first.applyConfig(.init(width: 300))
            first.setWidth(240)

            let second = VerticalTabsSettings(defaults: defaults)
            second.applyConfig(.init(width: 350))
            #expect(second.width == 350)

            let third = VerticalTabsSettings(defaults: defaults)
            third.applyConfig(.init(width: 300))
            #expect(third.width == 300)
        }
    }

    @Test func rowSpacingOverridesFitBothStyles() {
        let metrics = VerticalTabsMetrics(fontSize: 13, secondarySize: 11, verticalPadding: 0, rowGapOverride: 0)
        #expect(metrics.twoLineVerticalPadding == 0)
        #expect(metrics.compactMinHeight == nil)
        #expect(metrics.compactVerticalPadding == 0)
        #expect(metrics.rowGap == 0)

        let padded = VerticalTabsMetrics(
            fontSize: 13, secondarySize: 11, verticalPadding: 16, rowGapOverride: 20)
        #expect(padded.twoLineVerticalPadding == 16)
        #expect(padded.compactVerticalPadding == 16)
        #expect(padded.rowGap == 20)
    }

    @Test func fontSizeFollowsConfiguredStyleAndSize() {
        withFreshDefaults { defaults in
            let settings = VerticalTabsSettings(defaults: defaults)
            #expect(settings.fontSize == 13)
            #expect(settings.secondaryFontSize == 11)

            settings.applyConfig(.init(rowStyle: .compact))
            #expect(settings.fontSize == 14)
            #expect(settings.secondaryFontSize == 10.5)

            settings.applyConfig(.init(fontSize: 20, secondaryFontSize: 10))
            #expect(settings.fontSize == 20)
            #expect(settings.secondaryFontSize == 10)
            settings.applyConfig(.init(secondaryFontSize: 12))
            #expect(settings.fontSize == 13)
            #expect(settings.secondaryFontSize == 12)
        }
    }

    @Test func settingsReloadFromDefaults() {
        withFreshDefaults { defaults in
            let settings = VerticalTabsSettings(defaults: defaults)
            var published = 0
            let cancellable = settings.objectWillChange.sink { published += 1 }
            defer { cancellable.cancel() }

            settings.reloadFromDefaults()
            #expect(published == 0)

            // Another process (ghostty-test-mirror) writes the interaction state.
            defaults.set(true, forKey: "VerticalTabsEnabled")
            defaults.set(300.0, forKey: "VerticalTabsWidth")
            defaults.set(false, forKey: "VerticalTabsHistoryPinned")
            defaults.set(["pin-a", "pin-b"], forKey: "VerticalTabsPins")
            settings.reloadFromDefaults()
            #expect(settings.enabled)
            #expect(settings.width == 300)
            #expect(!settings.historyPinned)
            #expect(settings.pins.keys == ["pin-a", "pin-b"])

            #expect(defaults.dictionary(forKey: "VerticalTabsPinsSeen") == nil)
            settings.setWidth(200)
            #expect(defaults.double(forKey: "VerticalTabsWidth") == 200)
        }
    }

    @Test func oldAppearanceOverridesAreIgnoredAtLaunchAndAfterMirroring() {
        withFreshDefaults { defaults in
            func writeLegacyOverrides() {
                defaults.set("compact", forKey: "VerticalTabsRowStyle")
                defaults.set("two-line", forKey: "VerticalTabsRowStyleOverridesConfig")
                defaults.set("large", forKey: "VerticalTabsTextSize")
                defaults.set(18.0, forKey: "VerticalTabsTextSizeOverridesConfig")
                defaults.set(false, forKey: "VerticalTabsShowIcons")
                for option in ["Folders", "IdleTime", "Shortcuts", "History"] {
                    defaults.set(false, forKey: "VerticalTabsShow" + option)
                    defaults.set(true, forKey: "VerticalTabsShow" + option + "OverridesConfig")
                }
            }

            writeLegacyOverrides()
            let settings = VerticalTabsSettings(defaults: defaults)
            #expect(settings.fontSize == 13)
            #expect(settings.config == .init())

            let configured = VerticalTabsSettings.ConfigValues(fontSize: 18)
            settings.applyConfig(configured)
            #expect(settings.config == configured)
            #expect(settings.fontSize == 18)

            var published = 0
            let cancellable = settings.objectWillChange.sink { published += 1 }
            defer { cancellable.cancel() }
            writeLegacyOverrides()
            settings.reloadFromDefaults()
            #expect(published == 0)
            #expect(settings.config == configured)
            #expect(settings.fontSize == 18)

            settings.applyConfig(.init(rowStyle: .compact, showHistory: false))
            #expect(settings.fontSize == 14)
            #expect(!settings.config.showHistory)
        }
    }

    @Test func retiredDensityKeyIsRemoved() {
        withFreshDefaults { defaults in
            defaults.set("compact", forKey: "VerticalTabsDensity")
            let settings = VerticalTabsSettings(defaults: defaults)
            #expect(settings.config.rowStyle == .twoLine)
            #expect(defaults.object(forKey: "VerticalTabsDensity") == nil)
        }
    }

    @Test func leadingSlotsUseProjectIconsAndFallBackDynamically() {
        func layout(
            _ top: VerticalTabsSettings.LeadingSlot, _ bottom: VerticalTabsSettings.LeadingSlot, project: Bool
        ) -> VerticalTabsLeadingLayout {
            .init(top: top, bottom: bottom, hasProject: project, hasStatus: true, hasBell: false)
        }

        let standard = layout(.platform, .project, project: true)
        #expect(standard.top == .platform)
        #expect(standard.bottom == .project)
        #expect(standard.showsProject)
        #expect(standard.showsInlineStatus)

        let fallback = layout(.platform, .project, project: false)
        #expect(fallback.top == .platform)
        #expect(fallback.bottom == .status)
        #expect(!fallback.showsProject)
        #expect(!fallback.showsInlineStatus)

        // One slot draws no rail: the mark sits inline before the title.
        let loneProject = layout(.project, .none, project: true)
        #expect(!loneProject.showsRail)
        #expect(loneProject.top == .project)
        #expect(loneProject.bottom == .none)
        #expect(loneProject.showsInlineStatus)

        let swapped = layout(.project, .platform, project: true)
        #expect(swapped.top == .project)
        #expect(swapped.bottom == .platform)
        #expect(swapped.showsInlineStatus)
    }

    @Test func leadingStatusAndBellNeverDuplicate() {
        let slots = VerticalTabsSettings.LeadingSlot.allCases
        for top in slots {
            for bottom in slots {
                for hasProject in [true, false] {
                    let agent = VerticalTabsLeadingLayout(
                        top: top, bottom: bottom,
                        hasProject: hasProject, hasStatus: true, hasBell: true)
                    let railStatusCount = [agent.top, agent.bottom].count { $0 == .status }
                    #expect(railStatusCount + (agent.showsInlineStatus ? 1 : 0) == 1)
                    #expect(!agent.showsBell)
                    if bottom == .status, top != .status {
                        // In its rail cell, or moved up beside the title when the top cell would be empty.
                        #expect(agent.bottom == .status || (!agent.showsRail && agent.top == .status))
                    }

                    let shell = VerticalTabsLeadingLayout(
                        top: top, bottom: bottom,
                        hasProject: hasProject, hasStatus: false, hasBell: true)
                    #expect([shell.top, shell.bottom].count { $0 == .bell } <= 1)
                    #expect(!shell.showsInlineStatus)
                    if bottom == .status, top != .status {
                        #expect(shell.bottom == .bell || (!shell.showsRail && shell.top == .bell))
                    }
                }
            }
        }
        let shellFallback = VerticalTabsLeadingLayout(
            top: .platform, bottom: .project, hasProject: false, hasStatus: false, hasBell: true)
        #expect(shellFallback.bottom == .bell)
    }

    @Test func largeProjectIconKeepsStatusAndBell() {
        for (top, bottom) in [(VerticalTabsSettings.LeadingSlot.platform, VerticalTabsSettings.LeadingSlot.project),
                              (.project, .status), (.status, .project)] {
            for hasProject in [true, false] {
                let agent = VerticalTabsLeadingLayout(
                    top: top, bottom: bottom, hasProject: hasProject, hasStatus: true, hasBell: true,
                    largeProjectIcon: true)
                #expect(!agent.showsRail)
                #expect(agent.top == .none && agent.bottom == .none)
                // Status moves inline; the bell (never in the rail) shows on line 2.
                #expect(agent.showsInlineStatus)
                #expect(!agent.showsBell)
                #expect(agent.showsProject == hasProject)

                let shell = VerticalTabsLeadingLayout(
                    top: top, bottom: bottom, hasProject: hasProject, hasStatus: false, hasBell: true,
                    largeProjectIcon: true)
                #expect(!shell.showsInlineStatus)
                #expect(!shell.showsBell)
            }
        }
    }

    @Test func largeProjectIconMonograms() {
        #expect(VerticalTabsLargeProjectIcon.monogram("ghostty") == "G")
        #expect(VerticalTabsLargeProjectIcon.monogram("Clarc-observer") == "CO")
        #expect(VerticalTabsLargeProjectIcon.monogram("PopLab") == "PL")
        #expect(VerticalTabsLargeProjectIcon.monogram("~") == "~")
        #expect(VerticalTabsLargeProjectIcon.monogram(".config") == "C")
    }

    @Test func largeProjectIconFitsTheTwoLineRow() {
        for (font, secondary) in [(CGFloat(12), CGFloat(10)), (13, 11), (16, 14), (20, 18)] {
            let metrics = VerticalTabsMetrics(fontSize: font, secondarySize: secondary)
            #expect(metrics.largeProjectIconSize <= 30)
            #expect(metrics.largeProjectIconSize <= font + secondary + 1)
        }
    }

    @Test func settingsReloadProjectState() {
        withFreshDefaults { defaults in
            let settings = VerticalTabsSettings(defaults: defaults)
            #expect(settings.projectOrder.isEmpty && settings.collapsedProjects.isEmpty)
            settings.projectOrder = ["/a", "/b"]
            settings.collapsedProjects = ["/b"]
            #expect(defaults.stringArray(forKey: "VerticalTabsProjectOrder") == ["/a", "/b"])
            #expect(defaults.stringArray(forKey: "VerticalTabsCollapsedProjects") == ["/b"])

            // Another process (ghostty-test-mirror, another window's save) writes them.
            defaults.set(["/c"], forKey: "VerticalTabsProjectOrder")
            defaults.set(["/a", "/c"], forKey: "VerticalTabsCollapsedProjects")
            settings.reloadFromDefaults()
            #expect(settings.projectOrder == ["/c"])
            #expect(settings.collapsedProjects == ["/a", "/c"])
            #expect(VerticalTabsSettings(defaults: defaults).projectOrder == ["/c"])
        }
    }

    @Test func leadingRailCollapsesOnlyWhenDisabled() {
        // No slots: status leads the title, and line 2 runs flush.
        let noSlots = VerticalTabsLeadingLayout(
            top: .none, bottom: .none, hasProject: true, hasStatus: true, hasBell: false)
        #expect(!noSlots.showsRail)
        #expect(noSlots.top == .status && noSlots.bottom == .none)
        #expect(!noSlots.showsProject)
        #expect(!noSlots.showsInlineStatus)
        // A slot with nothing to draw leaves no rail of empty cells.
        let emptySlot = VerticalTabsLeadingLayout(
            top: .none, bottom: .project, hasProject: false, hasStatus: false, hasBell: false)
        #expect(!emptySlot.showsRail)
        #expect(emptySlot.top == .none && emptySlot.bottom == .none)

        #expect(!VerticalTabsLeadingLayout.showsCompactGlyph(top: .project, bottom: .none))
        #expect(!VerticalTabsLeadingLayout.showsCompactGlyph(top: .none, bottom: .none))
        #expect(VerticalTabsLeadingLayout.showsCompactGlyph(top: .project, bottom: .platform))
        #expect(VerticalTabsLeadingLayout.showsCompactGlyph(top: .status, bottom: .none))
    }

    @Test func iconTogglesMaskLeadingSlots() {
        typealias Layout = VerticalTabsLeadingLayout
        func visible(
            _ slot: VerticalTabsSettings.LeadingSlot, platform: Bool, project: Bool
        ) -> VerticalTabsSettings.LeadingSlot {
            Layout.visible(slot, platformIcons: platform, projectIcons: project)
        }
        #expect(visible(.platform, platform: false, project: true) == .none)
        #expect(visible(.project, platform: true, project: false) == .none)
        #expect(visible(.status, platform: false, project: false) == .status)
        #expect(visible(.platform, platform: true, project: false) == .platform)

        // Both off: the default slots leave no rail; status leads the title.
        let top = visible(.platform, platform: false, project: false)
        let bottom = visible(.project, platform: false, project: false)
        let bare = Layout(top: top, bottom: bottom, hasProject: true, hasStatus: true, hasBell: false)
        #expect(!bare.showsRail)
        #expect(bare.top == .status)
        #expect(!bare.showsInlineStatus)
        #expect(!bare.showsProject)

        // Hidden project icons never fall back to status: the platform mark
        // goes inline, line 2 runs flush, and status leads line 2.
        let noProject = Layout(
            top: .platform, bottom: visible(.project, platform: true, project: false),
            hasProject: true, hasStatus: true, hasBell: true)
        #expect(!noProject.showsRail)
        #expect(noProject.top == .platform && noProject.bottom == .none)
        #expect(noProject.showsInlineStatus)

        // Compact rows drop the glyph column with platform hidden, unless a status slot keeps it.
        #expect(!Layout.showsCompactGlyph(top: top, bottom: .project))
        #expect(Layout.showsCompactGlyph(top: visible(.platform, platform: false, project: true), bottom: .status))
    }

    @Test func leadingLayoutNeverLeavesADeadRailCell() {
        let slots = VerticalTabsSettings.LeadingSlot.allCases
        for top in slots {
            for bottom in slots {
                for hasProject in [true, false] {
                    for hasStatus in [true, false] {
                        for hasBell in [true, false] {
                            let layout = VerticalTabsLeadingLayout(
                                top: top, bottom: bottom,
                                hasProject: hasProject, hasStatus: hasStatus, hasBell: hasBell)
                            let marks = [layout.top, layout.bottom]
                            let context = "\(top)/\(bottom) project:\(hasProject) status:\(hasStatus) bell:\(hasBell)"
                            if hasStatus {
                                let shown = marks.count { $0 == .status } + (layout.showsInlineStatus ? 1 : 0)
                                #expect(shown == 1, "\(context)")
                            } else {
                                #expect(!marks.contains(.status) && !layout.showsInlineStatus, "\(context)")
                            }
                            #expect(marks.count { $0 == .bell } <= 1, "\(context)")
                            if hasStatus { #expect(!marks.contains(.bell), "\(context)") }
                            if !hasProject { #expect(!marks.contains(.project), "\(context)") }
                            // A rail always has its top cell; without one, line 2 has no leading mark.
                            if layout.showsRail { #expect(layout.top != .none, "\(context)") }
                            if !layout.showsRail { #expect(layout.bottom == .none, "\(context)") }
                            // A visible platform slot always draws.
                            if top == .platform || bottom == .platform {
                                #expect(marks.contains(.platform), "\(context)")
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func hiddenPlatformSlotLeadsWithStatus() {
        typealias Layout = VerticalTabsLeadingLayout
        // Platform off, project on, a row under its own project's header:
        // status beside the title, line 2 at full width.
        let native = Layout(top: .none, bottom: .project, hasProject: false, hasStatus: true, hasBell: false)
        #expect(native.top == .status && native.bottom == .none)
        #expect(!native.showsRail && !native.showsInlineStatus)

        // An adopted guest keeps its project icon on line 2, under status.
        let guest = Layout(top: .none, bottom: .project, hasProject: true, hasStatus: true, hasBell: false)
        #expect(guest.top == .status && guest.bottom == .project)
        #expect(guest.showsRail && !guest.showsInlineStatus && guest.showsProject)
        let ringingGuest = Layout(top: .none, bottom: .project, hasProject: true, hasStatus: false, hasBell: true)
        #expect(ringingGuest.top == .bell && ringingGuest.bottom == .project && ringingGuest.showsRail)
        let quietGuest = Layout(top: .none, bottom: .project, hasProject: true, hasStatus: false, hasBell: false)
        #expect(quietGuest.top == .project && quietGuest.bottom == .none && !quietGuest.showsRail)

        // A shell under its project: nothing to lead with, so nothing reserved.
        let shell = Layout(top: .none, bottom: .project, hasProject: false, hasStatus: false, hasBell: false)
        #expect(shell.top == .none && !shell.showsRail)

        // Platform on, project off: the platform mark leads; status on line 2.
        let platformOnly = Layout(top: .platform, bottom: .none, hasProject: false, hasStatus: true, hasBell: false)
        #expect(platformOnly.top == .platform && platformOnly.bottom == .none)
        #expect(!platformOnly.showsRail && platformOnly.showsInlineStatus)

        // Both on: the aligned rail, status under the platform mark.
        let both = Layout(top: .platform, bottom: .project, hasProject: false, hasStatus: true, hasBell: false)
        #expect(both.showsRail && both.top == .platform && both.bottom == .status)
    }

    @Test func customLeadingSlotsPromoteAnEmptyTop() {
        typealias Layout = VerticalTabsLeadingLayout
        // Project above status on a row without an icon: status moves up.
        let projectOverStatus = Layout(top: .project, bottom: .status, hasProject: false, hasStatus: true, hasBell: false)
        #expect(projectOverStatus.top == .status && projectOverStatus.bottom == .none)
        #expect(!projectOverStatus.showsRail && !projectOverStatus.showsInlineStatus)
        // …and with an icon, the rail stays.
        let withIcon = Layout(top: .project, bottom: .status, hasProject: true, hasStatus: true, hasBell: false)
        #expect(withIcon.showsRail && withIcon.top == .project && withIcon.bottom == .status)
        // A shell row there: no status, no rail.
        let projectOverStatusShell = Layout(
            top: .project, bottom: .status, hasProject: false, hasStatus: false, hasBell: false)
        #expect(projectOverStatusShell.top == .none && !projectOverStatusShell.showsRail)

        // Nothing above a lower platform mark: it leads the title, status stays inline.
        let lowerPlatform = Layout(top: .none, bottom: .platform, hasProject: true, hasStatus: true, hasBell: false)
        #expect(lowerPlatform.top == .platform && lowerPlatform.bottom == .none)
        #expect(!lowerPlatform.showsRail && lowerPlatform.showsInlineStatus)

        let platformAlone = Layout(top: .platform, bottom: .none, hasProject: true, hasStatus: true, hasBell: true)
        #expect(platformAlone.top == .platform && !platformAlone.showsRail && platformAlone.showsInlineStatus)
        #expect(!platformAlone.showsBell)

        // Status above platform on a shell row: the platform mark moves up.
        let statusOverPlatform = Layout(top: .status, bottom: .platform, hasProject: false, hasStatus: false, hasBell: false)
        #expect(statusOverPlatform.top == .platform && statusOverPlatform.bottom == .none)
        #expect(!statusOverPlatform.showsRail)
    }

    @MainActor @Test func sidebarMenuIsFlat() {
        let builder = VerticalTabsSidebarMenu()
        let menu = builder.sidebarMenu(.init())
        let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        #expect(titles == [
            "Group by Project", "Row Style", "Text Size", "Show", "History", "-",
            "New Tab Position", "Focus History on Close", "-", "Close Idle Tabs", "Open Config…",
        ])
        let show = menu.item(withTitle: "Show")?.submenu?.items.map { $0.isSeparatorItem ? "-" : $0.title }
        #expect(show == [
            "Platform Icons", "Project Icons", "Large Project Icons", "Project Labels", "Idle Time",
            "Shortcuts", "Jobs", "Splits", "-", "Activity Indicator", "Unread Style",
            "Draft Indicator",
        ])
        let unread = menu.item(withTitle: "Show")?.submenu?.item(withTitle: "Unread Style")?.submenu
        #expect(unread?.items.map(\.title) == ["Bar & Wash", "Bar", "Wash", "None"])
        #expect(unread?.items.first?.state == .on)
        let draft = menu.item(withTitle: "Show")?.submenu?.item(withTitle: "Draft Indicator")?.submenu
        #expect(draft?.items.map(\.title) == ["Icon", "Italic", "Both", "Off"])
        #expect(draft?.items.first?.state == .on)
    }

    @MainActor @Test func sidebarMenuGatesIconToggles() {
        let builder = VerticalTabsSidebarMenu()
        func show(_ config: VerticalTabsSettings.ConfigValues) -> NSMenu? {
            builder.sidebarMenu(config).item(withTitle: "Show")?.submenu
        }
        var config = VerticalTabsSettings.ConfigValues()
        #expect(show(config)?.item(withTitle: "Platform Icons")?.isEnabled == true)
        #expect(show(config)?.item(withTitle: "Large Project Icons")?.isEnabled == true)

        config.leadingTop = .status
        config.leadingBottom = .none
        #expect(show(config)?.item(withTitle: "Platform Icons")?.isEnabled == false)
        #expect(show(config)?.item(withTitle: "Project Icons")?.toolTip == VerticalTabsSidebarMenu.notInSlots)
        #expect(show(config)?.item(withTitle: "Large Project Icons")?.isEnabled == false)

        // Grouped: project headers draw icons, so Project Icons always matters.
        config.groupByProject = true
        #expect(show(config)?.item(withTitle: "Project Icons")?.isEnabled == true)
        // ... and Large Project Icons still styles pinned tabs and group cards' rows.
        config.leadingBottom = .project
        let grouped = show(config)?.item(withTitle: "Large Project Icons")
        #expect(grouped?.isEnabled == true)
        #expect(grouped?.toolTip == VerticalTabsSidebarMenu.outsideProjectFolders)

        config.groupByProject = false
        config.showProjectIcons = false
        #expect(show(config)?.item(withTitle: "Large Project Icons")?.isEnabled == false)
        config.showProjectIcons = true
        config.rowStyle = .compact
        #expect(show(config)?.item(withTitle: "Large Project Icons")?.toolTip == "Two-line rows only")
        // Compact rows draw no project icons; grouped headers still do.
        #expect(show(config)?.item(withTitle: "Project Icons")?.isEnabled == false)
        config.groupByProject = true
        #expect(show(config)?.item(withTitle: "Project Icons")?.isEnabled == true)
    }

    @MainActor @Test func historyMenuOffersSizesAndPromoteDelays() {
        var config = VerticalTabsSettings.ConfigValues()
        let builder = VerticalTabsSidebarMenu()
        func items(_ title: String) -> [NSMenuItem] {
            builder.historyMenu(config).item(withTitle: title)?.submenu?.items ?? []
        }
        let history = builder.historyMenu(config)
        #expect(history.items.map { $0.isSeparatorItem ? "-" : $0.title } == [
            "Show History Drawer", "-", "Text Size", "-",
            "Show in History", "Status Indicator", "Group Color Bar", "Project Icons",
            "Platform Icons", "Project Labels", "Idle Time", "-",
            "Visit Dwell", "Commit on Input", "Commit on Scroll", "Promote Delay",
        ])
        #expect(items("Text Size").map(\.title) == ["Default", "10 pt", "11 pt", "12 pt", "13 pt", "14 pt", "15 pt", "16 pt"])
        #expect(items("Text Size").first?.state == .on)
        #expect(items("Visit Dwell").map(\.title) == ["Off (Record Immediately)", "1 s", "2 s", "3 s", "5 s"])
        #expect(items("Visit Dwell").first { $0.state == .on }?.title == "2 s")
        #expect(items("Promote Delay").map(\.title) == ["Off", "2 s", "4 s", "8 s"])
        #expect(items("Promote Delay").first { $0.state == .on }?.title == "4 s")

        config.historyFontSize = 9
        config.tabHistorySettleDelay = 0.5
        #expect(items("Text Size").map(\.title) == ["Default", "9 pt", "10 pt", "11 pt", "12 pt", "13 pt", "14 pt", "15 pt", "16 pt"])
        #expect(items("Text Size").first { $0.state == .on }?.title == "9 pt")
        #expect(items("Promote Delay").map(\.title) == ["Off", "0.5 s", "2 s", "4 s", "8 s"])

        let change = items("Promote Delay").first?.representedObject as? VerticalTabsHistoryMenu.Change
        #expect(change?.key == "tab-history-settle-delay" && change?.value == "0")
        config.tabHistorySettleDelay = 0
        #expect(change?.took(config) == true)

        config.historyLimit = 0
        #expect(builder.historyMenu(config).item(withTitle: "Show History Drawer")?.isEnabled == false)
    }

    @Test func trailingSlotsRespectVisibleData() {
        typealias Slot = VerticalTabsSettings.TrailingSlot
        #expect(Slot.age.visible(hasShortcut: false, hasAge: true) == .age)
        #expect(Slot.age.visible(hasShortcut: true, hasAge: false) == .none)
        #expect(Slot.shortcut.visible(hasShortcut: true, hasAge: false) == .shortcut)
        #expect(Slot.shortcut.visible(hasShortcut: false, hasAge: true) == .none)
        #expect(Slot.none.visible(hasShortcut: true, hasAge: true) == .none)
    }

    @Test func twoLineMetrics() {
        let medium = VerticalTabsMetrics(fontSize: 13, secondarySize: 11)
        #expect(medium.railWidth == 14)
        #expect(medium.railSpacing == 5)
        #expect(medium.rowPadding == 7)
        #expect(medium.twoLineVerticalPadding == 5)
        #expect(medium.lineSpacing == 2)
        #expect(medium.cornerRadius == 6)
        #expect(medium.chipSize == 10)
        #expect(medium.projectIconSize == 13)
        #expect(medium.titleFloor == 91)
        #expect(medium.noteFloor == 66)
        let large = VerticalTabsMetrics(fontSize: 15, secondarySize: 13)
        #expect(large.railWidth == 16)
        #expect(large.projectIconSize == 15)
    }

    @MainActor @Test func railFitsTheShellMarkAtLargeSecondaryFontSize() {
        let metrics = VerticalTabsMetrics(fontSize: 8, secondarySize: 28)
        let mark = Text(">_").font(.system(size: 27, weight: .semibold, design: .monospaced)).fixedSize()
        #expect(metrics.railWidth >= NSHostingView(rootView: mark).fittingSize.width)
    }

    @Test func platformFromTheMatchedProvider() {
        #expect(VerticalTabs.platform(.terminal, provider: "codex") == .codex)
        #expect(VerticalTabs.platform(.terminal, provider: "Claude") == .claude)
        #expect(VerticalTabs.platform(.terminal, provider: "agy") == .agy)
        #expect(VerticalTabs.platform(.terminal, provider: "") == .terminal)
        #expect(VerticalTabs.platform(.terminal, provider: nil) == .terminal)
        // A title glyph wins.
        #expect(VerticalTabs.platform(.agy, provider: "codex") == .agy)
    }

    @Test func abbreviatedPaths() {
        #expect(VerticalTabs.abbreviatedPath("/Users/p/src/PopLab/", home: "/Users/p") == "~/src/PopLab")
        #expect(VerticalTabs.abbreviatedPath("/Users/p", home: "/Users/p") == "~")
        #expect(VerticalTabs.abbreviatedPath("/Users/pp/x", home: "/Users/p") == "/Users/pp/x")
        #expect(VerticalTabs.abbreviatedPath("file:///tmp/x", home: "/Users/p") == "/tmp/x")
        #expect(VerticalTabs.abbreviatedPath(nil) == nil)
    }

    @Test func folderNames() {
        #expect(VerticalTabs.folderName(forPath: "/Users/p/src/PopLab", home: "/Users/p") == "PopLab")
        #expect(VerticalTabs.folderName(forPath: "/Users/p/bin/", home: "/Users/p") == "bin")
        #expect(VerticalTabs.folderName(forPath: "/Users/p", home: "/Users/p") == "~")
        #expect(VerticalTabs.folderName(forPath: "file:///Users/p/src/ghostty", home: "/Users/p") == "ghostty")
        #expect(VerticalTabs.folderName(forPath: nil) == nil)
        #expect(VerticalTabs.folderName(forPath: "") == nil)
    }

    @Test func hueIsDeterministicAndInRange() {
        let hue = VerticalTabs.hue(for: "PopLab")
        #expect(hue == VerticalTabs.hue(for: "PopLab"))
        #expect(hue >= 0 && hue < 1)
        #expect(hue != VerticalTabs.hue(for: "ghostty"))
    }

    @Test func ageText() {
        let now = Date(timeIntervalSince1970: 100_000)
        #expect(VerticalTabs.ageText(since: nil, now: now) == nil)
        #expect(VerticalTabs.ageText(since: now.addingTimeInterval(-30), now: now) == "now")
        #expect(VerticalTabs.ageText(since: now.addingTimeInterval(-150), now: now) == "2m")
        #expect(VerticalTabs.ageText(since: now.addingTimeInterval(-3 * 3600 - 5), now: now) == "3h")
        #expect(VerticalTabs.ageText(since: now.addingTimeInterval(-2 * 86_400), now: now) == "2d")
    }

    // MARK: Pins

    @Test func pinAppendsToEndAndUnpinRemoves() {
        let tabs = (0..<4).map { tab($0) }
        var pins = VerticalTabs.Pins()
        pins.pin(tabs[2], among: tabs)
        pins.pin(tabs[0], among: tabs)
        #expect(pins.keys == ["s2", "s0"])

        // Pinning twice is a no-op.
        pins.pin(tabs[2], among: tabs)
        #expect(pins.keys == ["s2", "s0"])

        pins.toggle(tabs[2], among: tabs)
        #expect(pins.keys == ["s0"])
        #expect(!pins.isPinned(tabs[2], among: tabs))
        #expect(pins.isPinned(tabs[0], among: tabs))
    }

    @Test func pinnedReorderKeepsHiddenPinsInPlace() {
        let tabs = (0..<3).map { tab($0) }
        // "gone" belongs to a tab in another window or not yet restored.
        var pins = VerticalTabs.Pins(keys: ["s0", "gone", "s1", "s2"])
        let visible = VerticalTabs.sections(tabs: tabs, pins: pins.keys).pinned
        pins.move(visible: visible, among: tabs, fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(pins.keys == ["s2", "gone", "s0", "s1"])
    }

    @Test func pinFollowsItsTabWhenASplitMovesToANewTab() {
        // Tab 0 has surfaces A and B and is pinned by A. A then moves to a new tab 1.
        var old = tab(0, surfaces: ["B"])
        old.claimedPinKey = "A"
        let moved = tab(1, surfaces: ["A"])
        let matches = VerticalTabs.pinMatches(tabs: [old, moved], pins: ["A"])
        #expect(matches.map(\.tab) == [id(0)])

        var pins = VerticalTabs.Pins(keys: ["A"])
        pins.rekey(old: "A", new: "B")
        #expect(pins.keys == ["B"])
        #expect(VerticalTabs.sections(tabs: [old, moved], pins: pins.keys).pinned.map(\.id) == [id(0)])
    }

    @Test func pinMatchesAnySurfaceAfterRestore() {
        let restored = tab(0, surfaces: ["B", "A"])
        #expect(VerticalTabs.sections(tabs: [restored], pins: ["A"]).pinned.map(\.id) == [id(0)])
    }

    // MARK: Sections

    @Test func sectionsNeverDuplicateTabs() {
        let tabs = (0..<8).map { tab($0, selected: $0 == 2) }
        let sections = VerticalTabs.sections(tabs: tabs, pins: ["s1", "s7"])

        #expect(ids(sections.pinned) == [id(1), id(7)])
        #expect(ids(sections.open) == [0, 2, 3, 4, 5, 6].map(id))

        let all = ids(sections.pinned + sections.open)
        #expect(all.count == tabs.count)
        #expect(Set(all).count == tabs.count)
    }

    @Test func selectingNeverMovesATab() {
        // Open keeps tab group order whichever tab is (or was) selected:
        // nothing leaves Open for a Recents section any more.
        let order = (0..<6).map(id)
        for selected in 0..<6 {
            let tabs = (0..<6).map { tab($0, selected: $0 == selected) }
            let sections = VerticalTabs.sections(tabs: tabs, pins: ["s5"])
            #expect(ids(sections.pinned) == [id(5)])
            #expect(ids(sections.open) == Array(order.prefix(5)))
            #expect(ids(sections.visual) == ids(sections.numbered))
        }
    }

    @Test func previousAndNextFollowSidebarOrder() {
        // Pinned [3], Open [0, 1, 2, 4]; tab 2 is selected.
        let tabs = [tab(0), tab(1), tab(2, selected: true), tab(3), tab(4)]
        let sections = VerticalTabs.sections(tabs: tabs, pins: ["s3"])
        #expect(ids(sections.visual) == [id(3), id(0), id(1), id(2), id(4)])
        #expect(sections.tab(for: .next)?.id == id(4))
        #expect(sections.tab(for: .previous)?.id == id(1))

        func step(_ selected: Int, _ shortcut: VerticalTabs.Shortcut) -> ObjectIdentifier? {
            var copy = sections
            for keyPath in [\VerticalTabs.Sections.pinned, \.open] {
                copy[keyPath: keyPath] = copy[keyPath: keyPath].map { tab in
                    var tab = tab
                    tab.isSelected = tab.id == id(selected)
                    return tab
                }
            }
            return copy.tab(for: shortcut)?.id
        }
        // Pinned → Open, both ways, wrapping at the ends.
        #expect(step(3, .next) == id(0))
        #expect(step(0, .previous) == id(3))
        #expect(step(4, .next) == id(3))
        #expect(step(3, .previous) == id(4))
        // Nothing selected: the first row.
        #expect(step(11, .next) == id(3))
        #expect(sections.tab(for: .number(2))?.id == id(0))
        #expect(sections.tab(for: .last)?.id == id(4))
        #expect(VerticalTabs.Sections().tab(for: .next) == nil)
    }

    @Test func pinnedFollowPinOrderNotTabOrder() {
        let tabs = (0..<3).map { tab($0) }
        let sections = VerticalTabs.sections(tabs: tabs, pins: ["s2", "s0"])
        #expect(ids(sections.pinned) == [id(2), id(0)])
    }

    @Test func shortcutsNumberPinnedThenOpen() {
        let tabs = [tab(0), tab(1), tab(2, selected: true), tab(3), tab(4)]
        let sections = VerticalTabs.sections(tabs: tabs, pins: ["s4"])

        #expect(sections.tab(for: .number(1))?.id == id(4))
        #expect(sections.tab(for: .number(2))?.id == id(0))
        #expect(sections.tab(for: .number(4))?.id == id(2))
        #expect(sections.tab(for: .number(5))?.id == id(3))
        // Past the end selects the last numbered tab.
        #expect(sections.tab(for: .number(9))?.id == id(3))
        #expect(sections.tab(for: .number(0)) == nil)

        #expect(sections.shortcutNumber(for: id(4)) == 1)
        #expect(sections.shortcutNumber(for: id(1)) == 3)
        #expect(sections.shortcutNumber(for: id(3)) == 5)
    }

    // MARK: History drawer

    private func entry(_ index: Int, color: VerticalTabs.GroupColor? = nil, other: Bool = false)
        -> VerticalTabs.HistoryEntry {
        .init(id: id(index), title: "tab \(index)", groupColor: color, inOtherWindow: other)
    }

    @Test func historyRowsAreNewestFirstWithRoles() {
        // TabHistory [0, 1, 2, 3, 4] (oldest first), current 2.
        let state = VerticalTabs.HistoryState(
            entries: (0..<5).map { entry($0) }, current: 2, canGoBack: true, canGoForward: true)
        #expect(state.rows.map(\.id) == [4, 3, 2, 1, 0].map(id))
        #expect(state.rows.map(\.entryIndex) == [4, 3, 2, 1, 0])
        #expect(state.rows.map(\.role) == [.forward, .forward, .current, .back, .back])
        #expect(state.currentID == id(2))
        #expect(state.currentRow == 2)
        #expect(state.position! == (3, 5))
    }

    @Test func historyRowsSkipClosedTabsButKeepEntryIndices() {
        let state = VerticalTabs.HistoryState(
            entries: [entry(0, color: .teal), nil, entry(2, other: true)], current: 2,
            canGoBack: true, canGoForward: false)
        #expect(state.rows.map(\.entryIndex) == [2, 0])
        #expect(state.rows.map(\.role) == [.current, .back])
        #expect(state.rows.last?.entry.groupColor == .teal)
        #expect(state.rows.first?.entry.inOtherWindow == true)
        #expect(state.position! == (2, 2))
    }

    @Test func emptyHistoryHasNoPosition() {
        let state = VerticalTabs.HistoryState(entries: [], current: -1, canGoBack: false, canGoForward: false)
        #expect(state.rows.isEmpty)
        #expect(state.position == nil)
        #expect(state.currentID == nil)
        #expect(state == VerticalTabs.HistoryState())
    }

    @Test func historyIndicatorAndDwellKeysParse() throws {
        let defaults = VerticalTabsSettings.ConfigValues(try TemporaryConfig(""))
        #expect(defaults.historyDisplay == VerticalTabs.HistoryDisplay())
        #expect(defaults.tabHistoryVisitDwell == 2)
        #expect(defaults.tabHistorySettleDelay == 4)
        #expect(defaults.tabHistoryCommitOnInput)
        #expect(!defaults.tabHistoryCommitOnScroll)

        let values = VerticalTabsSettings.ConfigValues(try TemporaryConfig("""
        vertical-tabs-history-show-status = false
        vertical-tabs-history-show-group-dot = false
        vertical-tabs-history-show-project-icons = true
        vertical-tabs-history-show-platform-icons = true
        vertical-tabs-history-show-folders = true
        vertical-tabs-history-show-idle-time = false
        tab-history-visit-dwell = 120
        tab-history-commit-on-input = false
        tab-history-commit-on-scroll = true
        tab-history-settle-delay = 1.5
        """))
        #expect(values.historyDisplay == .init(
            showStatus: false, showGroupDot: false, showProjectIcons: true, showPlatformIcons: true,
            showFolders: true, showIdleTime: false))
        #expect(values.tabHistoryVisitDwell == 60)
        #expect(!values.tabHistoryCommitOnInput)
        #expect(values.tabHistoryCommitOnScroll)
        #expect(values.tabHistorySettleDelay == 1.5)
    }

    @Test func historyStatusIndicatorPicksTheLoudestMark() {
        var entry = entry(0)
        var display = VerticalTabs.HistoryDisplay()
        #expect(entry.statusIndicator(display) == nil)  // no dead gray dot
        entry.status = .idle
        #expect(entry.statusIndicator(display) == nil)
        entry.edge = .activity
        #expect(entry.statusIndicator(display) == .activity)
        display.activityIndicator = false
        #expect(entry.statusIndicator(display) == nil)
        entry.bell = true
        #expect(entry.statusIndicator(display) == .bell)
        entry.status = .unread
        #expect(entry.statusIndicator(display) == .unread)
        display.unreadStyle = .none
        #expect(entry.statusIndicator(display) == .bell)
        display.unreadStyle = .wash
        entry.status = .working
        entry.edge = .unread
        #expect(entry.statusIndicator(display) == .status(.working))
        #expect(entry.showsUnreadWash(display))
        display.unreadStyle = .bar
        #expect(!entry.showsUnreadWash(display))
        display.showStatus = false
        #expect(entry.statusIndicator(display) == nil)
    }

    @Test func historyColumnsAreSharedAndOnlyWhenUsed() {
        var plain = entry(0)
        plain.age = "3m"
        var rich = entry(1, color: .teal, other: true)
        rich.status = .awaiting
        rich.folder = "ghostty"
        rich.projectIcon = .init(source: .emoji("👻"), project: "ghostty")
        let state = VerticalTabs.HistoryState(
            entries: [plain, rich], current: 1, canGoBack: true, canGoForward: false, hasPendingVisit: true)
        #expect(state.hasPendingVisit)

        let none = VerticalTabs.HistoryState(
            entries: [plain], current: 0, canGoBack: false, canGoForward: false
        ).columns(.init(showStatus: true, showGroupDot: true, showProjectIcons: true, showFolders: true))
        #expect(none == .init(age: true))

        let all = state.columns(.init(
            showProjectIcons: true, showPlatformIcons: true, showFolders: true))
        #expect(all == .init(groupBar: true, status: true, platform: true, projectIcon: true,
                             otherWindow: true, folder: true, age: true))
        let off = state.columns(.init(showStatus: false, showGroupDot: false, showIdleTime: false))
        #expect(off == .init(otherWindow: true))
    }

    @Test func narrowHistoryDropsFolderThenAge() {
        func tier(_ width: CGFloat) -> VerticalTabs.HistoryWidthTier {
            .fitting(width: width, fixed: 40, titleFloor: 70, folder: 70, age: 25)
        }
        #expect(tier(300) == .full)
        #expect(tier(205) == .full)
        #expect(tier(204) == .age)
        #expect(tier(135) == .age)
        #expect(tier(134) == .bare)

        let metrics = VerticalTabsHistoryDrawer.Metrics(sidebarFontSize: 13)
        let columns = VerticalTabs.HistoryColumns(status: true, folder: true, age: true)
        let narrow = VerticalTabsHistoryDrawer.RowLayout(
            metrics: metrics, columns: columns, display: .init(), width: 160)
        #expect(!narrow.showsFolder)
        #expect(narrow.showsAge)
        let wide = VerticalTabsHistoryDrawer.RowLayout(
            metrics: metrics, columns: columns, display: .init(), width: 300)
        #expect(wide.showsFolder && wide.showsAge)
    }

    @Test func historyDragCanExceedBothConfiguredLimits() {
        let metrics = VerticalTabsHistoryDrawer.Metrics(sidebarFontSize: 13)
        let header = VerticalTabsHistoryDrawer.HeaderMetrics(rowFontSize: metrics.fontSize).height
        func viewport(_ height: CGFloat, rows: Int = 30) -> VerticalTabsHistoryDrawer.Viewport {
            .init(metrics: metrics, headerHeight: header, sidebarHeight: height, rows: rows, defaultRows: 6, defaultShare: 0.35)
        }
        let tall = viewport(600)
        #expect(tall.height(preferred: nil) == 6 * metrics.rowHeight + metrics.listBottomPadding)
        let short = viewport(320)
        #expect(short.height(preferred: nil) + header == 112)

        #expect(tall.changedHeight(350, replacing: nil) == 350)
        #expect(tall.height(preferred: 350) == 350)
        #expect(tall.height(preferred: 5_000) + header == 470)
        #expect(viewport(600, rows: 8).height(preferred: 350) == 8 * metrics.rowHeight + metrics.listBottomPadding)
        #expect(tall.height(preferred: 0) == metrics.rowHeight)
        #expect(viewport(120).height(preferred: 500) == metrics.rowHeight)
        #expect(viewport(600, rows: 0).height(preferred: 500) == 0)
    }

    @Test func cappedHistoryDragPreservesTheSavedPreference() {
        withFreshDefaults { defaults in
            let settings = VerticalTabsSettings(defaults: defaults)
            settings.applyConfig(.init())
            settings.setHistoryHeight(350)
            let metrics = VerticalTabsHistoryDrawer.Metrics(sidebarFontSize: 13)
            let header = VerticalTabsHistoryDrawer.HeaderMetrics(rowFontSize: metrics.fontSize).height
            let short = VerticalTabsHistoryDrawer.Viewport(
                metrics: metrics, headerHeight: header, sidebarHeight: 280, rows: 30, defaultRows: 6, defaultShare: 0.35)
            let tall = VerticalTabsHistoryDrawer.Viewport(
                metrics: metrics, headerHeight: header, sidebarHeight: 600, rows: 30, defaultRows: 6, defaultShare: 0.35)
            let fewRows = VerticalTabsHistoryDrawer.Viewport(
                metrics: metrics, headerHeight: header, sidebarHeight: 600, rows: 3, defaultRows: 6, defaultShare: 0.35)

            let start = short.height(preferred: settings.historyHeight)
            #expect(start < 350)
            #expect(short.changedHeight(start + 10, replacing: settings.historyHeight) == nil)
            #expect(fewRows.changedHeight(200, replacing: settings.historyHeight) == nil)
            #expect(tall.height(preferred: settings.historyHeight) == 350)
            #expect(short.changedHeight(start - 15, replacing: settings.historyHeight) == start - 15)

            settings.reloadFromDefaults()
            #expect(settings.historyHeight == 350)
        }
    }

    @Test func draggingUpAtTheShortWindowCapPreservesTheDefaultHeight() {
        let metrics = VerticalTabsHistoryDrawer.Metrics(sidebarFontSize: 13)
        let header = VerticalTabsHistoryDrawer.HeaderMetrics(rowFontSize: metrics.fontSize).height
        let viewport = VerticalTabsHistoryDrawer.Viewport(
            metrics: metrics, headerHeight: header, sidebarHeight: 400, rows: 30, defaultRows: 20, defaultShare: 0.75)
        let start = viewport.height(preferred: nil)
        #expect(start + header == 270)
        #expect(viewport.changedHeight(start + 30, replacing: nil) == nil)
    }

    @MainActor @Test func historyPeekOnlyHandlesPlainEscapeWithoutEditingRenameState() throws {
        let store = VerticalTabsStore()
        store.isHistoryPeeking = true
        store.renamingID = .tab(id(0))
        let group = UUID()
        store.renamingGroupID = group

        func keyEvent(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode))
        }

        for modifier: NSEvent.ModifierFlags in [.command, .option, .control, .shift, [.command, .shift]] {
            #expect(!HistoryPeekMonitor.isPlainEscape(try keyEvent(53, modifiers: modifier)))
        }
        #expect(!HistoryPeekMonitor.isPlainEscape(try keyEvent(36)))
        #expect(HistoryPeekMonitor.isPlainEscape(try keyEvent(53)))
        #expect(store.dismissHistoryPeek())
        #expect(!store.isHistoryPeeking)
        #expect(!store.dismissHistoryPeek())
        #expect(store.renamingID == .tab(id(0)))
        #expect(store.renamingGroupID == group)
    }

    @Test func historyDrawerPinAndHeightPersistAndReset() {
        withFreshDefaults { defaults in
            defaults.set(true, forKey: "VerticalTabsHistoryCollapsed")
            let settings = VerticalTabsSettings(defaults: defaults)
            #expect(!settings.historyPinned)
            #expect(settings.historyHeight == nil)

            settings.historyPinned = true
            settings.setHistoryHeight(56)
            let restored = VerticalTabsSettings(defaults: defaults)
            #expect(restored.historyPinned)
            #expect(restored.historyHeight == 56)

            restored.historyPinned = false
            restored.setHistoryHeight(nil)
            settings.reloadFromDefaults()
            #expect(!settings.historyPinned)
            #expect(settings.historyHeight == nil)
        }
    }

    @Test func historyLimitChangesTakeOverFromTheDraggedHeight() throws {
        let legacy = try TemporaryConfig("vertical-tabs-recents-limit = 7")
        let explicit = try TemporaryConfig("""
        vertical-tabs-recents-limit = 7
        vertical-tabs-history-limit = 12
        """)
        let changedWhileClosed = try TemporaryConfig("vertical-tabs-recents-limit = 9")

        withFreshDefaults { defaults in
            let settings = VerticalTabsSettings(defaults: defaults)
            settings.applyConfig(.init(legacy))
            settings.setHistoryHeight(50)
            settings.applyConfig(.init(historyLimit: 7, historyFontSize: 15))
            #expect(settings.historyHeight == 50)

            let relaunched = VerticalTabsSettings(defaults: defaults)
            relaunched.applyConfig(.init(legacy))
            #expect(relaunched.historyHeight == 50)

            relaunched.applyConfig(.init(explicit))
            #expect(relaunched.historyHeight == nil)
            relaunched.setHistoryHeight(60)
            let changed = VerticalTabsSettings(defaults: defaults)
            changed.applyConfig(.init(changedWhileClosed))
            #expect(changed.historyHeight == nil)
            changed.applyConfig(.init(explicit))
            #expect(changed.historyHeight == nil)
        }
    }

    @Test func changingHistoryLimitClearsAnOverrideMirroredFromAnotherConfig() {
        withFreshDefaults { defaults in
            let settings = VerticalTabsSettings(defaults: defaults)
            settings.applyConfig(.init(historyLimit: 8))
            let other = VerticalTabsSettings(defaults: defaults)
            other.applyConfig(.init(historyLimit: 10))
            other.setHistoryHeight(40)

            settings.reloadFromDefaults()
            #expect(settings.historyHeight == nil)
            settings.applyConfig(.init(historyLimit: 10))
            let reopened = VerticalTabsSettings(defaults: defaults)
            reopened.applyConfig(.init(historyLimit: 10))
            #expect(reopened.historyHeight == nil)
        }
    }

    @Test func historyDrawerMetricsScaleFromOverride() {
        for size: CGFloat in [12, 13, 14, 16, 20, 32] {
            let m = VerticalTabsHistoryDrawer.Metrics(sidebarFontSize: size)
            #expect((10...11).contains(m.fontSize))
            #expect((18...20).contains(m.rowHeight))
            #expect((30...31).contains(VerticalTabsHistoryDrawer.HeaderMetrics(rowFontSize: m.fontSize).height))
        }
        let small = VerticalTabsHistoryDrawer.Metrics(sidebarFontSize: 32, override: 7)
        let large = VerticalTabsHistoryDrawer.Metrics(sidebarFontSize: 12, override: 28)
        #expect(small.fontSize == 7)
        #expect(large.fontSize == 28)
        let header = { (m: VerticalTabsHistoryDrawer.Metrics) in VerticalTabsHistoryDrawer.HeaderMetrics(rowFontSize: m.fontSize) }
        #expect(header(large).height > header(small).height)
        #expect(header(large).fontSize > header(small).fontSize)
        #expect(large.rowHeight > small.rowHeight)
        #expect(large.rowPadding > small.rowPadding)
    }

    @Test func shortcutsMatchGhosttyDefaultsWithCmd9AsLastTab() {
        // Ghostty binds Cmd+1..8 to goto_tab:1..8 and Cmd+9 to last_tab.
        let tabs = (0..<12).map { tab($0) }
        let sections = VerticalTabs.sections(tabs: tabs, pins: ["s11"])
        // numbered: 11, 0, 1, ..., 10
        #expect(sections.shortcutNumber(for: id(11)) == 1)
        #expect(sections.shortcutNumber(for: id(6)) == 8)
        #expect(sections.shortcutNumber(for: id(7)) == nil)
        #expect(sections.shortcutNumber(for: id(10)) == 9)
        #expect(sections.tab(for: .last)?.id == id(10))
        #expect(sections.tab(for: .number(8))?.id == id(6))

        // With exactly nine rows, the ninth row is both goto_tab:9 and last_tab.
        let nine = VerticalTabs.sections(tabs: Array(tabs.prefix(9)), pins: [])
        #expect(nine.shortcutNumber(for: id(8)) == 9)
        #expect(nine.tab(for: .last)?.id == id(8))

        // Fewer than nine: no 9 label, last_tab still picks the last row.
        let three = VerticalTabs.sections(tabs: Array(tabs.prefix(3)), pins: [])
        #expect(three.shortcutNumber(for: id(2)) == 3)
        #expect(three.tab(for: .last)?.id == id(2))
    }

    @Test(arguments: [0, 1, 3, 8, 9, 10, 12])
    func shortcutNumbersMatchPerTabLookup(count: Int) {
        let tabs = (0..<count).map { tab($0) }
        for pins in [[], ["s2"], ["s11", "s0"]] {
            let sections = VerticalTabs.sections(tabs: tabs, pins: pins)
            let all = sections.shortcutNumbers()
            for tab in tabs {
                // Reference: the original index-based rule.
                let list = sections.numbered
                let index = list.firstIndex { $0.id == tab.id }
                let expected: Int? = index.flatMap { $0 < 8 ? $0 + 1 : ($0 == list.count - 1 ? 9 : nil) }
                #expect(all[tab.id] == expected)
                #expect(sections.shortcutNumber(for: tab.id) == expected)
            }
        }
    }

    @Test func pinnedFirstOrderRepairsDriftedNativeOrder() {
        // A new tab opened next to pinned P1 lands between the pinned tabs.
        let p1 = tab(0), new = tab(1), p2 = tab(2), open = tab(3)
        let drifted = [p1, new, p2, open]
        #expect(VerticalTabs.pinnedFirstOrder(tabs: drifted, pins: ["s0", "s2"]) == [id(0), id(2), id(1), id(3)])

        // Already pinned-first (in pin order): nothing to do.
        #expect(VerticalTabs.pinnedFirstOrder(tabs: [p1, p2, new, open], pins: ["s0", "s2"]) == nil)
        #expect(VerticalTabs.pinnedFirstOrder(tabs: drifted, pins: []) == nil)

        // Pin order wins over native order among pinned tabs.
        #expect(VerticalTabs.pinnedFirstOrder(tabs: [p1, p2, new], pins: ["s2", "s0"]) == [id(2), id(0), id(1)])
    }

    @Test func groupOrderPutsPinnedFirst() {
        let tabs = (0..<5).map { tab($0) }
        let order = VerticalTabs.groupOrder(tabs: tabs, pins: ["s3", "s1"])
        #expect(order == [id(3), id(1), id(0), id(2), id(4)])
    }

    @Test func movingASubsetKeepsOtherSlots() {
        let order = ["p", "a", "r", "b", "c"]
        let moved = VerticalTabs.move(["a", "b", "c"], in: order, fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(moved == ["p", "c", "r", "a", "b"])
    }

    // MARK: Close Idle Tabs

    @Test func closeIdlePresetsParseFromConfigAndReload() throws {
        typealias Preset = VerticalTabsSettings.IdlePreset
        #expect(Preset.defaults.map(\.interval) == [3_600, 14_400, 28_800, 86_400, 604_800])
        #expect(Preset.parse("") == Preset.defaults)
        #expect(Preset.parse("no, 0h, 2s, -3m, 1.5h") == Preset.defaults)

        let first = try TemporaryConfig("vertical-tabs-close-idle-presets = 1m, 30M, junk, 4h, 240m, 1d")
        let second = try TemporaryConfig("vertical-tabs-close-idle-presets = 2d")
        #expect(first.errors.isEmpty)
        #expect(first.verticalTabsCloseIdlePresets.map(\.interval) == [60, 1_800, 14_400, 86_400])
        #expect(first.verticalTabsCloseIdlePresets.map(\.label) == [
            "Older than 1 minute", "Older than 30 minutes", "Older than 4 hours", "Older than 1 day",
        ])
        withFreshDefaults { defaults in
            let settings = VerticalTabsSettings(defaults: defaults)
            settings.applyConfig(.init(first))
            #expect(settings.config.closeIdlePresets == first.verticalTabsCloseIdlePresets)
            settings.applyConfig(.init(second))
            #expect(settings.config.closeIdlePresets.map(\.label) == ["Older than 2 days"])
        }
    }

    @Test func closeIdleTabsProtectsPinnedSelectedWorkingAndAwaitingTabs() {
        let now = Date(timeIntervalSince1970: 100_000)
        var tabs = (0..<10).map { tab($0) }
        for index in tabs.indices { tabs[index].idleSince = now.addingTimeInterval(-5_000) }
        tabs[1].isSelected = true
        tabs[2].agent = VerticalTabs.Agent.summary(of: [.init(key: "working", status: .working)])
        tabs[3].agent = VerticalTabs.Agent.summary(of: [.init(key: "awaiting", status: .awaiting)])
        tabs[4].idleSince = now.addingTimeInterval(-3_599)
        tabs[5].idleSince = now.addingTimeInterval(-3_600)
        tabs[6].idleSince = nil
        tabs[7].agent = VerticalTabs.Agent.summary(of: [.init(key: "unread", status: .idle, unread: true)])
        var sections = VerticalTabs.sections(tabs: tabs, pins: ["s0"])
        sections.hidden = [id(8)] // A collapsed tab is still eligible.
        #expect(sections.idleTabIDs(olderThan: 3_600, now: now, selectedID: id(9)) == [id(5), id(7), id(8)])
        #expect(sections.idleTabIDs(olderThan: 5_001, now: now, selectedID: id(9)).isEmpty)
    }

    @Test func closeIdleTabsProtectsErroredTabs() {
        let now = Date(timeIntervalSince1970: 100_000)
        var tabs = (0..<5).map { tab($0) }
        for index in tabs.indices { tabs[index].idleSince = now.addingTimeInterval(-5_000) }
        tabs[1].agent = VerticalTabs.Agent.summary(of: [.init(key: "e", status: .error, errorDetail: "boom")])
        // The error outranks its working sibling, which must still keep the tab.
        tabs[2].agent = VerticalTabs.Agent.summary(of: [
            .init(key: "w", status: .working), .init(key: "e2", status: .error),
        ])
        tabs[3].agent = VerticalTabs.Agent.summary(of: [.init(key: "i", status: .idle)])
        #expect(tabs[2].agent?.display == .error)
        let sections = VerticalTabs.sections(tabs: tabs, pins: [])
        #expect(sections.idleTabIDs(olderThan: 3_600, now: now, selectedID: nil) == [id(0), id(3), id(4)])
    }
}
