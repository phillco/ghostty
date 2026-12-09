import Foundation
import Security
import Testing
import zlib
@testable import Ghostty

// MARK: - Fixtures

private enum IPS {
    static let bundle = "io.phillip.ghostty-phil"

    /// A synthetic `.ips`: a one-line JSON header, then a pretty-printed payload.
    static func make(
        bugType: String = "309",
        headerBundle: String? = bundle,
        payloadBundle: String? = bundle,
        headerID: String? = "1A2B3C4D-0000-4000-8000-00000000AAAA",
        payloadID: String? = "1A2B3C4D-0000-4000-8000-00000000AAAA",
        padding: Int = 0
    ) -> Data {
        var header: [String: Any] = [
            "app_name": "Ghostty Phil", "bug_type": bugType, "app_version": "1.3.0",
            "build_version": "123", "slice_uuid": "b476115c-ff18-38a2-92ab-6904bc6fd06e",
        ]
        header["bundleID"] = headerBundle
        header["incident_id"] = headerID
        var payload: [String: Any] = [
            "procName": "ghostty", "exception": ["type": "EXC_BAD_ACCESS"],
            "usedImages": Array(repeating: ["name": "Ghostty", "arch": "arm64"], count: padding),
        ]
        if let payloadBundle { payload["bundleInfo"] = ["CFBundleIdentifier": payloadBundle] }
        payload["incident"] = payloadID
        var data = (try? JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])) ?? Data()
        data.append(UInt8(ascii: "\n"))
        data.append((try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])) ?? Data())
        return data
    }
}

private func gunzip(_ data: Data) -> Data? {
    var stream = z_stream()
    guard inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
    defer { inflateEnd(&stream) }
    var out = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    var status: Int32 = Z_OK
    data.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
        stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
        stream.avail_in = uInt(input.count)
        repeat {
            let produced: Int = buffer.withUnsafeMutableBytes { raw in
                stream.next_out = raw.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(raw.count)
                status = inflate(&stream, Z_NO_FLUSH)
                return raw.count - Int(stream.avail_out)
            }
            out.append(contentsOf: buffer[0..<produced])
        } while status == Z_OK
    }
    return status == Z_STREAM_END ? out : nil
}

/// Routes requests to a per-test handler. Tests using it are serialized.
final class CrashMockProtocol: URLProtocol {
    struct Seen {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
    }

    enum Reply {
        case status(Int)
        case failure(URLError.Code)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (Seen) -> Reply = { _ in .status(201) }
    nonisolated(unsafe) private static var log: [Seen] = []

    static func reset(_ handler: @escaping (Seen) -> Reply) {
        lock.withLock { self.handler = handler; log = [] }
    }

    static var seen: [Seen] { lock.withLock { log } }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        }
        let seen = Seen(
            method: request.httpMethod ?? "", path: request.url?.path ?? "",
            headers: request.allHTTPHeaderFields ?? [:], body: body)
        let reply = Self.lock.withLock { () -> Reply in
            Self.log.append(seen)
            return Self.handler(seen)
        }
        switch reply {
        case .status(let code):
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}
}

/// A temporary sandbox with report directories and a state file.
private final class Sandbox {
    let root: URL
    let reports: URL
    let retired: URL
    let state: URL
    let now = Date()

    init() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("crash-uploader-\(UUID().uuidString)")
        reports = root.appendingPathComponent("DiagnosticReports")
        retired = reports.appendingPathComponent("Retired")
        state = root.appendingPathComponent("support/uploaded-crashes.json")
        try? FileManager.default.createDirectory(at: retired, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func write(_ name: String, _ data: Data, age: TimeInterval = 3600, in dir: URL? = nil) -> URL {
        let url = (dir ?? reports).appendingPathComponent(name)
        try? data.write(to: url)
        try? FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    func uploader(token: String? = "secret-token", directories: [URL]? = nil, host: String? = "test-mac") -> CrashUploader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CrashMockProtocol.self]
        let now = self.now
        return CrashUploader(config: .init(
            endpoint: URL(string: "https://collector.example/crashes/")!,
            bundleIdentifier: IPS.bundle,
            token: { token },
            reportDirectories: directories ?? [reports, retired],
            stateFile: state,
            session: URLSession(configuration: configuration),
            host: host,
            now: { now },
            sleep: { _ in }))
    }
}

