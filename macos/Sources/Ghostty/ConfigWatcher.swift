import CoreServices
import Foundation

/// Reloads the configuration when its files change: anything under the XDG
/// `ghostty` dir (config, themes), `ghostty-local.ghostty` beside it, the
/// config files in `ghostty-phil/` and App Support, and the targets of any
/// symlinks among them. See `WatchSet.compute`.
final class ConfigWatcher {
    /// Matches `bundle_id` in src/build_config.zig, which picks the App Support dir.
    private static let appSupportBundleID = "io.phillip.ghostty-phil"

    private let onChange: () -> Void
    /// What to watch, recomputed after each change (tests pass a fixture's).
    private let watchSet: () -> WatchSet
    private var stream: FSEventStreamRef?
    private var watching = WatchSet()

    init(watchSet: @escaping () -> WatchSet = ConfigWatcher.currentWatchSet, onChange: @escaping () -> Void) {
        self.watchSet = watchSet
        self.onChange = onChange
    }

    deinit { stop() }

    func start() {
        stop()
        watching = watchSet()
        let roots = watching.roots
        guard !roots.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<ConfigWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            watcher.handle(Array(list.prefix(count)))
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context,
            roots as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3, // latency: coalesces an editor's write/rename burst into one reload
            FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents |
                kFSEventStreamCreateFlagUseCFTypes |
                kFSEventStreamCreateFlagNoDefer)
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
        Ghostty.logger.info("watching config: \(String(describing: self.watching), privacy: .public)")
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    static func currentWatchSet() -> WatchSet {
        let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? (NSHomeDirectory() as NSString).appendingPathComponent(".config")
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(appSupportBundleID).path
        return WatchSet.compute(xdgConfigHome: xdg, appSupportDir: appSupport)
    }

    private func handle(_ paths: [String]) {
        let changed = paths.filter(watching.matches)
        guard !changed.isEmpty else { return }
        Ghostty.logger.info("config files changed, reloading: \(changed, privacy: .public)")
        onChange()
        // A new symlink may point somewhere we aren't watching yet. Restart
        // outside this callback; releasing a stream from its own callback is unsafe.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if watchSet() != watching { start() }
        }
    }
}

extension ConfigWatcher {
    /// The paths whose changes reload the config. All are canonical (real)
    /// paths, as FSEvents reports them; files that don't exist yet are kept
    /// under their real parent so their creation counts.
    struct WatchSet: Equatable, CustomStringConvertible {
        /// Any change under these counts (the XDG `ghostty` dir, `themes`).
        var dirs: Set<String> = []
        /// Only `config` and `*.ghostty` directly inside count: these dirs
        /// may hold other state (App Support's window-snapshot.json).
        var configDirs: Set<String> = []
        /// These exact paths count.
        var files: Set<String> = []

        var description: String {
            "dirs=\(dirs.sorted()) configDirs=\(configDirs.sorted()) files=\(files.sorted())"
        }

        /// The directories to stream events from: the nearest existing
        /// ancestor of each watched path, deduplicated.
        var roots: [String] {
            let parents = files.map { ($0 as NSString).deletingLastPathComponent }
            let all = Set((Array(dirs) + Array(configDirs) + parents).map(Self.existingAncestor))
            // Drop roots inside another root: the stream is recursive.
            return all.filter { root in !all.contains { root.hasPrefix($0 + "/") } }.sorted()
        }

        func matches(_ path: String) -> Bool {
            let name = (path as NSString).lastPathComponent
            // Editor temp/swap files (vim also probes writability with "4913").
            if name.hasPrefix(".") || name.hasSuffix("~") || name.hasSuffix(".swp")
                || name.hasSuffix(".swx") || name == "4913" { return false }
            if files.contains(path) || dirs.contains(where: { path.hasPrefix($0 + "/") }) { return true }
            let parent = (path as NSString).deletingLastPathComponent
            return configDirs.contains(parent) && Self.isConfigName(name)
        }

        static func isConfigName(_ name: String) -> Bool {
            name == "config" || name.hasSuffix(".ghostty")
        }

