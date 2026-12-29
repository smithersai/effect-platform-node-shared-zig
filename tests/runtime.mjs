import * as NodeRuntime from '@effect/platform-node-shared/NodeRuntime'
import { Effect, Runtime } from 'effect'
import { spawnSync } from 'node:child_process'
import assert from 'node:assert/strict'
import { closeSync, mkdtempSync, openSync, readFileSync, rmSync, writeSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const [executable, mode, logging, teardown] = process.argv.slice(2)
if (executable === '--reference') {
  const failure = new Error('DIAGNOSTIC')
  if (mode === 'usage') failure[Runtime.errorExitCode] = 2
  if (mode === 'help') failure[Runtime.errorExitCode] = 0
  if (mode === 'silent') {
    failure[Runtime.errorExitCode] = 7
    failure[Runtime.errorReported] = false
  }
  const command =
    mode === 'success' ? Effect.succeed(7) :
    mode === 'interrupted' ? Effect.interrupt :
    mode === 'defect' ? Effect.die('DIAGNOSTIC') :
    Effect.fail(failure)
  const plan = Effect.ensuring(command, Effect.sync(() => writeSync(2, 'CLEANUP\n')))
  NodeRuntime.runMain(plan, {
    disableErrorReporting: logging === 'off',
    teardown: teardown === 'custom' ? (exit, finish) => {
      writeSync(2, 'TEARDOWN\n')
      Runtime.defaultTeardown(exit, code => finish(code === 0 ? 19 : 0))
    } : undefined
  })
} else {
  assert(executable, 'Pass the native runner path')
  const dir = mkdtempSync(join(tmpdir(), 'run-main-'))
  const log = join(dir, 'output')
  // Share one file descriptor so stdout and stderr retain their write order.
  function run(command, args, native) {
    const fd = openSync(log, 'w')
    let child
    try {
      child = spawnSync(command, args, { stdio: ['ignore', fd, fd], timeout: 10_000 })
    } finally {
      closeSync(fd)
    }
    if (child.error) throw child.error
    const output = readFileSync(log, 'utf8')
    assert.equal(child.signal, null, output)
    const events = output.match(/CLEANUP|DIAGNOSTIC|TEARDOWN|RETURN/g) ?? []
    if (native) assert.equal(events.pop(), 'RETURN', output)
    assert.equal(events[0], 'CLEANUP', output)
    return { code: child.status, events }
  }
  let count = 0
  try {
    for (const name of ['success', 'plain', 'usage', 'help', 'silent', 'defect', 'interrupted']) {
      for (const logMode of ['on', 'off']) {
        for (const style of ['default', 'custom']) {
          const args = [name, logMode, style]
          const expected = run(process.execPath, [import.meta.filename, '--reference', ...args], false)
          const actual = run(executable, args, true)
          assert.deepEqual(actual, expected, JSON.stringify({ args, expected, actual }))
          count++
        }
      }
    }
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
  console.log('Matched', count, 'command exits and event traces')
}
