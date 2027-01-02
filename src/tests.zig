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

test "the shared POSIX path helpers take a working directory explicitly" {
    const posix = api.node_path;
    const resolved = try posix.resolvePosixAlloc(t.allocator, "/app", &.{ "old", "/output", "./a/../file.js" });
    defer t.allocator.free(resolved);
    try t.expectEqualStrings("/output/file.js", resolved);
    const relative = try posix.relativePosixAlloc(t.allocator, "/app", "src", "/apple/src");
    defer t.allocator.free(relative);
    try t.expectEqualStrings("../../apple/src", relative);
    try t.expectError(error.RelativeWorkingDirectory, posix.resolvePosixAlloc(t.allocator, ".", &.{"/output"}));
    try t.expectError(error.RelativeWorkingDirectory, posix.relativePosixAlloc(t.allocator, ".", "/a", "/b"));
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
    var bun = older;
    bun.stat_runtime = .bun;
    const entry = api.Metadata{ .path = "." };
    const plan = entry.stat();
    try t.expectEqual(@as(?i64, 1000), plan.provideService(api.FileSystem, &bun).run().success.modified_at_ms);
    try t.expectEqual(@as(?i64, 1000), plan.provideService(api.FileSystem, &current).run().success.modified_at_ms);
    try t.expectEqual(@as(?i64, 1001), plan.provideService(api.FileSystem, &older).run().success.modified_at_ms);
    try t.expectEqual(@as(?i64, 1000), plan.provideService(api.FileSystem, &current).run().success.modified_at_ms);
}

test "Bun numeric dates clip toward zero after floating point conversion" {
    const limit = 8_640_000_000_000_000;
    const samples = [_]struct { ns: i96, numeric: ?i64, bigint: ?i64 }{
        .{ .ns = -1_500_001, .numeric = -1, .bigint = -1 },
        .{ .ns = -999_999, .numeric = 0, .bigint = 0 },
        .{ .ns = -1, .numeric = 0, .bigint = 0 },
        .{ .ns = 0, .numeric = 0, .bigint = 0 },
        .{ .ns = 500_000, .numeric = 0, .bigint = 0 },
        .{ .ns = 1_000_600_000, .numeric = 1000, .bigint = 1000 },
        .{ .ns = 1_735_116_390_032_999_999, .numeric = 1_735_116_390_033, .bigint = 1_735_116_390_032 },
        .{ .ns = limit * 1_000_000, .numeric = limit, .bigint = limit },
        .{ .ns = -limit * 1_000_000, .numeric = -limit, .bigint = -limit },
        .{ .ns = (limit + 1) * 1_000_000, .numeric = null, .bigint = null },
        .{ .ns = -(limit + 1) * 1_000_000, .numeric = null, .bigint = null },
        .{ .ns = std.math.maxInt(i96), .numeric = null, .bigint = null },
        .{ .ns = std.math.minInt(i96), .numeric = null, .bigint = null },
    };
    for (samples) |row| {
        const time: std.Io.Timestamp = .{ .nanoseconds = row.ns };
        try t.expectEqual(row.numeric, api.modifiedAtMsFor(time, .number, .bun));
        try t.expectEqual(row.bigint, api.modifiedAtMsFor(time, .bigint, .bun));
    }
    try t.expectEqual(@as(?i64, 1001), api.modifiedAtMsFor(.{ .nanoseconds = 1_000_600_000 }, .number, .node));
    try t.expectEqual(@as(?i64, -1), api.modifiedAtMsFor(.{ .nanoseconds = -1_500_000 }, .number, .node));
}

const Command = struct {
    const Exit = fx.Exit(u8, error{Usage});
    const Plan = fx.Effect(u8, error{Usage});

    outcome: Exit,
    events: [8]u8 = undefined,
    len: usize = 0,
    code: ?u8 = null,

    fn record(self: *Command, event: u8) void {
        self.events[self.len] = event;
        self.len += 1;
    }

    fn run(self: *Command) Exit {
        self.record('R');
        return self.outcome;
    }

    fn cleanup(self: *Command, _: Exit) void {
        self.record('C');
    }

    fn report(self: *Command, exit: *const Exit) void {
        self.record(switch (exit.*) {
            .failure => 'F',
            .defect => 'D',
            else => unreachable,
        });
    }

    fn teardown(self: *Command, exit: *const Exit, code: u8) u8 {
        self.record('T');
        self.code = code;
        return if (exit.* == .success) exit.success else 42;
    }

    fn usage(_: error{Usage}) fx.ErrorStatus {
        return .{ .code = 0 };
    }
};

