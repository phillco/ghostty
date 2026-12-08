import AppKit
import Darwin
import Foundation
import SwiftUI
import Testing
@testable import Ghostty

/// `agentd` integration: wire parsing, split matching, aggregation, the age
/// slot, reply acknowledgement and the socket client.
struct VerticalTabsAgentTests {
    typealias Agent = VerticalTabs.Agent

    private func frame(_ json: String) throws -> Agent.Frame {
        try #require(Agent.Frame.decode(Data(json.utf8)))
    }

    private static let stage1Snapshot = """
    {"type":"snapshot","v":1,"seq":1,"host":"laptop","sessions":[{"key":"claude://laptop/default/a",\
    "provider":"claude","host":"laptop","account":"default","nativeId":"a","peerName":"cc-a","cwd":"/x",\
    "projectKey":"~/x","title":"Fix","status":"working","awaitingKind":"","turnSinceMs":1795364000000,\
    "lastPromptMs":null,"lastReplyMs":1795363800000,"lastReplyId":"r1","unread":false}],\
    "attachments":[{"sessionKey":"claude://laptop/default/a","frontend":"cli","pids":[123],"ttys":["ttys004"]}],\
    "userState":{"ackedReplyId":{}}}
    """

    // MARK: Parsing

    @Test func parsesStage1SnapshotWithoutNoteOrJobs() throws {
        var state = Agent.Snapshot()
        #expect(state.apply(try frame(Self.stage1Snapshot)))
        let session = try #require(state.sessions["claude://laptop/default/a"])
        #expect(session.status == .working)
        #expect(session.turnSinceMs == 1_795_364_000_000)
        #expect(session.lastPromptMs == nil)
        #expect(session.lastReplyId == "r1")
        #expect(session.nativeId == "a" && session.peerName == "cc-a")
        #expect(session.note == nil)
        #expect(session.childJobs.isEmpty)
        #expect(state.attachments.first?.ttys == ["ttys004"])
    }