        /// - Parameters:
        ///   - xdgConfigHome: `$XDG_CONFIG_HOME` (or `~/.config`).
        ///   - appSupportDir: this build's App Support dir; watched only if it exists.
        static func compute(xdgConfigHome: String, appSupportDir: String?,
                            fileManager fm: FileManager = .default) -> WatchSet {
            var set = WatchSet()

            // The XDG `ghostty` dir holds only config, so anything in it counts.
            // Symlinks inside (`themes`, `config.ghostty`) are followed one level.
            let ghostty = linkPath((xdgConfigHome as NSString).appendingPathComponent("ghostty"))
            set.files.insert(ghostty) // the dir or link itself: repointing or creating it
            if Self.isDirectory(ghostty) {
                let real = canonical(ghostty)
                set.dirs.insert(real)
                for name in (try? fm.contentsOfDirectory(atPath: real)) ?? [] {
                    set.addSymlinkTarget(of: (real as NSString).appendingPathComponent(name), fileManager: fm)
                }
            }

            // Machine-local overrides beside it, typically included with
            // `config-file = ?~/.config/ghostty-local.ghostty`; may appear later.
            let local = linkPath((xdgConfigHome as NSString).appendingPathComponent("ghostty-local.ghostty"))
            set.files.insert(local)
            set.addSymlinkTarget(of: local, fileManager: fm)

            // Ghostty Phil's own config dir: `config.ghostty` (often a link into
            // shared dotfiles) and `local.ghostty`, even before they exist.
            let phil = linkPath((xdgConfigHome as NSString).appendingPathComponent("ghostty-phil"))
            set.files.insert(phil)
            set.addConfigDir(phil, fileManager: fm)

            // App Support also holds app state, so only its config files count.
            if let appSupportDir, fm.fileExists(atPath: appSupportDir) {
                set.addConfigDir(linkPath(appSupportDir), fileManager: fm)
            }
            return set
        }

        private mutating func addConfigDir(_ path: String, fileManager fm: FileManager) {
            // The link's own dir catches a dir that doesn't exist yet.
            configDirs.insert(path)
            guard Self.isDirectory(path) else { return }
            let real = Self.canonical(path)
            configDirs.insert(real)
            for name in (try? fm.contentsOfDirectory(atPath: real)) ?? [] where Self.isConfigName(name) {
                addSymlinkTarget(of: (real as NSString).appendingPathComponent(name), fileManager: fm)
            }
        }

        /// If `path` is a symlink, watches its target: a whole dir (themes),
        /// or the file, even if it dangles. Targets already watched are skipped.
        private mutating func addSymlinkTarget(of path: String, fileManager fm: FileManager) {
            guard let destination = try? fm.destinationOfSymbolicLink(atPath: path) else { return }
            let absolute = destination.hasPrefix("/")
                ? destination
                : ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(destination)
            let target = Self.canonical(absolute)
            if dirs.contains(where: { target == $0 || target.hasPrefix($0 + "/") }) { return }
            if Self.isDirectory(target) { dirs.insert(target) } else { files.insert(target) }
        }

        // MARK: Paths

        /// `path` with every symlink resolved. A missing tail (or a dangling
        /// link) is kept as is under its nearest real ancestor.
        static func canonical(_ path: String) -> String {
            var tail: [String] = []
            var current = (path as NSString).standardizingPath
            while true {
                if let real = realpath(current, nil) {
                    defer { free(real) }
                    return tail.reversed().reduce(String(cString: real)) {
                        ($0 as NSString).appendingPathComponent($1)
                    }
                }
                let parent = (current as NSString).deletingLastPathComponent
                if parent == current || parent.isEmpty { return path }
                tail.append((current as NSString).lastPathComponent)
                current = parent
            }
        }

        /// `path` with its parent resolved but not itself: a symlink's own path.
        static func linkPath(_ path: String) -> String {
            let standard = (path as NSString).standardizingPath
            return (canonical((standard as NSString).deletingLastPathComponent) as NSString)
                .appendingPathComponent((standard as NSString).lastPathComponent)
        }

        static func existingAncestor(_ path: String) -> String {
            var current = path
            while !FileManager.default.fileExists(atPath: current) {
                let parent = (current as NSString).deletingLastPathComponent
                if parent == current || parent.isEmpty { break }
                current = parent
            }
            return current
        }

        static func isDirectory(_ path: String) -> Bool {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }
    }
}
