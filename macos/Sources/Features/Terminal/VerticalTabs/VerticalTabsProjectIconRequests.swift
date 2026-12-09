import AppKit
import Foundation
import ImageIO

/// Generated project icons, shared with `agentd-note-nudger` through
/// `$XDG_CACHE_HOME/project-icons/` (else `~/.cache/project-icons/`):
///
/// - `auto.toml` (read only here): `[projects."<id>"]` tables like
///   `project-icons.toml`'s, keyed by a `ProjectIdentity.id` exactly. They
///   only decorate an identity that resolved with no icon; they never take
///   part in grouping.
/// - `requests.json` (written only here): the projects still wanting an
///   icon. A request is done once `auto.toml`'s entry carries its `request_id`.
extension VerticalTabs.ProjectIcons {
    // MARK: Project roots

    enum ProjectRoots {
        /// Version control: the nearest one is the checkout.
        static let vcsMarkers: Set<String> = [".git", ".jj"]
        /// Manifests that make a folder without version control a project root.
        static let rootManifests: Set<String> = ["Package.swift", "go.mod", "package.json", "Cargo.toml", "pyproject.toml"]
        /// Root manifests plus build files: enough to ask for a generated icon.
        static let requestManifests: Set<String> = rootManifests.union(["Makefile", "BUILD", "CMakeLists.txt"])
        static let projectSuffixes = [".xcodeproj", ".xcworkspace"]

        static func hasVCS(_ dir: String, fileManager: FileManager = .default) -> Bool {
            vcsMarkers.contains { fileManager.fileExists(atPath: (dir as NSString).appendingPathComponent($0)) }
        }

        /// A checkout, or an Xcode, SwiftPM, Go, Node, Rust or Python project.
        static func isRoot(_ dir: String, fileManager: FileManager = .default) -> Bool {
            contains(dir, names: vcsMarkers.union(rootManifests), fileManager: fileManager)
        }

        /// `isRoot`, or a folder with a build file (`Makefile`, `BUILD`, `CMakeLists.txt`).
        static func isRequestable(_ dir: String, fileManager: FileManager = .default) -> Bool {
            contains(dir, names: vcsMarkers.union(requestManifests), fileManager: fileManager)
        }

        private static func contains(_ dir: String, names: Set<String>, fileManager: FileManager) -> Bool {
            guard let entries = try? fileManager.contentsOfDirectory(atPath: dir) else { return false }
            return entries.contains { name in
                names.contains(name) || projectSuffixes.contains { name.hasSuffix($0) }
            }
        }
    }

    // MARK: Local raster icons

    /// A repo's own square-ish logo, for projects with no app icon.
    enum LocalAssets {
        /// Tried in order; only these, so the probe stays a handful of `stat`s.
        static let candidates = ["icon.png", "logo.png", "favicon.png", "favicon.ico", ".github/logo.png", "docs/logo.png"]
        static let minSide = 32
        /// Wider than this is a wordmark banner, not an icon.
        static let maxAspect = 1.4

        /// The first acceptable candidate under `root`.
        static func icon(inProject root: String, fileManager: FileManager = .default) -> String? {
            for name in candidates {
                let path = (root as NSString).appendingPathComponent(name)
                if fileManager.fileExists(atPath: path), isAcceptable(path) { return path }
            }
            return nil
        }

        /// Big enough, roughly square (from the header, without decoding),
        /// and decodable.
        static func isAcceptable(_ path: String) -> Bool {
            guard let size = pixelSize(path) else { return false }
            return isIconShaped(width: size.width, height: size.height) && NSImage(contentsOfFile: path) != nil
        }

        static func isIconShaped(width: Int, height: Int) -> Bool {
            guard width >= minSide, height >= minSide else { return false }
            return Double(max(width, height)) / Double(min(width, height)) <= maxAspect
        }

        /// The largest frame's pixel size (an `.ico` holds several).
        static func pixelSize(_ path: String) -> (width: Int, height: Int)? {
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
            var best: (width: Int, height: Int)?
            for index in 0..<min(CGImageSourceGetCount(source), 16) {
                guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                      let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                      let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { continue }
                if best == nil || width * height > best!.width * best!.height { best = (width, height) }
            }
            return best
        }
    }

    // MARK: Requests

    struct IconRequest: Codable, Equatable {
        /// The project's `ProjectIdentity.id`.
        var path: String
        var name: String
        /// Neighbouring project names, so the generator can pick a distinct icon.
        var siblings: [String]
        /// `auto:<path>` for a passive request, a UUID for Regenerate.
        var requestID: String
        /// Regenerate: replace an existing auto icon.
        var force: Bool
        /// Regenerate: the SF Symbol shown now, to avoid picking again.
        var rejectSymbol: String

        enum CodingKeys: String, CodingKey {
            case path, name, siblings, force
            case requestID = "request_id"
            case rejectSymbol = "reject_symbol"
        }

        static func passiveID(_ path: String) -> String { "auto:" + path }
    }

    struct RequestFile: Codable, Equatable {
        var version = 1
        var requests: [IconRequest] = []

        static func decode(_ data: Data) -> RequestFile? {
            try? JSONDecoder().decode(RequestFile.self, from: data)
        }

        func encoded() -> Data? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try? encoder.encode(self)
        }

        /// Adds a request, replacing the project's earlier one; a passive
        /// request never replaces a waiting one (a forced one, say).
        mutating func add(_ request: IconRequest) {
            if !request.force, requests.contains(where: { $0.path == request.path }) { return }
            requests.removeAll { $0.path == request.path }
            requests.append(request)
        }

        /// Drops requests `auto.toml` answered (its entry carries the request's ID).
        mutating func prune(answeredBy auto: [String: Entry]) -> Bool {
            let before = requests.count
            requests.removeAll { auto[$0.path]?.requestID == $0.requestID }
            return requests.count != before
        }
    }

    /// Folders too broad to name one project.
    static func isBroadRoot(_ path: String, home: String) -> Bool {
        let broad: Set<String> = [
            "", "/", home, "/tmp", "/private/tmp", "/var", "/private/var",
            (home as NSString).appendingPathComponent("Desktop"),
            (home as NSString).appendingPathComponent("Downloads"),
            (home as NSString).appendingPathComponent("Documents"),
        ]
        return broad.contains(path)
    }

    /// Writes `data` to `path` through a sibling temp file and `rename`, so
    /// readers never see a partial file.
    @discardableResult
    static func writeAtomically(_ data: Data, to path: String) -> Bool {
        let dir = (path as NSString).deletingLastPathComponent
        let temp = (dir as NSString).appendingPathComponent(
            ".\((path as NSString).lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).tmp")
        guard FileManager.default.createFile(atPath: temp, contents: data) else { return false }
        guard rename(temp, path) == 0 else {
            unlink(temp)
            return false
        }
        return true
    }
}
