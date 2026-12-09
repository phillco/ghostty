import AppKit
import Foundation
import GhosttyKit

/// Writes the sidebar `⋯` menu's choices into Ghostty's config file, then
/// reloads it, so a menu toggle and a hand edit are the same setting.
///
/// Edits are surgical: only the last active line for the key changes (or one
/// line is appended); comments, blank lines, other keys, a UTF-8 BOM and LF
/// or CRLF endings stay byte for byte. A symlinked config (dotfiles) is
/// edited at its target, never replaced by a plain file.
enum VerticalTabsConfigWriter {
    enum Failure: Error, Equatable, CustomStringConvertible {
        /// Only the XDG config exists: an App Support file would shadow it.
        case onlyXDG(String)
        /// Ghostty Phil's config is shared (a symlink) and includes no local file.
        case sharedPhil(String)
        /// Ghostty Phil's whole config dir is shared (a symlink), local.ghostty included.
        case sharedPhilDir(String)
        case symlinkLoop(String)
        case notRegularFile(String)
        /// The file changed while we edited it; nothing was written.
        case changedUnderneath(String)
        case io(String)

        var description: String {
            switch self {
            case .onlyXDG(let path):
                return "the config lives at \(path); add vertical-tabs-* keys there by hand"
            case .sharedPhil(let path):
                return "\(path) is shared; add `config-file = ?local.ghostty` to it to save menu choices locally"
            case .sharedPhilDir(let path):
                return "\(path) is a symlinked, shared directory, so nothing in it stays local; set vertical-tabs-* keys by hand"
            case .symlinkLoop(let path): return "symlink loop at \(path)"
            case .notRegularFile(let path): return "\(path) is not a regular file"
            case .changedUnderneath(let path): return "\(path) changed while saving"
            case .io(let message): return message
            }
        }
    }

    // MARK: Editing

    /// `text` with `key` set to `value`: the last active `key = …`, `key =`
    /// or bare `key` line is rewritten in place (keeping its indent), else
    /// `key = value` is appended. Commented lines never count.
    static func setting(_ key: String, to value: String, in text: Data) -> Data {
        var bytes = [UInt8](text)
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let start = bytes.starts(with: bom) ? bom.count : 0
        let space: Set<UInt8> = [0x20, 0x09]
        let keyBytes = Array(key.utf8)

        var match: (indentEnd: Int, end: Int)?
        var usesCRLF: Bool?
        var lineStart = start
        while lineStart < bytes.count {
            let newline = bytes[lineStart...].firstIndex(of: 0x0A)
            var end = newline ?? bytes.count
            if end > lineStart, bytes[end - 1] == 0x0D {
                end -= 1
                if newline != nil, usesCRLF == nil { usesCRLF = true }
            } else if newline != nil, usesCRLF == nil {
                usesCRLF = false
            }
            var first = lineStart
            while first < end, space.contains(bytes[first]) { first += 1 }
            if first < end, bytes[first] != 0x23 { // `#`
                let equals = bytes[first..<end].firstIndex(of: 0x3D) ?? end
                var keyEnd = equals
                while keyEnd > first, space.contains(bytes[keyEnd - 1]) { keyEnd -= 1 }
                if Array(bytes[first..<keyEnd]) == keyBytes { match = (first, end) }
            }
            guard let newline else { break }
            lineStart = newline + 1
        }

        let line = Array("\(key) = \(value)".utf8)
        if let match {
            bytes.replaceSubrange(match.indentEnd..<match.end, with: line)
        } else {
            let eol: [UInt8] = usesCRLF == true ? [0x0D, 0x0A] : [0x0A]
            if bytes.count > start, bytes.last != 0x0A { bytes += eol }
            bytes += line + eol
        }
        return Data(bytes)
    }

    // MARK: Target

