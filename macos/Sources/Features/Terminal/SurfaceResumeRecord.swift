import Foundation

/// One `ghostty-resume` record: `$GHOSTTY_RESUME_DIR/<surface UUID>`.
///
/// Line 1 is `<cwd>\t<fish command>` (ghostty-resume-mark, older `ag`). Newer `ag` adds
/// line 2, compact JSON `{"v":1,"cwd":…,"backend":…,"sid":…,…}`.
///
/// Two separate questions are asked of a record:
/// - `parse` succeeding means it's a *marker*: some agent ran here, so
///   `macos-restore-resumable-only` keeps the tab.
/// - `isAg` means `ag --resume-surface` can resume it natively.
struct SurfaceResumeRecord: Equatable {
    var cwd: String
    var command: String
    /// Line 2 is `ag`'s v1 JSON naming a session (`sid`).
    var hasAgMetadata: Bool

    /// `ag --resume-surface` owns this record: line 2 is `ag`'s JSON, or line 1 runs `ag`.
    var isAg: Bool { hasAgMetadata || Self.commandInvokesAg(command) }

    // MARK: Location

    static let directoryEnvironmentKey = "GHOSTTY_RESUME_DIR"
    static let disabledEnvironmentKey = "GHOSTTY_RESUME_DISABLED"

    /// `$GHOSTTY_RESUME_DIR` (a leading `~` expanded), else `~/.local/state/ghostty-resume`.
    /// A relative override is ignored, as in ghostty-resume-mark, the Fish hook and
    /// fish_resume.zig, so writer, loader and cleanup always agree.
    static func directory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let dir = environment[directoryEnvironmentKey].map({ ($0 as NSString).expandingTildeInPath }),
           dir.hasPrefix("/") {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/state/ghostty-resume", isDirectory: true)
    }

    static func load(_ id: UUID, in directory: URL) -> SurfaceResumeRecord? {
        let url = directory.appendingPathComponent(id.uuidString).resolvingSymlinksInPath()
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let contents = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parse(contents)
    }

    // MARK: Parsing

    /// Nil unless line 1 has a non-empty cwd and command.
    static func parse(_ contents: String) -> SurfaceResumeRecord? {
        // `isNewline`: Swift reads `\r\n` as one Character.
        var lines = contents.split(maxSplits: 2, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = lines.first else { return nil }
        let fields = first.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        guard fields.count == 2 else { return nil }
        let cwd = String(fields[0])
        let command = fields[1].trimmingCharacters(in: .whitespaces)
        guard !cwd.isEmpty, !command.isEmpty else { return nil }
        lines.removeFirst()
        return SurfaceResumeRecord(cwd: cwd, command: command,
                                   hasAgMetadata: lines.first.map { isAgMetadata(String($0)) } ?? false)
    }

    private static func isAgMetadata(_ line: String) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            return false
        }
        // A version alone names no session for `ag --resume-surface` to resume.
        guard (json["v"] as? NSNumber)?.intValue == 1, let sid = json["sid"] as? String else { return false }
        return !sid.isEmpty
    }

    // MARK: ag detection

    /// Fish prefixes that run the next word as a command (`if ag …`, `and ag …`).
    private static let commandPrefixes: Set<String> = [
        "if", "else", "while", "and", "or", "not", "!", "begin", "command", "builtin", "exec", "time",
    ]

    /// True when some simple command in `command` runs `ag` (`ag …`, `if ag --resumable …`,
    /// `cd x; /path/to/ag`); `ag` as another command's argument (`echo ag`) doesn't count.
    static func commandInvokesAg(_ command: String) -> Bool {
        simpleCommands(command).contains { words in
            var rest = words[...]
            while let word = rest.first {
                if commandPrefixes.contains(word) || isAssignment(word) || word == "env" {
                    rest = rest.dropFirst()
                    continue
                }
                return word == "ag" || word.hasSuffix("/ag")
            }
            return false
        }
    }

    private static func isAssignment(_ word: String) -> Bool {
        guard let eq = word.firstIndex(of: "="), eq != word.startIndex else { return false }
        return word[..<eq].allSatisfy { $0 == "_" || $0.isLetter || $0.isNumber }
    }

    /// Splits on unquoted `;`, `&`, `|`, `(`, `)` and newlines, then into unquoted words.
    private static func simpleCommands(_ command: String) -> [[String]] {
        var commands: [[String]] = []
        var words: [String] = []
        var word = ""
        var inWord = false
        var quote: Character?
        var escaped = false

        func endWord() {
            if inWord { words.append(word) }
            word = ""
            inWord = false
        }
        func endCommand() {
            endWord()
            if !words.isEmpty { commands.append(words) }
            words = []
        }

        for char in command {
            if escaped {
                word.append(char)
                inWord = true
                escaped = false
            } else if let open = quote {
                if char == open {
                    quote = nil
                } else if char == "\\" && open == "\"" {
                    escaped = true
                } else {
                    word.append(char)
                }
            } else if char == "\\" {
                escaped = true
                inWord = true
            } else if char == "'" || char == "\"" {
                quote = char
                inWord = true
            } else if char.isWhitespace && !char.isNewline {
                endWord()
            } else if char.isNewline || ";&|()".contains(char) {
                endCommand()
            } else {
                word.append(char)
                inWord = true
            }
        }
        endCommand()
        return commands
    }
}

/// Native `ag` resume for surfaces decoded by terminal window restoration. Only
/// `TerminalWindowRestoration` and `WindowSnapshot` bind `current` around their decode;
/// fresh surfaces and the Quick Terminal never see it.
struct SurfaceResumeLaunch {
    @TaskLocal static var current: SurfaceResumeLaunch?

    static let surfaceEnvironmentKey = "GHOSTTY_PHIL_RESUME_SURFACE"
    static let doneEnvironmentKey = "__GHOSTTY_RESUME_DONE"

    var directory: URL
    /// `GHOSTTY_RESUME_DISABLED` is set: resume nothing, natively or via the Fish hook.
    var disabled: Bool

    init(directory: URL, disabled: Bool) {
        self.directory = directory
        self.disabled = disabled
    }

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.init(directory: SurfaceResumeRecord.directory(environment: environment),
                  disabled: !(environment[SurfaceResumeRecord.disabledEnvironmentKey] ?? "").isEmpty)
    }

    /// Runs `body` (a decode that creates restored surfaces) with native resume on.
    static func restoring<T>(_ body: () throws -> T) rethrows -> T {
        try $current.withValue(SurfaceResumeLaunch(), operation: body)
    }

    /// Adds the resume environment for restored surface `id`. `__GHOSTTY_RESUME_DONE` is
    /// only preset when disabled: otherwise whichever launcher actually runs (the Fish
    /// hook or Ghostty's `fish -C`) sets it, so a shell that can't launch natively still
    /// falls back to the hook.
    func apply(to config: inout Ghostty.SurfaceConfiguration, id: UUID,
               fileManager: FileManager = .default) {
        if disabled {
            config.environmentVariables[Self.doneEnvironmentKey] = id.uuidString
            return
        }
        guard let record = SurfaceResumeRecord.load(id, in: directory), record.isAg else { return }
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: record.cwd, isDirectory: &isDirectory), isDirectory.boolValue {
            config.workingDirectory = record.cwd
        }
        config.environmentVariables[Self.surfaceEnvironmentKey] = id.uuidString
    }
}
