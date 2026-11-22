import AppKit
import CoreServices
import SwiftUI

/// Project icons for vertical tab rows, from `~/.config/project-icons.toml`
/// (shared with Clarc) or an app named like the project's folder.
///
///     # Most-specific path prefix wins; `<repo>.worktrees/<name>` counts as `<repo>`.
///     # With no entry, a folder named like an app in /Applications or ~/Applications gets its icon.
///     [projects."~/src/ports/ghostty"]
///     app = "~/Applications/Ghostty Phil.app"   # the app's icon
///     [projects."~/bin"]
///     emoji = "🧰"                               # optional: tint = true, color = "#RRGGBB"
///     [projects."~/src/agentic"]
///     sf_symbol = "cpu"                          # tinted: color = "#RRGGBB" or "auto" (default)
///     [projects."~/src/notes"]
///     glyph = "\u{F02D}"                         # a Nerd Font glyph, tinted like sf_symbol
///     [projects."~"]
///     emoji = "🏠"
///     exact = true                               # only this folder, not everything under it
///
/// The parsing and matching here are pure; `VerticalTabsProjectIconStore`
/// reads the file, watches it and caches app icons.
extension VerticalTabs {
    struct ProjectIcon: Equatable {
        enum Source: Equatable {
            /// A file (usually an `.app`) whose Finder icon is the project's.
            case app(path: String)
            case emoji(String)
            case sfSymbol(String)
            /// A Nerd Font glyph.
            case glyph(String)
        }

        enum Tint: Equatable {
            /// Natural colors.
            case none
            /// A hue derived from `project`, like the folder labels.
            case auto
            case rgb(red: Double, green: Double, blue: Double)
        }

        var source: Source
        var tint: Tint = .none
        /// The matched project's folder name: `auto` hues and the tooltip use it.
        var project: String
        /// Bumped on every config reload, so an app's redrawn icon redraws rows.
        var generation = 0
    }

    enum ProjectIcons {
        struct Entry: Equatable {
            /// Normalized (see `normalize`).
            var path: String
            var icon: ProjectIcon
            /// Matches only `path` itself, not its subfolders.
            var exact = false
        }

        struct Config: Equatable {
            var entries: [Entry] = []
            /// Lines skipped, for the log.
            var warnings: [String] = []
        }

        // MARK: Paths

        /// An absolute, `/`-separated path with `~` and `file://` expanded,
        /// `.`/`..` and repeated or trailing slashes resolved, and every
        /// `<repo>.worktrees/<name>` folded into `<repo>` (unless `foldWorktrees`
        /// is false: an app path names a real file). Symlinks are kept.
        /// nil for an empty or relative path.
        static func normalize(_ raw: String, home: String, foldWorktrees: Bool = true) -> String? {
            var path = raw.trimmingCharacters(in: .whitespaces)
            if path.hasPrefix("file://"), let url = URL(string: path) { path = url.path }
            if path == "~" {
                path = home
            } else if path.hasPrefix("~/") {
                path = home + path.dropFirst(1)
            }
            guard path.hasPrefix("/") else { return nil }
            var parts: [String] = []
            for part in path.split(separator: "/", omittingEmptySubsequences: true) {
                switch part {
                case ".": continue
                case "..": if !parts.isEmpty { parts.removeLast() }
                default: parts.append(String(part))
                }
            }
            var folded: [String] = []
            var index = 0
            while index < parts.count {
                let part = parts[index]
                let suffix = ".worktrees"
                if foldWorktrees, part.count > suffix.count, part.hasSuffix(suffix), index + 1 < parts.count {
                    folded.append(String(part.dropLast(suffix.count)))
                    index += 2
                } else {
                    folded.append(part)
                    index += 1
                }
            }
            return "/" + folded.joined(separator: "/")
        }

        static func components(_ normalized: String) -> [Substring] {
            normalized.split(separator: "/")
        }

        // MARK: Matching

