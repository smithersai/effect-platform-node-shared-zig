# Effect Node services for Zig

Choose the path syntax for a build manifest and check the files it names.
A caller supplies the directory and I/O service when it runs the plan.
The same plan can inspect a different checkout on its next run.

This package implements a **read-only subset** of
[`@effect/platform-node-shared` 4.2.1](https://www.npmjs.com/package/@effect/platform-node-shared/v/4.2.1).
It composes [effect-zig](https://github.com/smithersai/effect-zig)
and [node-path-zig](https://github.com/smithersai/node-path-zig).
The implementation runs synchronously in Zig.

## Read the example file

Start with Zig 0.17.1 and Git on Linux x86-64. Use an empty directory.
The initial build downloads two pinned public Zig packages from GitHub.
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

## Service contracts

| Operation | Successful result | Boundary |
|---|---|---|
| `Metadata.exists()` | A Boolean | Missing paths and broken links return false. Other errors propagate. |
| `Metadata.stat()` | `Info` with a kind and byte size | The kind is file, directory or other. Links follow their targets. |
| `Read.readFile()` | A new byte slice, including an empty slice for an empty file | Supply `allocator`, `path` and an inclusive `max_bytes`. Each successful result must be freed with that allocator. |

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

## Scope and safe use

Use trusted, stable directory trees and ordinary files. The directory
handle sets the base for relative names. Absolute paths, parent segments
and symbolic links can lead outside it. Checking a name and opening a
file are separate operations. This package provides no confinement or
protection against concurrent path replacement.

The read limit bounds the returned bytes. Allocation overhead can exceed
that size. The API omits writes, watchers, streams, file URLs, permission
metadata and asynchronous interruption. Node error messages, arbitrary
JavaScript strings and device files are outside the comparison.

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
presence and selected error categories, including link cycles and
invalid paths. The harness removes its temporary directory on exit.

[MIT license](LICENSE)
