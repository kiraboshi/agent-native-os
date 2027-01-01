import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

import * as plugin from '../index.js'

const TINY_JPEG = Buffer.from([0xff, 0xd8, 0xff, 0xd9]).toString('base64')

function fakeBroker(overrides = {}) {
  const calls = []
  const sessions = overrides.sessions ?? [
    { id: 'session-200', display: 200, status: 'running', label: 'desk' },
    { id: 'session-201', display: 201, status: 'stopped', label: '' },
  ]
  const frameResult = overrides.frameResult ?? { ok: true, exit: 0, stdout: TINY_JPEG, stderr: '' }
  const call = async (request) => {
    calls.push(request)
    if (request.op === 'session.list') return { ok: true, sessions }
    if (request.op === 'session.exec') return { ok: true, result: frameResult }
    return { ok: false, error: 'unknown operation' }
  }
  return { call, calls }
}

test('list returns session rows with display and status', async () => {
  const broker = fakeBroker()
  const handlers = plugin.createHandlers({ call: broker.call, readToken: () => 'tok' })
  const value = await handlers.list()
  assert.equal(value.ok, true)
  assert.deepEqual(value.sessions.map((row) => [row.id, row.display, row.status]), [
    ['session-200', 200, 'running'],
    ['session-201', 201, 'stopped'],
  ])
  assert.equal(broker.calls[0].op, 'session.list')
  assert.equal(broker.calls[0].token, 'tok')
})

test('frame captures one MJPEG frame through session.exec', async () => {
  const broker = fakeBroker()
  const handlers = plugin.createHandlers({ call: broker.call, readToken: () => 'tok' })
  const bytes = await handlers.frame({ session: 'session-200', width: 640, height: 400, quality: 8 })
  assert.equal(bytes[0], 0xff)
  assert.equal(bytes[1], 0xd8)
  const exec = broker.calls.find((request) => request.op === 'session.exec')
  assert.equal(exec.session, 'session-200')
  assert.equal(exec.token, 'tok')
  assert.ok(exec.cmd[0] === '/bin/sh' && exec.cmd[1] === '-c')
  const script = exec.cmd[2]
  assert.match(script, /ffmpeg/)
  assert.match(script, /x11grab/)
  assert.match(script, /-video_size' '640x400'/)
  assert.match(script, /-i' ':200'/)
  assert.match(script, /-q:v' '8'/)
  assert.match(script, /base64 -w0/)
})

test('frame rejects unknown and non-running sessions before exec', async () => {
  const broker = fakeBroker()
  const handlers = plugin.createHandlers({ call: broker.call, readToken: () => 'tok' })
  await assert.rejects(() => handlers.frame({ session: 'session-999' }), /unknown session/)
  await assert.rejects(() => handlers.frame({ session: 'session-201' }), /not running/)
  assert.equal(broker.calls.filter((request) => request.op === 'session.exec').length, 0)
})

test('frame rejects invalid session ids and non-JPEG output', async () => {
  const broker = fakeBroker({ frameResult: { ok: true, exit: 0, stdout: Buffer.from('not a jpeg').toString('base64'), stderr: '' } })
  const handlers = plugin.createHandlers({ call: broker.call, readToken: () => 'tok' })
  await assert.rejects(() => handlers.frame({ session: '../etc' }), /session must be/)
  await assert.rejects(() => handlers.frame({ session: 'session-200' }), /JPEG/)
})

test('apply registers both fetch routes and disposes them', async () => {
  const registered = []
  const ctx = {
    connection: { fetch: { register: (route) => { registered.push(route); return async () => {} } } },
    effect: (fn) => { fn() },
  }
  plugin.apply(ctx, {})
  assert.deepEqual(registered.map((route) => route.path), [
    '/api/session-x11/list',
    '/api/session-x11/frame',
  ])
  assert.ok(registered.every((route) => route.methods.includes('POST')))
  assert.ok(registered.every((route) => route.requestBody === 'buffered'))
})

test('route handlers return JSON envelopes and JPEG responses', async () => {
  const broker = fakeBroker()
  const handlers = plugin.createHandlers({ call: broker.call, readToken: () => 'tok' })
  const routes = plugin.buildRoutes(handlers)
  const listRes = await routes[0].fetch(new Request('http://localhost/api/session-x11/list', { method: 'POST', body: '{}' }))
  assert.equal(listRes.status, 200)
  assert.equal((await listRes.json()).sessions.length, 2)
  const frameRes = await routes[1].fetch(new Request('http://localhost/api/session-x11/frame', {
    method: 'POST', body: JSON.stringify({ session: 'session-200' }),
  }))
  assert.equal(frameRes.status, 200)
  assert.equal(frameRes.headers.get('content-type'), 'image/jpeg')
  assert.equal(Buffer.from(await frameRes.arrayBuffer())[0], 0xff)
})

test('package manifest exports host, client, locale and icon', () => {
  const dir = path.dirname(new URL(import.meta.url).pathname)
  const manifest = JSON.parse(fs.readFileSync(path.join(dir, '..', 'package.json'), 'utf8'))
  assert.equal(manifest.name, '@local/dsh-session-x11-live')
  assert.equal(manifest.exports['.'], './index.js')
  assert.equal(manifest.exports['./client'], './client.js')
  assert.equal(manifest.dsh.bundle.patch, './cordis.patch.yml')
  assert.equal(manifest.dsh.client.platform, 'web')
  for (const file of ['index.js', 'client.js', 'cordis.patch.yml', 'locale/en.json', 'locale/zh.json', 'docs/DETAIL.md', 'icon.svg']) {
    assert.ok(fs.existsSync(path.join(dir, '..', file)), `${file} exists`)
  }
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'session-x11-live-'))
  try {
    const text = fs.readFileSync(path.join(dir, '..', 'client.js'), 'utf8')
    assert.match(text, /__ModuleLoader__\.load/)
    assert.ok(text.length > 100)
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true })
  }
})