        /// The icon for a tab's working directory: the deepest matching entry.
        /// Without one, an app named like one of its folders
        /// (`/Applications/<name>.app`, via `appNamed`), shallowest first, so
        /// entering a project's subfolder never changes its icon. Only folders
        /// inside `home` are tried as app names (outside it, only the last).
        static func icon(
            forPath raw: String?, config: Config, home: String, appNamed: (String) -> String?
        ) -> ProjectIcon? {
            guard let raw, let path = normalize(raw, home: home) else { return nil }
            let parts = components(path)
            var best: (depth: Int, icon: ProjectIcon)?
            for entry in config.entries {
                let matches = entry.exact
                    ? path == entry.path
                    : path == entry.path || entry.path == "/" || path.hasPrefix(entry.path + "/")
                guard matches else { continue }
                let depth = components(entry.path).count
                if best == nil || depth > best!.depth { best = (depth, entry.icon) }
            }

            if let best { return best.icon }

            let homeParts = normalize(home, home: home).map(components) ?? []
            let insideHome = !homeParts.isEmpty && parts.starts(with: homeParts)
            let first = insideHome ? homeParts.count : max(0, parts.count - 1)
            for index in first..<max(first, parts.count) {
                let name = String(parts[index])
                guard !name.hasPrefix("."), let app = appNamed(name) else { continue }
                return ProjectIcon(source: .app(path: app), project: name)
            }
            return nil
        }

        // MARK: Parsing

        /// Parses the TOML subset the file uses: `[projects."<path>"]` tables
        /// (basic, literal or bare keys) holding string and boolean keys, and
        /// `#` comments. Anything else is skipped with a warning, never fatal.
        static func parse(_ text: String, home: String) -> Config {
            var config = Config()
            var table: (path: String, keys: [String: Value], line: Int)?

            func finish() {
                guard let current = table else { return }
                table = nil
                switch entry(path: current.path, keys: current.keys, home: home) {
                case .success(let entry):
                    config.entries.removeAll { $0.path == entry.path }
                    config.entries.append(entry)
                case .failure(let problem):
                    config.warnings.append("line \(current.line): \(problem.message)")
                }
            }

            for (offset, rawLine) in text.components(separatedBy: .newlines).enumerated() {
                let number = offset + 1
                var scanner = Scanner(Substring(rawLine))
                scanner.skipSpace()
                if scanner.atEnd || scanner.peek == "#" { continue }

                if scanner.peek == "[" {
                    finish()
                    if let path = scanner.projectHeader() {
                        table = (path, [:], number)
                    } else if !scanner.isTableHeader {
                        config.warnings.append("line \(number): malformed table header")
                    }
                    continue
                }

                guard let key = scanner.key() else {
                    config.warnings.append("line \(number): expected `key = value`")
                    continue
                }
                scanner.skipSpace()
                guard scanner.take("=") else {
                    config.warnings.append("line \(number): expected `=` after \(key)")
                    continue
                }
                scanner.skipSpace()
                guard let value = scanner.value() else {
                    config.warnings.append("line \(number): unsupported value for \(key)")
                    continue
                }
                scanner.skipSpace()
                guard scanner.atEnd || scanner.peek == "#" else {
                    config.warnings.append("line \(number): unexpected text after \(key)")
                    continue
                }
                table?.keys[key] = value
            }
            finish()
            return config
        }

        enum Value: Equatable {
            case string(String)
            case bool(Bool)
        }

        struct Problem: Error, Equatable {
            let message: String
        }

        /// One `[projects."…"]` table as an entry.
        static func entry(path rawPath: String, keys: [String: Value], home: String) -> Result<Entry, Problem> {
            guard let path = normalize(rawPath, home: home) else {
                return .failure(Problem(message: "\(rawPath): not an absolute or ~ path"))
            }
            func string(_ key: String) -> String? {
                if case .string(let value)? = keys[key], !value.isEmpty { return value }
                return nil
            }
            func bool(_ key: String) -> Bool {
                if case .bool(let value)? = keys[key] { return value }
                return false
            }

            let source: ProjectIcon.Source
            if let app = string("app") {
                source = .app(path: normalize(app, home: home, foldWorktrees: false) ?? app)
            } else if let emoji = string("emoji") {
                source = .emoji(emoji)
            } else if let symbol = string("sf_symbol") {
                source = .sfSymbol(symbol)
            } else if let glyph = string("glyph") {
                source = .glyph(glyph)
            } else {
                return .failure(Problem(message: "\(rawPath): no app, emoji, sf_symbol or glyph"))
            }

            let color = string("color").map { $0.lowercased() == "auto" ? ProjectIcon.Tint.auto : parseColor($0) }
            if let color, color == nil {
                return .failure(Problem(message: "\(rawPath): color must be #RRGGBB, #RGB or auto"))
            }
            let tint: ProjectIcon.Tint
            switch source {
            case .sfSymbol, .glyph:
                tint = color.flatMap { $0 } ?? .auto
            case .app, .emoji:
                tint = bool("tint") ? color.flatMap { $0 } ?? .auto : .none
            }

            let name = (path as NSString).lastPathComponent
            return .success(Entry(
                path: path,
                icon: ProjectIcon(source: source, tint: tint, project: name.isEmpty ? "/" : name),
                exact: bool("exact")))
        }

