const std = @import("std");
const platform = @import("platform");
const Text = []const u8;
const Writer = std.Io.Writer;

fn failure(w: *Writer, err: platform.Failure) !void {
    try std.json.Stringify.value(.{ .error_reason = @tagName(err.reason) }, .{}, w);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    var input_buffer: [4096]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(init.io, &input_buffer);
    const bytes = try input.interface.allocRemaining(arena, .limited(1 << 20));
    const names = try std.json.parseFromSliceLeaky([]const Text, arena, bytes, .{});
    var output_buffer: [4096]u8 = undefined;
    var output = std.Io.File.stdout().writer(init.io, &output_buffer);
    const w = &output.interface;
    const fs = platform.NodeFileSystem{ .io = init.io, .dir = std.Io.Dir.cwd() };
    try w.writeByte('[');
    for (names, 0..) |name, i| {
        if (i != 0) try w.writeByte(',');
        const request = platform.Metadata{ .path = name };
        const read = platform.Read{ .path = name, .allocator = arena, .max_bytes = 65536 };
        try w.writeByte('[');
        switch (request.exists().provideService(platform.FileSystem, &fs).run()) {
            .success => |ok| try std.json.Stringify.value(ok, .{}, w),
            .failure => |err| try failure(w, err),
            else => return error.NoResult,
        }
        try w.writeByte(',');
        switch (request.stat().provideService(platform.FileSystem, &fs).run()) {
            .success => |info| try std.json.Stringify.value(info, .{}, w),
            .failure => |err| try failure(w, err),
            else => return error.NoResult,
        }
        try w.writeByte(',');
        switch (read.readFile().provideService(platform.FileSystem, &fs).run()) {
            .success => |data| {
                const encoder = std.base64.standard.Encoder;
                const buffer = try arena.alloc(u8, encoder.calcSize(data.len));
                try std.json.Stringify.value(encoder.encode(buffer, data), .{}, w);
            },
            .failure => |err| try failure(w, err),
            else => return error.NoResult,
        }
        try w.writeByte(']');
    }
    try w.writeByte(']');
    try w.flush();
}