// MARK: - Gating

struct CrashUploaderGateTests {
    private static let info: [String: Any] = [CrashUploader.infoPlistKey: "https://apps.example/ghostty-phil/crashes/"]

    @Test func testEnrolledProductionBuildIsSupported() {
        #expect(CrashUploader.isSupported(bundleIdentifier: IPS.bundle, infoDictionary: Self.info, token: "t"))
        #expect(CrashUploader.makeLive(bundleIdentifier: IPS.bundle, infoDictionary: Self.info, token: { "t" }) != nil)
    }

    @Test(arguments: ["io.phillip.ghostty-phil.debug", "io.phillip.ghostty-phil.test", "com.mitchellh.ghostty"])
    func testOtherBundlesAreInert(_ bundle: String) {
        #expect(!CrashUploader.isSupported(bundleIdentifier: bundle, infoDictionary: Self.info, token: "t"))
        #expect(CrashUploader.makeLive(bundleIdentifier: bundle, infoDictionary: Self.info, token: { "t" }) == nil)
    }

    @Test(arguments: [nil, "", "  ", "http://apps.example/crashes/", "ftp://apps.example/", "https://", "not a url"])
    func testURLMustBeHTTPS(_ value: String?) {
        let info: [String: Any] = value.map { [CrashUploader.infoPlistKey: $0] } ?? [:]
        #expect(CrashUploader.uploadURL(infoDictionary: info) == nil)
        #expect(!CrashUploader.isSupported(bundleIdentifier: IPS.bundle, infoDictionary: info, token: "t"))
    }

    @Test func testURLIsTrimmed() {
        let info = [CrashUploader.infoPlistKey: " https://x.example/c/\n"]
        #expect(CrashUploader.uploadURL(infoDictionary: info)?.absoluteString == "https://x.example/c/")
    }

    @Test(arguments: [nil, ""] as [String?])
    func testTokenRequired(_ token: String?) {
        #expect(!CrashUploader.isSupported(bundleIdentifier: IPS.bundle, infoDictionary: Self.info, token: token))
        #expect(CrashUploader.makeLive(bundleIdentifier: IPS.bundle, infoDictionary: Self.info, token: { token }) == nil)
    }

    /// Dev builds never even read the Keychain.
    @Test func testTokenNotReadWhenBundleGateFails() {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func bump() -> String { lock.withLock { value += 1 }; return "t" }
            var count: Int { lock.withLock { value } }
        }
        let reads = Counter()
        _ = CrashUploader.makeLive(bundleIdentifier: "com.mitchellh.ghostty", infoDictionary: Self.info) { reads.bump() }
        _ = CrashUploader.makeLive(bundleIdentifier: IPS.bundle, infoDictionary: [:]) { reads.bump() }
        #expect(reads.count == 0)
    }

    @Test func testTokenFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("crash-token-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("crash-upload-token")

        #expect(CrashUploader.readTokenFile(at: file) == nil)  // missing
        try Data("  abc123 \nsecond line\n".utf8).write(to: file)
        #expect(CrashUploader.readTokenFile(at: file) == "abc123")
        try Data("\n".utf8).write(to: file)
        #expect(CrashUploader.readTokenFile(at: file) == nil)  // blank first line
        try Data("tok".utf8).write(to: file)
        #expect(CrashUploader.readTokenFile(at: file) == "tok")  // no newline

        // Symlinks and directories are ignored.
        let link = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(CrashUploader.readTokenFile(at: link) == nil)
        #expect(CrashUploader.readTokenFile(at: dir) == nil)
    }

    @Test func testTokenFileLivesInSupportDirectory() {
        #expect(CrashUploader.tokenFile.path.hasSuffix(
            "Library/Application Support/io.phillip.ghostty-phil/crash-upload-token"))
    }

    /// The test host is a Debug bundle with no stamped URL.
    @Test func testTestHostIsInert() {
        #expect(CrashUploader.makeLive(token: { "t" }) == nil)
    }
}

// MARK: - Host

struct CrashUploaderHostTests {
    @Test func testDefaultStripsLocal() {
        #expect(CrashUploader.resolveHost(override: nil, hostName: "studio.local") == "studio")
        #expect(CrashUploader.resolveHost(override: "", hostName: "MBA.LOCAL") == "MBA")
        #expect(CrashUploader.resolveHost(override: "  ", hostName: "nas.lan") == "nas.lan")
    }