test "runMain runs the same plan once per call and reports after cleanup, before teardown" {
    var cmd = Command{ .outcome = .{ .failure = error.Usage } };
    const plan = Command.Plan.sync(&cmd, Command.run).onExit(&cmd, Command.cleanup);
    const options: api.NodeRuntime.Options(@TypeOf(plan), *Command) = .{
        .report = Command.report,
        .policy = .{ .classify = Command.usage },
        .teardown = Command.teardown,
    };
    try t.expectEqual(42, api.NodeRuntime.runMain(&plan, &cmd, options));
    try t.expectEqual(0, cmd.code.?);
    try t.expectEqualStrings("RCFT", cmd.events[0..cmd.len]);
    cmd.outcome = .{ .success = 7 };
    try t.expectEqual(7, api.NodeRuntime.runMain(&plan, &cmd, options));
    try t.expectEqual(0, cmd.code.?);
    try t.expectEqualStrings("RCFTRCT", cmd.events[0..cmd.len]);
}

test "defects and interrupts reach teardown and suppression affects only reporting" {
    var cmd = Command{ .outcome = .{ .defect = "broken" } };
    const plan = Command.Plan.sync(&cmd, Command.run);
    try t.expectEqual(1, api.NodeRuntime.runMain(&plan, &cmd, .{ .report = Command.report }));
    try t.expectEqualStrings("RD", cmd.events[0..cmd.len]);
    try t.expectEqual(42, api.NodeRuntime.runMain(&plan, &cmd, .{
        .report = Command.report,
        .policy = .{ .disable_error_reporting = true },
        .teardown = Command.teardown,
    }));
    try t.expectEqual(1, cmd.code.?);
    cmd.outcome = .{ .interrupted = null };
    try t.expectEqual(42, api.NodeRuntime.runMain(&plan, &cmd, .{
        .report = Command.report,
        .teardown = Command.teardown,
    }));
    try t.expectEqual(130, cmd.code.?);
    try t.expectEqualStrings("RDRTRT", cmd.events[0..cmd.len]);
}

test "runMain accepts void and read-only callback contexts" {
    const Handlers = struct {
        fn never(_: void, _: *const Command.Exit) void {
            unreachable;
        }

        fn check(expected: *const u8, exit: *const Command.Exit) void {
            if (exit.defect[0] != expected.*) unreachable;
        }
    };
    const ok = Command.Plan.succeed(255);
    try t.expectEqual(0, api.NodeRuntime.runMain(&ok, {}, .{ .report = Handlers.never }));
    const defect = Command.Plan.die("X");
    const letter: u8 = 'X';
    try t.expectEqual(1, api.NodeRuntime.runMain(&defect, &letter, .{ .report = Handlers.check }));
}

test "the caller preserves diagnostic storage through release, report and teardown" {
    const Resource = struct {
        scratch: [4]u8 = "gone".*,
        saved: [4]u8 = undefined,
        reported: bool = false,

        fn use(self: *@This(), _: u8) Command.Plan {
            self.saved = self.scratch;
            return Command.Plan.die(&self.saved);
        }

        fn release(self: *@This(), _: u8, _: Command.Exit) void {
            @memset(&self.scratch, 0);
        }

        fn report(self: *@This(), exit: *const Command.Exit) void {
            self.reported = self.scratch[0] == 0 and std.mem.eql(u8, exit.defect, "gone");
        }

        fn teardown(self: *@This(), exit: *const Command.Exit, code: u8) u8 {
            return if (self.reported and exit.defect.ptr == &self.saved) code else 99;
        }
    };
    var r = Resource{};
    const plan = Command.Plan.succeed(1).acquireUseRelease(&r, Resource.use, Resource.release);
    try t.expectEqual(1, api.NodeRuntime.runMain(&plan, &r, .{
        .report = Resource.report,
        .teardown = Resource.teardown,
    }));
    try t.expect(r.reported);
}

test "a command without typed failures can still report a defect" {
    const Report = struct {
        fn write(did_report: *bool, exit: *const fx.Exit(void, noreturn)) void {
            did_report.* = exit.* == .defect;
        }
    };
    var did_report = false;
    const command = fx.Effect(void, noreturn).die("broken");
    try t.expectEqual(1, api.NodeRuntime.runMain(&command, &did_report, .{ .report = Report.write }));
    try t.expect(did_report);
}

