const std = @import("std");
const platform = @import("platform");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const fs = platform.NodeFileSystem{ .io = init.io, .dir = std.Io.Dir.cwd() };
    const path = try platform.NodePath.layer.joinAlloc(allocator, &.{ "examples", "artifact.txt" });
    defer allocator.free(path);

    const request = platform.Read{ .allocator = allocator, .path = path, .max_bytes = 256 };
    const plan = request.readFile().provideService(platform.FileSystem, &fs);
    switch (plan.run()) {
        .success => |bytes| {
            defer allocator.free(bytes);
            std.debug.print("{s}", .{bytes});
        },
        .failure => |failure| return failure.cause,
        .defect => return error.MissingProvider,
        .interrupted => return error.Canceled,
    }
}