    @Test func testOverrideWins() {
        #expect(CrashUploader.resolveHost(override: " laptop\n", hostName: "studio.local") == "laptop")
        // An override is taken as written, even if it ends in .local.
        #expect(CrashUploader.resolveHost(override: "box.local", hostName: "x") == "box.local")
    }

    @Test func testSanitized() {
        #expect(CrashUploader.resolveHost(override: "Phil's Mac Studio", hostName: nil) == "PhilsMacStudio")
        #expect(CrashUploader.resolveHost(override: String(repeating: "a", count: 100), hostName: nil)?.count == 64)
        #expect(CrashUploader.resolveHost(override: nil, hostName: nil) == nil)
        #expect(CrashUploader.resolveHost(override: "\u{1F600}", hostName: nil) == nil)
        #expect(CrashUploader.resolveHost(override: nil, hostName: ".local") == nil)
    }
}

// MARK: - Matching

struct CrashUploaderMatchTests {
    private func classify(_ data: Data, fresh: Bool = false) -> CrashUploader.Classification {
        CrashUploader.classify(data, bundleIdentifier: IPS.bundle, fresh: fresh)
    }

    @Test func testAcceptsOwnCrash() {
        #expect(classify(IPS.make()) == .candidate(incidentID: "1A2B3C4D-0000-4000-8000-00000000AAAA"))
    }

    @Test func testEitherBundleSourceSuffices() {
        #expect(classify(IPS.make(headerBundle: nil)) != .rejected("no bundle ID"))
        if case .candidate = classify(IPS.make(headerBundle: nil)) {} else { Issue.record("payload-only bundle") }
        if case .candidate = classify(IPS.make(payloadBundle: nil)) {} else { Issue.record("header-only bundle") }
        #expect(classify(IPS.make(headerBundle: nil, payloadBundle: nil)) == .rejected("no bundle ID"))
    }

    @Test(arguments: ["com.mitchellh.ghostty", "io.phillip.ghostty-phil.test", "ghostty-test", "io.phillip.ghostty-phil.debug"])
    func testRejectsOtherBundles(_ bundle: String) {
        #expect(classify(IPS.make(headerBundle: bundle, payloadBundle: bundle)) == .rejected("other bundle"))
        #expect(classify(IPS.make(headerBundle: nil, payloadBundle: bundle)) == .rejected("other bundle"))
    }

    @Test func testRejectsBundleDisagreement() {
        #expect(classify(IPS.make(payloadBundle: "com.mitchellh.ghostty")) == .rejected("bundle ID mismatch"))
        #expect(classify(IPS.make(headerBundle: "com.mitchellh.ghostty")) == .rejected("bundle ID mismatch"))
    }

    @Test(arguments: ["298", "385", "288", "211"])
    func testRejectsNonCrashBugTypes(_ bugType: String) {
        #expect(classify(IPS.make(bugType: bugType)) == .rejected("bug_type"))
    }

    @Test func testIncidentIDRules() {
        #expect(classify(IPS.make(payloadID: "1a2b3c4d-0000-4000-8000-00000000aaaa"))
            == .candidate(incidentID: "1A2B3C4D-0000-4000-8000-00000000AAAA"))
        #expect(classify(IPS.make(payloadID: "FFFFFFFF-0000-4000-8000-00000000AAAA")) == .rejected("incident ID mismatch"))
        #expect(classify(IPS.make(headerID: nil)) == .candidate(incidentID: "1A2B3C4D-0000-4000-8000-00000000AAAA"))
        #expect(classify(IPS.make(headerID: nil, payloadID: nil)) == .rejected("no incident ID"))
        #expect(classify(IPS.make(headerID: "short", payloadID: nil)) == .rejected("bad incident ID"))
        #expect(classify(IPS.make(headerID: "../../etc/passwd", payloadID: nil)) == .rejected("bad incident ID"))
    }

    @Test func testPartialFiles() {
        let full = IPS.make()
        let partial = full.prefix(full.count - 20)
        #expect(classify(partial, fresh: true) == .freshPartial)
        #expect(classify(partial, fresh: false) == .rejected("unparseable"))
        #expect(classify(full.prefix(30), fresh: true) == .freshPartial)
    }
}

// MARK: - Encoding

