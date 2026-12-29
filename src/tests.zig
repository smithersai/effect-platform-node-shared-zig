const std = @import("std");
const api = @import("root.zig");
const t = std.testing;
const fx = api.effect;

fn provider(dir: std.Io.Dir) api.NodeFileSystem {
    return .{ .io = t.io, .dir = dir };
}

test "a read checks the bound directory when run and owns each result" {
    var a = t.tmpDir(.{});
    defer a.cleanup();
    var b = t.tmpDir(.{});
    defer b.cleanup();
    const fs = provider(a.dir);
    const other = provider(b.dir);
    const request = api.Read{ .path = "blob", .allocator = t.allocator, .max_bytes = 3 };
    const read = request.readFile();
    try t.expect(read.run() == .defect);
    const bound = read.provideService(api.FileSystem, &fs);
    const missing = bound.run().failure;
    try t.expectEqual(.not_found, missing.reason);
    try t.expectEqual(.read_file, missing.operation);
    try t.expectEqualStrings("blob", missing.path);
    try a.dir.writeFile(t.io, .{ .sub_path = "blob", .data = "one" });
    try b.dir.writeFile(t.io, .{ .sub_path = "blob", .data = "two" });
    const first = bound.run().success;
    defer t.allocator.free(first);
    const second = read.provideService(api.FileSystem, &other).run().success;
    defer t.allocator.free(second);
    try a.dir.writeFile(t.io, .{ .sub_path = "blob", .data = "new" });
    const third = bound.run().success;
    defer t.allocator.free(third);
    try t.expectEqualStrings("one", first);
    try t.expectEqualStrings("two", second);
    try t.expectEqualStrings("new", third);
    try t.expect(read.run() == .defect);
}

test "reads preserve bytes and enforce an inclusive limit, including zero" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const fs = provider(tmp.dir);
    const value = "\x00\xff1234";
    try tmp.dir.writeFile(t.io, .{ .sub_path = "empty", .data = "" });
    try tmp.dir.writeFile(t.io, .{ .sub_path = "binary", .data = value });
    const empty = try fs.readFile(t.allocator, "empty", 0);
    defer t.allocator.free(empty);
    try t.expectEqual(0, empty.len);
    const bytes = try fs.readFile(t.allocator, "binary", value.len);
    defer t.allocator.free(bytes);
    try t.expectEqualSlices(u8, value, bytes);
    const unbounded = try fs.readFile(t.allocator, "binary", std.math.maxInt(usize));
    defer t.allocator.free(unbounded);
    try t.expectEqualSlices(u8, value, unbounded);
    const request = api.Read{ .allocator = t.allocator, .max_bytes = value.len - 1, .path = "binary" };
    const failure = request.readFile().provideService(api.FileSystem, &fs).run().failure;
    try t.expectEqual(.too_large, failure.reason);
    try t.expectEqual(error.StreamTooLong, failure.cause);
}

test "metadata distinguishes absence, directories, and invalid parents" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const fs = provider(tmp.dir);
    const entry = api.Metadata{ .path = "artifact" };
    const exists = entry.exists().provideService(api.FileSystem, &fs);
    const info = entry.stat().provideService(api.FileSystem, &fs);
    try t.expect(!exists.run().success);
    try t.expectEqual(.not_found, info.run().failure.reason);
    try tmp.dir.writeFile(t.io, .{ .sub_path = "artifact", .data = "abc" });
    try t.expect(exists.run().success);
    try t.expectEqual(.file, info.run().success.kind);
    try t.expectEqual(3, info.run().success.size);
    try t.expectEqual(.directory, (try fs.stat(".")).kind);
    try t.expectError(error.NotRegularFile, fs.readFile(t.allocator, ".", 42));
    const child = api.Metadata{ .path = "artifact/child" };
    const outcome = child.exists().provideService(api.FileSystem, &fs).run();
    try t.expect(outcome == .failure);
    const failure = outcome.failure;
    try t.expectEqual(.exists, failure.operation);
    try t.expectEqual(.bad_resource, failure.reason);
    try t.expectEqual(error.NotDir, failure.cause);
}

test "empty paths are absent and embedded zero or malformed UTF-8 is invalid" {
    const fs = provider(std.Io.Dir.cwd());
    try t.expect(!try fs.exists(""));
    for ([_][]const u8{ "name\x00suffix", "\xff" }) |path| {
        const entry = api.Metadata{ .path = path };
        const failure = entry.stat().provideService(api.FileSystem, &fs).run().failure;
        try t.expectEqual(.bad_argument, failure.reason);
        try t.expectEqual(.stat, failure.operation);
        try t.expectError(error.InvalidPath, fs.exists(path));
        try t.expectError(error.InvalidPath, fs.readFile(t.allocator, path, 1024));
    }
}

