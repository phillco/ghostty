import CoreServices
import Foundation

/// Reloads the configuration when its files change: anything under the XDG
/// `ghostty` dir (config, themes), and the App Support config files.
/// Symlinked config files are followed: their targets are watched by exact path.
final class ConfigWatcher {
    /// Matches `bundle_id` in src/build_config.zig, which picks the App Support dir.
    private static let appSupportBundleID = "io.phillip.ghostty-phil"

    private let onChange: () -> Void
    private var stream: FSEventStreamRef?
    /// Any change under these directories counts.
    private var dirs: [String] = []
    /// Only these exact files count (App Support config, symlink targets outside `dirs`).
    private var files: Set<String> = []

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    deinit { stop() }

    func start() {
        stop()
        computePaths()
        let roots = dirs + files.map { ($0 as NSString).deletingLastPathComponent }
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
            Array(Set(roots)) as CFArray,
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
        Ghostty.logger.info("watching config: dirs=\(self.dirs) files=\(self.files)")
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func computePaths() {
        let fm = FileManager.default
        var dirs: [String] = []
        var files: Set<String> = []

        // The XDG dir holds only config, so anything in it counts (themes/, etc.).
        let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? (NSHomeDirectory() as NSString).appendingPathComponent(".config")
        let xdgDir = (xdg as NSString).appendingPathComponent("ghostty")
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: xdgDir, isDirectory: &isDir), isDir.boolValue {
            let real = (xdgDir as NSString).resolvingSymlinksInPath
            dirs.append(real)
            for name in (try? fm.contentsOfDirectory(atPath: xdgDir)) ?? [] {
                let path = (xdgDir as NSString).appendingPathComponent(name)
                guard (try? fm.destinationOfSymbolicLink(atPath: path)) != nil else { continue }
                let target = (path as NSString).resolvingSymlinksInPath
                if !target.hasPrefix(real + "/") { files.insert(target) }
            }
        }

        // App Support also holds app state (window-snapshot.json), so only the
        // config files themselves count. Listed even if absent, to catch creation.
        if let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let dir = support.appendingPathComponent(Self.appSupportBundleID).path
            if fm.fileExists(atPath: dir) {
                for name in ["config.ghostty", "config"] {
                    let path = (dir as NSString).appendingPathComponent(name)
                    files.insert((path as NSString).resolvingSymlinksInPath)
                }
            }
        }

        self.dirs = dirs
        self.files = files
    }

    private func handle(_ paths: [String]) {
        let relevant = paths.contains { path in
            let name = (path as NSString).lastPathComponent
            // Editor temp/swap files (vim also probes writability with "4913").
            if name.hasPrefix(".") || name.hasSuffix("~") || name.hasSuffix(".swp")
                || name.hasSuffix(".swx") || name == "4913" { return false }
            return files.contains(path) || dirs.contains { path.hasPrefix($0 + "/") }
        }
        guard relevant else { return }
        Ghostty.logger.info("config files changed, reloading")
        onChange()
        // A new symlink may point somewhere we aren't watching yet. Restart
        // outside this callback; releasing a stream from its own callback is unsafe.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let (oldDirs, oldFiles) = (dirs, files)
            computePaths()
            if dirs != oldDirs || files != oldFiles { start() }
        }
    }
}