test "file URL plans choose a dialect at run time and own every result" {
    const request = api.FileUrl{ .allocator = t.allocator, .input = .{ .fromFileUrl = "file:///d:/src%20dir/main.ts?rev=2" } };
    const plan = request.plan();
    try t.expect(plan.run() == .defect);
    const win = plan.provideService(api.Path, api.NodePath.layerWin32);
    const first = win.run().success;
    defer t.allocator.free(first);
    const second = win.run().success;
    defer t.allocator.free(second);
    try t.expect(first.ptr != second.ptr);
    try t.expectEqualStrings("d:\\src dir\\main.ts", first);
    try t.expectEqualStrings(first, second);
    const posix = plan.provideService(api.Path, api.NodePath.layerPosix).run().success;
    defer t.allocator.free(posix);
    try t.expectEqualStrings("/d:/src dir/main.ts", posix);
}

test "relative module path can be encoded again" {
    const request = api.FileUrl{ .allocator = t.allocator, .input = .{ .resolve = .{
        .base = "file:///my%20project/scripts/build.ts",
        .reference = "../README.md",
    } } };
    const path = request.plan().provideService(api.Path, api.NodePath.layerPosix).run().success;
    defer t.allocator.free(path);
    try t.expectEqualStrings("/my project/README.md", path);
    const encoder = api.FileUrl{ .allocator = t.allocator, .input = .{ .toFileUrl = path } };
    const href = encoder.plan().provideService(api.Path, api.NodePath.layerPosix).run().success;
    defer t.allocator.free(href);
    try t.expectEqualStrings("file:///my%20project/README.md", href);
}

test "bad URL arguments preserve the method and cause without hiding allocation failure" {
    const request = api.FileUrl{ .allocator = t.allocator, .input = .{ .fromFileUrl = "file:///C:/a%5cb" } };
    const err = request.plan().provideService(api.Path, api.NodePath.layerWin32).run().failure;
    try t.expectEqual(.fromFileUrl, err.method);
    try t.expectEqual(.bad_argument, err.reason);
    try t.expectEqual(error.EncodedSeparator, err.cause);
    const bad_path = api.FileUrl{ .allocator = t.allocator, .input = .{ .toFileUrl = "../relative" } };
    const missing = bad_path.plan().provideService(api.Path, api.NodePath.layerPosix).run().failure;
    try t.expectEqual(.toFileUrl, missing.method);
    try t.expectEqual(error.NotAbsolute, missing.cause);
    var empty = std.heap.FixedBufferAllocator.init(&.{});
    const valid = api.FileUrl{ .allocator = empty.allocator(), .input = .{ .toFileUrl = "/valid" } };
    const oom = valid.plan().provideService(api.Path, api.NodePath.layerPosix).run().failure;
    try t.expectEqual(.out_of_memory, oom.reason);
    try t.expectEqual(error.OutOfMemory, oom.cause);
}

test "scoped file reads release their finalizer on success, failure and missing service" {
    const Observer = struct {
        count: u8 = 0,
        last: ?fx.ScopeExit = null,

        fn note(self: *@This(), tag: fx.ScopeExit) void {
            self.count += 1;
            self.last = tag;
        }
    };
    var observer: Observer = .{};
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "input", .data = "abc" });
    const fs = provider(tmp.dir);
    var request = api.Read{ .path = "input", .allocator = t.allocator, .max_bytes = 3 };
    const notify = fx.addFinalizer(api.Failure, &observer, Observer.note);
    const plan = fx.scoped(1, notify.andThen(request.readFile()));
    const bound = plan.provideService(api.FileSystem, &fs);
    const bytes = bound.run().success;
    defer t.allocator.free(bytes);
    try t.expectEqual(fx.ScopeExit.success, observer.last.?);
    try t.expectEqualStrings("abc", bytes);

    request.max_bytes = 2;
    try t.expect(bound.run().failure.reason == .too_large);
    try t.expectEqual(fx.ScopeExit.failure, observer.last.?);
    try t.expect(plan.run() == .defect);
    try t.expectEqual(fx.ScopeExit.defect, observer.last.?);
    try t.expectEqual(3, observer.count);
    try t.expectEqualStrings("abc", bytes);
}
