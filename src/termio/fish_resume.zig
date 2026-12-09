//! Ghostty Phil: native `ag` session resume for restored surfaces.
//!
//! The macOS app sets `GHOSTTY_PHIL_RESUME_SURFACE=<uuid>` on a restored surface whose
//! resume record (`$GHOSTTY_RESUME_DIR/<uuid>`) belongs to `ag`. For an interactive
//! Fish, `inject` prepends `-C <snippet>` so Fish runs `ag --resume-surface` once its
//! config is loaded, then drops to its prompt when `ag` exits. This needs neither shell
//! integration nor the `ghostty-resume.fish` conf.d hook; if the hook is installed it
//! runs first and claims the resume through `__GHOSTTY_RESUME_DONE`.
//!
//! Other shells and non-interactive Fish invocations are left alone (and lose the
//! variable, so it can't leak into children).
const std = @import("std");
const Allocator = std.mem.Allocator;
const configpkg = @import("../config.zig");

const EnvMap = std.process.Environ.Map;

pub const surface_key = "GHOSTTY_PHIL_RESUME_SURFACE";
pub const disabled_key = "GHOSTTY_RESUME_DISABLED";

/// Fish run by `-C`. It is fixed text: the UUID is read from the environment and
/// never spliced in, and it holds no single quote so `inject` can single-quote it
/// for `/bin/sh -c` and macOS's `bash -c "exec -l …"` alike.
///
/// 1. Takes the UUID and erases it from the environment at once, so nested shells,
///    `exec fish` and every child start clean.
/// 2. Registers a `fish_preexec` cleanup of this surface's record: running another
///    command means the session is over (even after a failed resume). Not on the
///    prompt: when Ghostty quits, `ag` can exit and a prompt draw before Fish dies.
/// 3. Skips when resume is disabled or the conf.d hook already resumed this surface.
/// 4. Runs `ag` in the foreground, so exiting it lands at this shell's prompt with the
///    user's full `PATH`, environment and shell integration.
pub const snippet =
    "begin; " ++
    "set -l __id \"$" ++ surface_key ++ "\"; " ++
    "set -e " ++ surface_key ++ "; " ++
    "set -l __uuid \"$GHOSTTY_SURFACE_UUID\"; " ++
    "test -n \"$__uuid\"; or set __uuid \"$__id\"; " ++
    "set -l __dir ~/.local/state/ghostty-resume; " ++
    "set -l __d \"$GHOSTTY_RESUME_DIR\"; " ++
    "test \"$__d\" = \"~\"; and set __d $HOME; " ++
    "string match -q \"~/*\" -- $__d; and set __d $HOME/(string sub -s 3 -- $__d); " ++
    "string match -q \"/*\" -- $__d; and set __dir $__d; " ++
    "if test -n \"$__uuid\"; and not functions -q __ghostty_phil_resume_clear; " ++
    "set -g __ghostty_phil_resume_file \"$__dir/$__uuid\"; " ++
    "function __ghostty_phil_resume_clear --on-event fish_preexec; " ++
    "rm -f -- \"$__ghostty_phil_resume_file\"; " ++
    "end; " ++
    "end; " ++
    "if test -n \"$__id\"; and test -z \"$" ++ disabled_key ++ "\"; " ++
    "and test \"$__GHOSTTY_RESUME_DONE\" != \"$__id\"; and command -q ag; " ++
    "set -gx __GHOSTTY_RESUME_DONE \"$__id\"; " ++
    "command ag --resume-surface \"$__id\"; " ++
    "end; " ++
    "end";

comptime {
    if (std.mem.indexOfScalar(u8, snippet, '\'') != null) @compileError("snippet must not contain a single quote");
}

/// Returns `command` with the resume `-C` added when `env` asks for a resume and
/// `command` starts an interactive Fish; otherwise `command` itself. Call after all
/// environment overrides are applied. `env` keeps `GHOSTTY_PHIL_RESUME_SURFACE` only
/// when the snippet will consume it.
pub fn inject(
    alloc: Allocator,
    command: configpkg.Command,
    env: *EnvMap,
) Allocator.Error!configpkg.Command {
    const wanted = wanted: {
        const id = env.get(surface_key) orelse break :wanted false;
        if (id.len == 0) break :wanted false;
        if (env.get(disabled_key)) |v| if (v.len > 0) break :wanted false;
        break :wanted try isInteractiveFish(alloc, command);
    };
    if (!wanted) {
        _ = env.orderedRemove(surface_key);
        return command;
    }

    // Last, so the user's own `-C` commands (which may set up `PATH` for `ag`) run
    // first. Safe because `isInteractiveFish` admits no positional arguments.
    switch (command) {
        .direct => |args| {
            const result = try alloc.alloc([:0]const u8, args.len + 2);
            @memcpy(result[0..args.len], args);
            result[args.len] = "-C";
            result[args.len + 1] = snippet;
            return .{ .direct = result };
        },

        .shell => |v| {
            // Append to the user's string as-is, keeping their quoting and
            // expansions, but only to a single simple command.
            if (!isSimpleCommand(v)) {
                _ = env.orderedRemove(surface_key);
                return command;
            }
            const trimmed = std.mem.trimEnd(u8, v, " \t");
            return .{ .shell = try std.mem.concatWithSentinel(alloc, u8, &.{
                trimmed,
                " -C '",
                snippet,
                "'",
            }, 0) };
        },
    }
}

