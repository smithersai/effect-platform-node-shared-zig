const std = @import("std");
const platform = @import("platform");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    var input_buffer: [4096]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(init.io, &input_buffer);
    const bytes = try input.interface.allocRemaining(allocator, .unlimited);
    const paths = try std.json.parseFromSliceLeaky([]const []const u8, allocator, bytes, .{});

    const numeric = platform.NodeFileSystem{
        .io = init.io,
        .dir = std.Io.Dir.cwd(),
        .stat_runtime = .bun,
        .stat_mode = .number,
    };
    var bigint = numeric;
    bigint.stat_mode = .bigint;

    var output_buffer: [4096]u8 = undefined;
    var output = std.Io.File.stdout().writer(init.io, &output_buffer);
    for (paths) |path| {
        const a = try numeric.stat(path);
        const b = try bigint.stat(path);
        try std.json.Stringify.value(.{ a.modified_at_ms, b.modified_at_ms }, .{}, &output.interface);
        try output.interface.writeByte('\n');
    }
    try output.interface.flush();
}