test "stat and reads follow live links and distinguish dangling links" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const fs = provider(tmp.dir);
    try tmp.dir.symLink(t.io, "value", "link", .{});
    try t.expect(!try fs.exists("link"));
    try tmp.dir.writeFile(t.io, .{ .sub_path = "value", .data = "contents" });
    try t.expectEqual(.file, (try fs.stat("link")).kind);
    const data = try fs.readFile(t.allocator, "link", 100);
    defer t.allocator.free(data);
    try t.expectEqualStrings("contents", data);
}

test "path providers have independent scopes and a host default" {
    const Parent = struct {
        fn parent(_: void, dialect: api.Path.Service) []const u8 {
            return dialect.dirname("dir\\asset");
        }
    };
    const request = fx.service(api.Path, void).map({}, Parent.parent);
    const nested = request.provideService(api.Path, api.NodePath.layerWin32).provideService(api.Path, api.NodePath.layerPosix);
    try t.expectEqualStrings("dir", nested.run().success);
    try t.expectEqualStrings(".", request.provideService(api.Path, api.NodePath.layerPosix).run().success);
    const native = if (@import("builtin").os.tag == .windows) "dir" else ".";
    try t.expectEqualStrings(native, request.provideService(api.Path, api.NodePath.layer).run().success);
    try t.expect(request.run() == .defect);
}

fn allocate(allocator: std.mem.Allocator, fs: api.FileSystem.Service) !void {
    const bytes = try fs.readFile(allocator, "blob", 8192);
    defer allocator.free(bytes);
    try t.expectEqual(4097, bytes.len);
}

test "allocation failure never leaks or hides a resource error" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const fs = provider(tmp.dir);
    var payload: [4097]u8 = undefined;
    @memset(&payload, 'a');
    try tmp.dir.writeFile(t.io, .{ .sub_path = "blob", .data = &payload });
    try t.checkAllAllocationFailures(t.allocator, allocate, .{&fs});
    const request = api.Read{ .path = "blob", .allocator = t.failing_allocator, .max_bytes = 8192 };
    const failed = request.readFile().provideService(api.FileSystem, &fs).run().failure;
    try t.expectEqual(.out_of_memory, failed.reason);
}

test "symlink loops are bad resources, not absence" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const fs = provider(tmp.dir);
    try tmp.dir.symLink(t.io, "cycle", "cycle", .{});
    const entry = api.Metadata{ .path = "cycle" };
    const failure = entry.exists().provideService(api.FileSystem, &fs).run().failure;
    try t.expectEqual(error.SymLinkLoop, failure.cause);
    try t.expectEqual(.bad_resource, failure.reason);
}

test "stat errors propagate and an understated file size cannot bypass the read limit" {
    const Dir = std.Io.Dir;
    const Host = struct {
        fn stat(ctx: ?*anyopaque, dir: Dir, name: []const u8, options: Dir.StatFileOptions) Dir.StatFileError!std.Io.File.Stat {
            if (std.mem.eql(u8, name, "denied")) return error.AccessDenied;
            if (std.mem.eql(u8, name, "long")) return error.NameTooLong;
            var entry = try t.io.vtable.dirStatFile(ctx, dir, name, options);
            entry.size = 1;
            return entry;
        }
    };
    var table = t.io.vtable.*;
    table.dirStatFile = Host.stat;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const fs = api.NodeFileSystem{ .io = .{ .userdata = t.io.userdata, .vtable = &table }, .dir = tmp.dir };
    try tmp.dir.writeFile(t.io, .{ .sub_path = "denied", .data = "" });
    try tmp.dir.writeFile(t.io, .{ .sub_path = "long", .data = "" });
    const denied = api.Metadata{ .path = "denied" };
    const long = api.Metadata{ .path = "long" };
    try t.expectEqual(.permission_denied, denied.exists().provideService(api.FileSystem, &fs).run().failure.reason);
    try t.expectEqual(.other, long.stat().provideService(api.FileSystem, &fs).run().failure.reason);
    try tmp.dir.writeFile(t.io, .{ .sub_path = "growing", .data = "more" });
    try t.expectError(error.StreamTooLong, fs.readFile(t.allocator, "growing", 1));
    try t.expectError(error.StreamTooLong, fs.readFile(t.allocator, "growing", 3));
    const exact = try fs.readFile(t.allocator, "growing", 4);
    defer t.allocator.free(exact);
    try t.expectEqualStrings("more", exact);
}

