import Foundation
import OSLog
import Security
import zlib

/// Uploads this app's macOS crash reports (`.ips`, bug type 309) to the Ghostty Phil
/// crash collector in the background, silently.
///
/// Inert unless all three gates pass: the production bundle ID, an `https://` URL
/// stamped into Info.plist as `GhosttyPhilCrashUploadURL` by `ghostty-rebuild publish`,
/// and a write token in the Keychain. Neither the URL nor the token lives in source.
///
/// Reports are sent byte-for-byte: the `.ips` already names the crashed binary's own
/// version, slice UUID and images, so nothing about the uploading build is attached.
actor CrashUploader {
    /// Info.plist key holding the collector's base URL.
    static let infoPlistKey = "GhosttyPhilCrashUploadURL"
    /// Keychain generic-password service holding the bearer write token.
    static let keychainService = "ghostty-phil-crash-write-token"

    static let maxReportBytes = 2 * 1024 * 1024
    static let maxReportAge: TimeInterval = 14 * 24 * 3600
    static let freshWindow: TimeInterval = 30
    static let maxPerPass = 10
    static let stateCap = 200
    static let gzipThreshold = 4 * 1024
    static let requestTimeout: TimeInterval = 15
    static let firstPassDelay: TimeInterval = 2
    static let secondPassDelay: TimeInterval = 20
    static let periodicInterval: TimeInterval = 6 * 3600
    static let backoff: [TimeInterval] = [60, 5 * 60, 30 * 60]
    /// Delay before the next pass when one stopped at `maxPerPass` or saw a fresh partial file.
    static let followUpDelay: TimeInterval = 30

    struct Config: Sendable {
        /// Collector base URL; reports go to `<endpoint>/v1/reports/<incident_id>`.
        var endpoint: URL
        var bundleIdentifier: String
        /// Read on every pass, so re-enrolling a token takes effect without a relaunch.
        var token: @Sendable () -> String?
        var reportDirectories: [URL]
        var stateFile: URL
        var session: URLSession
        /// Sent as `X-Ghostty-Host` so reports say which Mac crashed; nil or empty omits it.
        var host: String?
        var now: @Sendable () -> Date
        var sleep: @Sendable (TimeInterval) async throws -> Void
    }

    private let config: Config
    private let log: Logger
    private var loop: Task<Void, Never>?

    init(config: Config) {
        self.config = config
        self.log = Logger(subsystem: config.bundleIdentifier, category: "crash-upload")
    }

    // MARK: Gating

    /// The stamped upload URL, or nil unless it's a non-empty `https://` URL with a host.
    static func uploadURL(infoDictionary: [String: Any]?) -> URL? {
        guard let raw = infoDictionary?[infoPlistKey] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func isSupported(bundleIdentifier: String?, infoDictionary: [String: Any]?, token: String?) -> Bool {
        guard bundleIdentifier == UpdateController.otaBundleIdentifier,
              uploadURL(infoDictionary: infoDictionary) != nil else { return false }
        return !(token ?? "").isEmpty
    }

    /// The live uploader, or nil when any gate fails. The token is only read once the
    /// bundle and URL gates pass, so dev builds never touch the Keychain.
    static func makeLive(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        token: @escaping @Sendable () -> String? = { liveToken() }
    ) -> CrashUploader? {
        guard bundleIdentifier == UpdateController.otaBundleIdentifier,
              let endpoint = uploadURL(infoDictionary: infoDictionary),
              isSupported(bundleIdentifier: bundleIdentifier, infoDictionary: infoDictionary, token: token())
        else { return nil }

        let reports = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout * 2
        configuration.waitsForConnectivity = false
        return CrashUploader(config: Config(
            endpoint: endpoint,
            bundleIdentifier: UpdateController.otaBundleIdentifier,
            token: token,
            reportDirectories: [reports, reports.appendingPathComponent("Retired")],
            stateFile: supportDirectory.appendingPathComponent("uploaded-crashes.json"),
            session: URLSession(configuration: configuration),
            host: resolveHost(
                override: UserDefaults.standard.string(forKey: hostDefaultsKey),
                hostName: ProcessInfo.processInfo.hostName),
            now: { Date() },
            sleep: { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }))
    }

    /// `~/Library/Application Support/io.phillip.ghostty-phil`.
    static var supportDirectory: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(UpdateController.otaBundleIdentifier)
    }

    /// Token file written by enrollment; preferred over the Keychain, whose partition
    /// lists make `security`-added items unreadable to the app without a prompt.
    static var tokenFile: URL { supportDirectory.appendingPathComponent("crash-upload-token") }

    /// The token file first, then the silent Keychain lookup.
    static func liveToken() -> String? {
        readTokenFile(at: tokenFile) ?? readKeychainToken()
    }

    /// The trimmed first line of a regular (non-symlink) file, or nil.
    static func readTokenFile(at url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let data = try? Data(contentsOf: url), data.count <= 4096,
              let text = String(data: data, encoding: .utf8) else { return nil }
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let token = line.trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }

    /// UserDefaults key overriding the host name sent with reports.
    static let hostDefaultsKey = "GhosttyPhilCrashUploadHost"

    /// The override if set, else the host name without `.local`; limited to 64 chars of
    /// `[A-Za-z0-9._-]`. Nil when nothing usable remains.
    static func resolveHost(override: String?, hostName: String?) -> String? {
        let trimmed = override?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var raw = trimmed.isEmpty ? (hostName ?? "") : trimmed
        if trimmed.isEmpty, raw.lowercased().hasSuffix(".local") { raw.removeLast(".local".count) }
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let clean = String(raw.filter { allowed.contains($0) }.prefix(64))
        return clean.isEmpty ? nil : clean
    }

    /// The enrolled write token. Never shows Keychain UI: an item that would need a
    /// prompt reads as absent.
    ///
    /// `kSecUseAuthenticationUISkip` alone doesn't stop the legacy keychain's ACL and
    /// partition-list prompts (verified on macOS 27), so interaction is switched off
    /// for the read. Ghostty has no other Keychain users that could race this toggle.
    static func readKeychainToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUISkip,
        ]
        var result: AnyObject?
        var wasAllowed: DarwinBoolean = true
        SecKeychainGetUserInteractionAllowed(&wasAllowed)
        SecKeychainSetUserInteractionAllowed(false)
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        SecKeychainSetUserInteractionAllowed(wasAllowed.boolValue)
        guard status == errSecSuccess,
              let data = result as? Data,
              let token = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else { return nil }
        return token
    }

    // MARK: Scheduling

    /// Starts the background schedule: passes at +2s and +20s, then every 6 hours, with
    /// bounded backoff while transient failures leave reports pending. Idempotent.
    func start() {
        guard loop == nil else { return }
        // Strong capture: the schedule owns the uploader until stop().
        loop = Task { await self.runSchedule() }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    private func runSchedule() async {
        var outcome = PassOutcome()
        do {
            try await config.sleep(Self.firstPassDelay)
            outcome = await runPass()
            try await config.sleep(Self.secondPassDelay - Self.firstPassDelay)
            outcome = await runPass()
            var failures = 0
            while !Task.isCancelled {
                let delay: TimeInterval
                (delay, failures) = Self.nextDelay(after: outcome, failures: failures)
                try await config.sleep(delay)
                outcome = await runPass()
            }
        } catch {
            // Cancelled.
        }
    }

    /// How long to wait before the next pass, and the updated consecutive-failure count.
    static func nextDelay(after outcome: PassOutcome, failures: Int) -> (TimeInterval, Int) {
        if outcome.transient {
            return (backoff[min(failures, backoff.count - 1)], failures + 1)
        }
        if outcome.morePending || outcome.freshPending {
            return (followUpDelay, 0)
        }
        return (periodicInterval, 0)
    }

    // MARK: Passes

    struct PassOutcome: Equatable, Sendable {
        var uploaded: [String] = []
        var rejected: [String] = []
        /// A 429, 5xx or network error left reports pending.
        var transient = false
        /// A 401/403 stopped the pass.
        var authFailed = false
        /// The pass stopped at `maxPerPass` with more candidates waiting.
        var morePending = false
        /// A fresh, still-unparseable `.ips` was skipped for a later pass.
        var freshPending = false
    }

    /// One scan-and-upload pass. Serialized by the actor; safe to call directly in tests.
    @discardableResult
    func runPass() async -> PassOutcome {
        var outcome = PassOutcome()
        var state = loadState()
        let endpoint = config.endpoint.absoluteString
        let scan = scan(done: state.ids(endpoint: endpoint))
        outcome.freshPending = scan.freshPending
        guard !scan.candidates.isEmpty else { return outcome }
        guard let token = config.token(), !token.isEmpty else {
            log.info("crash upload: no write token; skipping \(scan.candidates.count) report(s)")
            return outcome
        }

        let batch = scan.candidates.prefix(Self.maxPerPass)
        outcome.morePending = scan.candidates.count > Self.maxPerPass
        for report in batch {
            if Task.isCancelled { break }
            let result = await upload(report, token: token)
            switch result {
            case .done(let status):
                if (200...299).contains(status) {
                    outcome.uploaded.append(report.incidentID)
                } else {
                    outcome.rejected.append(report.incidentID)
                }
                log.info("crash upload: \(report.incidentID, privacy: .public) -> \(status)")
                state.record(report.incidentID, endpoint: endpoint, status: status, at: config.now())
                saveState(state)
            case .auth(let status):
                log.error("crash upload: token rejected (\(status)); stopping pass")
                outcome.authFailed = true
                outcome.morePending = false
                return outcome
            case .transient(let detail):
                log.info("crash upload: \(report.incidentID, privacy: .public) transient: \(detail, privacy: .public)")
                outcome.transient = true
            }
        }
        return outcome
    }

    enum UploadResult: Equatable {
        /// Stored, duplicate or permanently rejected: never retry.
        case done(Int)
        /// Bad or revoked token: abandon the pass.
        case auth(Int)
        /// Retry later.
        case transient(String)
    }

    static func classify(status: Int) -> UploadResult {
        switch status {
        case 200, 201, 409, 400, 413: return .done(status)
        case 401, 403: return .auth(status)
        default: return .transient("HTTP \(status)")
        }
    }

    private func upload(_ report: Report, token: String) async -> UploadResult {
        let url = config.endpoint
            .appendingPathComponent("v1")
            .appendingPathComponent("reports")
            .appendingPathComponent(report.incidentID)
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.httpMethod = "PUT"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let body = Self.encodeBody(report.data)
        if let host = config.host, !host.isEmpty {
            request.setValue(host, forHTTPHeaderField: "X-Ghostty-Host")
        }
        if body.gzipped {
            request.setValue("gzip", forHTTPHeaderField: "Content-Encoding")
        }
        do {
            let (_, response) = try await config.session.upload(for: request, from: body.data)
            guard let http = response as? HTTPURLResponse else { return .transient("non-HTTP response") }
            return Self.classify(status: http.statusCode)
        } catch {
            return .transient((error as NSError).localizedDescription)
        }
    }

    /// The request body: gzip when the report is over 4 KiB and compression helps.
    static func encodeBody(_ data: Data) -> (data: Data, gzipped: Bool) {
        guard data.count > gzipThreshold, let gz = gzip(data), gz.count < data.count else {
            return (data, false)
        }
        return (gz, true)
    }

    /// RFC 1952 gzip via zlib (`windowBits = 15 + 16`).
    static func gzip(_ data: Data) -> Data? {
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY,
            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data(count: Int(deflateBound(&stream, uLong(data.count))))
        let status: Int32 = data.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                stream.next_in = UnsafeMutablePointer(
                    mutating: input.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = out.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(out.count)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { return nil }
        output.count = Int(stream.total_out)
        return output
    }

    // MARK: Discovery

    struct Report: Equatable, Sendable {
        var incidentID: String
        var url: URL
        var modified: Date
        var data: Data
    }

    enum Classification: Equatable {
        case candidate(incidentID: String)
        case rejected(String)
        /// Fresh and unparseable: probably still being written. Try again later.
        case freshPartial
    }

    struct ScanResult {
        /// Newest first, deduplicated, not yet uploaded.
        var candidates: [Report] = []
        var freshPending = false
    }

    private func scan(done: Set<String>) -> ScanResult {
        var result = ScanResult()
        var seen = done
        let now = config.now()
        var found: [Report] = []
        for directory in config.reportDirectories {
            for file in listReports(in: directory, now: now) {
                guard let data = try? Data(contentsOf: file.url, options: .mappedIfSafe) else { continue }
                let fresh = now.timeIntervalSince(file.modified) < Self.freshWindow
                switch Self.classify(data, bundleIdentifier: config.bundleIdentifier, fresh: fresh) {
                case .candidate(let id):
                    guard !seen.contains(id) else { continue }
                    seen.insert(id)
                    found.append(Report(incidentID: id, url: file.url, modified: file.modified, data: data))
                case .freshPartial:
                    result.freshPending = true
                case .rejected:
                    break
                }
            }
        }
        result.candidates = found.sorted { $0.modified > $1.modified }
        return result
    }

    struct ListedFile {
        var url: URL
        var modified: Date
    }

    /// Regular `.ips` files within the size and age limits. Missing or unreadable
    /// directories just yield nothing.
    private func listReports(in directory: URL, now: Date) -> [ListedFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                log.debug("crash upload: \(directory.path, privacy: .public) missing")
            } else {
                log.info("crash upload: \(directory.path, privacy: .public) unreadable: \(error.code)")
            }
            return []
        }
        if entries.isEmpty {
            log.debug("crash upload: \(directory.path, privacy: .public) empty")
        }
        return entries.compactMap { url in
            guard url.pathExtension.lowercased() == "ips",
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true, values.isRegularFile == true,
                  let size = values.fileSize, size > 0, size <= Self.maxReportBytes,
                  let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) <= Self.maxReportAge else { return nil }
            return ListedFile(url: url, modified: modified)
        }
    }

    /// `^[A-Za-z0-9_-]{8,80}$`, as the collector requires.
    static func isValidIncidentID(_ id: String) -> Bool {
        (8...80).contains(id.utf8.count) && id.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "-"): return true
            default: return false
            }
        }
    }

    /// Whether `data` is a crash report (bug type 309) from exactly `bundleIdentifier`.
    static func classify(_ data: Data, bundleIdentifier: String, fresh: Bool) -> Classification {
        let newline = data.firstIndex(of: UInt8(ascii: "\n")) ?? data.endIndex
        let headerData = data[data.startIndex..<newline]
        let payloadData = newline < data.endIndex ? data[data.index(after: newline)...] : Data()

        let header = (try? JSONSerialization.jsonObject(with: headerData)) as? [String: Any]
        let payload = (try? JSONSerialization.jsonObject(with: payloadData)) as? [String: Any]
        guard let header, let payload else {
            return fresh ? .freshPartial : .rejected("unparseable")
        }

        guard header["bug_type"] as? String == "309" else { return .rejected("bug_type") }

        let headerBundle = header["bundleID"] as? String
        let payloadBundle = (payload["bundleInfo"] as? [String: Any])?["CFBundleIdentifier"] as? String
        guard let bundle = headerBundle ?? payloadBundle else { return .rejected("no bundle ID") }
        if let headerBundle, let payloadBundle, headerBundle != payloadBundle {
            return .rejected("bundle ID mismatch")
        }
        guard bundle == bundleIdentifier else { return .rejected("other bundle") }

        let headerID = header["incident_id"] as? String
        let payloadID = payload["incident"] as? String
        guard let id = headerID ?? payloadID else { return .rejected("no incident ID") }
        if let headerID, let payloadID, headerID.caseInsensitiveCompare(payloadID) != .orderedSame {
            return .rejected("incident ID mismatch")
        }
        guard isValidIncidentID(id) else { return .rejected("bad incident ID") }
        return .candidate(incidentID: id)
    }

    // MARK: State

    /// Finished reports per collector, so an upload to a staging URL never hides the
    /// incident from production.
    struct State: Codable, Equatable {
        struct Entry: Codable, Equatable {
            var id: String
            var endpoint: String
            var status: Int
            var at: Date
        }

        var entries: [Entry] = []

        func entries(endpoint: String) -> [Entry] { entries.filter { $0.endpoint == endpoint } }

        func ids(endpoint: String) -> Set<String> { Set(entries(endpoint: endpoint).map(\.id)) }

        /// Records a finished report, keeping each endpoint's `stateCap` most recent.
        mutating func record(_ id: String, endpoint: String, status: Int, at date: Date) {
            entries.removeAll { $0.id == id && $0.endpoint == endpoint }
            entries.append(Entry(id: id, endpoint: endpoint, status: status, at: date))
            entries.sort { $0.at < $1.at }
            let mine = entries.indices.filter { entries[$0].endpoint == endpoint }
            if mine.count > CrashUploader.stateCap {
                let drop = Set(mine.prefix(mine.count - CrashUploader.stateCap))
                entries = entries.indices.filter { !drop.contains($0) }.map { entries[$0] }
            }
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    func loadState() -> State {
        guard let data = try? Data(contentsOf: config.stateFile),
              let state = try? Self.decoder.decode(State.self, from: data) else { return State() }
        return state
    }

    private func saveState(_ state: State) {
        do {
            try FileManager.default.createDirectory(
                at: config.stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.encoder.encode(state).write(to: config.stateFile, options: .atomic)
        } catch {
            log.error("crash upload: couldn't save state: \(error.localizedDescription, privacy: .public)")
        }
    }
}