    /// The file the menu edits, first match wins:
    /// 1. `GHOSTTY_CONFIG_PATH` (tests, harnesses).
    /// 2. `phil`: Ghostty Phil's XDG config, when core loads one (`philTarget`);
    ///    a refusal there stands, so App Support can't take a shared write.
    /// 3. The App Support config core loads (`ghostty_config_app_support_path`).
    /// 4. When only stock Ghostty's XDG config exists, `philNew`: a new
    ///    `ghostty-phil/config.ghostty` (`philNewTarget`). Core loads it after
    ///    the stock file, and it stays Phil's own: the stock config is shared
    ///    with stock Ghostty and never edited, and an App Support file would
    ///    take over Open Config.
    /// 5. Nothing at all: App Support (core writes its template there).
    ///
    /// - Parameter exists: true for anything at the path, a dangling symlink included.
    static func target(
        configPath: String?, phil: Result<String, Failure>? = nil, philNew: Result<String, Failure>? = nil,
        appSupportPath: String?, xdgPaths: [String], exists: (String) -> Bool
    ) -> Result<String, Failure> {
        if let configPath, !configPath.isEmpty { return .success(configPath) }
        if let phil { return phil }
        guard let appSupportPath, !appSupportPath.isEmpty else {
            return .failure(.io("no App Support config path"))
        }
        if !exists(appSupportPath), let xdg = xdgPaths.first(where: exists) {
            return philNew ?? .failure(.onlyXDG(xdg))
        }
        return .success(appSupportPath)
    }

    static func xdgConfigHome(environment: [String: String] = ProcessInfo.processInfo.environment,
                              home: String = NSHomeDirectory()) -> String {
        environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (home as NSString).appendingPathComponent(".config")
    }

    static func xdgPaths(environment: [String: String] = ProcessInfo.processInfo.environment,
                         home: String = NSHomeDirectory()) -> [String] {
        let dir = (xdgConfigHome(environment: environment, home: home) as NSString).appendingPathComponent("ghostty")
        return ["config.ghostty", "config"].map { (dir as NSString).appendingPathComponent($0) }
    }

    /// The file to edit in Ghostty Phil's config dir (`$XDG_CONFIG_HOME/ghostty-phil`),
    /// or nil when core loads no main file (`config.ghostty`, else `config`)
    /// there. Only a loaded, machine-local file:
    /// - its `local.ghostty` when the main file includes it: it loads later,
    ///   so it wins. It may not exist yet, or be a symlink (`write` follows it).
    /// - else the main file, unless that's a symlink (a shared, tracked config).
    /// - else `sharedPhil` (`sharedPhilDir` for a symlinked dir): no fallback, since App Support may link to the
    ///   same shared file. A symlinked dir is shared whole.
    static func philTarget(dir: String) -> Result<String, Failure>? {
        let main = ["config.ghostty", "config"]
            .map { (dir as NSString).appendingPathComponent($0) }
            .first(where: isActive)
        guard let main else { return nil }
        if isSymlink(dir) { return .failure(.sharedPhilDir(dir)) }
        let local = (dir as NSString).appendingPathComponent("local.ghostty")
        let text = FileManager.default.contents(atPath: main).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
        if includes(local, text: text, dir: dir) { return .success(local) }
        return isSymlink(main) ? .failure(.sharedPhil(main)) : .success(main)
    }

    /// A new main config in Ghostty Phil's dir, for when core loads none
    /// there (`philTarget` is nil): `config.ghostty`, created by `write`
    /// along with the dir. Refuses what would write into a shared file: a
    /// symlinked dir, or a (dangling) symlink at `config.ghostty`.
    static func philNewTarget(dir: String) -> Result<String, Failure> {
        if isSymlink(dir) { return .failure(.sharedPhilDir(dir)) }
        let main = (dir as NSString).appendingPathComponent("config.ghostty")
        if isSymlink(main) { return .failure(.sharedPhil(main)) }
        return .success(main)
    }

