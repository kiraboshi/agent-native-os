// Unit tests for the cell tool without DSH or a real agentctl: a fake
// agentctl executable records the argv it was called with and prints JSON.
import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { apply } from '../index.js'

function harness() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'celltool-'))
  const bin = path.join(dir, 'agentctl')
  fs.writeFileSync(bin, '#!/bin/sh\nprintf \'{"ok":true,"argv":["%s"]}\\n\' "$*"\n', { mode: 0o755 })
  const tools = {}
  const ctx = {
    tools: { register: (t) => { tools[t.name] = t } },
    inject: (_names, fn) => fn({ skills: { register: () => {} } }),
  }
  apply(ctx, { agentctl: bin })
  return { dir, tool: tools.cell }
}

test('registers the cell tool', () => {
  const { tool } = harness()
  assert.ok(tool)
  assert.equal(tool.name, 'cell')
})

test('list calls agentctl cell list', async () => {
  const { tool } = harness()
  const out = JSON.parse(await tool.execute({ action: 'list' }, {}))
  assert.equal(out.ok, true)
  assert.match(out.argv[0], /cell list/)
})

test('prompt passes text, session and mode', async () => {
  const { tool } = harness()
  const out = JSON.parse(await tool.execute(
    { action: 'prompt', cell_id: 'c-1', text: 'hi', mode: 'steer' }, {}))
  assert.match(out.argv[0], /cell dsh prompt c-1 --text hi --mode steer/)
})

test('exec passes argv after --', async () => {
  const { tool } = harness()
  const out = JSON.parse(await tool.execute(
    { action: 'exec', cell_id: 'c-1', command: ['uname', '-a'] }, {}))
  assert.match(out.argv[0], /cell exec c-1 -- uname -a/)
})

test('destroy requires confirm equal to cell id', async () => {
  const { tool } = harness()
  await assert.rejects(() => tool.execute({ action: 'destroy', cell_id: 'c-1' }, {}),
    /confirm/)
  await assert.rejects(() => tool.execute({ action: 'destroy', cell_id: 'c-1', confirm: 'x' }, {}),
    /confirm/)
})

test('actions needing cell_id reject without it', async () => {
  const { tool } = harness()
  await assert.rejects(() => tool.execute({ action: 'status' }, {}), /cell_id/)
})

test('missing agentctl returns a JSON error, not a throw', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'celltool-'))
  const tools = {}
  apply({ tools: { register: (t) => { tools[t.name] = t } }, inject: (_n, f) => f({ skills: { register: () => {} } }) },
    { agentctl: path.join(dir, 'missing') })
  const out = JSON.parse(await tools.cell.execute({ action: 'list' }, {}))
  assert.equal(out.ok, false)
  assert.equal(out.error.code, 'exec_failed')
})
