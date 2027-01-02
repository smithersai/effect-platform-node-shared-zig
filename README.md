# Effect Node services for Zig

Choose the path syntax for a build manifest and check the files it names.
A caller supplies the directory and I/O service when it runs the plan.
The same plan can inspect a different checkout on its next run.

This package implements a synchronous command runner and read-only services from
[`@effect/platform-node-shared` 4.2.1](https://www.npmjs.com/package/@effect/platform-node-shared/v/4.2.1).
It composes [effect-zig](https://github.com/smithersai/effect-zig),
[node-path-zig](https://github.com/smithersai/node-path-zig) and
[node-url-zig](https://github.com/smithersai/node-url-zig).
The implementation runs synchronously in Zig. The [Bun date option](#file-dates-in-bun)
lets a service compare modification times with a Bun application.

## Read the example file

Start with Zig 0.17.1 and Git on Linux x86-64. Use an empty directory.
The initial build downloads three pinned public Zig packages from GitHub.
It needs network access and a writable cache. No credentials or Node
installation are needed for the example and unit tests.

```sh
git clone https://github.com/smithersai/effect-platform-node-shared-zig.git
cd effect-platform-node-shared-zig
zig build example
zig build test --summary all
```

The [program](examples/demo.zig) reads [a small file](examples/artifact.txt).
Expect one line on standard error followed by a passing test summary.

```text
artifact ready
```

Run the example from the root of the clone. If it reports
`FileNotFound`, check that `examples/artifact.txt` is present there.
If a dependency hash differs, stop and compare the archive and pinned
commit in `build.zig.zon`. Keep hash verification enabled.

## Use it in a project

In the parent directory of the clone, create a sibling application.

```sh
mkdir inspect_files
cd inspect_files
zig init
```

In the generated `build.zig.zon`, insert this entry inside `.dependencies`.

```zig
.platform = .{ .path = "../effect-platform-node-shared-zig" },
```

Add these lines to `build.zig` after creating the executable `exe`.

```zig
const dep = b.dependency("platform", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("platform", dep.module("platform"));
```

Replace `src/main.zig` with this program.

```zig
const std = @import("std");
const platform = @import("platform");

pub fn main(init: std.process.Init) !void {
    const fs = platform.NodeFileSystem{ .io = init.io, .dir = std.Io.Dir.cwd() };
    const entry = platform.Metadata{ .path = "build.zig" };
    const check = entry.exists().provideService(platform.FileSystem, &fs);
    switch (check.run()) {
        .success => |found| std.debug.print("build file present = {}\n", .{found}),
        .failure => |failure| return failure.cause,
        .defect => return error.MissingProvider,
        .interrupted => return error.Canceled,
    }
}
```

Run `zig build run` from the new project. Expect this line on standard error.

```text
build file present = true
```

Change the request path to `absent.txt` and rerun it in the fresh project.
Expect `build file present = false`. A file used as a parent directory
produces a failure instead.

## Share the Effect runtime

An application using only this module can take its Effect types from
`platform.effect`. For example, the following check belongs in the sibling
application's `src/main.zig` at file scope.

```zig
comptime {
    if (!@hasDecl(platform.effect, "scoped")) @compileError("Update the Effect pin");
}
```

For a separate direct import, copy the entire `.effect` dependency
from [build.zig.zon](build.zig.zon) into the application's manifest.
In the same place as the other executable imports, add these lines.

```zig
const fx = b.dependency("effect", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("effect", fx.module("effect"));
```

Add this second check to `src/main.zig` and run `zig build run`.
Expect the same output as before.

```zig
comptime {
    if (@import("effect") != platform.effect) @compileError("Different Effect modules");
}
```

Zig types from different package revisions are distinct even if the
compiler prints identical names. This candidate uses
[effect-zig 4630856](https://github.com/smithersai/effect-zig/commit/4630856e0dfc0ff25b2031f256d5fd6bbe782086).
Match the archive, package hash, target and optimization mode across
all imports. Using an independent checkout through `.path` can create
a second module. Keep the package manager's hash check enabled.

### Upgrade and rollback

If you also import `node_path` directly, update its URL and hash together
to match [the manifest](build.zig.zon). A dialect from a different module
cannot be used as a `platform.Path.Service`. Use `platform.node_path.posix`
or `platform.NodePath.layerPosix` for the value or its pointer respectively.
When rolling back, restore both dependency pins together.

From the [previous candidate](https://github.com/smithersai/effect-platform-node-shared-zig/commit/a4270481fa87e37054071c5af32bb1f09fb291a2),
save the original dependency entries and the sibling application's
source and output. Update the library, run the unchanged application
and compare its output, then try the two runtime checks above.
The file check still prints `build file present = true` for `build.zig`
and `build file present = false` for a missing file. A successful
`readFile` still returns caller-owned bytes after the scope closes.

Existing callers keep Node date semantics. If you opt into Bun dates,
rebuild metadata snapshots that store millisecond dates or record the
runtime and stat mode alongside them. Reverting requires the same care.

The library stores no state. To roll back, restore the previous
library and consumer files together and rerun the starter. Remove the
scratch clone and application when finished.

## Service contracts

| Operation | Successful result | Boundary |
|---|---|---|
| `Metadata.exists()` | A Boolean | Missing paths and broken links return false. Other errors propagate. |
| `Metadata.stat()` | `Info` with a kind, byte size and modification time | The kind is file, directory or other. Links follow their targets. |
| `Read.readFile()` | A new byte slice, including an empty slice for an empty file | Supply `allocator`, `path` and an inclusive `max_bytes`. Each successful result must be freed with that allocator. |

`Info.modified_at_ms` follows the Node stat mode used by the caller.
For example, a timestamp of 1.0006 seconds gives different results.

| `NodeFileSystem.stat_mode` | Reference | Milliseconds |
|---|---|---|
| `.bigint` (default) | Effect 4.1.1 and 4.2.1 truncate toward zero | 1,000 |
| `.number` | Effect 4.0.0-rc.108 rounds to nearest, with ties toward the later instant | 1,001 |

Use `platform.modifiedAtMs(timestamp, mode)` to compare a native
`std.Io.Timestamp` with a Node file date. Values outside the JavaScript
Date range give `null`. Keep the original nanoseconds for native ordering
and expiration decisions. Different instants can give the same value.

### File dates in Bun

To compare file metadata with a Bun caller, set both the runtime and the
mode used when the file was inspected. This example matches numeric
stats from Bun 1.4.5 on Linux x86-64.

```zig
const files = platform.NodeFileSystem{
    .io = init.io,
    .dir = std.Io.Dir.cwd(),
    .stat_runtime = .bun,
    .stat_mode = .number,
};
const info = try files.stat("build.zig");
```

Only the modification date conversion changes. Reads, paths and the
shape of `Info` stay the same. For an existing `std.Io.Timestamp`, call
`platform.modifiedAtMsFor(time, .number, .bun)`. The two-argument
`modifiedAtMs` retains its Node behavior.

The following modes were observed separately through the file services
installed by [Flows Proto](https://github.com/smithersai/flows-proto/blob/32eabeb6446c02b3c7700c29af2d8aca6c8c33c0/pnpm-lock.yaml)
and [Smithers](https://github.com/smithersai/smithers/blob/0614fa99943d0d1e1b27941802d51f17569ba524/pnpm-lock.yaml).
The repository test compares the underlying Bun APIs directly.

| Bun 1.4.5 caller | Mode | 1,000,600,000 ns | 1,735,116,390,032,999,999 ns |
|---|---|---:|---:|
| Effect 4.0.0-rc.108 and 4.0.0-rc.109 | `.number` | 1,000 ms | 1,735,116,390,033 ms |
| Effect 4.1.1 | `.bigint` | 1,000 ms | 1,735,116,390,032 ms |

Bun truncates a numeric date toward zero after converting seconds and
nanoseconds to floating-point milliseconds. That conversion can already
have crossed into the next millisecond. The bigint path divides the
original integer nanoseconds. Check other releases against their own
file service before choosing a mode. Compare contents when deciding
whether an artifact changed. Equal dates alone cannot prove equality.

### Evaluating plans

The methods return plans. Call `.provideService(platform.FileSystem, &fs)`
on the plan, then `.run()`. Keep the request, path, allocator, directory
and I/O service alive for as long as a run can use them. Reading a
borrowed request after its owner returns is invalid. Reusing the plan
performs a fresh lookup and a fresh read.

`NodeFileSystem.exists`, `stat` and `readFile` are also available as
immediate Zig operations. They return native error unions. The plan
adapter reports a missing provider as an Effect defect. A file operation
failure carries the borrowed path, requested operation, a reason and
the original Zig error in `cause`.

| Reason | Typical case |
|---|---|
| `not_found` | Missing file on stat or read |
| `bad_argument` | Embedded zero byte or invalid UTF-8 |
| `bad_resource` | Directory passed to read, regular file used as a parent, link cycle |
| `permission_denied` | Access denied by the operating system |
| `too_large` | File exceeds the requested limit |
| `out_of_memory` | Allocator failed |
| `other` | Native error with no dedicated mapping |

Use `platform.effect.service(platform.Path, E)` with your failure type
`E` to request a path service. Supply `platform.NodePath.layerPosix`,
`layerWin32` or `layer` with `provideService`. These point to static
dialects. They control string operations only. The filesystem always
uses the host OS. Import `platform.effect` and `platform.node_path` to
share the exact module identities used by the package.

The shared `platform.node_path` module now exposes the POSIX helpers
from [0.2.0](https://github.com/smithersai/node-path-zig/tree/f27e6df2d1c7637bb30be171d43eca716bf5160a).
For instance, `try platform.node_path.resolvePosixAlloc(a, "/app", &.{"src/../out"})`
returns `/app/out`. Free the result with `a.free`. Both this function and
`relativePosixAlloc` require an absolute working directory and return
`error.RelativeWorkingDirectory` for a relative base. They always use POSIX
syntax, independent of the injected path service.

## Return a command status

Replace `src/main.zig` in the same project with this command. It handles
a typed usage error and returns the code to the operating system.

```zig
const platform = @import("platform");
const fx = platform.effect;
const std = @import("std");
const Fault = error{Usage};

fn report(_: void, result: *const fx.Exit(void, Fault)) void {
    switch (result.*) {
        .failure => std.debug.print("usage error\n", .{}),
        .defect => |message| std.debug.print("{s}\n", .{message}),
        else => unreachable,
    }
}

fn classify(_: Fault) fx.ErrorStatus {
    return .{ .code = 2 };
}

pub fn main() u8 {
    const plan = fx.Effect(void, Fault).fail(error.Usage);
    return platform.NodeRuntime.runMain(&plan, {}, .{
        .report = report,
        .policy = .{ .classify = classify },
    });
}
```

Build and run the installed executable. A direct invocation lets you
check the command's own status.

```sh
zig build
status=0
./zig-out/bin/inspect_files || status=$?
test "$status" = 2
```

Expect `usage error` on standard error. Restore the previous example
to continue inspecting files.

`NodeRuntime.runMain` borrows a pointer to a plan and runs it once on
the calling thread. Pass `{}` or a pointer as the callback context.
The plan finishes its releases and exit callbacks before the runner
applies [the status policy](https://github.com/smithersai/effect-zig#choose-a-command-exit-code).
Success returns 0 and explicit interruption returns 130. Both are quiet.
Typed failures and string defects default to 1 with a diagnostic. Only
typed failures support custom codes and reporting preferences.

Supply a `report` callback. The runner calls it once if reporting is
requested. Set `.policy = .{ .disable_error_reporting = true }` to
suppress diagnostics. Optional `teardown(context, exit, code) u8`
runs last for every outcome. It can flush output and change the code.
Both callbacks borrow the same exit for the duration of the call.
Keep every referenced value alive through teardown. Copy diagnostic
text to caller-owned storage before releasing a resource that owns it.

This synchronous runner returns a byte to its caller. It starts no fiber,
does no logging of its own and installs no process signal handlers.
An OS signal or panic can stop the process before cleanup. Use the Node
runtime for signal handling, asynchronous teardown and annotated defects.


## Scope and safe use

Use trusted, stable directory trees and ordinary files. The directory
handle sets the base for relative names. Absolute paths, parent segments
and symbolic links can lead outside it. Checking a name and opening a
file are separate operations. This package provides no confinement or
protection against concurrent path replacement.

The read limit bounds the returned bytes. Allocation overhead can exceed
that size. The API omits writes, watchers, streams, permission
metadata and asynchronous interruption. Node error messages, arbitrary
JavaScript strings and device files are outside the comparison.

## Convert a local file URL

Use a `FileUrl` request to convert an absolute path to a serialized href
(`.toFileUrl`), convert a serialized href to a path (`.fromFileUrl`) or
resolve a simple relative module reference (`.resolve`). Each plan
looks up the `Path` provider on every run. A missing service is a defect.

For example, replace `src/main.zig` in the sibling project with this code
and run `zig build run`. Expect `/my app/README.md` on standard error.

```zig
const std = @import("std");
const platform = @import("platform");

pub fn main() !void {
    const a = std.heap.page_allocator;
    const request = platform.FileUrl{ .allocator = a, .input = .{ .resolve = .{
        .base = "file:///my%20app/scripts/build.ts",
        .reference = "../README.md",
    } } };
    const plan = request.plan().provideService(platform.Path, platform.NodePath.layerPosix);
    switch (plan.run()) {
        .success => |path| {
            defer a.free(path);
            std.debug.print("{s}\n", .{path});
        },
        .failure => |err| return err.cause,
        else => return error.UnexpectedExit,
    }
}
```

Keep the request, inputs and allocator alive for every evaluation. Free
each successful result. `UrlFailure` keeps the method and original cause.
Its reason distinguishes `bad_argument` from `out_of_memory`. The returned
URL is text. A decoded path can contain NUL, which the file service rejects.

The [codec limits](https://github.com/smithersai/node-url-zig#input-limits)
apply here. Use pre-normalized absolute local paths. Keep Node for relative
filesystem paths, UNC names, arbitrary URL parsing and references beyond
the simple module grammar. To undo this example, restore the first
`src/main.zig` and check that `zig build run` prints `build file present = true`.

## Reproduce the comparison

Run these commands from the library checkout on Linux. The final two
need Node 24.22.2, npm and network access to the npm registry.

```sh
zig fmt --check build.zig build.zig.zon src examples tests
zig build test -Doptimize=ReleaseSafe --summary all
npm ci --prefix tests --ignore-scripts --no-audit --no-fund
zig build parity
```

[The comparison](tests/parity.mjs) creates a disposable directory, runs
the original service, reads the same paths through Zig and then checks
the original service again. It compares bytes, file kinds, sizes,
modification times, presence and selected error categories, including
link cycles and invalid paths. The harness removes its temporary directory
on exit.

[The command comparison](tests/runtime.mjs) starts both runners as
child processes for 28 combinations of outcome, logging and teardown.
It checks exit codes, cleanup and reporting order. A final marker
confirms that the native command ran its deferred cleanup on return.

[The URL comparison](tests/urls.mjs) checks 436 outcomes against the
POSIX and Windows service layers, including invalid escapes, the error
method and URL resolution relative to a module.

### Check Bun file dates

From the checkout root, use Bun 1.4.5, Python 3 and a temporary Linux
filesystem that preserves nanosecond timestamps from 1901 through 2100.

```sh
zig build bun-dates
```

The [test](tests/bun-dates.mjs) compares both modes on 1,899 files.
Expect 80 timestamps where the two results differ. If the filesystem
changes the supplied timestamps, set `TMPDIR` to a directory on a
filesystem that supports the range and precision. The test deletes its
temporary files on exit. It uses Bun’s built-in file APIs directly.

[MIT license](LICENSE)
