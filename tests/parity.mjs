import * as NodeFileSystem from '@effect/platform-node-shared/NodeFileSystem'
import { Effect, FileSystem, Option } from 'effect'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtemp, rm, mkdir, symlink, utimes, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const executable = resolve(process.argv[2])
const fs = await Effect.runPromise(Effect.provide(FileSystem.FileSystem, NodeFileSystem.layer))
const root = await mkdtemp(join(tmpdir(), 'platform-'))
const codes = new Map([
  ['NotFound', 'not_found'], ['BadResource', 'bad_resource'], ['BadArgument', 'bad_argument'], ['Unknown', 'other'],
])
const inspect = (plan, convert) => Effect.runPromise(Effect.match(plan, {
  onSuccess: convert,
  onFailure: error => {
    assert.equal(error._tag, 'PlatformError')
    const reason = error.reason._tag
    assert.ok(codes.has(reason), 'unexpected error ' + reason)
    return { error_reason: codes.get(reason) }
  },
}))
async function expected(name) {
  return [
    await inspect(fs.exists(name), value => value),
    await inspect(fs.stat(name), info => ({
      kind: info.type.toLowerCase(),
      size: Number(info.size),
      modified_at_ms: Option.getOrNull(info.mtime)?.getTime() ?? null,
    })),
    await inspect(fs.readFile(name), bytes => Buffer.from(bytes).toString('base64')),
  ]
}

try {
  await mkdir(join(root, 'blobs'))
  await mkdir(join(root, 'empty directory'))
  const names = ['blobs', 'empty directory', 'absent', 'absent/child', 'embedded\0zero']
  await symlink('self', join(root, 'self'))
  await symlink('b', join(root, 'a'))
  await symlink('a', join(root, 'b'))
  await symlink('x'.repeat(256), join(root, 'long-link'))
  names.push('self', 'a', 'b', 'x'.repeat(256), 'long-link', 'é'.repeat(128))
  const lengths = [0, 1, 2, 3, 31, 63, 255, 256, 1023, 4095, 4096, 4097, 65535, 65536]
  for (let i = 0; i < 100; i++) {
    const name = 'blobs/' + i + ' - 🦎.bin'
    const value = Buffer.alloc(lengths[i] ?? (i * 19) % 113)
    for (let j = 0; j < value.length; j++) value[j] = (i * 7 + j * 11) % 256
    await writeFile(join(root, name), value)
    // Exercise both sides of a half millisecond on files and their links.
    if (i < 4) {
      const seconds = [1.0004, 1.0006, 1700000000.0004, 1700000000.0006][i]
      await utimes(join(root, name), seconds, seconds)
    }
    await symlink(name, join(root, 'link-' + i))
    await symlink('absent-' + i, join(root, 'broken-' + i))
    names.push(name, 'link-' + i, 'broken-' + i, name + '/child')
  }
  const paths = names.map(name => join(root, name))
  paths.push('', join(root, 'blobs') + '/../blobs/0 - 🦎.bin')
  const baseline = []
  for (const file of paths) baseline.push(await expected(file))
  const native = spawnSync(executable, [], {
    input: JSON.stringify(paths), encoding: 'utf8', maxBuffer: 8 << 20,
  })
  assert.ifError(native.error)
  assert.equal(native.status, 0, native.stderr)
  const rows = JSON.parse(native.stdout)
  assert.equal(rows.length, paths.length)
  for (const [i, file] of paths.entries()) {
    assert.deepEqual(rows[i], baseline[i], 'Zig result for ' + file)
    assert.deepEqual(await expected(file), baseline[i], 'reference after replay for ' + file)
  }
  console.log('Matched and rechecked', paths.length * 3, 'outcomes across', paths.length, 'paths')
} finally {
  await rm(root, { recursive: true, force: true })
}