    @Test func parsesStage2NoteAndChildJobs() throws {
        let json = """
        {"type":"snapshot","v":1,"seq":2,"sessions":[{"key":"k","status":"idle","unread":true,\
        "note":{"state":"waiting","text":"Codex reviewing","progress":"1/3","icon":"⏳","updatedAtMs":5,"stale":false},\
        "childJobs":[{"name":"agentd-stage2","agent":"claude","status":"running","startedAtMs":7}]}],"attachments":[]}
        """
        var state = Agent.Snapshot()
        state.apply(try frame(json))
        let session = try #require(state.sessions["k"])
        #expect(session.note == Agent.Note(
            state: "waiting", text: "Codex reviewing", progress: "1/3", icon: "⏳", updatedAtMs: 5, stale: false))
        #expect(session.childJobs == [Agent.ChildJob(
            name: "agentd-stage2", agent: "claude", status: "running", startedAtMs: 7)])
    }

    @Test func decodesHasNewActivityDefaultingToFalse() throws {
        var state = Agent.Snapshot()
        state.apply(try frame(#"""
        {"type":"snapshot","sessions":[{"key":"a","status":"working","hasNewActivity":true},\#
        {"key":"b","status":"idle"},{"key":"c","status":"idle","hasNewActivity":null}]}
        """#))
        #expect(state.sessions["a"]?.hasNewActivity == true)
        #expect(state.sessions["b"]?.hasNewActivity == false)
        #expect(state.sessions["c"]?.hasNewActivity == false)
    }

    @Test func decodesHasDraftFromTheFlagOrADraftObject() throws {
        var state = Agent.Snapshot()
        state.apply(try frame(#"""
        {"type":"snapshot","sessions":[{"key":"flag","status":"idle","hasDraft":true},\#
        {"key":"legacy","status":"idle","draft":{"text":"half a thought","generation":3}},\#
        {"key":"neither","status":"idle"},{"key":"off","status":"idle","hasDraft":false,"draft":null}]}
        """#))
        #expect(state.sessions["flag"]?.hasDraft == true)
        #expect(state.sessions["legacy"]?.hasDraft == true)
        #expect(state.sessions["neither"]?.hasDraft == false)
        #expect(state.sessions["off"]?.hasDraft == false)
    }

    @Test func anySplitsDraftMarksTheTab() throws {
        var drafting = session("b", .idle)
        drafting.hasDraft = true
        let summary = try #require(Agent.summary(of: [session("a", .working), drafting]))
        #expect(summary.badge.hasDraft)
        #expect(summary.details.contains("Unsent draft"))
        // A draft alone draws no note badge: the pencil is its own mark.
        #expect(summary.badge.isEmpty)
        let clean = try #require(Agent.summary(of: [session("a", .working), session("b", .idle)]))
        #expect(!clean.badge.hasDraft)
        #expect(!clean.details.contains("Unsent draft"))
    }

    @Test func draftSurvivesUnknownTurnStatus() throws {
        var drafting = session("a", .unknown)
        drafting.hasDraft = true
        let sessions = [drafting, session("b", .unknown)]
        // No turn sample yet: no summary, but the draft still marks the row.
        #expect(Agent.summary(of: sessions) == nil)
        #expect(Agent.hasDraft(sessions))
        let row = Agent.rowBadge(summary: Agent.summary(of: sessions), hasDraft: Agent.hasDraft(sessions))
        #expect(row.badge.hasDraft)
        #expect(row.badge.isEmpty)
        #expect(row.details == ["Unsent draft"])
        let clean = Agent.rowBadge(summary: nil, hasDraft: Agent.hasDraft([session("b", .unknown)]))
        #expect(!clean.badge.hasDraft)
        #expect(clean.details.isEmpty)
        // A known split's summary wins, draft included.
        let known = try #require(Agent.summary(of: [session("c", .idle), drafting]))
        #expect(Agent.rowBadge(summary: known, hasDraft: true).badge == known.badge)
    }

    @Test func draftStyleConfigKeyDefaultsToIconAndLiveReloads() throws {
        let config = try TemporaryConfig("")
        #expect(VerticalTabsSettings.ConfigValues(config).draftStyle == .icon)
        for style in VerticalTabsSettings.DraftStyle.allCases {
            try config.reload("vertical-tabs-draft-style = \(style.rawValue)")
            #expect(VerticalTabsSettings.ConfigValues(config).draftStyle == style)
        }
        typealias Style = VerticalTabsSettings.DraftStyle
        #expect(Style.allCases.filter(\.showsIcon) == [.icon, .both])
        #expect(Style.allCases.filter(\.italicizes) == [.italic, .both])
    }

    @Test func decodesErrorStatusAndDetail() throws {
        var state = Agent.Snapshot()
        state.apply(try frame(#"""
        {"type":"snapshot","sessions":[{"key":"a","status":"error","errorDetail":"API 529: overloaded"},\#
        {"key":"b","status":"error"},{"key":"c","status":"idle","errorDetail":null}]}
        """#))
        #expect(state.sessions["a"]?.status == .error)
        #expect(state.sessions["a"]?.errorDetail == "API 529: overloaded")
        #expect(state.sessions["b"]?.status == .error)
        #expect(state.sessions["b"]?.errorDetail == "")
        #expect(state.sessions["c"]?.errorDetail == "")
    }

    @Test func unknownStatusAndMissingFieldsDecodeLeniently() throws {
        var state = Agent.Snapshot()
        state.apply(try frame(#"{"type":"snapshot","sessions":[{"key":"k","status":"napping"}]}"#))
        #expect(state.sessions["k"]?.status == .unknown)
        #expect(state.attachments.isEmpty)
        #expect(Agent.Frame.decode(Data("not json".utf8)) == nil)
    }

    @Test func deltasUpsertRemoveAndReplaceAttachments() throws {
        var state = Agent.Snapshot()
        state.apply(try frame(Self.stage1Snapshot))
        // No attachments key: they stay.
        #expect(state.apply(try frame(
            #"{"type":"delta","seq":2,"sessionsUpsert":[{"key":"claude://laptop/default/a","status":"idle"}]}"#)))
        #expect(state.sessions["claude://laptop/default/a"]?.status == .idle)
        #expect(state.attachments.count == 1)
        // `[]` replaces them all.
        #expect(state.apply(try frame(#"{"type":"delta","seq":3,"attachments":[]}"#)))
        #expect(state.attachments.isEmpty)
        #expect(state.apply(try frame(#"{"type":"delta","seq":4,"sessionsRemove":["claude://laptop/default/a"]}"#)))
        #expect(state.isEmpty)
    }

    @Test func unchangedDeltaReportsNoChange() throws {
        var state = Agent.Snapshot()
        state.apply(try frame(Self.stage1Snapshot))
        #expect(!state.apply(try frame(Self.stage1Snapshot)))
        #expect(!state.apply(try frame(#"{"type":"ack","id":"x","ok":true}"#)))
    }

    @Test func ackReplyLineIsOneJSONLine() throws {
        let line = Agent.ackReplyLine(id: "1", key: "k", replyId: "r")
        #expect(line.last == 0x0A)
        let object = try #require(try JSONSerialization.jsonObject(with: line.dropLast()) as? [String: String])
        #expect(object == ["type": "ackReply", "id": "1", "key": "k", "replyId": "r"])
    }

    @Test func decodesTitleFields() throws {
        var state = Agent.Snapshot()
        state.apply(try frame(#"""
        {"type":"snapshot","sessions":[{"key":"a","manualTitle":true,"autoTitle":"Ghostty Italic Titles",\#
        "autoTitleState":"provisional","suggestedTitle":"CopyNav Compat"}],"attachments":[]}
        """#))
        let session = try #require(state.sessions["a"])
        #expect(session.manualTitle)
        #expect(session.autoTitle == "Ghostty Italic Titles")
        #expect(session.autoTitleState == "provisional")
        #expect(session.suggestedTitle == "CopyNav Compat")
    }

    @Test func titleFieldsDefaultWhenOmitted() throws {
        var state = Agent.Snapshot()
        state.apply(try frame(Self.stage1Snapshot))
        let session = try #require(state.sessions["claude://laptop/default/a"])
        #expect(!session.manualTitle)
        #expect(session.autoTitle.isEmpty && session.autoTitleState.isEmpty && session.suggestedTitle.isEmpty)
    }

    @Test func aTitleChangeIsADelta() throws {
        var state = Agent.Snapshot()
        state.apply(try frame(#"{"type":"snapshot","sessions":[{"key":"a","autoTitle":"Draft","autoTitleState":"provisional"}]}"#))
        #expect(state.apply(try frame(
            #"{"type":"delta","sessionsUpsert":[{"key":"a","autoTitle":"Draft","autoTitleState":"locked"}]}"#)))
        #expect(state.sessions["a"]?.autoTitleState == "locked")
    }

    @Test func decodesAutoTitleProvisional() throws {
        var state = Agent.Snapshot()
        state.apply(try frame(#"""
        {"type":"snapshot","sessions":[{"key":"a","autoTitle":"Draft","autoTitleProvisional":true},\#
        {"key":"b","autoTitle":"Settled"},\#
        {"key":"c","autoTitle":"Old Daemon Draft","autoTitleState":"provisional"},\#
        {"key":"d","autoTitle":"Rollout","autoTitleProvisional":false,"autoTitleState":"provisional"},\#
        {"key":"e","autoTitle":"Both","autoTitleProvisional":true,"autoTitleState":"provisional","autoTitleCleared":true}]}
        """#))
        let a = try #require(state.sessions["a"])
        #expect(a.autoTitleProvisional == true && a.isAutoTitleProvisional)
        // Omitted (agentd's omitempty false): settled, upright.
        let b = try #require(state.sessions["b"])
        #expect(b.autoTitleProvisional == nil && !b.isAutoTitleProvisional && !b.autoTitleCleared)
        // An older daemon: the legacy state still italicizes.
        #expect(try #require(state.sessions["c"]).isAutoTitleProvisional)
        // The new field wins over the legacy one.
        #expect(try #require(state.sessions["d"]).isAutoTitleProvisional == false)
        #expect(try #require(state.sessions["e"]).autoTitleCleared)
    }

    @Test func provisionalNeedsAnUnnamedSessionWithATitle() {
        #expect(!Agent.Session(key: "k", manualTitle: true, autoTitle: "A", autoTitleProvisional: true)
            .isAutoTitleProvisional)
        #expect(!Agent.Session(key: "k", autoTitle: " ", autoTitleProvisional: true).isAutoTitleProvisional)
        let title = Agent.tabTitle(
            terminalTitle: "Claude Code", hasCustomTitle: false,
            session: Agent.Session(key: "k", autoTitle: "Draft", autoTitleProvisional: true))
        #expect(title == .init(text: "Draft", isProvisional: true))
        // Ghostty's own rename still beats it.
        #expect(Agent.tabTitle(
            terminalTitle: "Mine", hasCustomTitle: true,
            session: Agent.Session(key: "k", autoTitle: "Draft", autoTitleProvisional: true)) == .init(text: "Mine"))
    }

    @Test func setTabGroupsLineIsOneJSONLine() throws {
        let line = Agent.setTabGroupsLine(id: "1", groups: [
            "claude://x/a": .init(id: "G1", name: "PopLab"), "codex://x/b": .init(id: "G2", name: ""),
        ])
        #expect(line.last == 0x0A)
        #expect(!line.dropLast().contains(0x0A))
        let object = try #require(try JSONSerialization.jsonObject(with: line.dropLast()) as? [String: Any])
        #expect(object["type"] as? String == "setTabGroups" && object["id"] as? String == "1")
        let groups = try #require(object["groups"] as? [String: [String: String]])
        #expect(groups == ["claude://x/a": ["id": "G1", "name": "PopLab"], "codex://x/b": ["id": "G2", "name": ""]])
        // An empty report clears this connection's groups, so it still carries the key.
        let empty = try #require(try JSONSerialization.jsonObject(
            with: Agent.setTabGroupsLine(id: "2", groups: [:]).dropLast()) as? [String: Any])
        #expect((empty["groups"] as? [String: Any])?.isEmpty == true)
    }

    @Test func tabGroupReportsStayWithinAgentdLimits() throws {
        // Long names and keys: unbounded this would be several MiB, past agentd's 1 MiB line.
        let name = String(repeating: "N", count: 500)
        var huge: [String: Agent.TabGroup] = [:]
        for i in 0..<6000 {
            huge["claude://host/default/\(String(format: "%05d", i))-" + String(repeating: "k", count: 200)] =
                .init(id: UUID().uuidString, name: name)
        }
        let bounded = Agent.boundedTabGroups(huge)
        #expect(!bounded.isEmpty && bounded.count <= Agent.maxTabGroups)
        #expect(bounded.values.allSatisfy { $0.name.count == Agent.maxTabGroupNameLength })
        let line = Agent.setTabGroupsLine(id: UUID().uuidString, groups: bounded)
        #expect(line.count < 1 << 20)
        // A stable cut: the first keys in order.
        let kept = Set(bounded.keys)
        let first = huge.keys.sorted().prefix(bounded.count)
        #expect(kept == Set(first))
        // Over the count limit alone.
        let many = Dictionary(uniqueKeysWithValues: (0..<5000).map { ("k\($0)", Agent.TabGroup(id: "G", name: "")) })
        #expect(Agent.boundedTabGroups(many).count == Agent.maxTabGroups)
        // Escapes: control characters cost 6 bytes each in JSON, quotes and slashes 2.
        let nasty = String(repeating: "\u{01}\"/\\", count: 15)
        var escaped: [String: Agent.TabGroup] = [:]
        for i in 0..<4096 {
            escaped["\u{01}\u{02}/\"\(i)" + String(repeating: "\u{1f}", count: 120)] = .init(id: "G", name: nasty)
        }
        let escapedLine = Agent.setTabGroupsLine(id: "x", groups: Agent.boundedTabGroups(escaped))
        #expect(escapedLine.count < 1 << 20, "\(escapedLine.count) bytes")
        for sample in ["plain", "a\"b", "x/y\\z", "\u{01}\n\t", "é✳", nasty] {
            let encoded = try JSONSerialization.data(withJSONObject: [sample])
            #expect(Agent.jsonLength(sample) >= encoded.count - 4, "\(sample)")  // minus `["` `"]`
        }
        // Small reports pass through untouched.
        let small: [String: Agent.TabGroup] = ["a": .init(id: "G", name: "Pod")]
        #expect(Agent.boundedTabGroups(small) == small)
    }

    @Test func tabGroupReportsMergeAcrossWindows() {
        let a: [String: Agent.TabGroup] = ["s1": .init(id: "A", name: "One"), "dup": .init(id: "Z", name: "Late")]
        let b: [String: Agent.TabGroup] = ["s2": .init(id: "B", name: "Two"), "dup": .init(id: "M", name: "Early")]
        let expected: [String: Agent.TabGroup] = [
            "s1": .init(id: "A", name: "One"), "s2": .init(id: "B", name: "Two"), "dup": .init(id: "M", name: "Early"),
        ]
        #expect(Agent.mergeTabGroups([a, b]) == expected)
        #expect(Agent.mergeTabGroups([b, a]) == expected)
        #expect(Agent.mergeTabGroups([[String: Agent.TabGroup]]()).isEmpty)
        // A rename lands in every window's sessions, not just the window that refreshed.
        let renamed = Agent.mergeTabGroups([a, b], names: ["A": "Renamed", "M": ""])
        #expect(renamed["s1"] == .init(id: "A", name: "Renamed"))
        #expect(renamed["dup"] == .init(id: "M", name: ""))
        #expect(renamed["s2"] == .init(id: "B", name: "Two"))
    }

    @Test(arguments: [Agent.TitleAction.accept, .dismiss, .clear])
    func resolveTitleLineIsOneJSONLine(action: Agent.TitleAction) throws {
        let line = Agent.resolveTitleLine(id: "1", key: "k", action: action)
        #expect(line.last == 0x0A)
        #expect(!line.dropLast().contains(0x0A))
        let object = try #require(try JSONSerialization.jsonObject(with: line.dropLast()) as? [String: String])
        #expect(object == ["type": "resolveTitle", "id": "1", "key": "k", "action": action.rawValue])
    }

    // MARK: Titles

    private func titled(
        manual: Bool = false, auto: String = "", state: String = "", suggested: String = ""
    ) -> Agent.Session {
        Agent.Session(
            key: "k", title: "session title", manualTitle: manual, autoTitle: auto,
            autoTitleState: state, suggestedTitle: suggested)
    }

    @Test func ghosttyRenameWinsOverEverything() {
        let title = Agent.tabTitle(
            terminalTitle: "My Rename", hasCustomTitle: true,
            session: titled(auto: "Auto", state: "provisional", suggested: "Pivot"))
        #expect(title == .init(text: "My Rename"))
    }

    @Test func aManuallyNamedSessionKeepsItsTitle() {
        let title = Agent.tabTitle(
            terminalTitle: "Named", hasCustomTitle: false,
            session: titled(manual: true, auto: "Auto", state: "provisional", suggested: "Pivot"))
        #expect(title == .init(text: "Named"))
    }

    @Test func aLockedAutoTitleIsUpright() {
        let title = Agent.tabTitle(
            terminalTitle: "Claude Code", hasCustomTitle: false, session: titled(auto: "Agentd Title Wire", state: "locked"))
        #expect(title == .init(text: "Agentd Title Wire", isProvisional: false))
    }

    @Test func aProvisionalAutoTitleIsItalic() {
        let title = Agent.tabTitle(
            terminalTitle: "Claude Code", hasCustomTitle: false, session: titled(auto: "Draft Title", state: "provisional"))
        #expect(title.text == "Draft Title")
        #expect(title.isProvisional)
    }

    @Test(arguments: ["", "weird"])
    func anyOtherStateIsUpright(state: String) {
        #expect(!Agent.tabTitle(terminalTitle: "t", hasCustomTitle: false, session: titled(auto: "A", state: state))
            .isProvisional)
    }

    @Test func noAutoTitleFallsBackToTheTerminal() {
        #expect(Agent.tabTitle(terminalTitle: "zsh", hasCustomTitle: false, session: nil) == .init(text: "zsh"))
        // Blank or provisional-without-text never italicizes the terminal title.
        #expect(Agent.tabTitle(
            terminalTitle: "zsh", hasCustomTitle: false, session: titled(auto: "  ", state: "provisional"))
            == .init(text: "zsh"))
    }

    // MARK: Frame-0 placeholder titles

    @Test func aPlaceholderBeforeAgentdKnowsTheSessionIsItalic() {
        let title = Agent.tabTitle(
            terminalTitle: "New Session in ghostty", hasCustomTitle: false, session: nil, isTerminalPlaceholder: true)
        #expect(title == .init(text: "New Session in ghostty", isProvisional: true))
    }

    @Test func aPlaceholderWithASessionButNoAutoTitleIsItalicAndKeepsItsSuggestion() {
        let title = Agent.tabTitle(
            terminalTitle: "Resuming gem-1…", hasCustomTitle: false, session: titled(suggested: "Pivot"),
            isTerminalPlaceholder: true)
        #expect(title == .init(
            text: "Resuming gem-1…", isProvisional: true, suggestion: .init(sessionKey: "k", title: "Pivot")))
    }

    @Test func aGhosttyRenameIsNeverAPlaceholder() {
        #expect(Agent.tabTitle(
            terminalTitle: "My Rename", hasCustomTitle: true, session: nil, isTerminalPlaceholder: true)
            == .init(text: "My Rename"))
    }

    @Test func aManuallyNamedSessionIsNeverAPlaceholder() {
        #expect(Agent.tabTitle(
            terminalTitle: "Named", hasCustomTitle: false, session: titled(manual: true), isTerminalPlaceholder: true)
            == .init(text: "Named"))
    }

    @Test(arguments: [("provisional", true), ("locked", false)])
    func anAutoTitleReplacesThePlaceholder(state: String, italic: Bool) {
        let title = Agent.tabTitle(
            terminalTitle: "New Session in ghostty", hasCustomTitle: false, session: titled(auto: "Auto", state: state),
            isTerminalPlaceholder: true)
        #expect(title == .init(text: "Auto", isProvisional: italic))
    }

    @Test func anUnmarkedTerminalTitleIsUpright() {
        #expect(!Agent.tabTitle(terminalTitle: "zsh", hasCustomTitle: false, session: nil).isProvisional)
    }

    @Test func autoTitleIsOneLine() {
        let title = Agent.tabTitle(
            terminalTitle: "t", hasCustomTitle: false, session: titled(auto: "Two\n  Lines", state: "locked"))
        #expect(title.text == "Two Lines")
    }

    @Test func aSuggestionIsOfferedOnlyWithoutAManualName() {
        let suggestion = Agent.TitleSuggestion(sessionKey: "k", title: "Pivot")
        #expect(Agent.tabTitle(terminalTitle: "t", hasCustomTitle: false, session: titled(suggested: "Pivot"))
            .suggestion == suggestion)
        #expect(Agent.tabTitle(
            terminalTitle: "t", hasCustomTitle: false, session: titled(auto: "A", state: "locked", suggested: "Pivot"))
            .suggestion == suggestion)
        #expect(Agent.tabTitle(terminalTitle: "t", hasCustomTitle: true, session: titled(suggested: "Pivot"))
            .suggestion == nil)
        #expect(Agent.tabTitle(terminalTitle: "t", hasCustomTitle: false, session: titled(manual: true, suggested: "Pivot"))
            .suggestion == nil)
        #expect(Agent.tabTitle(terminalTitle: "t", hasCustomTitle: false, session: titled(suggested: " "))
            .suggestion == nil)
    }

    // MARK: Matching

    @Test(arguments: [
        ("/dev/ttys004", "ttys004"), ("ttys004", "ttys004"), ("s004", "ttys004"),
        ("", nil), ("??", nil),
    ] as [(String, String?)])
    func normalizesTTYs(raw: String, expected: String?) {
        #expect(Agent.normalizeTTY(raw) == expected)
    }

    private let surfaceA = "8D2E0C6A-0000-4000-8000-00000000000A"

    private var matchingState: Agent.Snapshot {
        .init(
            sessions: [.init(key: "bySurface"), .init(key: "byPID"), .init(key: "byTTY")],
            attachments: [
                .init(sessionKey: "byTTY", pids: [999], ttys: ["ttys004"]),
                .init(sessionKey: "byPID", pids: [123], ttys: []),
                .init(sessionKey: "bySurface", surfaceId: surfaceA.lowercased(), pids: [555]),
                .init(sessionKey: "gone", surfaceId: "X", pids: [1], ttys: ["ttys009"]),
            ])
    }

    @Test func matchPrefersSurfaceThenPIDThenTTY() {
        let state = matchingState
        let all = Agent.Snapshot.Terminal(surfaceID: surfaceA, pids: [123], tty: "/dev/ttys004")
        #expect(state.session(for: all)?.key == "bySurface")
        let pidAndTTY = Agent.Snapshot.Terminal(surfaceID: "other", pids: [123], tty: "/dev/ttys004")
        #expect(state.session(for: pidAndTTY)?.key == "byPID")
        let ttyOnly = Agent.Snapshot.Terminal(surfaceID: "other", pids: [42], tty: "/dev/ttys004")
        #expect(state.session(for: ttyOnly)?.key == "byTTY")
        #expect(state.session(for: .init(surfaceID: "other", pids: [42], tty: "ttys001")) == nil)
    }

    @Test func lazyMatchAgreesWithEagerMatch() {
        let state = matchingState
        let cases: [Agent.Snapshot.Terminal] = [
            .init(surfaceID: surfaceA, pids: [123], tty: "/dev/ttys004"),
            .init(surfaceID: "other", pids: [123], tty: "/dev/ttys004"),
            .init(surfaceID: "other", pids: [42], tty: "/dev/ttys004"),
            .init(surfaceID: "other", pids: [42], tty: "ttys001"),
            .init(surfaceID: "other", pids: [], tty: nil),
        ]
        for terminal in cases {
            let lazy = state.session(
                surfaceID: terminal.surfaceID, foregroundPID: { terminal.pids.first }, tty: { terminal.tty })
            #expect(lazy?.key == state.session(for: terminal)?.key)
        }
    }

    @Test func lazyMatchSkipsPIDAndTTYWhenTheSurfaceMatches() {
        var asked = 0
        let session = matchingState.session(
            surfaceID: surfaceA, foregroundPID: { asked += 1; return 123 }, tty: { asked += 1; return nil })
        #expect(session?.key == "bySurface")
        #expect(asked == 0)
    }

    @Test func lazyMatchSkipsPIDWhenNoAttachmentHasOne() {
        let state = Agent.Snapshot(
            sessions: [.init(key: "byTTY")], attachments: [.init(sessionKey: "byTTY", pids: [], ttys: ["ttys004"])])
        var askedPID = false
        let session = state.session(
            surfaceID: "other", foregroundPID: { askedPID = true; return nil }, tty: { "/dev/ttys004" })
        #expect(session?.key == "byTTY")
        #expect(!askedPID)
    }

    @Test func attachmentsForUnknownSessionsNeverMatch() {
        let state = matchingState
        #expect(state.session(for: .init(surfaceID: "X", pids: [1], tty: "ttys009")) == nil)
        #expect(state.bySurfaceID["X"] == nil)
    }

    // MARK: Aggregation

    private func session(
        _ key: String, _ status: Agent.Status, unread: Bool = false, turn: Int64? = nil,
        prompt: Int64? = nil, reply: Int64? = nil, note: Agent.Note? = nil, jobs: [Agent.ChildJob] = [],
        errorDetail: String = ""
    ) -> Agent.Session {
        .init(key: key, status: status, errorDetail: errorDetail, turnSinceMs: turn, lastPromptMs: prompt,
              lastReplyMs: reply,
              lastReplyId: reply.map { "r\($0)" } ?? "", unread: unread, note: note, childJobs: jobs)
    }

    @Test(arguments: [
        ([Agent.Status.idle, .working, .awaiting], Agent.Display.awaiting),
        ([.idle, .working], .working),
        ([.working, .unknown], .working),
        ([.interrupted, .idle], .idle),
        ([.working, .error], .error),
        ([.error, .idle, .working], .error),
        ([.error, .awaiting], .awaiting),
    ])
    func aggregatesByPriority(statuses: [Agent.Status], expected: Agent.Display) throws {
        let sessions = statuses.enumerated().map { session("s\($0.offset)", $0.element) }
        #expect(try #require(Agent.summary(of: sessions)).display == expected)
    }

    @Test func errorRanksBetweenWorkingAndAwaiting() {
        #expect(Agent.Display.working < .error)
        #expect(Agent.Display.error < .awaiting)
        #expect(Agent.Display.unread < .error)
        #expect(Agent.Display.working.isActive && Agent.Display.awaiting.isActive)
        #expect(!Agent.Display.error.isActive && !Agent.Display.idle.isActive && !Agent.Display.unread.isActive)
    }

    @Test func errorDetailComesFromTheErroredPrimarySplit() throws {
        let failed = session("e", .error, errorDetail: "API 529:\n  overloaded")
        let summary = try #require(Agent.summary(of: [session("w", .working), failed]))
        #expect(summary.display == .error)
        #expect(summary.primaryKey == "e")
        #expect(summary.errorDetail == "API 529: overloaded")
        #expect(summary.hasActiveSplit)
        // An awaiting sibling outranks it: no error detail on that row.
        let awaiting = try #require(Agent.summary(of: [failed, session("a", .awaiting)]))
        #expect(awaiting.display == .awaiting)
        #expect(awaiting.errorDetail == "")
        // A lone error has no active split.
        #expect(try #require(Agent.summary(of: [failed])).hasActiveSplit == false)
        #expect(try #require(Agent.summary(of: [session("i", .idle)])).hasActiveSplit == false)
    }

    @Test func errorTooltipAndMarks() {
        var row = VerticalTabRow(
            id: .tab(ObjectIdentifier(NSObject())), tabID: ObjectIdentifier(NSObject()), title: "", platform: .claude, folder: nil, bell: false, age: nil,
            shortcut: nil, isSelected: false, isPinned: false, status: .error)
        #expect(VerticalTabsAgentBadges.statusText(row) == "Error")
        row.errorDetail = "API 529"
        #expect(VerticalTabsAgentBadges.statusText(row) == "Error: API 529")
        #expect(VerticalTabsAgentBadges.StatusDot.label(.error) == "Error")
        #expect(VerticalTabsAgentBadges.StatusDot.label(.awaiting) == "Awaiting")
        #expect(VerticalTabsAgentBadges.StatusDot.label(.working) == "Working")
        #expect(VerticalTabsAgentBadges.StatusDot.color(.error) == VerticalTabsAgentBadges.error)
        #expect(VerticalTabsAgentBadges.ErrorMark.symbol == "exclamationmark.triangle.fill")
    }

    @Test func errorLineKeepsASiblingsRequestWithItsProgress() throws {
        let request = Agent.Note(state: "needs-you", text: "Choose input folder", progress: "3/4")
        let failed = session("e", .error, note: .init(state: "active", text: "Retrying", progress: "1/2"),
                             errorDetail: "API 529")
        let summary = try #require(Agent.summary(of: [failed, session("s", .idle, unread: true, note: request)]))
        #expect(summary.display == .error)
        let line = VerticalTabsAgentBadges.errorLine(errorDetail: summary.errorDetail, badge: summary.badge)
        #expect(line.detail == "Choose input folder")
        #expect(line.progress == "3/4")
        // Without a request: the failure, with the errored split's own chip.
        let alone = try #require(Agent.summary(of: [failed, session("s", .idle, note: .init(state: "done", progress: "4/4"))]))
        let plain = VerticalTabsAgentBadges.errorLine(errorDetail: alone.errorDetail, badge: alone.badge)
        #expect(plain.detail == "API 529")
        #expect(plain.progress == "1/2")
        // No failure text: the errored split's note.
        let bare = VerticalTabsAgentBadges.errorLine(errorDetail: "", badge: alone.badge)
        #expect(bare.detail == "Retrying")
    }

    @Test(arguments: [
        (Agent.Display?.none, false, VerticalTabsAgentBadges.CompactGlyph.platform),
        (.idle, false, .platform), (.unread, false, .platform), (.working, true, .platform),
        (.error, true, .error), (.awaiting, true, .awaiting),
    ])
    func compactDotAndGlyph(status: Agent.Display?, dot: Bool, glyph: VerticalTabsAgentBadges.CompactGlyph) {
        #expect(VerticalTabsAgentBadges.showsStatusDot(status) == dot)
        #expect(VerticalTabsAgentBadges.CompactGlyph(status) == glyph)
    }

    @Test func collapsedGroupRollsUpTheLoudestDot() {
        let rollup = VerticalTabsAgentBadges.rollupDotStatus
        #expect(rollup([.idle, .working, .error, nil]) == .error)
        #expect(rollup([.error, .awaiting]) == .awaiting)
        #expect(rollup([.working, .unread]) == .working)
        #expect(rollup([.unread, .idle, nil]) == nil)
        #expect(rollup([]) == nil)
    }

    @Test func unreadOutranksIdleButNotWorking() throws {
        let unread = session("u", .idle, unread: true)
        #expect(try #require(Agent.summary(of: [session("i", .idle), unread])).display == .unread)
        #expect(try #require(Agent.summary(of: [unread, session("w", .working)])).display == .working)
    }

    @Test func edgeBarIsIndependentOfWorkingAndAwaiting() throws {
        // A split still working beside one with an unread reply: dot and bar both.
        let pair = [session("w", .working), session("u", .idle, unread: true)]
        #expect(try #require(Agent.summary(of: pair)).display == .working)
        #expect(Agent.EdgeMark(pair) == .unread)
        var awaiting = session("a", .awaiting)
        awaiting.hasNewActivity = true
        #expect(try #require(Agent.summary(of: [awaiting])).display == .awaiting)
        #expect(Agent.EdgeMark([awaiting]) == .activity)
        // Unread outranks activity; neither leaves no bar.
        #expect(Agent.EdgeMark([awaiting, session("u", .idle, unread: true)]) == .unread)
        #expect(Agent.EdgeMark([session("i", .idle)]) == nil)
        // A brief `unknown` status (no summary) keeps an unread reply's bar.
        let blip = session("u", .unknown, unread: true)
        #expect(Agent.summary(of: [blip]) == nil)
        #expect(Agent.EdgeMark([blip]) == .unread)
    }

    @Test func activityIndicatorConfigHidesOnlyTheDimBar() {
        #expect(Agent.EdgeMark.shown(.activity, activityIndicator: true) == .activity)
        #expect(Agent.EdgeMark.shown(.activity, activityIndicator: false) == nil)
        #expect(Agent.EdgeMark.shown(.unread, activityIndicator: false) == .unread)
        #expect(Agent.EdgeMark.shown(nil, activityIndicator: true) == nil)
        #expect(VerticalTabsAgentBadges.EdgeBar.opacity(.unread) == 1)
        #expect(VerticalTabsAgentBadges.EdgeBar.opacity(.activity) == 0.4)
    }

    @Test func activityIndicatorConfigKeyDefaultsOnAndLiveReloads() throws {
        let config = try TemporaryConfig("")
        #expect(config.verticalTabsActivityIndicator)
        #expect(VerticalTabsSettings.ConfigValues(config).activityIndicator)
        try config.reload("vertical-tabs-activity-indicator = false")
        #expect(!config.verticalTabsActivityIndicator)
        #expect(!VerticalTabsSettings.ConfigValues(config).activityIndicator)
    }

    @Test func allUnknownDegradesToNoSummary() {
        #expect(Agent.summary(of: [session("a", .unknown), session("b", .unknown)]) == nil)
        #expect(Agent.summary(of: []) == nil)
    }

    @Test func tiesGoToTheFocusedSplit() throws {
        let summary = try #require(Agent.summary(of: [session("focused", .working), session("other", .working)]))
        #expect(summary.primaryKey == "focused")
    }

    @Test func noteAndJobsFeedTheBadgeAndTooltip() throws {
        let note = Agent.Note(state: "needs-you", text: "Pick a plan", progress: "2/3")
        let jobs = [Agent.ChildJob(name: "a"), .init(name: "b", agent: "codex", status: "finishing", working: true),
                    .init(name: "old", status: "done")]
        let summary = try #require(Agent.summary(of: [session("k", .idle, note: note, jobs: jobs)]))
        #expect(summary.badge == .init(
            kind: .attention, progress: "2/3", jobs: 2, noteText: "Pick a plan", noteState: "needs-you",
            primaryNoteText: "Pick a plan", primaryProgress: "2/3", jobNames: ["a", "b"]))
        #expect(summary.badge.text == "2/3 ⚙2")
        #expect(summary.details == ["needs-you: Pick a plan (2/3)", "⚙ a — running", "⚙ b [codex] — finishing"])
    }

    @Test(arguments: [nil as Bool?, false, true])
    func finishingChildJobOnlyCountsWhileWorking(working: Bool?) throws {
        let field = working.map { ",\"working\":\($0)" } ?? ""
        let job = try JSONDecoder().decode(
            Agent.ChildJob.self, from: Data("{\"name\":\"job\",\"status\":\"finishing\"\(field)}".utf8))
        #expect(job.working == working)

        let active = working == true
        let sessions = [session("k", .idle, jobs: [job])]
        let summary = try #require(Agent.summary(of: sessions))
        #expect(summary.badge.jobs == (active ? 1 : 0))
        #expect(summary.badge.jobNames == (active ? ["job"] : []))
        #expect(!summary.badge.hasBlockedJob)
        #expect(summary.details == (active ? ["⚙ job — finishing"] : []))
        #expect(summary.hasActiveSplit == active)
        #expect(Agent.hasLiveWork(sessions) == active)
    }

    @Test func staleNotesAreHidden() throws {
        let note = Agent.Note(state: "blocked", text: "old", stale: true)
        let summary = try #require(Agent.summary(of: [session("k", .idle, note: note)]))
        #expect(summary.badge.isEmpty)
        #expect(summary.details.isEmpty)
    }

    @Test(arguments: [
        ("needs-you", Agent.BadgeKind.attention), ("blocked", .attention), ("done", .done),
        ("waiting", .waiting), ("active", .active),
    ])
    func noteStatesMapToBadges(state: String, kind: Agent.BadgeKind) {
        #expect(Agent.badgeKind(noteState: state) == kind)
    }

    @Test func aSiblingsRequestOutranksTheFocusedSplitsActiveNote() throws {
        let focused = session("f", .idle, note: .init(state: "active", text: "Refactoring"))
        let sibling = session("s", .idle, note: .init(state: "needs-you", text: "Pick a plan"))
        let summary = try #require(Agent.summary(of: [focused, sibling]))
        #expect(summary.badge.kind == .attention)
        #expect(summary.details == ["active: Refactoring", "needs-you: Pick a plan"])
        // Equal rank: the focused split's note.
        let other = session("o", .idle, note: .init(state: "needs-you", text: "Other", progress: "1/2"))
        #expect(try #require(Agent.summary(of: [sibling, other])).badge.progress == nil)
    }

    @Test func activeNoteAloneDrawsNoBadge() throws {
        let summary = try #require(Agent.summary(of: [session("k", .idle, note: .init(state: "active", text: "x"))]))
        #expect(summary.badge.isEmpty)
        #expect(summary.details == ["active: x"])
    }

    @Test func badgeCarriesTheShownNoteForTwoLineRows() throws {
        let summary = try #require(Agent.summary(of: [
            session("a", .idle, note: .init(state: "active", text: "Refactoring")),
            session("b", .idle, note: .init(state: "needs-you", text: "  Pick\n a   plan ", progress: "2/3")),
        ]))
        #expect(summary.badge.noteText == "Pick a plan")
        #expect(summary.badge.noteState == "needs-you")
        #expect(summary.badge.progress == "2/3")
        #expect(!summary.badge.hasBlockedJob)

        // An empty note text or state is nil; no note, nothing.
        let blank = try #require(Agent.summary(of: [session("c", .idle, note: .init(state: "", text: " \n "))]))
        #expect(blank.badge.noteText == nil)
        #expect(blank.badge.noteState == nil)
        let none = try #require(Agent.summary(of: [session("d", .working)]))
        #expect(none.badge.noteText == nil && none.badge.noteState == nil)

        // A stale note is never shown.
        let stale = try #require(Agent.summary(of: [
            session("e", .idle, note: .init(state: "done", text: "Old", stale: true)),
        ]))
        #expect(stale.badge.noteText == nil)
    }

    /// An awaiting row's detail is its own split's note, never a sibling's.
    @Test func awaitingDetailComesFromTheAwaitingSplit() throws {
        let sibling = session("a", .idle, note: .init(state: "needs-you", text: "Refactoring", progress: "2/3"))
        let waiting = session("b", .awaiting)
        let summary = try #require(Agent.summary(of: [sibling, waiting]))
        #expect(summary.display == .awaiting)
        #expect(summary.badge.noteText == "Refactoring")
        #expect(summary.badge.primaryNoteText == nil)
        #expect(summary.badge.primaryProgress == nil)
        var withNote = waiting
        withNote.note = .init(state: "needs-you", text: "Approve Bash", progress: "1/4")
        let own = try #require(Agent.summary(of: [sibling, withNote])).badge
        #expect(own.primaryNoteText == "Approve Bash")
        #expect(own.primaryProgress == "1/4")
        withNote.note?.stale = true
        #expect(try #require(Agent.summary(of: [sibling, withNote])).badge.primaryNoteText == nil)
    }

    @Test func requestsOutrankTheWorkingDot() {
        #expect(VerticalTabsAgentBadges.LineStatusMark.attentionSymbol("needs-you")?.name == "questionmark.circle.fill")
        #expect(VerticalTabsAgentBadges.LineStatusMark.attentionSymbol("blocked")?.name == "exclamationmark.circle.fill")
        #expect(VerticalTabsAgentBadges.LineStatusMark.attentionSymbol("done") == nil)
        #expect(VerticalTabsAgentBadges.LineStatusMark.attentionSymbol(nil) == nil)
    }

    @Test func blockedChildJobFlagsTheBadge() throws {
        let running = [Agent.ChildJob(name: "a", status: "running"), .init(name: "b", status: "finishing", working: true)]
        let calm = try #require(Agent.summary(of: [session("a", .working, jobs: running)]))
        #expect(calm.badge.jobs == 2)
        #expect(!calm.badge.hasBlockedJob)

        // Any split's blocked job counts; finished ones don't count at all.
        let blocked = try #require(Agent.summary(of: [
            session("a", .working, jobs: running),
            session("b", .idle, jobs: [Agent.ChildJob(name: "c", status: "blocked"),
                                       Agent.ChildJob(name: "d", status: "done")]),
        ]))
        #expect(blocked.badge.jobs == 3)
        #expect(blocked.badge.hasBlockedJob)
        #expect(blocked.badge.text == "⚙3")
    }

    @Test func awaitingDetailPrefersTheNote() {
        #expect(VerticalTabsAgentBadges.awaitingDetail(kind: "approval", noteText: "Approve Bash") == "Approve Bash")
        #expect(VerticalTabsAgentBadges.awaitingDetail(kind: "approval", noteText: nil) == "Approval")
        #expect(VerticalTabsAgentBadges.awaitingDetail(kind: "question", noteText: nil) == "Question")
        #expect(VerticalTabsAgentBadges.awaitingDetail(kind: "", noteText: nil) == nil)
    }

    @Test(arguments: [
        ("needs-you", "questionmark.circle.fill"), ("blocked", "exclamationmark.circle.fill"),
        ("done", "checkmark.circle.fill"), ("waiting", "clock"),
    ])
    func noteStateSymbols(state: String, symbol: String) {
        #expect(VerticalTabsAgentBadges.LineStatusMark.noteSymbol(state)?.name == symbol)
    }

    @Test func activeAndUnknownNoteStatesDrawNoSymbol() {
        #expect(VerticalTabsAgentBadges.LineStatusMark.noteSymbol("active") == nil)
        #expect(VerticalTabsAgentBadges.LineStatusMark.noteSymbol(nil) == nil)
    }

    // MARK: Age slot

    private let now = Date(timeIntervalSince1970: 1_795_364_100)
    private func ms(_ secondsAgo: Double) -> Int64 { Int64((now.timeIntervalSince1970 - secondsAgo) * 1000) }

    @Test(arguments: [(28.0, "28s"), (0, "0s"), (125, "2m"), (3700, "1h"), (90_000, "1d")])
    func elapsedText(secondsAgo: Double, expected: String) {
        #expect(Agent.elapsedText(since: now.addingTimeInterval(-secondsAgo), now: now) == expected)
    }

    @Test func nextTickFollowsTheShownUnit() {
        #expect(abs(Agent.nextElapsedTick(since: now.addingTimeInterval(-28.25), now: now) - 0.75) < 0.001)
        #expect(abs(Agent.nextElapsedTick(since: now.addingTimeInterval(-125), now: now) - 55) < 0.001)
        #expect(abs(Agent.nextElapsedTick(since: now.addingTimeInterval(-3700), now: now) - 3500) < 0.001)
    }

    @Test func workingShowsElapsedSinceTheTurnBegan() {
        let summary = Agent.summary(of: [session("k", .working, turn: ms(28), reply: ms(5000))])
        let fallback = now.addingTimeInterval(-7200)
        #expect(Agent.ageText(summary: summary, fallback: fallback, now: now) == "28s")
    }

    @Test func activeTurnWithoutStartShowsNoAge() {
        let summary = Agent.summary(of: [session("k", .awaiting)])
        #expect(Agent.ageText(summary: summary, fallback: now, now: now) == nil)
    }

    @Test func idleShowsTheLatestPromptOrReply() {
        let summary = Agent.summary(of: [session("k", .idle, prompt: ms(600), reply: ms(180))])
        let fallback = now.addingTimeInterval(-7200)
        // The selected tab shows it too.
        #expect(Agent.ageText(summary: summary, fallback: fallback, now: now) == "3m")
    }

    @Test func errorShowsTheLastActivityNotATurnTimer() throws {
        // A failed turn is over: no ticking elapsed time from `turnSinceMs`.
        let summary = try #require(Agent.summary(of: [
            session("k", .error, turn: ms(28), prompt: ms(900), reply: ms(300), errorDetail: "boom"),
        ]))
        #expect(summary.display == .error)
        #expect(summary.turnSince == nil)
        #expect(Agent.ageText(summary: summary, fallback: now.addingTimeInterval(-7200), now: now) == "5m")
        // Beside a working split the error still leads, and its age stays idle-style.
        let mixed = Agent.summary(of: [session("w", .working, turn: ms(28)), session("e", .error, reply: ms(300))])
        #expect(mixed?.display == .error)
        #expect(Agent.ageText(summary: mixed, fallback: nil, now: now) == "5m")
    }

    @Test func idleWithoutTimesAndPlainShellsUseGhosttysAge() {
        let fallback = now.addingTimeInterval(-7200)
        let idle = Agent.summary(of: [session("k", .interrupted)])
        #expect(Agent.ageText(summary: idle, fallback: fallback, now: now) == "2h")
        #expect(Agent.ageText(summary: nil, fallback: fallback, now: now) == "2h")
    }

    // MARK: Acknowledging replies

    private let dwell: TimeInterval = 3

    @Test func noAckBeforeTheDwell() {
        let focus = Agent.Focus(surfaceID: "s", since: now.addingTimeInterval(-1))
        let unread = session("k", .idle, unread: true, reply: 1)
        #expect(Agent.ackDecision(focus: focus, session: unread, now: now, dwell: dwell, sent: [:])
            == .wait(until: now.addingTimeInterval(2)))
    }

    @Test func acksOnceAfterTheDwell() {
        let focus = Agent.Focus(surfaceID: "s", since: now.addingTimeInterval(-3))
        let unread = session("k", .idle, unread: true, reply: 1)
        #expect(Agent.ackDecision(focus: focus, session: unread, now: now, dwell: dwell, sent: [:])
            == .send(key: "k", replyId: "r1"))
        let sent = [Agent.ackToken(key: "k", replyId: "r1"): Agent.AckAttempt(count: 1, last: now)]
        #expect(Agent.ackDecision(focus: focus, session: unread, now: now, dwell: dwell, sent: sent)
            == .wait(until: now.addingTimeInterval(Agent.ackRetryAfter)))
    }

    @Test func aReplyStillUnreadIsRetriedAFewTimes() {
        let focus = Agent.Focus(surfaceID: "s", since: now.addingTimeInterval(-60))
        let unread = session("k", .idle, unread: true, reply: 1)
        let token = Agent.ackToken(key: "k", replyId: "r1")
        let later = now.addingTimeInterval(Agent.ackRetryAfter)
        let once = [token: Agent.AckAttempt(count: 1, last: now)]
        #expect(Agent.ackDecision(focus: focus, session: unread, now: later, dwell: dwell, sent: once)
            == .send(key: "k", replyId: "r1"))
        let exhausted = [token: Agent.AckAttempt(count: Agent.ackMaxAttempts, last: now)]
        #expect(Agent.ackDecision(focus: focus, session: unread, now: later, dwell: dwell, sent: exhausted) == .none)
        // Acknowledged (no longer unread): nothing more to send.
        let read = session("k", .idle, unread: false, reply: 1)
        #expect(Agent.ackDecision(focus: focus, session: read, now: later, dwell: dwell, sent: once) == .none)
    }

    @Test func aNewReplyWhileFocusedAcksImmediately() {
        let focus = Agent.Focus(surfaceID: "s", since: now.addingTimeInterval(-60))
        let sent = [Agent.ackToken(key: "k", replyId: "r1"): Agent.AckAttempt(count: 1, last: now)]
        let newer = session("k", .idle, unread: true, reply: 2)
        #expect(Agent.ackDecision(focus: focus, session: newer, now: now, dwell: dwell, sent: sent)
            == .send(key: "k", replyId: "r2"))
    }

    @Test func nothingToAckWithoutFocusOrUnread() {
        let focus = Agent.Focus(surfaceID: "s", since: now.addingTimeInterval(-60))
        let unread = session("k", .idle, unread: true, reply: 1)
        // No visibly focused split: background tab, unfocused window or inactive app.
        #expect(Agent.ackDecision(focus: nil, session: unread, now: now, dwell: dwell, sent: [:]) == .none)
        // The focused split has no session (its neighbor's unread stays).
        #expect(Agent.ackDecision(focus: focus, session: nil, now: now, dwell: dwell, sent: [:]) == .none)
        let read = session("k", .idle, unread: false, reply: 1)
        #expect(Agent.ackDecision(focus: focus, session: read, now: now, dwell: dwell, sent: [:]) == .none)
        let noReply = session("k", .idle, unread: true)
        #expect(Agent.ackDecision(focus: focus, session: noReply, now: now, dwell: dwell, sent: [:]) == .none)
    }

    @Test func explicitSelectionAcksAtOnceButSteppingWaitsTheDwell() {
        let unread = session("k", .idle, unread: true, reply: 1)
        // Just focused: a click or Cmd+N sends now; previous/next waits.
        let focus = Agent.Focus(surfaceID: "s", since: now)
        let explicit = Agent.ackDwell(enteredDirectionally: false, recentsDwell: dwell)
        let stepped = Agent.ackDwell(enteredDirectionally: true, recentsDwell: dwell)
        #expect(explicit == 0)
        #expect(stepped == dwell)
        #expect(Agent.ackDecision(focus: focus, session: unread, now: now, dwell: explicit, sent: [:])
            == .send(key: "k", replyId: "r1"))
        #expect(Agent.ackDecision(focus: focus, session: unread, now: now, dwell: stepped, sent: [:])
            == .wait(until: now.addingTimeInterval(dwell)))
    }

    @Test func optimisticReadsClearOnlyTheAckedReply() {
        let state = Agent.Snapshot(sessions: [
            session("a", .idle, unread: true, reply: 1),
            session("b", .working, unread: true, reply: 2),
        ])
        let token = Agent.ackToken(key: "a", replyId: "r1")
        let shown = state.markingRead([token])
        #expect(shown.sessions["a"]?.unread == false)
        #expect(shown.sessions["b"]?.unread == true)
        #expect(state.isUnread(token: token))
        #expect(!shown.isUnread(token: token))
        // A newer reply isn't covered by the old ack.
        let newer = Agent.Snapshot(sessions: [session("a", .idle, unread: true, reply: 3)])
        #expect(newer.markingRead([token]).sessions["a"]?.unread == true)
        #expect(!newer.isUnread(token: token))
    }

    // MARK: Narrow rows

    @MainActor
    @Test(arguments: [(CGFloat(12), CGFloat(24)), (14, 12), (24, 10), (9, 9)])
    func statusDotsFitTheGutterAtAnyFontSizes(title: CGFloat, secondary: CGFloat) {
        let metrics = VerticalTabsMetrics(fontSize: title, secondarySize: secondary)
        for status in [Agent.Display.awaiting, .working, .unread] {
            let width = NSHostingView(rootView: VerticalTabsAgentBadges.StatusDot(
                status: status, metrics: metrics)).fittingSize.width
            #expect(width < metrics.rowPadding)
        }
    }

    @MainActor
    @Test(arguments: [CGFloat(9), 14, 24])
    func edgeBarSitsInTheSidebarGutter(fontSize: CGFloat) {
        let metrics = VerticalTabsMetrics(fontSize: fontSize, secondarySize: fontSize - 2)
        let bar = VerticalTabsAgentBadges.EdgeBar(edge: .unread, metrics: metrics)
        // Layout rounds the 3.5pt bar to whole points.
        #expect(abs(NSHostingView(rootView: bar).fittingSize.width - VerticalTabsAgentBadges.EdgeBar.width) <= 0.5)
        // Left of the row, inside the sidebar's gutter.
        #expect(VerticalTabsAgentBadges.EdgeBar.offset(inCard: false) < 0)
        #expect(-VerticalTabsAgentBadges.EdgeBar.offset(inCard: false) <= VerticalTabsMetrics.sidebarGutter)
    }

    @Test func groupedEdgeBarsShareTheLooseRowsRail() {
        typealias Bar = VerticalTabsAgentBadges.EdgeBar
        let gutter = VerticalTabsMetrics.sidebarGutter
        // A loose row starts at the gutter; a card's row, innerPadding further in.
        let loose = gutter + Bar.offset(inCard: false)
        let grouped = gutter + VerticalTabsGroupStyle.innerPadding + Bar.offset(inCard: true)
        #expect(loose == grouped)
        // Never clipped by the sidebar's edge, and clear of the card's border
        // (which starts at the gutter).
        #expect(loose >= 0)
        #expect(loose + Bar.width < gutter)
    }

    @Test func unreadEdgeBarIsBrightActivityDim() {
        #expect(VerticalTabsAgentBadges.EdgeBar.width == 3.5)
        #expect(VerticalTabsAgentBadges.EdgeBar.opacity(.unread) > VerticalTabsAgentBadges.EdgeBar.opacity(.activity))
    }

    @Test(arguments: [true, false])
    func rowHighlightsStayDistinct(dark: Bool) {
        typealias Hi = VerticalTabsRowHighlight
        // Selection outranks hover; its rim is a soft edge, not a wireframe.
        #expect(Hi.selectedFill(dark: dark) > Hi.hoverFill * 1.5)
        if dark { #expect(Hi.selectedRim(dark: dark) > Hi.selectedFill(dark: dark)) }
        #expect(Hi.selectedRim(dark: dark) <= 0.25)
        // The unread wash fades left to right and stays a wash.
        let wash = Hi.unreadWash(dark: dark)
        #expect(wash.leading > wash.trailing)
        #expect(wash.leading <= 0.16)
        #expect(VerticalTabsSettings.ConfigValues().readTitleOpacity < 0.88)
    }

    @MainActor
    @Test(arguments: [CGFloat(14), 16])
    func badgeFallbacksShrinkAndStayCompact(fontSize: CGFloat) {
        let metrics = VerticalTabsMetrics(fontSize: fontSize, secondarySize: fontSize - 2)
        let badge = Agent.Badge(kind: .waiting, progress: "2/3", jobs: 2)
        func width(_ detail: VerticalTabsAgentBadges.Detail) -> CGFloat {
            NSHostingView(rootView: VerticalTabsAgentBadges.BadgeView(
                badge: badge, detail: detail, metrics: metrics)).fittingSize.width
        }
        let full = width(.full)
        let glyph = width(.glyph)
        #expect(glyph < full)
        // The glyph alone is about one character, so it fits beside `titleMinWidth`.
        #expect(glyph <= fontSize * 1.5)
        // Status dots sit in the row's leading padding, costing the title nothing.
        for status in [Agent.Display.awaiting, .working, .unread] {
            let dot = NSHostingView(rootView: VerticalTabsAgentBadges.StatusDot(
                status: status, metrics: metrics)).fittingSize
            #expect(dot.width < metrics.rowPadding)
        }
    }
}

// MARK: - Socket client

/// A real Unix socket server feeding the client.
@MainActor
struct VerticalTabsAgentClientTests {
    private final class Server {
        let path: String
        let listener: Int32
        var client: Int32 = -1

        init() throws {
            path = NSTemporaryDirectory() + "agentd-test-\(UUID().uuidString.prefix(8)).sock"
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                raw.copyBytes(from: bytes)
                raw[bytes.count] = 0
            }
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            try #require(bound == 0)
            try #require(listen(listener, 4) == 0)
        }

        /// Gives up after a few seconds, so a regression fails instead of hanging.
        func accept() {
            var fds = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&fds, 1, 5000) == 1 else { return }
            client = Darwin.accept(listener, nil, nil)
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }

        func send(_ text: String) {
            _ = Array(text.utf8).withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
        }

        func readLine() -> String? {
            var out = [UInt8]()
            var byte: UInt8 = 0
            while Darwin.read(client, &byte, 1) == 1 {
                if byte == 0x0A { return String(bytes: out, encoding: .utf8) }
                out.append(byte)
            }
            return nil
        }

        func dropClient() {
            Darwin.close(client)
            client = -1
        }

        deinit {
            if client >= 0 { Darwin.close(client) }
            Darwin.close(listener)
            unlink(path)
        }
    }

    private final class Updates {
        var all: [VerticalTabs.Agent.Snapshot] = []
    }

    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    @Test func streamsPartialLinesAndClearsOnDisconnect() async throws {
        let server = try Server()
        let updates = Updates()
        let client = VerticalTabsAgentClient(socketPath: server.path) { updates.all.append($0) }
        client.start()
        defer { client.stop() }
        await Task.detached { server.accept() }.value
        try #require(server.client >= 0)

        // One snapshot split across writes, then a delta in the same write as
        // the snapshot's tail.
        server.send(#"{"type":"snapshot","sessions":[{"key":"k","status":"wor"#)
        try? await Task.sleep(nanoseconds: 50_000_000)
        server.send(#"king","lastReplyId":"r1","unread":true}],"attachments":[]}"# + "\n"
            + #"{"type":"delta","sessionsUpsert":[{"key":"k","status":"idle","lastReplyId":"r1","unread":true}]}"#
            + "\n")
        await waitFor { updates.all.last?.sessions["k"]?.status == .idle }
        #expect(updates.all.last?.sessions["k"]?.status == .idle)
        // Coalesced: never more updates than frames.
        #expect(updates.all.count <= 2)

        client.ackReply(key: "k", replyId: "r1")
        let line = await Task.detached { server.readLine() }.value
        let ack = try #require(line.flatMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String]
        })
        #expect(ack["type"] == "ackReply" && ack["key"] == "k" && ack["replyId"] == "r1")

        client.resolveTitle(key: "k", action: .accept)
        let resolveLine = await Task.detached { server.readLine() }.value
        let resolve = try #require(resolveLine.flatMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String]
        })
        #expect(resolve["type"] == "resolveTitle" && resolve["key"] == "k" && resolve["action"] == "accept")
        #expect(!(resolve["id"] ?? "").isEmpty)

        server.dropClient()
        await waitFor { updates.all.last?.isEmpty == true }
        #expect(updates.all.last?.isEmpty == true)
    }

    private func readJSON(_ server: Server) async -> [String: Any]? {
        let line = await Task.detached { server.readLine() }.value
        return line.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    @Test func tabGroupsAreSentOnConnectDedupedAndReplayedOnReconnect() async throws {
        let server = try Server()
        let client = VerticalTabsAgentClient(socketPath: server.path) { _ in }
        // Reported before any connection: sent once connected.
        let first: [String: VerticalTabs.Agent.TabGroup] = ["k1": .init(id: "G", name: "Alpha")]
        client.setTabGroups(first)
        client.start()
        defer { client.stop() }
        await Task.detached { server.accept() }.value
        try #require(server.client >= 0)
        let hello = try #require(await readJSON(server))
        #expect(hello["type"] as? String == "setTabGroups")
        #expect(hello["groups"] as? [String: [String: String]] == ["k1": ["id": "G", "name": "Alpha"]])

        // Unchanged: not resent (the next line is the ack).
        client.setTabGroups(first)
        client.ackReply(key: "k1", replyId: "r")
        #expect(try #require(await readJSON(server))["type"] as? String == "ackReply")

        // Renamed and a tab added, then everything ungrouped.
        client.setTabGroups(["k1": .init(id: "G", name: "Beta"), "k2": .init(id: "G", name: "Beta")])
        let renamed = try #require(await readJSON(server))
        #expect(renamed["groups"] as? [String: [String: String]]
            == ["k1": ["id": "G", "name": "Beta"], "k2": ["id": "G", "name": "Beta"]])
        client.setTabGroups([:])
        let cleared = try #require(await readJSON(server))
        #expect(cleared["type"] as? String == "setTabGroups" && (cleared["groups"] as? [String: Any])?.isEmpty == true)

        // A new connection starts empty on agentd's side: the latest map goes again.
        client.setTabGroups(["k3": .init(id: "H", name: "")])
        _ = try #require(await readJSON(server))
        server.dropClient()
        await Task.detached { server.accept() }.value
        try #require(server.client >= 0)
        let replay = try #require(await readJSON(server))
        #expect(replay["type"] as? String == "setTabGroups")
        #expect(replay["groups"] as? [String: [String: String]] == ["k3": ["id": "H", "name": ""]])
    }

    @Test func aReportLargerThanTheSocketBufferArrivesWholeOnOneConnection() async throws {
        let server = try Server()
        let client = VerticalTabsAgentClient(socketPath: server.path) { _ in }
        client.start()
        defer { client.stop() }
        await Task.detached { server.accept() }.value
        try #require(server.client >= 0)
        // ~300 KB, far past the 8 KB default send buffer, written before the server reads.
        var big: [String: VerticalTabs.Agent.TabGroup] = [:]
        for i in 0..<3000 { big["claude://host/default/session-\(i)"] = .init(id: "G\(i % 7)", name: "Group \(i % 7)") }
        client.setTabGroups(big)
        try? await Task.sleep(nanoseconds: 200_000_000)
        // Newer reports while it drains coalesce into the latest, sent after it.
        client.setTabGroups(["k": .init(id: "A", name: "One")])
        client.setTabGroups(["k": .init(id: "B", name: "Two")])
        client.ackReply(key: "k", replyId: "r")
        let first = try #require(await readJSON(server))
        #expect((first["groups"] as? [String: Any])?.count == 3000)
        #expect(try #require(await readJSON(server))["type"] as? String == "ackReply")
        let latest = try #require(await readJSON(server))
        #expect(latest["groups"] as? [String: [String: String]] == ["k": ["id": "B", "name": "Two"]])
    }

    @Test func noTabGroupsMeansNothingSentOnConnect() async throws {
        let server = try Server()
        let client = VerticalTabsAgentClient(socketPath: server.path) { _ in }
        client.setTabGroups([:])
        client.start()
        defer { client.stop() }
        await Task.detached { server.accept() }.value
        try #require(server.client >= 0)
        client.ackReply(key: "k", replyId: "r")
        #expect(try #require(await readJSON(server))["type"] as? String == "ackReply")
    }

    @Test func missingSocketStaysSilentAndEmpty() async {
        let updates = Updates()
        let client = VerticalTabsAgentClient(socketPath: "/nonexistent/agentd.sock") { updates.all.append($0) }
        client.start()
        try? await Task.sleep(nanoseconds: 700_000_000)
        client.stop()
        #expect(updates.all.isEmpty)
        // Acks while disconnected are dropped, not queued.
        client.ackReply(key: "k", replyId: "r")
    }
}
