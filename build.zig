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
    lib.addImport("node_url", b.dependency("node_url", opts).module("node_url"));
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

    const parity = b.step("parity", "Compare with Effect Node services 4.2.1");
    inline for (.{ "parity", "runtime", "urls" }) |suite| {
        const runner = b.addExecutable(.{
            .name = "platform-" ++ suite,
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/" ++ suite ++ ".zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "platform", .module = lib }},
            }),
        });
        const compare = b.addSystemCommand(&.{ "node", "tests/" ++ suite ++ ".mjs" });
        compare.addArtifactArg(runner);
        parity.dependOn(&compare.step);
    }

    const dates = b.addExecutable(.{
        .name = "bun-dates",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/bun-dates.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "platform", .module = lib }},
        }),
    });
    const check_dates = b.addSystemCommand(&.{ "bun", "tests/bun-dates.mjs" });
    check_dates.addArtifactArg(dates);
    b.step("bun-dates", "Compare numeric and bigint file dates with Bun").dependOn(&check_dates.step);
}
