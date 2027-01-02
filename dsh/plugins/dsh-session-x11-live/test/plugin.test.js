import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

import * as plugin from '../index.js'

const TINY_JPEG = Buffer.from([0xff, 0xd8, 0xff, 0xd9]).toString('base64')
const TWO_FRAMES = Buffer.concat([
  Buffer.from([0xff, 0xd8, 0xff, 0xd9]),
  Buffer.from([0xff, 0xd8, 0xff, 0xd9]),
]).toString('base64')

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

test('splitMjpeg splits concatenated JPEG frames', () => {
  const bytes = Buffer.from([0xff, 0xd8, 0x01, 0x02, 0xff, 0xd9, 0xff, 0xd8, 0x03, 0xff, 0xd9])
  const frames = plugin.splitMjpeg(bytes)
  assert.equal(frames.length, 2)
  assert.deepEqual([...frames[0]], [0xff, 0xd8, 0x01, 0x02, 0xff, 0xd9])
  assert.deepEqual([...frames[1]], [0xff, 0xd8, 0x03, 0xff, 0xd9])
})

test('stream captures a short MJPEG burst and returns multipart frames', async () => {
  const broker = fakeBroker({ frameResult: { ok: true, exit: 0, stdout: TWO_FRAMES, stderr: '' } })
  const handlers = plugin.createHandlers({ call: broker.call, readToken: () => 'tok' })
  const res = await handlers.stream({ session: 'session-200', width: 640, height: 400, quality: 8, fps: 10, duration: 0.6 })
  assert.equal(res.status, 200)
  assert.equal(res.headers.get('content-type'), 'multipart/x-mixed-replace; boundary=frame')
  const text = Buffer.from(await res.arrayBuffer()).toString('latin1')
  assert.equal((text.match(/--frame\r\n/g) || []).length, 2)
  const exec = broker.calls.find((request) => request.op === 'session.exec')
  assert.match(exec.cmd[2], /-framerate' '10'/)
  assert.match(exec.cmd[2], /-t' '0\.6'/)
  assert.match(exec.cmd[2], /-f' 'mjpeg'/)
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

test('apply registers all fetch routes and disposes them', async () => {
  const registered = []
  const ctx = {
    connection: { fetch: { register: (route) => { registered.push(route); return async () => {} } } },
    effect: (fn) => { fn() },
  }
  plugin.apply(ctx, {})
  assert.deepEqual(registered.map((route) => route.path), [
    '/api/session-x11/list',
    '/api/session-x11/frame',
    '/api/session-x11/stream',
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
  const streamRes = await routes[2].fetch(new Request('http://localhost/api/session-x11/stream', {
    method: 'POST', body: JSON.stringify({ session: 'session-200', duration: 0.2 }),
  }))
  assert.equal(streamRes.status, 200)
  assert.equal(streamRes.headers.get('content-type'), 'multipart/x-mixed-replace; boundary=frame')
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

test('client multipart parser preserves binary JPEG bytes', () => {
  const dir = path.dirname(new URL(import.meta.url).pathname)
  const src = fs.readFileSync(path.join(dir, '..', 'client.js'), 'utf8')
  let registration
  globalThis.window = { __ModuleLoader__: { load(value) { registration = value } } }
  try {
    new Function('window', src)(globalThis.window)
    const React = {
      createElement: () => ({}),
      useEffect: () => {},
      useRef: () => ({}),
      useState: (value) => [value, () => {}],
    }
    const exported = registration.factory(() => React)
    const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0xff, 0xd9])
    const head = new TextEncoder().encode(`--frame\r\ncontent-type: image/jpeg\r\ncontent-length: ${jpeg.length}\r\n\r\n`)
    const tail = new TextEncoder().encode('\r\n')
    const multipart = new Uint8Array(head.length + jpeg.length + tail.length)
    multipart.set(head, 0)
    multipart.set(jpeg, head.length)
    multipart.set(tail, head.length + jpeg.length)
    const parsed = exported.__test.takeMultipartFrames(multipart)
    assert.equal(parsed.frames.length, 1)
    assert.deepEqual([...parsed.frames[0]], [...jpeg])
    assert.equal(parsed.rest.length, 0)
  } finally {
    delete globalThis.window
  }
})