/// Fish short options that take a value (`fish -h`): the rest of a cluster, or the
/// next argument, is that value.
const short_with_value = "cCpdfDo";

/// Long options that take a value as the next argument unless given `--opt=value`.
const long_with_value = [_][]const u8{
    "--init-command", "--debug",   "--debug-output",    "--debug-stack-frames",
    "--features",     "--profile", "--profile-startup",
};

/// Long options that make Fish exit without an interactive session.
const long_non_interactive = [_][]const u8{
    "--command",           "--no-execute",             "--version", "--help",
    "--print-rusage-self", "--print-debug-categories",
};

/// True for `fish` with no `-c`/`--command`, script argument, or other option that
/// skips the interactive session.
fn isInteractiveFish(alloc: Allocator, command: configpkg.Command) Allocator.Error!bool {
    switch (command) {
        .direct => |args| {
            var it: SliceIterator = .{ .args = args };
            return interactiveArgs(&it);
        },
        .shell => |v| {
            // Unlike `Command.argIterator`, honor single quotes (`fish -C 'set x 1'`).
            var it = try std.process.Args.IteratorGeneral(.{ .single_quotes = true }).init(alloc, v);
            defer it.deinit();
            return interactiveArgs(&it);
        },
    }
}

const SliceIterator = struct {
    args: []const [:0]const u8,
    i: usize = 0,

    fn next(self: *SliceIterator) ?[:0]const u8 {
        if (self.i >= self.args.len) return null;
        defer self.i += 1;
        return self.args[self.i];
    }
};

fn interactiveArgs(it: anytype) bool {
    const arg0 = it.next() orelse return false;
    if (!std.mem.eql(u8, std.fs.path.basename(arg0), "fish")) return false;

    while (it.next()) |arg| {
        // `fish --` would read anything appended after it as a script name.
        if (std.mem.eql(u8, arg, "--")) return false;
        if (std.mem.startsWith(u8, arg, "--")) {
            const name = if (std.mem.indexOfScalar(u8, arg, '=')) |eq| arg[0..eq] else arg;
            for (long_non_interactive) |opt| {
                if (std.mem.eql(u8, name, opt)) return false;
            }
            if (name.len == arg.len) for (long_with_value) |opt| {
                if (std.mem.eql(u8, name, opt)) {
                    _ = it.next();
                    break;
                }
            };
            continue;
        }
        // A script path, or `-` (commands from stdin).
        if (arg.len < 2 or arg[0] != '-') return false;
        for (arg[1..], 1..) |c, i| {
            switch (c) {
                'c', 'n', 'v', 'h' => return false,
                else => {},
            }
            if (std.mem.indexOfScalar(u8, short_with_value, c) != null) {
                if (i + 1 == arg.len) _ = it.next();
                break;
            }
        }
    }
    return true;
}

/// True when `s` is one simple POSIX shell command we can append arguments to: no
/// unquoted operators, redirections, substitutions or comments, no unterminated quote
/// and no trailing backslash.
fn isSimpleCommand(s: []const u8) bool {
    var quote: ?u8 = null;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (quote) |q| {
            if (c == q) {
                quote = null;
            } else if (c == '\\' and q == '"') {
                i += 1;
            } else if (q == '"' and (c == '`' or c == '$')) {
                return false;
            }
            continue;
        }
        switch (c) {
            '\'', '"' => quote = c,
            '\\' => {
                if (i + 1 >= s.len) return false;
                i += 1;
            },
            ';', '&', '|', '<', '>', '(', ')', '`', '$', '#', '\n' => return false,
            else => {},
        }
    }
    return quote == null and i == s.len;
}

// MARK: Tests

const testing = std.testing;

fn testEnv(alloc: Allocator, id: ?[]const u8, disabled: ?[]const u8) !EnvMap {
    var env: EnvMap = .init(alloc);
    if (id) |v| try env.put(surface_key, v);
    if (disabled) |v| try env.put(disabled_key, v);
    return env;
}

const test_id = "11111111-2222-3333-4444-555555555555";

test "fish_resume: interactive fish shell command" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var env = try testEnv(alloc, test_id, null);

    const result = try inject(alloc, .{ .shell = "/opt/homebrew/bin/fish -l" }, &env);
    try testing.expectEqualStrings(
        "/opt/homebrew/bin/fish -l -C '" ++ snippet ++ "'",
        result.shell,
    );
    // Fish reads and erases it itself.
    try testing.expectEqualStrings(test_id, env.get(surface_key).?);
    // Never the UUID in the command line.
    try testing.expect(std.mem.indexOf(u8, result.shell, test_id) == null);
}

