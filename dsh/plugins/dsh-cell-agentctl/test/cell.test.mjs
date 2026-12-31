// Unit tests for the cell tool without DSH: a fake API worker records the
// request it received and answers with JSON.
import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { apply } from '../index.js'

function harnessBinary() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'celltool-bin-'))
  const bin = path.join(dir, 'fake-agentctl')
  fs.writeFileSync(bin, `#!/bin/sh
if [ "$1" != "api-worker" ]; then echo bad-argv >&2; exit 2; fi
while IFS= read -r line; do
  printf '%s\\n' "$line" | sed 's/.*"id":\\([0-9]*\\).*/{"id":\\1,"out":{"ok":true,"cells":[]}}/'
done
`, { mode: 0o755 })
  const tools = {}
  let dispose
  const ctx = {
    tools: { register: (t) => { tools[t.name] = t } },
    inject: (_names, fn) => fn({ skills: { register: () => {} } }),
    effect: (fn) => { const d = fn(); dispose = d },
  }
  apply(ctx, { binary: bin, root: '/tmp/root' })
  workers.push({ dispose })
  return { tool: tools.cell }
}

const workers = []
test.after(() => { for (const w of workers) { try { w.dispose() } catch {} } })

function harness() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'celltool-'))
  const worker = path.join(dir, 'worker.mjs')
  fs.writeFileSync(worker, `#!/usr/bin/env node
let buf = ''
process.stdin.setEncoding('utf8')
process.stdin.on('data', (c) => {
  buf += c
  let i
  while ((i = buf.indexOf('\\n')) >= 0) {
    const line = buf.slice(0, i); buf = buf.slice(i + 1)
    if (!line.trim()) continue
    const req = JSON.parse(line)
    process.stdout.write(JSON.stringify({ id: req.id, out: { ok: true, action: req.action, params: req.params, root: req.root } }) + '\\n')
  }
})
`, { mode: 0o755 })
  const tools = {}
  let dispose
  const ctx = {
    tools: { register: (t) => { tools[t.name] = t } },
    inject: (_names, fn) => fn({ skills: { register: () => {} } }),
    effect: (fn) => { const d = fn(); dispose = d },
  }
  apply(ctx, { python: process.execPath, apiScript: worker, root: '/tmp/root' })
  workers.push({ dispose })
  return { tool: tools.cell }
}

test('registers the cell tool', () => {
  const { tool } = harness()
  assert.ok(tool)
  assert.equal(tool.name, 'cell')
})

test('list calls the list action with the configured root', async () => {
  const { tool } = harness()
  const out = JSON.parse(await tool.execute({ action: 'list' }, {}))
  assert.equal(out.ok, true)
  assert.equal(out.action, 'list')
  assert.equal(out.root, '/tmp/root')
})

test('prompt passes text, session and mode', async () => {
  const { tool } = harness()
  const out = JSON.parse(await tool.execute(
    { action: 'prompt', cell_id: 'c-1', text: 'hi', mode: 'steer' }, {}))
  assert.equal(out.action, 'prompt')
  assert.equal(out.params.cell_id, 'c-1')
  assert.equal(out.params.text, 'hi')
  assert.equal(out.params.mode, 'steer')
})

test('exec passes the command argv', async () => {
  const { tool } = harness()
  const out = JSON.parse(await tool.execute(
    { action: 'exec', cell_id: 'c-1', command: ['uname', '-a'] }, {}))
  assert.equal(out.action, 'exec')
  assert.deepEqual(out.params.command, ['uname', '-a'])
})

test('destroy requires confirm equal to cell id', async () => {
  const { tool } = harness()
  await assert.rejects(() => tool.execute({ action: 'destroy', cell_id: 'c-1' }, {}), /confirm/)
  await assert.rejects(() => tool.execute({ action: 'destroy', cell_id: 'c-1', confirm: 'x' }, {}), /confirm/)
})

test('actions needing cell_id reject without it', async () => {
  const { tool } = harness()
  await assert.rejects(() => tool.execute({ action: 'status' }, {}), /cell_id/)
})

test('provision maps provision_action to flags', async () => {
  const { tool } = harness()
  const out = JSON.parse(await tool.execute(
    { action: 'provision', cell_id: 'c-1', provision_action: 'apply' }, {}))
  assert.equal(out.params.apply, true)
  assert.equal(out.params.check, false)
})

test('binary worker uses api-worker with --root and JSON-lines', async () => {
  const { tool } = harnessBinary()
  const out = JSON.parse(await tool.execute({ action: 'list' }, {}))
  assert.equal(out.ok, true)
  assert.deepEqual(out.cells, [])
})