        /// `#RRGGBB` or `#RGB` (the `#` optional).
        static func parseColor(_ text: String) -> ProjectIcon.Tint? {
            var hex = text.trimmingCharacters(in: .whitespaces)
            if hex.hasPrefix("#") { hex.removeFirst() }
            if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
            return .rgb(
                red: Double((value >> 16) & 0xFF) / 255,
                green: Double((value >> 8) & 0xFF) / 255,
                blue: Double(value & 0xFF) / 255)
        }

        /// Reads one line of the TOML subset.
        struct Scanner {
            private var rest: Substring
            init(_ line: Substring) { rest = line }

            var atEnd: Bool { rest.isEmpty }
            var peek: Character? { rest.first }

            /// Whether the line was some other `[table]` (ignored quietly).
            private(set) var isTableHeader = false

            mutating func skipSpace() {
                while let first = rest.first, first == " " || first == "\t" { rest.removeFirst() }
            }

            mutating func take(_ char: Character) -> Bool {
                guard rest.first == char else { return false }
                rest.removeFirst()
                return true
            }

            /// `[projects."<path>"]`'s path; nil for any other header.
            mutating func projectHeader() -> String? {
                guard take("[") else { return nil }
                if take("[") { // [[array]] tables: not ours
                    isTableHeader = rest.contains("]]")
                    return nil
                }
                skipSpace()
                var keys: [String] = []
                while true {
                    guard let key = key() else { return nil }
                    keys.append(key)
                    skipSpace()
                    if take(".") {
                        skipSpace()
                        continue
                    }
                    break
                }
                guard take("]") else { return nil }
                skipSpace()
                guard atEnd || peek == "#" else { return nil }
                isTableHeader = true
                return keys.count == 2 && keys[0] == "projects" ? keys[1] : nil
            }

            /// A bare (`A-Za-z0-9_-`), "basic" or 'literal' key.
            mutating func key() -> String? {
                if peek == "\"" { return basicString() }
                if peek == "'" { return literalString() }
                var key = ""
                while let first = rest.first, first.isASCII, first.isLetter || first.isNumber || first == "_" || first == "-" {
                    key.append(first)
                    rest.removeFirst()
                }
                return key.isEmpty ? nil : key
            }

            mutating func value() -> Value? {
                switch peek {
                case "\"":
                    if rest.hasPrefix("\"\"\"") { return nil } // multi-line strings: unsupported
                    return basicString().map(Value.string)
                case "'":
                    if rest.hasPrefix("'''") { return nil }
                    return literalString().map(Value.string)
                default:
                    for (word, value) in [("true", true), ("false", false)] where rest.hasPrefix(word) {
                        rest.removeFirst(word.count)
                        return .bool(value)
                    }
                    return nil
                }
            }

            private mutating func literalString() -> String? {
                guard take("'"), let end = rest.firstIndex(of: "'") else { return nil }
                let text = String(rest[..<end])
                rest = rest[rest.index(after: end)...]
                return text
            }

            /// A double-quoted string with TOML's escapes.
            private mutating func basicString() -> String? {
                guard take("\"") else { return nil }
                var text = ""
                while let char = rest.first {
                    rest.removeFirst()
                    switch char {
                    case "\"":
                        return text
                    case "\\":
                        guard let escaped = rest.first else { return nil }
                        rest.removeFirst()
                        switch escaped {
                        case "\"": text.append("\"")
                        case "\\": text.append("\\")
                        case "n": text.append("\n")
                        case "t": text.append("\t")
                        case "r": text.append("\r")
                        case "b": text.append("\u{08}")
                        case "f": text.append("\u{0C}")
                        case "e": text.append("\u{1B}")
                        case "u", "U":
                            let count = escaped == "u" ? 4 : 8
                            let hex = String(rest.prefix(count))
                            guard hex.count == count, let value = UInt32(hex, radix: 16),
                                  let scalar = Unicode.Scalar(value) else { return nil }
                            rest.removeFirst(count)
                            text.unicodeScalars.append(scalar)
                        default:
                            return nil
                        }
                    default:
                        text.append(char)
                    }
                }
                return nil // unterminated
            }
        }
    }
}

