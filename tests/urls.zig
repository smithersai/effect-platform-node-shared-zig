const std = @import("std");
const platform = @import("platform");

const Case = struct {
    windows: bool,
    input: platform.FileUrl.Input,
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    var in_buf: [4096]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(init.io, &in_buf);
    const bytes = try input.interface.allocRemaining(arena, .limited(4 << 20));
    const cases = try std.json.parseFromSliceLeaky([]const Case, arena, bytes, .{});
    var out_buf: [4096]u8 = undefined;
    var output = std.Io.File.stdout().writer(init.io, &out_buf);
    const w = &output.interface;
    try w.writeByte('[');
    for (cases, 0..) |case, i| {
        if (i != 0) try w.writeByte(',');
        const layer = if (case.windows) platform.NodePath.layerWin32 else platform.NodePath.layerPosix;
        const request = platform.FileUrl{ .allocator = arena, .input = case.input };
        switch (request.plan().provideService(platform.Path, layer).run()) {
            .success => |value| try std.json.Stringify.value(.{ .value = value }, .{}, w),
            .failure => |err| try std.json.Stringify.value(.{
                .method = @tagName(err.method),
                .reason = @tagName(err.reason),
            }, .{}, w),
            else => return error.MissingPath,
        }
    }
    try w.writeByte(']');
    try w.flush();
}