test "Linux limits count bytes in each filename separately" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const fs = provider(tmp.dir);
    var name: [256]u8 = undefined;
    @memset(&name, 'a');
    try tmp.dir.writeFile(t.io, .{ .sub_path = name[0..255], .data = "fits" });
    try t.expect(try fs.exists(name[0..255]));
    try t.expectError(error.NameTooLong, fs.stat(&name));
    try tmp.dir.symLink(t.io, &name, "via-link", .{});
    try t.expectError(error.NameTooLong, fs.stat("via-link"));
    name[254] = 0xc3;
    name[255] = 0xa9;
    try t.expectError(error.NameTooLong, fs.exists(&name));
    const read = api.Read{ .allocator = t.allocator, .max_bytes = 16, .path = &name };
    try t.expectEqual(error.NameTooLong, read.readFile().provideService(api.FileSystem, &fs).run().failure.cause);
    var full: [4096]u8 = undefined;
    @memset(&full, '/');
    try t.expectError(error.NameTooLong, fs.stat(&full));
}

test "Numeric Node file dates round to the later millisecond at ties and respect Date limits" {
    const limit = 8_640_000_000_000_000;
    const samples = [_]struct { ns: i96, ms: ?i64 }{
        .{ .ns = 0, .ms = 0 },
        .{ .ns = 499_999, .ms = 0 },
        .{ .ns = 500_000, .ms = 1 },
        .{ .ns = 500_001, .ms = 1 },
        .{ .ns = -500_001, .ms = -1 },
        .{ .ns = -500_000, .ms = 0 },
        .{ .ns = -1_500_000, .ms = -1 },
        .{ .ns = -999_999_999, .ms = -1_000 },
        .{ .ns = 1_700_000_000_000_499_999, .ms = 1_700_000_000_001 },
        .{ .ns = limit * 1_000_000, .ms = limit },
        .{ .ns = -limit * 1_000_000, .ms = -limit },
        .{ .ns = (limit + 1) * 1_000_000, .ms = null },
        .{ .ns = -(limit + 1) * 1_000_000, .ms = null },
        .{ .ns = std.math.maxInt(i96), .ms = null },
        .{ .ns = std.math.minInt(i96), .ms = null },
    };
    for (samples) |sample| try t.expectEqual(sample.ms, api.modifiedAtMs(.{ .nanoseconds = sample.ns }, .number));
}

test "BigInt stat truncates towards zero and providers choose the date independently" {
    const limit = 8_640_000_000_000_000;
    try t.expectEqual(@as(?i64, 1), api.modifiedAtMs(.{ .nanoseconds = 1_999_999 }, .bigint));
    try t.expectEqual(@as(?i64, -1), api.modifiedAtMs(.{ .nanoseconds = -1_999_999 }, .bigint));
    try t.expectEqual(@as(?i64, limit), api.modifiedAtMs(.{ .nanoseconds = limit * 1_000_000 }, .bigint));
    try t.expectEqual(null, api.modifiedAtMs(.{ .nanoseconds = (limit + 1) * 1_000_000 }, .bigint));
    try t.expectEqual(null, api.modifiedAtMs(.{ .nanoseconds = std.math.minInt(i96) }, .bigint));

    const Host = struct {
        fn stat(ctx: ?*anyopaque, dir: std.Io.Dir, name: []const u8, options: std.Io.Dir.StatFileOptions) std.Io.Dir.StatFileError!std.Io.File.Stat {
            var entry = try t.io.vtable.dirStatFile(ctx, dir, name, options);
            entry.mtime = .{ .nanoseconds = 1_000_600_000 };
            return entry;
        }
    };
    var table = t.io.vtable.*;
    table.dirStatFile = Host.stat;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const current = api.NodeFileSystem{ .io = .{ .userdata = t.io.userdata, .vtable = &table }, .dir = tmp.dir };
    var older = current;
    older.stat_mode = .number;
    const entry = api.Metadata{ .path = "." };
    const plan = entry.stat();
    try t.expectEqual(@as(?i64, 1000), plan.provideService(api.FileSystem, &current).run().success.modified_at_ms);
    try t.expectEqual(@as(?i64, 1001), plan.provideService(api.FileSystem, &older).run().success.modified_at_ms);
    try t.expectEqual(@as(?i64, 1000), plan.provideService(api.FileSystem, &current).run().success.modified_at_ms);
}