    static func isSymlink(_ path: String) -> Bool {
        var info = stat()
        return lstat((path as NSString).standardizingPath, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    /// Whether config `text` read from `dir` has a `config-file` line naming
    /// `path` (relative to `dir`, `~/`, absolute; optional `?`; quoted).
    static func includes(_ path: String, text: String, dir: String, home: String = NSHomeDirectory()) -> Bool {
        let wanted = (path as NSString).standardizingPath
        return text.split(whereSeparator: \.isNewline).contains { line in
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces) == "config-file" else { return false }
            // Like core: the line's quotes, then `?`, then the path's quotes.
            func unquote(_ text: String) -> String {
                text.count >= 2 && text.hasPrefix("\"") && text.hasSuffix("\"") ? String(text.dropFirst().dropLast()) : text
            }
            var value = unquote(parts[1].trimmingCharacters(in: .whitespaces))
            if value.hasPrefix("?") { value.removeFirst() }
            value = unquote(value)
            if value.hasPrefix("~/") { value = (home as NSString).appendingPathComponent(String(value.dropFirst(2))) }
            if !value.hasPrefix("/") { value = (dir as NSString).appendingPathComponent(value) }
            return (value as NSString).standardizingPath == wanted
        }
    }

    /// Whether anything is at `path`, without following a final symlink.
    static func lexists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// Whether core loads `path`: it skips a missing or empty file, and a
    /// dangling symlink.
    static func isActive(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_size > 0
    }

    // MARK: Writing

    /// Follows `path`'s symlinks, a bounded number of hops, to the file to
    /// edit; a dangling link's target is returned as is (it gets created).
    static func resolvedTarget(_ path: String, fileManager: FileManager = .default) throws -> String {
        var current = path
        for _ in 0..<40 {
            guard let destination = try? fileManager.destinationOfSymbolicLink(atPath: current) else {
                return current
            }
            let absolute = destination.hasPrefix("/")
                ? destination
                : ((current as NSString).deletingLastPathComponent as NSString).appendingPathComponent(destination)
            current = (absolute as NSString).standardizingPath
        }
        throw Failure.symlinkLoop(path)
    }

    /// Sets `key` in the file at `path` (through symlinks). Stages a sibling
    /// temp file with the original's permissions and renames it over the
    /// target, but only if the target still holds what was read.
    /// - Returns: whether the file changed.
    @discardableResult
    static func write(_ key: String, value: String, toFileAt path: String,
                      fileManager: FileManager = .default) throws -> Bool {
        let target = try resolvedTarget(path, fileManager: fileManager)
        var info = stat()
        let exists = lstat(target, &info) == 0
        if exists, info.st_mode & S_IFMT != S_IFREG { throw Failure.notRegularFile(target) }
        let original: Data
        do {
            original = exists ? try Data(contentsOf: URL(fileURLWithPath: target)) : Data()
        } catch {
            throw Failure.io("can't read \(target): \(error.localizedDescription)")
        }
        let updated = setting(key, to: value, in: original)
        guard updated != original else { return false }

        let dir = (target as NSString).deletingLastPathComponent
        let mode = exists ? mode_t(info.st_mode & 0o7777) : 0o644
        let temp = (dir as NSString).appendingPathComponent(
            ".\((target as NSString).lastPathComponent).vtabs-\(UUID().uuidString.prefix(8))")
        do {
            try fileManager.createDirectory(atPath: dir, withIntermediateDirectories: true)
            guard fileManager.createFile(atPath: temp, contents: updated, attributes: [.posixPermissions: mode])
            else { throw Failure.io("can't write \(temp)") }
            // `createFile` applies the umask: set the mode outright.
            chmod(temp, mode)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.io("can't write next to \(target): \(error.localizedDescription)")
        }
        // Another writer (an editor, a second menu) got there first: leave theirs.
        let unchanged = exists
            ? (try? Data(contentsOf: URL(fileURLWithPath: target))) == original
            : !lexists(target)
        if !unchanged {
            unlink(temp)
            throw Failure.changedUnderneath(target)
        }
        if exists {
            // Swap atomically, then check what was swapped out: a save that
            // landed since the check goes back, so it's never lost.
            guard renamex_np(temp, target, UInt32(RENAME_SWAP)) == 0 else {
                let failed = errno
                // No swap on this volume (SMB): a plain replace, just checked.
                if failed == ENOTSUP || failed == EINVAL, rename(temp, target) == 0 { return true }
                unlink(temp)
                throw Failure.io("can't replace \(target): \(String(cString: strerror(failed)))")
            }
            if (try? Data(contentsOf: URL(fileURLWithPath: temp))) != original {
                _ = renamex_np(temp, target, UInt32(RENAME_SWAP))
                // Normally ours comes back out; if yet another save landed,
                // keep what came out beside the file rather than lose it.
                if (try? Data(contentsOf: URL(fileURLWithPath: temp))) == updated {
                    unlink(temp)
                } else {
                    let conflict = "\(target).conflict-\(UUID().uuidString.prefix(8))"
                    _ = rename(temp, conflict)
                    Ghostty.logger.warning("vertical tabs: kept a concurrent config save at \(conflict, privacy: .public)")
                }
                throw Failure.changedUnderneath(target)
            }
            unlink(temp)
            return true
        }
        // New file: never replace one created meanwhile.
        guard renamex_np(temp, target, UInt32(RENAME_EXCL)) == 0 else {
            let failed = errno
            unlink(temp)
            if failed == EEXIST { throw Failure.changedUnderneath(target) }
            throw Failure.io("can't create \(target): \(String(cString: strerror(failed)))")
        }
        return true
    }

    // MARK: Applying

    /// Writes `key = value`, reloads the config, and checks the setting took:
    /// a config that loads later (App Support, an include) or a CLI flag can override it. A refusal,
    /// a failed write or an override shows its reason in a toast (and beeps);
    /// creating a config file says where. Call after the menu closes.
    @MainActor
    static func apply(_ key: String, _ value: String,
                      took: @escaping (VerticalTabsSettings.ConfigValues) -> Bool) {
        guard let ghostty = (NSApp.delegate as? AppDelegate)?.ghostty else { return }
        let appSupport = Ghostty.AllocatedString(ghostty_config_app_support_path()).string
        let path: String
        let created: Bool
        do {
            let philDir = (xdgConfigHome() as NSString).appendingPathComponent("ghostty-phil")
            let phil = philTarget(dir: philDir)
            path = try target(
                configPath: ghostty.configPath, phil: phil,
                philNew: phil == nil ? philNewTarget(dir: philDir) : nil, appSupportPath: appSupport,
                xdgPaths: xdgPaths(), exists: isActive).get()
            let resolved = try resolvedTarget(path)
            created = !lexists(resolved)
            try write(key, value: value, toFileAt: path)
        } catch {
            Ghostty.logger.warning("vertical tabs: can't set \(key, privacy: .public): \(String(describing: error), privacy: .public)")
            notify("Couldn't save \(key): \(error)", failed: true)
            return
        }
        if created {
            Ghostty.logger.info("vertical tabs: created \(path, privacy: .public) for \(key, privacy: .public)")
        }
        ghostty.reloadConfig()
        DispatchQueue.main.async {
            guard !took(VerticalTabsSettings.shared.config) else {
                if created { notify("Saved to new config \(tilde(path))", failed: false) }
                return
            }
            Ghostty.logger.warning(
                "vertical tabs: \(key, privacy: .public) = \(value, privacy: .public) didn't take effect after the reload")
            // Core doesn't say which source won: App Support loads after
            // ghostty-phil/, includes after both, CLI flags last.
            notify("Saved \(key) = \(value) to \(tilde(path)), but it didn't take effect: "
                   + "a config that loads later (App Support, a config-file include) or a CLI flag sets it",
                   failed: true)
        }
    }

    private static func tilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    /// A toast over the frontmost terminal window; failures also beep.
    @MainActor
    private static func notify(_ message: String, failed: Bool) {
        if failed { NSSound.beep() }
        let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.orderedWindows.first { $0.isVisible }
        guard let view = window?.contentView else { return }
        let home = NSHomeDirectory() + "/"
        CopyToast.show(message.replacingOccurrences(of: home, with: "~/"), over: view, duration: failed ? 6 : 2.5)
    }
}
