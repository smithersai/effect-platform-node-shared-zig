//! Synchronous Effect services for command exits, lexical paths and bounded file reads.
//! Accepts trusted paths. Directory handles select a working directory.
//! They do not confine absolute paths, parent segments or symbolic links.
const std = @import("std");
const builtin = @import("builtin");
pub const effect = @import("effect");
pub const node_path = @import("node_path");
pub const node_url = @import("node_url");
pub const FileUrl = @import("file_url.zig").Request;
pub const UrlFailure = @import("file_url.zig").Failure;
pub const NodeRuntime = @import("runtime.zig");
const Text = []const u8;
const Allocator = std.mem.Allocator;

/// The path service key. Dialects are independent of the host I/O service.
pub const Path = struct {
    pub const Service = *const node_path.Dialect;
};

/// Each pointer refers to static storage. Use with provideService(Path, ...).
pub const NodePath = struct {
    pub const layerPosix: Path.Service = &node_path.posix;
    pub const layerWin32: Path.Service = &node_path.win32;
    pub const layer: Path.Service = if (builtin.os.tag == .windows) layerWin32 else layerPosix;
};

pub const FileSystem = struct {
    pub const Service = *const NodeFileSystem;
};

/// The operation and path are retained even for native errors outside the
/// mapped subset. The caller must keep the path alive while using this value.
pub const Failure = struct {
    operation: enum { exists, stat, read_file },
    path: Text,
    reason: enum { not_found, bad_argument, bad_resource, permission_denied, too_large, out_of_memory, other },
    cause: anyerror,

    fn from(op: @FieldType(Failure, "operation"), path: Text, err: anyerror) Failure {
        return .{
            .operation = op,
            .path = path,
            .reason = switch (err) {
                error.FileNotFound => .not_found,
                error.InvalidPath => .bad_argument,
                error.IsDir, error.NotDir, error.SymLinkLoop, error.NotRegularFile => .bad_resource,
                error.PermissionDenied, error.AccessDenied => .permission_denied,
                error.StreamTooLong => .too_large,
                error.OutOfMemory => .out_of_memory,
                else => .other,
            },
            .cause = err,
        };
    }
};

pub const Info = struct {
    kind: enum { file, directory, other },
    size: u64,
    /// The Node Date projection. Null when outside the JavaScript Date range.
    modified_at_ms: ?i64 = null,
};

/// Whether the caller requested integer or numeric stat fields.
pub const StatMode = enum { bigint, number };

/// Numeric stat dates use different conversions in Node and Bun.
pub const StatRuntime = enum { node, bun };

/// Project a native timestamp to Stats.mtime.getTime() in the selected
/// mode. Keep the original timestamp for native ordering and expiry.
pub fn modifiedAtMs(time: std.Io.Timestamp, mode: StatMode) ?i64 {
    return modifiedAtMsFor(time, mode, .node);
}

/// Reproduce the selected runtime's Date projection. In numeric mode the
/// floating-point addition can carry into the next millisecond before
/// either runtime converts the result to a Date.
pub fn modifiedAtMsFor(time: std.Io.Timestamp, mode: StatMode, runtime: StatRuntime) ?i64 {
    const limit = 8_640_000_000_000_000;
    if (mode == .bigint) {
        const ms = @divTrunc(time.nanoseconds, std.time.ns_per_ms);
        return if (@abs(ms) > limit) null else @intCast(ms);
    }
    // Match the two parts of a timespec before rounding. Converting the
    // entire nanosecond count to a double first can move a half-ms tie.
    const seconds: f64 = @floatFromInt(@divFloor(time.nanoseconds, std.time.ns_per_s));
    const nanos: f64 = @floatFromInt(@mod(time.nanoseconds, std.time.ns_per_s));
    const ms = seconds * std.time.ms_per_s + nanos / std.time.ns_per_ms;
    if (runtime == .bun) {
        // Date clips the floating-point value toward zero after checking
        // the range. Integer division of the original time loses carries.
        return if (@abs(ms) > limit) null else @intFromFloat(ms);
    }
    const lower = @floor(ms);
    // Math.round chooses the later millisecond even before the Unix epoch.
    const rounded = if (ms - lower >= 0.5) lower + 1 else lower;
    return if (@abs(rounded) > limit) null else @intFromFloat(rounded);
}

