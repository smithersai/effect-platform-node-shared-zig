//! Exercise the process boundary, including normal return through defer.
const std = @import("std");
const platform = @import("platform");
const fx = platform.effect;
const Mode = enum { success, plain, usage, help, silent, defect, interrupted };
const Plan = fx.Effect(u8, Mode);
const Exit = fx.Exit(u8, Mode);

fn policy(mode: Mode) fx.ErrorStatus {
    return switch (mode) {
        .plain => .{},
        .usage => .{ .code = 2 },
        .help => .{ .code = 0 },
        .silent => .{ .code = 7, .report_error = false },
        else => unreachable,
    };
}

fn cleanup(_: void, _: Exit) void {
    std.debug.print("CLEANUP\n", .{});
}

fn report(_: void, _: *const Exit) void {
    std.debug.print("DIAGNOSTIC\n", .{});
}

fn override(_: void, _: *const Exit, code: u8) u8 {
    std.debug.print("TEARDOWN\n", .{});
    return if (code == 0) 19 else 0;
}

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.ExpectedModeAndTwoFlags;
    const mode = std.meta.stringToEnum(Mode, args[1]) orelse return error.InvalidMode;
    const command = switch (mode) {
        .success => Plan.succeed(7),
        .interrupted => Plan.interrupt(null),
        .defect => Plan.die("DIAGNOSTIC"),
        else => Plan.fail(mode),
    };
    const plan = command.onExit({}, cleanup);
    defer std.debug.print("RETURN\n", .{});
    return platform.NodeRuntime.runMain(&plan, {}, .{
        .report = report,
        .policy = .{ .classify = policy, .disable_error_reporting = std.mem.eql(u8, args[2], "off") },
        .teardown = if (std.mem.eql(u8, args[3], "custom")) override else null,
    });
}
