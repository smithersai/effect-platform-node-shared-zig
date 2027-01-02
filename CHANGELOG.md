# Changelog

## Unreleased

- Expose Node path 0.2.0 through `node_path`. Existing path services
  and their default dialects stay the same. Use `platform.node_path` or
  align your direct import with the new archive to share the dialect type.

## 0.2.0

- Compare file modification dates with Bun 1.4.5 using `stat_runtime`
  and `modifiedAtMsFor`. Node remains the default. Existing stat modes,
  file metadata fields and the two-argument helper are unchanged.
- Add `zig build bun-dates` to check both conversions against real files.

## 0.1.0 candidate

- Align the runtime with effect-zig 4630856. Test cleanup on a successful file read, a size violation and a missing service.
