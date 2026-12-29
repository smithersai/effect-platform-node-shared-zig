const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const lib = b.addModule("platform", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const opts = .{ .target = target, .optimize = optimize };
    lib.addImport("node_path", b.dependency("node_path", opts).module("node_path"));
    lib.addImport("effect", b.dependency("effect", opts).module("effect"));
    const tests = b.addTest(.{ .root_module = lib });
    b.step("test", "Run unit tests").dependOn(&b.addRunArtifact(tests).step);

    const demo = b.addExecutable(.{
        .name = "platform-demo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/demo.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "platform", .module = lib }},
        }),
    });
    b.installArtifact(demo);
    b.step("example", "Inspect a file through an Effect service").dependOn(&b.addRunArtifact(demo).step);

    const runner = b.addExecutable(.{
        .name = "platform-batch",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/parity.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "platform", .module = lib }},
        }),
    });
    const compare = b.addSystemCommand(&.{ "node", "tests/parity.mjs" });
    compare.addArtifactArg(runner);

    const command = b.addExecutable(.{
        .name = "platform-command",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/runtime.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "platform", .module = lib }},
        }),
    });
    const exits = b.addSystemCommand(&.{ "node", "tests/runtime.mjs" });
    exits.addArtifactArg(command);
    const parity = b.step("parity", "Compare with Effect Node services 4.2.1");
    parity.dependOn(&compare.step);
    parity.dependOn(&exits.step);
}
