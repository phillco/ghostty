const std = @import("std");
const builtin = @import("builtin");
const assert = @import("../quirks.zig").inlineAssert;
const Allocator = std.mem.Allocator;
const internal_os = @import("../os/main.zig");
const global = @import("../global.zig");
const build_config = @import("../build_config.zig");

const log = std.log.scoped(.config);

/// True for Ghostty Phil builds, which also load `$XDG_CONFIG_HOME/ghostty-phil/`.
/// A prefix match: `ghostty-rebuild -t` renames the bundle ID
/// (`io.phillip.ghostty-phil.link-test.debug`). False for stock bundle IDs
/// (`com.mitchellh.ghostty`, every non-macOS build).
pub const phil_build = std.mem.startsWith(u8, build_config.bundle_id, "io.phillip.ghostty-phil");

/// `$XDG_CONFIG_HOME/<subdir>`. Returned value must be freed by the caller.
fn xdgConfigPath(alloc: Allocator, subdir: []const u8) ![]const u8 {
    var environ_map = try global.environMap();
    defer environ_map.deinit();
    return try internal_os.xdg.config(
        global.io(),
        alloc,
        &environ_map,
        .{ .subdir = subdir },
    );
}

/// `path` if it's a non-empty file, else `legacy` if that is, else `path`.
/// Takes ownership of both; frees the one not returned.
fn preferred(alloc: Allocator, path: []const u8, legacy: []const u8) []const u8 {
    if (!isNonEmptyFile(path) and isNonEmptyFile(legacy)) {
        alloc.free(path);
        return legacy;
    }
    alloc.free(legacy);
    return path;
}

fn isNonEmptyFile(path: []const u8) bool {
    const f = open(global.io(), path) catch return false;
    f.close(global.io());
    return true;
}

/// Default path for the XDG home configuration file. Returned value
/// must be freed by the caller.
pub fn defaultXdgPath(alloc: Allocator) ![]const u8 {
    return try xdgConfigPath(alloc, "ghostty/config.ghostty");
}

/// Ghostty <1.3.0 default path for the XDG home configuration file.
/// Returned value must be freed by the caller.
pub fn legacyDefaultXdgPath(alloc: Allocator) ![]const u8 {
    return try xdgConfigPath(alloc, "ghostty/config");
}

/// Preferred default path for the XDG home configuration file.
/// Returned value must be freed by the caller.
pub fn preferredXdgPath(alloc: Allocator) ![]const u8 {
    const xdg_path = try defaultXdgPath(alloc);
    errdefer alloc.free(xdg_path);
    return preferred(alloc, xdg_path, try legacyDefaultXdgPath(alloc));
}

/// Ghostty Phil-only config file, loaded right after the XDG `ghostty` one:
/// `$XDG_CONFIG_HOME/ghostty-phil/config.ghostty`. Returned value must be
/// freed by the caller.
pub fn defaultPhilXdgPath(alloc: Allocator) ![]const u8 {
    return try xdgConfigPath(alloc, "ghostty-phil/config.ghostty");
}

/// Extensionless `$XDG_CONFIG_HOME/ghostty-phil/config`, loaded before
/// `config.ghostty` like the stock legacy `config`. Returned value must be
/// freed by the caller.
pub fn legacyDefaultPhilXdgPath(alloc: Allocator) ![]const u8 {
    return try xdgConfigPath(alloc, "ghostty-phil/config");
}

/// Preferred Ghostty Phil XDG config file: `config.ghostty`, or `config`
/// when only that exists. Returned value must be freed by the caller.
pub fn preferredPhilXdgPath(alloc: Allocator) ![]const u8 {
    const path = try defaultPhilXdgPath(alloc);
    errdefer alloc.free(path);
    return preferred(alloc, path, try legacyDefaultPhilXdgPath(alloc));
}

/// Default path for the macOS Application Support configuration file.
/// Returned value must be freed by the caller.
pub fn defaultAppSupportPath(alloc: Allocator) ![]const u8 {
    return try internal_os.macos.appSupportDir(alloc, "config.ghostty");
}

/// Ghostty <1.3.0 default path for the macOS Application Support
/// configuration file. Returned value must be freed by the caller.
pub fn legacyDefaultAppSupportPath(alloc: Allocator) ![]const u8 {
    return try internal_os.macos.appSupportDir(alloc, "config");
}

/// Preferred default path for the macOS Application Support configuration file.
/// Returned value must be freed by the caller.
pub fn preferredAppSupportPath(alloc: Allocator) ![]const u8 {
    const app_support_path = try defaultAppSupportPath(alloc);
    errdefer alloc.free(app_support_path);
    return preferred(alloc, app_support_path, try legacyDefaultAppSupportPath(alloc));
}

/// Returns the path to the preferred default configuration file.
/// This is the file where users should place their configuration.
///
/// This doesn't create or populate the file with any default
/// contents; downstream callers must handle this.
///
/// The returned value must be freed by the caller.
pub fn preferredDefaultFilePath(alloc: Allocator) ![]const u8 {
    switch (builtin.target.os.tag) {
        .macos => {
            // macOS prefers the Application Support directory
            // if it exists.
            const app_support_path = try preferredAppSupportPath(alloc);
            const app_support_file = open(global.io(), app_support_path) catch {
                // Try the XDG path if it exists
                const xdg_path = try preferredXdgPath(alloc);
                const xdg_file = open(global.io(), xdg_path) catch {
                    // If neither file exists, use app support
                    alloc.free(xdg_path);
                    return app_support_path;
                };
                xdg_file.close(global.io());
                alloc.free(app_support_path);
                return xdg_path;
            };
            app_support_file.close(global.io());
            return app_support_path;
        },

        // All other platforms use XDG only
        else => return try preferredXdgPath(alloc),
    }
}

const OpenFileError = error{
    FileNotFound,
    FileIsEmpty,
    FileOpenFailed,
    NotAFile,
};

/// Opens the file at the given path and returns the file handle
/// if it exists and is non-empty. This also constrains the possible
/// errors to a smaller set that we can explicitly handle.
pub fn open(io: std.Io, path: []const u8) OpenFileError!std.Io.File {
    assert(std.fs.path.isAbsolute(path));

    var file = std.Io.Dir.openFileAbsolute(
        io,
        path,
        .{},
    ) catch |err| switch (err) {
        error.FileNotFound => return OpenFileError.FileNotFound,
        else => {
            log.warn("unexpected file open error path={s} err={}", .{
                path,
                err,
            });
            return OpenFileError.FileOpenFailed;
        },
    };
    errdefer file.close(io);

    const stat = file.stat(io) catch |err| {
        log.warn("error getting file stat path={s} err={}", .{
            path,
            err,
        });
        return OpenFileError.FileOpenFailed;
    };
    switch (stat.kind) {
        .file => {},
        else => return OpenFileError.NotAFile,
    }

    if (stat.size == 0) return OpenFileError.FileIsEmpty;

    return file;
}