test "fish_resume: quoted fish path keeps its quoting" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var env = try testEnv(alloc, test_id, null);

    const result = try inject(alloc, .{ .shell = "'/my apps/fish' --login" }, &env);
    try testing.expectEqualStrings("'/my apps/fish' --login -C '" ++ snippet ++ "'", result.shell);

    var env2 = try testEnv(alloc, test_id, null);
    const bare = try inject(alloc, .{ .shell = "fish" }, &env2);
    try testing.expectEqualStrings("fish -C '" ++ snippet ++ "'", bare.shell);
}

test "fish_resume: direct fish command" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var env = try testEnv(alloc, test_id, null);

    const result = try inject(alloc, .{ .direct = &.{ "/usr/local/bin/fish", "-l" } }, &env);
    try testing.expectEqual(4, result.direct.len);
    try testing.expectEqualStrings("/usr/local/bin/fish", result.direct[0]);
    try testing.expectEqualStrings("-l", result.direct[1]);
    try testing.expectEqualStrings("-C", result.direct[2]);
    try testing.expectEqualStrings(snippet, result.direct[3]);
}

test "fish_resume: non-interactive fish untouched" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const cases = [_][:0]const u8{
        "fish -c 'echo hi'",
        "fish -lc ls",
        "fish --command=ls",
        "fish --command ls",
        "fish script.fish",
        "fish -l script.fish",
        "fish -",
        "fish -n x.fish",
        "fish --version",
        "fish -- script.fish",
        "fish -c",
        "fish --",
    };
    for (cases) |cmd| {
        var env = try testEnv(alloc, test_id, null);
        const result = try inject(alloc, .{ .shell = cmd }, &env);
        try testing.expectEqualStrings(cmd, result.shell);
        try testing.expect(env.get(surface_key) == null);
    }

    var env = try testEnv(alloc, test_id, null);
    const direct: []const [:0]const u8 = &.{ "fish", "-c", "ls" };
    const result = try inject(alloc, .{ .direct = direct }, &env);
    try testing.expectEqual(direct.ptr, result.direct.ptr);
}

test "fish_resume: option values are not scripts" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const cases = [_][:0]const u8{
        "fish -C 'set x 1'",
        "fish --init-command 'set x 1' -l",
        "fish --init-command='set x 1'",
        "fish -d all -o /tmp/log",
        "fish -dall",
        "fish --features qmark-noglob",
        "fish -l -i -N -P",
    };
    for (cases) |cmd| {
        var env = try testEnv(alloc, test_id, null);
        const result = try inject(alloc, .{ .shell = cmd }, &env);
        try testing.expect(std.mem.indexOf(u8, result.shell, snippet) != null);
    }
}

test "fish_resume: other shells untouched" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    for ([_][:0]const u8{ "zsh -l", "/bin/bash --login", "nu", "fishy", "sh -c fish" }) |cmd| {
        var env = try testEnv(alloc, test_id, null);
        const result = try inject(alloc, .{ .shell = cmd }, &env);
        try testing.expectEqualStrings(cmd, result.shell);
        try testing.expect(env.get(surface_key) == null);
    }
}

test "fish_resume: needs a surface and no disable" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var none = try testEnv(alloc, null, null);
    try testing.expectEqualStrings("fish", (try inject(alloc, .{ .shell = "fish" }, &none)).shell);

    var empty = try testEnv(alloc, "", null);
    try testing.expectEqualStrings("fish", (try inject(alloc, .{ .shell = "fish" }, &empty)).shell);
    try testing.expect(empty.get(surface_key) == null);

    var disabled = try testEnv(alloc, test_id, "1");
    try testing.expectEqualStrings("fish", (try inject(alloc, .{ .shell = "fish" }, &disabled)).shell);
    try testing.expect(disabled.get(surface_key) == null);

    // An empty GHOSTTY_RESUME_DISABLED doesn't disable.
    var blank = try testEnv(alloc, test_id, "");
    try testing.expect(std.mem.indexOf(u8, (try inject(alloc, .{ .shell = "fish" }, &blank)).shell, snippet) != null);
}

test "fish_resume: user -C runs before the resume" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var env = try testEnv(alloc, test_id, null);

    const result = try inject(alloc, .{ .shell = "fish -C 'set -gx PATH ~/bin $PATH' -l  " }, &env);
    try testing.expectEqualStrings("fish -C 'set -gx PATH ~/bin $PATH' -l -C '" ++ snippet ++ "'", result.shell);
}

test "fish_resume: only simple shell commands are extended" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    for ([_][:0]const u8{
        "fish -l;",      "fish -l >/dev/null", "fish -l # c", "fish $FLAGS",
        "fish \"$(x)\"", "fish 'unterminated", "fish -l \\",  "fish -l\nfish",
    }) |cmd| {
        var env = try testEnv(alloc, test_id, null);
        const result = try inject(alloc, .{ .shell = cmd }, &env);
        try testing.expectEqualStrings(cmd, result.shell);
        try testing.expect(env.get(surface_key) == null);
    }
    try testing.expect(isSimpleCommand("'/a b/fish' \"-l\" a\\ b"));
}
