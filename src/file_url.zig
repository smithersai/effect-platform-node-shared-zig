//! Resolve file URLs using the dialect supplied by the Path service.
const std = @import("std");
const platform = @import("root.zig");
const url = platform.node_url;
const Text = []const u8;

pub const Failure = struct {
    method: std.meta.Tag(Request.Input),
    reason: enum { bad_argument, out_of_memory },
    cause: url.Error,
};

/// Borrow the request, allocator and all inputs for every evaluation.
/// A successful run transfers one new slice to the caller.
pub const Request = struct {
    allocator: std.mem.Allocator,
    input: Input,

    pub const Input = union(enum) {
        /// A serialized local file URL, as in import.meta.url.
        fromFileUrl: Text,
        /// A normalized absolute path in the selected dialect.
        toFileUrl: Text,
        /// A simple relative module reference and a serialized base URL.
        resolve: struct { base: Text, reference: Text },
    };

    pub fn plan(self: *const Request) @TypeOf(paths().flatMap(self, convert)) {
        return paths().flatMap(self, convert);
    }

    fn paths() platform.effect.Effect(platform.Path.Service, Failure) {
        return platform.effect.service(platform.Path, Failure);
    }

    fn convert(self: *const Request, service: platform.Path.Service) platform.effect.Effect([]u8, Failure) {
        const Result = platform.effect.Effect([]u8, Failure);
        const dialect: url.Dialect = switch (service.*) {
            .posix => .posix,
            .win32 => .win32,
        };
        const result = switch (self.input) {
            .fromFileUrl => |href| dialect.fileURLToPathAlloc(self.allocator, href),
            .toFileUrl => |path| dialect.pathToFileURLAlloc(self.allocator, path),
            .resolve => |ref| dialect.resolveFilePathAlloc(self.allocator, ref.base, ref.reference),
        };
        const value = result catch |err| return Result.fail(.{
            .method = std.meta.activeTag(self.input),
            .reason = if (err == error.OutOfMemory) .out_of_memory else .bad_argument,
            .cause = err,
        });
        return Result.succeed(value);
    }
};