struct CrashUploaderGzipTests {
    @Test func testGzipRoundTrips() throws {
        let data = IPS.make(padding: 400)
        #expect(data.count > CrashUploader.gzipThreshold)
        let gz = try #require(CrashUploader.gzip(data))
        #expect(gz.prefix(3) == Data([0x1f, 0x8b, 0x08]))  // RFC 1952 magic + deflate
        #expect(gz.count < data.count)
        #expect(gunzip(gz) == data)
    }

    @Test func testSmallBodiesStayPlain() {
        let data = IPS.make()
        #expect(data.count <= CrashUploader.gzipThreshold)
        let body = CrashUploader.encodeBody(data)
        #expect(!body.gzipped)
        #expect(body.data == data)
    }

    @Test func testIncompressibleBodiesStayPlain() {
        var random = Data(count: 8 * 1024)
        random.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        let body = CrashUploader.encodeBody(random)
        #expect(!body.gzipped)
        #expect(body.data == random)
    }

    @Test func testStatusClassification() {
        for code in [200, 201, 409, 400, 413] { #expect(CrashUploader.classify(status: code) == .done(code)) }
        for code in [401, 403] { #expect(CrashUploader.classify(status: code) == .auth(code)) }
        for code in [429, 500, 502, 503, 504, 302, 404] {
            #expect(CrashUploader.classify(status: code) == .transient("HTTP \(code)"))
        }
    }

    @Test func testScheduleDelays() {
        typealias Outcome = CrashUploader.PassOutcome
        func delay(_ outcome: Outcome, _ failures: Int) -> [Double] {
            let (seconds, next) = CrashUploader.nextDelay(after: outcome, failures: failures)
            return [seconds, Double(next)]
        }
        var transient = Outcome()
        transient.transient = true
        #expect(delay(transient, 0) == [60, 1])
        #expect(delay(transient, 1) == [300, 2])
        #expect(delay(transient, 2) == [1800, 3])
        #expect(delay(transient, 9) == [1800, 10])
        #expect(delay(Outcome(), 3) == [6 * 3600, 0])
        var more = Outcome()
        more.morePending = true
        #expect(delay(more, 0) == [30, 0])
    }
}

// MARK: - Upload state machine

@Suite(.serialized)
struct CrashUploaderUploadTests {
    private static func id(_ n: Int) -> String { String(format: "1A2B3C4D-0000-4000-8000-%012d", n) }

    @Test func testUploadsOwnCrashOnceWithHeaders() async throws {
        let box = Sandbox()
        let data = IPS.make(padding: 400)
        box.write("Ghostty Phil-2026-12-08-120000.ips", data)
        box.write("ghostty-2026-12-08-120000.ips", IPS.make(
            headerBundle: "com.mitchellh.ghostty", payloadBundle: "com.mitchellh.ghostty",
            headerID: Self.id(9), payloadID: Self.id(9)))
        CrashMockProtocol.reset { _ in .status(201) }
        let uploader = box.uploader()

        let outcome = await uploader.runPass()
        #expect(outcome.uploaded == ["1A2B3C4D-0000-4000-8000-00000000AAAA"])
        let seen = CrashMockProtocol.seen
        try #require(seen.count == 1)
        #expect(seen[0].method == "PUT")
        #expect(seen[0].path == "/crashes/v1/reports/1A2B3C4D-0000-4000-8000-00000000AAAA")
        #expect(seen[0].headers["Authorization"] == "Bearer secret-token")
        #expect(seen[0].headers["Content-Type"] == "application/octet-stream")
        #expect(seen[0].headers["Content-Encoding"] == "gzip")
        #expect(seen[0].headers["X-Ghostty-Host"] == "test-mac")
        #expect(gunzip(seen[0].body) == data)

        // Recorded: a second pass sends nothing.
        #expect(await uploader.loadState().ids(endpoint: "https://collector.example/crashes/") == ["1A2B3C4D-0000-4000-8000-00000000AAAA"])
        let again = await uploader.runPass()
        #expect(again == CrashUploader.PassOutcome())
        #expect(CrashMockProtocol.seen.count == 1)

        // Persisted across instances.
        _ = await box.uploader().runPass()
        #expect(CrashMockProtocol.seen.count == 1)
    }

    @Test func testSmallReportIsSentPlain() async {
        let box = Sandbox()
        let data = IPS.make()
        box.write("a.ips", data)
        CrashMockProtocol.reset { _ in .status(201) }
        _ = await box.uploader().runPass()
        #expect(CrashMockProtocol.seen.first?.headers["Content-Encoding"] == nil)
        #expect(CrashMockProtocol.seen.first?.body == data)
    }

    @Test(arguments: [200, 409, 400, 413])
    func testFinalStatusesAreMarkedDone(_ status: Int) async {
        let box = Sandbox()
        box.write("a.ips", IPS.make())
        CrashMockProtocol.reset { _ in .status(status) }
        let uploader = box.uploader()
        let outcome = await uploader.runPass()
        #expect(!outcome.transient)
        #expect(await uploader.loadState().entries.map(\.status) == [status])
        #expect(await uploader.loadState().entries.map(\.endpoint) == ["https://collector.example/crashes/"])
        _ = await uploader.runPass()
        #expect(CrashMockProtocol.seen.count == 1)
    }

    @Test(arguments: [401, 403])
    func testAuthFailureAbortsPass(_ status: Int) async {
        let box = Sandbox()
        for n in 0..<3 {
            box.write("r\(n).ips", IPS.make(headerID: Self.id(n), payloadID: Self.id(n)), age: Double(100 + n))
        }
        CrashMockProtocol.reset { _ in .status(status) }
        let uploader = box.uploader()
        let outcome = await uploader.runPass()
        #expect(outcome.authFailed)
        #expect(CrashMockProtocol.seen.count == 1)
        #expect(await uploader.loadState().entries.isEmpty)

        // A fixed token works on the next pass.
        CrashMockProtocol.reset { _ in .status(201) }
        let next = await uploader.runPass()
        #expect(next.uploaded.count == 3)
    }

    @Test(arguments: [CrashMockProtocol.Reply.status(503), .status(429), .failure(.notConnectedToInternet), .failure(.timedOut)])
    func testTransientFailuresRetry(_ reply: CrashMockProtocol.Reply) async {
        let box = Sandbox()
        box.write("a.ips", IPS.make())
        box.write("b.ips", IPS.make(headerID: Self.id(2), payloadID: Self.id(2)))
        CrashMockProtocol.reset { _ in reply }
        let uploader = box.uploader()
        let outcome = await uploader.runPass()
        #expect(outcome.transient)
        #expect(outcome.uploaded.isEmpty)
        #expect(CrashMockProtocol.seen.count == 2)  // transient doesn't stop the pass
        #expect(await uploader.loadState().entries.isEmpty)

        CrashMockProtocol.reset { _ in .status(201) }
        #expect(await uploader.runPass().uploaded.count == 2)
    }

    @Test func testTenPerPass() async {
        let box = Sandbox()
        for n in 0..<13 {
            box.write("r\(n).ips", IPS.make(headerID: Self.id(n), payloadID: Self.id(n)), age: Double(100 + n))
        }
        CrashMockProtocol.reset { _ in .status(201) }
        let uploader = box.uploader()
        let first = await uploader.runPass()
        #expect(first.uploaded.count == 10)
        #expect(first.morePending)
        // Newest first.
        #expect(first.uploaded.first == Self.id(0))
        let second = await uploader.runPass()
        #expect(second.uploaded == [Self.id(10), Self.id(11), Self.id(12)])
        #expect(!second.morePending)
    }

    @Test func testStateIsCappedToMostRecent() async throws {
        let box = Sandbox()
        var state = CrashUploader.State()
        let base = Date(timeIntervalSince1970: 1_700_000_000)  // before the sandbox's now
        let endpoint = "https://collector.example/crashes/"
        for n in 0..<250 { state.record(Self.id(n), endpoint: endpoint, status: 201, at: base.addingTimeInterval(Double(n))) }
        // Another collector's entries neither count toward nor get evicted by this cap.
        state.record("STAGINGID-1", endpoint: "https://staging.example/c/", status: 201, at: base)
        #expect(state.entries(endpoint: endpoint).count == 200)
        #expect(state.entries.count == 201)
        #expect(state.entries(endpoint: endpoint).first?.id == Self.id(50))
        #expect(state.entries.last?.id == Self.id(249))

        // A pass writes a valid capped file.
        try FileManager.default.createDirectory(at: box.state.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: box.state)
        box.write("a.ips", IPS.make())
        CrashMockProtocol.reset { _ in .status(201) }
        let uploader = box.uploader()
        _ = await uploader.runPass()
        let saved = await uploader.loadState()
        #expect(saved.entries(endpoint: endpoint).count == 200)
        #expect(saved.entries.last?.id == "1A2B3C4D-0000-4000-8000-00000000AAAA")
        #expect(!saved.ids(endpoint: endpoint).contains(Self.id(50)))
        #expect(saved.ids(endpoint: "https://staging.example/c/") == ["STAGINGID-1"])
    }

    @Test func testFileFilters() async throws {
        let box = Sandbox()
        let good = IPS.make()
        box.write("stale.ips", IPS.make(headerID: Self.id(1), payloadID: Self.id(1)), age: 15 * 24 * 3600)
        box.write("huge.ips", IPS.make(headerID: Self.id(2), payloadID: Self.id(2), padding: 60_000))
        box.write("wrong.crash", IPS.make(headerID: Self.id(3), payloadID: Self.id(3)))
        box.write("empty.ips", Data())
        let target = box.write("target.json", IPS.make(headerID: Self.id(4), payloadID: Self.id(4)))
        try FileManager.default.createSymbolicLink(
            at: box.reports.appendingPathComponent("link.ips"), withDestinationURL: target)
        box.write("retired.ips", good, in: box.retired)
        box.write("dup.ips", good)  // same incident in both dirs
        let huge = try Data(contentsOf: box.reports.appendingPathComponent("huge.ips"))
        #expect(huge.count > CrashUploader.maxReportBytes)

        CrashMockProtocol.reset { _ in .status(201) }
        let outcome = await box.uploader().runPass()
        #expect(outcome.uploaded == ["1A2B3C4D-0000-4000-8000-00000000AAAA"])
        #expect(CrashMockProtocol.seen.count == 1)
    }

    @Test func testFreshPartialIsRetried() async throws {
        let box = Sandbox()
        let full = IPS.make()
        let url = box.write("fresh.ips", full.prefix(full.count / 2), age: 5)
        CrashMockProtocol.reset { _ in .status(201) }
        let uploader = box.uploader()
        let first = await uploader.runPass()
        #expect(first.freshPending)
        #expect(CrashMockProtocol.seen.isEmpty)
        #expect(await uploader.loadState().entries.isEmpty)

        // ReportCrash finishes writing; the next pass sends it.
        try full.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: box.now.addingTimeInterval(-25)], ofItemAtPath: url.path)
        let second = await uploader.runPass()
        #expect(second.uploaded == ["1A2B3C4D-0000-4000-8000-00000000AAAA"])
    }

