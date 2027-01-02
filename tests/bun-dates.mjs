import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, rmSync, statSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const dir = mkdtempSync(join(tmpdir(), 'bun-dates-'))
try {
  const options = { encoding: 'utf8' }
  const count = Number(execFileSync('python3', ['tests/file-dates.py', dir], options))
  assert.equal(count, 1899)
  const paths = Array.from({ length: count }, (_, index) => join(dir, String(index)))
  const rows = execFileSync(process.argv[2], [], {
    ...options, input: JSON.stringify(paths)
  }).trimEnd().split('\n')
  assert.equal(rows.length, paths.length)
  let different = 0
  for (const [i, path] of paths.entries()) {
    const numeric = statSync(path).mtime.getTime()
    const bigint = statSync(path, { bigint: true }).mtime.getTime()
    assert.deepEqual(JSON.parse(rows[i]), [numeric, bigint], 'timestamp ' + i)
    if (numeric !== bigint) different++
  }
  assert.equal(different, 80)
  console.log('Matched 1,899 file dates in both Bun stat modes, including 80 distinct results')
} finally {
  rmSync(dir, { recursive: true, force: true })
}
