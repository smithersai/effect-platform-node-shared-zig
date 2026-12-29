import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import * as NodePath from '@effect/platform-node-shared/NodePath'
import { Effect, Path } from 'effect'

const cases = []
const expected = []
for (const windows of [false, true]) {
  const layer = windows ? NodePath.layerWin32 : NodePath.layerPosix
  const service = await Effect.runPromise(Effect.provide(Path.Path, layer))
  const root = windows ? 'd:\\' : '/'
  async function compare(input, plan) {
    const result = await Effect.runPromise(Effect.match(plan, {
      onSuccess: value => ({ value: typeof value === 'string' ? value : value.href }),
      onFailure: error => {
        assert.equal(error._tag, 'BadArgument')
        assert.equal(error.module, 'Path')
        return { method: error.method, reason: 'bad_argument' }
      },
    }))
    cases.push({ windows, input })
    expected.push(result)
    return result.value
  }
  for (const dir of ['src', 'data #1', '🧪', 'e\u0301', 'é']) {
    for (const leaf of ['main.js', 'x+y', 'with spaces', '%2f', '#', '?', '汉字']) {
      const path = root + dir + service.sep + leaf
      const href = await compare({ toFileUrl: path }, service.toFileUrl(path))
      assert.equal(await compare({ fromFileUrl: href }, service.fromFileUrl(new URL(href))), path)
      for (const reference of ['..', './index.js', '../wiki/', '../README.md#one']) {
        const input = { resolve: { base: href, reference } }
        await compare(input, service.fromFileUrl(new URL(reference, href)))
      }
    }
  }
  for (const href of [
    'file:///C:/a%2Fb', 'file:///C:/a%5Cb', 'file:///C:/%FF', 'file:///C:/%xy',
    'file:///C:/%00', 'file:///C:/%252f', 'https://example.org/', 'file:///tmp/file',
  ]) {
    await compare({ fromFileUrl: href }, service.fromFileUrl(new URL(href)))
  }
}

const child = spawnSync(process.argv[2], [], { input: JSON.stringify(cases), encoding: 'utf8' })
assert.ifError(child.error)
assert.equal(child.status, 0, child.stderr)
const actual = JSON.parse(child.stdout)
assert.equal(actual.length, expected.length)
for (const [i, item] of actual.entries())
  assert.deepEqual(item, expected[i], JSON.stringify(cases[i]))
console.log('Matched ' + actual.length + ' file URL service calls')