// MARK: - Store

/// Reads, watches and caches `project-icons.toml` for every sidebar.
/// Rows resolve their icon during a refresh (memoized per directory); views
/// only read `image(forApp:)`'s in-memory cache, so drawing never touches the
/// disk or `NSWorkspace`.
final class VerticalTabsProjectIconStore {
    static let shared = VerticalTabsProjectIconStore()

    /// Called on the main queue after the file changed and was re-read.
    var onChange: (() -> Void)?

    private(set) var config = VerticalTabs.ProjectIcons.Config()
    private var generation = 0
    private let home = NSHomeDirectory()
    private let fileManager = FileManager.default

    /// Working directory → icon, including misses.
    private var resolved: [String: VerticalTabs.ProjectIcon?] = [:]
    /// Folder name → its app, including misses.
    private var appsByName: [String: String?] = [:]
    /// App path → its icon, drawn once at the size rows use.
    private var images: [String: NSImage] = [:]

    private var stream: FSEventStreamRef?
    /// The paths whose changes count: the config path and its symlink target.
    private var watchedFiles: Set<String> = []
    private var watchedDirs: [String] = []
    private var started = false

    /// `$XDG_CONFIG_HOME/project-icons.toml`, else `~/.config/project-icons.toml`.
    var configPath: String {
        let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (home as NSString).appendingPathComponent(".config")
        return (xdg as NSString).appendingPathComponent("project-icons.toml")
    }

    deinit { stopWatching() }

    /// Loads the file and starts watching it. Idempotent.
    func start() {
        guard !started else { return }
        started = true
        load()
        watch()
    }

    /// The icon for a tab's working directory.
    func icon(forPath path: String?) -> VerticalTabs.ProjectIcon? {
        start()
        guard let path, !path.isEmpty else { return nil }
        if let cached = resolved[path] { return cached }
        var icon = VerticalTabs.ProjectIcons.icon(
            forPath: path, config: config, home: home, appNamed: app(named:))
        icon?.generation = generation
        if case .app(let app)? = icon?.source, images[app] == nil {
            images[app] = Self.render(NSWorkspace.shared.icon(forFile: app))
        }
        resolved[path] = icon
        return icon
    }

    /// An app's icon, if a resolved row uses it. Memory only.
    func image(forApp path: String) -> NSImage? { images[path] }

    // MARK: Loading

    private func load() {
        resolved = [:]
        appsByName = [:]
        images = [:]
        generation += 1
        guard let data = fileManager.contents(atPath: configPath),
              let text = String(bytes: data, encoding: .utf8) else {
            config = .init()
            return
        }
        config = VerticalTabs.ProjectIcons.parse(text, home: home)
        for warning in config.warnings {
            Ghostty.logger.warning("project-icons.toml \(warning, privacy: .public)")
        }
    }

    /// `/Applications/<name>.app` or `~/Applications/<name>.app`, remembered either way.
    private func app(named name: String) -> String? {
        if let known = appsByName[name] { return known }
        let found = ["/Applications", (home as NSString).appendingPathComponent("Applications")]
            .map { ($0 as NSString).appendingPathComponent("\(name).app") }
            .first { fileManager.fileExists(atPath: $0) }
        appsByName[name] = found
        return found
    }

    /// Big enough for a 16pt icon at 2x, so rows never decode the full icns.
    private static func render(_ icon: NSImage) -> NSImage {
        let points: CGFloat = 16
        let image = NSImage(size: NSSize(width: points, height: points))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(points * 2), pixelsHigh: Int(points * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return icon }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        icon.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        image.addRepresentation(rep)
        return image
    }

    // MARK: Watching