    /// An upload to another collector doesn't hide the incident from this one.
    @Test func testLedgerIsPerEndpoint() async throws {
        let box = Sandbox()
        box.write("a.ips", IPS.make())
        var state = CrashUploader.State()
        state.record("1A2B3C4D-0000-4000-8000-00000000AAAA", endpoint: "https://staging.example/c/", status: 201, at: box.now)
        try FileManager.default.createDirectory(at: box.state.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: box.state)
        CrashMockProtocol.reset { _ in .status(201) }
        let outcome = await box.uploader().runPass()
        #expect(outcome.uploaded == ["1A2B3C4D-0000-4000-8000-00000000AAAA"])
        #expect(await box.uploader().loadState().entries.count == 2)
    }

    @Test func testNoHostOmitsHeader() async {
        let box = Sandbox()
        box.write("a.ips", IPS.make())
        CrashMockProtocol.reset { _ in .status(201) }
        _ = await box.uploader(host: nil).runPass()
        #expect(CrashMockProtocol.seen.count == 1)
        #expect(CrashMockProtocol.seen.first?.headers["X-Ghostty-Host"] == nil)
    }

    @Test func testMissingDirectoriesAndNoTokenAreQuiet() async {
        let box = Sandbox()
        CrashMockProtocol.reset { _ in .status(201) }
        let missing = box.root.appendingPathComponent("nope")
        #expect(await box.uploader(directories: [missing]).runPass() == CrashUploader.PassOutcome())

        box.write("a.ips", IPS.make())
        #expect(await box.uploader(token: nil).runPass() == CrashUploader.PassOutcome())
        #expect(CrashMockProtocol.seen.isEmpty)
    }
}
