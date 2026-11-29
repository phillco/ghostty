import Foundation

// `<scheme>://artifact/<id>`: an OSC 8 link `richblock` producers (ag) print beside a rich
// block preview. A click opens the artifact's interactive card docked in the clicked split.
// AppKit-free so it runs in hostless tests.
//
// Only in-surface OSC 8 clicks open cards. Regex-detected links, external opens, malformed
// links and links in another build's scheme are claimed and dropped, so none of them reach
// Launch Services or the untrusted-URL opener.

/// How a URL string relates to artifact links.
enum ArtifactLink: Equatable {
    /// Not an artifact link; callers fall through.
    case notOurs
    /// An artifact link we claim but can't honor (bad id, extra parts, other build's scheme).
    case rejected
    /// A well-formed link for this build.
    case open(id: String)

    static let host = "artifact"

    /// Exported to every surface so producers (ag) print only links this build can open:
    /// artifact cards at all, and widget cards (sandboxed, so safe to offer).
    static let surfaceEnvironment = ["GHOSTTY_PHIL_ARTIFACT": "1", "GHOSTTY_PHIL_ARTIFACT_WIDGET": "1"]

    /// Schemes whose `artifact` links are always claimed, whichever build is running.
    static let familySchemes: Set<String> = ["ghostty-phil", "ghostty-phil-test"]

    /// Classifies `string`. `schemes` are the ones this build honors (`FocusLink.schemes`).
    static func classify(_ string: String, schemes: Set<String>) -> ArtifactLink {
        guard let colon = string.firstIndex(of: ":") else { return .notOurs }
        let scheme = string[..<colon].lowercased()
        guard familySchemes.union(schemes).contains(scheme) else { return .notOurs }
        // Read the raw text: URLComponents accepts `artifact:80`, `%61rtifact` and others as
        // host `artifact`, and slash-less `ghostty-phil:artifact/…` must be claimed too.
        let rest = string[string.index(after: colon)...]
        let trimmed = rest.drop { $0 == "/" }
        let authority = trimmed.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        let decoded = (String(authority).removingPercentEncoding ?? String(authority)).lowercased()
        guard decoded.contains(host) else { return .notOurs }

        guard schemes.contains(scheme), rest.count - trimmed.count == 2, authority == host else { return .rejected }
        let path = trimmed.dropFirst(authority.count)
        guard path.hasPrefix("/") else { return .rejected }
        let id = String(path.dropFirst())
        return isValidID(id) ? .open(id: id) : .rejected
    }

    /// Exactly 24 lowercase hex characters (`^[a-f0-9]{24}$`).
    static func isValidID(_ id: String) -> Bool {
        id.utf8.count == 24 && id.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    /// `^[A-Za-z0-9._-]{1,64}$`, and not `.` or `..`.
    static func isValidVersion(_ ver: String) -> Bool {
        guard (1...64).contains(ver.utf8.count), ver != ".", ver != ".." else { return false }
        return ver.utf8.allSatisfy {
            ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A)
                || $0 == 0x2E || $0 == 0x5F || $0 == 0x2D
        }
    }
}

/// `meta.json` of one artifact, validated.
struct ArtifactMeta: Equatable, Decodable {
    enum Kind: String, Decodable {
        case vegaLite = "vega-lite", mermaid, svg, table, widget

        var label: String {
            switch self {
            case .vegaLite: "Vega-Lite"
            case .mermaid: "Mermaid"
            case .svg: "SVG"
            case .table: "Table"
            case .widget: "Widget"
            }
        }

        /// SF Symbol for the header badge.
        var symbol: String {
            switch self {
            case .vegaLite: "chart.bar.xaxis"
            case .mermaid: "point.3.connected.trianglepath.dotted"
            case .svg: "photo"
            case .table: "tablecells"
            case .widget: "cursorarrow.rays"
            }
        }
    }

    var id: String
    var kind: Kind
    var title: String?
    var version: String
    var width: Double?
    var height: Double?

    /// The preferred content aspect (width / height), when the producer gave a sane one.
    var aspect: Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        let a = width / height
        return (0.4...3).contains(a) ? a : nil
    }
}

/// The on-disk artifact store: `$RICHBLOCK_STATE_DIR`, else `~/.local/state/richblock`.
struct ArtifactStore: Equatable {
    var root: URL

    static func `default`(environment: [String: String] = ProcessInfo.processInfo.environment) -> ArtifactStore {
        if let dir = environment["RICHBLOCK_STATE_DIR"], !dir.isEmpty {
            return ArtifactStore(root: URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true))
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ArtifactStore(root: home.appendingPathComponent(".local/state/richblock", isDirectory: true))
    }

    /// Reads and validates `meta.json`; nil when missing, oversized, malformed or mismatched.
    /// Blocking: call off the main thread.
    func meta(id: String) -> ArtifactMeta? {
        guard ArtifactLink.isValidID(id),
              let data = ConfinedFile.read(root: root, ["artifacts", id, "meta.json"], maxBytes: 64 * 1024),
              let meta = try? JSONDecoder().decode(ArtifactMeta.self, from: data),
              meta.id == id, ArtifactLink.isValidVersion(meta.version) else { return nil }
        return meta
    }

    /// `source.txt`, for the card's Copy button. Blocking.
    func source(id: String) -> String? {
        guard ArtifactLink.isValidID(id),
              let data = ConfinedFile.read(root: root, ["artifacts", id, "source.txt"], maxBytes: 1024 * 1024)
        else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Reads a regular file at `root/<components...>` that must stay inside the store: the
/// root may be a symlink (a symlinked state dir), nothing below it may be. Walks from the
/// root with `openat(O_NOFOLLOW)` one component at a time, so a concurrent rename or
/// symlink swap in the store can't redirect the read, then checks the leaf with `fstat`.
enum ConfinedFile {
    static func read(root: URL, _ components: [String], maxBytes: Int) -> Data? {
        guard !components.isEmpty, components.allSatisfy(isSafeComponent) else { return nil }
        var fd = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        for (i, name) in components.enumerated() {
            let leaf = i == components.count - 1
            let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (leaf ? O_NONBLOCK : O_DIRECTORY)
            let next = openat(fd, name, flags)
            close(fd)
            guard next >= 0 else { return nil }
            fd = next
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size >= 0,
              st.st_size <= off_t(maxBytes) else { return nil }
        var data = Data(count: Int(st.st_size))
        var total = 0
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return true }
            while total < buf.count {
                let n = Darwin.read(fd, base + total, buf.count - total)
                if n < 0 { if errno == EINTR { continue }; return false }
                if n == 0 { break }
                total += n
            }
            return true
        }
        return ok ? data.prefix(total) : nil
    }

    /// One plain path component: not `.`/`..`, no separators, NUL, `%` or backslash.
    static func isSafeComponent(_ c: String) -> Bool {
        !c.isEmpty && c.utf8.count <= 255 && c != "." && c != ".."
            && !c.utf8.contains(where: { $0 == 0x2F || $0 == 0 || $0 == 0x25 || $0 == 0x5C })
    }
}