    /// Watches the config path's folder and, when it's a symlink (into
    /// `~/bin/dotfiles`), the target's folder, so editors' atomic saves and
    /// checkouts on either side reload.
    private func watch() {
        stopWatching()
        let path = configPath
        let target = symlinkTarget(path)
        let dir = ((path as NSString).deletingLastPathComponent as NSString).resolvingSymlinksInPath
        let linkPath = (dir as NSString).appendingPathComponent((path as NSString).lastPathComponent)
        // Also the fully resolved file, for a chain of symlinks (sc#833a).
        let resolved = (path as NSString).resolvingSymlinksInPath
        watchedFiles = [linkPath, target, resolved]
        // A folder that doesn't exist yet is watched through its nearest
        // existing ancestor, so creating it (and the file) still reloads.
        watchedDirs = Array(Set(watchedFiles.map { ($0 as NSString).deletingLastPathComponent }
            .compactMap(existingAncestor)))
        guard !watchedDirs.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let store = Unmanaged<VerticalTabsProjectIconStore>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            store.handle(Array(list.prefix(count)))
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, watchedDirs as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3, // coalesces an editor's write-and-rename into one reload
            FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                    | kFSEventStreamCreateFlagNoDefer)
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    /// Where the config path points, even through a symlink whose target
    /// doesn't exist yet (`resolvingSymlinksInPath` can't follow those).
    private func symlinkTarget(_ path: String) -> String {
        guard let destination = try? fileManager.destinationOfSymbolicLink(atPath: path) else {
            return (path as NSString).resolvingSymlinksInPath
        }
        let absolute = destination.hasPrefix("/")
            ? destination
            : ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(destination)
        let parent = ((absolute as NSString).deletingLastPathComponent as NSString).resolvingSymlinksInPath
        return (parent as NSString).appendingPathComponent((absolute as NSString).lastPathComponent)
    }

    private func existingAncestor(_ path: String) -> String? {
        var path = path
        while !fileManager.fileExists(atPath: path) {
            let parent = (path as NSString).deletingLastPathComponent
            guard parent != path, !parent.isEmpty else { return nil }
            path = parent
        }
        return path
    }

    private func stopWatching() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func handle(_ paths: [String]) {
        guard paths.contains(where: watchedFiles.contains) else { return }
        // Restart outside the stream's own callback: a re-pointed symlink may
        // need another folder watched.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            load()
            // Re-aim: a symlink may have been re-pointed, or a missing folder created.
            watch()
            onChange?()
        }
    }
}

// MARK: - View

/// A project icon sized for the row's leading rail. App icons come from the
/// store's memory cache; emoji and app icons keep their colors unless the
/// entry asks for a tint.
struct VerticalTabsProjectIconView: View {
    let icon: VerticalTabs.ProjectIcon
    let metrics: VerticalTabsMetrics

    /// The first installed Nerd Font symbols face, looked up once.
    private static let nerdFont: String? = ["Symbols Nerd Font Mono", "Symbols Nerd Font", "JetBrainsMono Nerd Font"]
        .first { NSFont(name: $0, size: 12) != nil }

    var body: some View {
        let size = metrics.secondarySize
        Group {
            switch icon.source {
            case .app(let path):
                if let image = VerticalTabsProjectIconStore.shared.image(forApp: path) {
                    tinted(Image(nsImage: image).resizable().interpolation(.high))
                        .frame(width: metrics.projectIconSize, height: metrics.projectIconSize)
                }
            case .emoji(let emoji):
                // Color emoji run ~1.45x their point size wide: fit the rail.
                tinted(Text(emoji).font(.system(size: (metrics.railWidth / 1.45 * 2).rounded() / 2)))
            case .sfSymbol(let name):
                // Wide symbols (wrench.and.screwdriver) would overflow at a font size.
                Image(systemName: name)
                    .resizable()
                    .fontWeight(.medium)
                    .scaledToFit()
                    .frame(width: metrics.projectIconSize - 1, height: metrics.projectIconSize - 1)
                    .foregroundStyle(color ?? Color.secondary)
            case .glyph(let glyph):
                Text(glyph)
                    .font(Self.nerdFont.map { .custom($0, size: size) } ?? .system(size: size))
                    .foregroundStyle(color ?? Color.secondary)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityHidden(true)
    }

    /// Natural colors, or a wash toward the tint.
    @ViewBuilder
    private func tinted(_ view: some View) -> some View {
        if let color {
            view.saturation(0.25).colorMultiply(color)
        } else {
            view
        }
    }

    private var color: Color? {
        switch icon.tint {
        case .none: return nil
        case .auto: return Color(hue: VerticalTabs.hue(for: icon.project), saturation: 0.55, brightness: 0.95)
        case let .rgb(red, green, blue): return Color(red: red, green: green, blue: blue)
        }
    }
}