fn validate(path: Text) !void {
    if (path.len == 0) return error.FileNotFound;
    if (std.mem.findScalar(u8, path, 0) != null or !std.unicode.utf8ValidateSlice(path)) return error.InvalidPath;
}

/// Borrow io and dir for all evaluations. All operations follow symlinks.
/// Use on regular files in a trusted tree with no concurrent file replacement.
pub const NodeFileSystem = struct {
    io: std.Io,
    dir: std.Io.Dir,
    /// Effect 4.1.1 uses bigint. For 4.0.0-rc.108 select number and
    /// choose the producer runtime. See the README for tested versions.
    stat_mode: StatMode = .bigint,
    stat_runtime: StatRuntime = .node,

    pub fn stat(self: *const NodeFileSystem, path: Text) !Info {
        try validate(path);
        // Linux statFile in Zig 0.17.1 can panic on ENAMETOOLONG. Check
        // first, including names reached via a link. access folds NotDir
        // into FileNotFound, so statFile must distinguish the two.
        if (builtin.os.tag == .linux) {
            self.dir.access(self.io, path, .{}) catch |err| switch (err) {
                error.FileNotFound => {},
                else => return err,
            };
        }
        const entry = try self.dir.statFile(self.io, path, .{ .follow_symlinks = true });
        return .{
            .kind = switch (entry.kind) {
                .file => .file,
                .directory => .directory,
                else => .other,
            },
            .size = entry.size,
            .modified_at_ms = modifiedAtMsFor(entry.mtime, self.stat_mode, self.stat_runtime),
        };
    }

    /// Only a missing file or parent means false. Keep other errors visible.
    pub fn exists(self: *const NodeFileSystem, path: Text) !bool {
        _ = self.stat(path) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };
        return true;
    }

    /// The caller owns the returned bytes. The inclusive limit applies both
    /// to the initial file size and to bytes read if the file grows.
    pub fn readFile(self: *const NodeFileSystem, allocator: Allocator, path: Text, max_bytes: usize) ![]u8 {
        const info = try self.stat(path);
        if (info.kind != .file) return error.NotRegularFile;
        if (info.size > max_bytes) return error.StreamTooLong;
        // readFileAlloc rejects a stream as soon as it reaches the limit.
        // Add one for this API's inclusive bound, even if the file grew
        // after stat. The widest usize budget saturates at Io.Limit.unlimited.
        return self.dir.readFileAlloc(self.io, path, allocator, .limited(max_bytes +| 1));
    }
};

/// Keep the request and its path alive for every run. Look up the provider
/// and inspect the filesystem only when the plan is evaluated.
pub const Metadata = struct {
    path: Text,

    pub fn exists(self: *const Metadata) @TypeOf(files().flatMap(self, check)) {
        return files().flatMap(self, check);
    }

    pub fn stat(self: *const Metadata) @TypeOf(files().flatMap(self, inspect)) {
        return files().flatMap(self, inspect);
    }

    fn check(self: *const Metadata, fs: FileSystem.Service) effect.Effect(bool, Failure) {
        const Plan = effect.Effect(bool, Failure);
        const present = fs.exists(self.path) catch |err| return Plan.fail(Failure.from(.exists, self.path, err));
        return Plan.succeed(present);
    }

    fn inspect(self: *const Metadata, fs: FileSystem.Service) effect.Effect(Info, Failure) {
        const Plan = effect.Effect(Info, Failure);
        const info = fs.stat(self.path) catch |err| return Plan.fail(Failure.from(.stat, self.path, err));
        return Plan.succeed(info);
    }
};

/// Borrow the request and allocator for the plan lifetime. Free each
/// successful result with the supplied allocator, including repeated runs.
pub const Read = struct {
    path: Text,
    allocator: Allocator,
    max_bytes: usize,

    pub fn readFile(self: *const Read) @TypeOf(files().flatMap(self, read)) {
        return files().flatMap(self, read);
    }

    fn read(self: *const Read, fs: FileSystem.Service) effect.Effect([]u8, Failure) {
        const Plan = effect.Effect([]u8, Failure);
        const bytes = fs.readFile(self.allocator, self.path, self.max_bytes) catch |err|
            return Plan.fail(Failure.from(.read_file, self.path, err));
        return Plan.succeed(bytes);
    }
};

fn files() effect.Effect(FileSystem.Service, Failure) {
    return effect.service(FileSystem, Failure);
}

test {
    _ = @import("tests.zig");
}
