import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import { DatabaseSync } from 'node:sqlite'

import * as plugin from '../index.js'
import { createRouteHandler } from '../src/host/routes.js'

const LIB_TOKEN = 'route-lib-token-CCCCCCCCCCCC'
const MEM_TOKEN = 'route-mem-token-DDDDDDDDDDDD'

const EXPECTED_OPS = [
  'overview', 'search', 'pages', 'read', 'orient',
  'unresolved', 'status', 'sync', 'wake', 'kbCatalog',
]

function makeTempDir(t, prefix = 'kbx-routes-') {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), prefix))
  t.after(() => {
    fs.rmSync(dir, { recursive: true, force: true })
  })
  return dir
}

async function startFakeServer(t, handler) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'kbx-rsock-'))
  const socketPath = path.join(dir, 'k.sock')
  const requests = []
  const server = http.createServer(async (req, res) => {
    const chunks = []
    req.on('data', c => chunks.push(c))
    req.on('end', async () => {
      let body = null
      const raw = Buffer.concat(chunks).toString('utf8')
      if (raw !== '') {
        try { body = JSON.parse(raw) } catch { body = raw }
      }
      const url = new URL(req.url || '/', 'http://localhost')
      const rec = {
        method: req.method,
        pathname: url.pathname,
        searchParams: url.searchParams,
        body,
        authorization: req.headers.authorization || null,
        res,
      }
      requests.push(rec)
      const out = await handler(rec)
      if (!out || res.writableEnded || res.destroyed) return
      const status = out.status ?? 200
      const payload = JSON.stringify(out.body ?? {})
      res.writeHead(status, { 'content-type': 'application/json', 'content-length': Buffer.byteLength(payload) })
      res.end(payload)
    })
  })
  await new Promise((resolve, reject) => {
    server.once('error', reject)
    server.listen(socketPath, () => {
      server.off('error', reject)
      resolve()
    })
  })
  t.after(async () => {
    server.closeAllConnections?.()
    await new Promise(r => server.close(r))
    fs.rmSync(dir, { recursive: true, force: true })
  })
  return { serviceUrl: `unix:${socketPath}`, socketPath, requests }
}

function makeFakePluginCtx(tokens = { DSH_KNOWLEDGE_TOKEN: LIB_TOKEN, DSH_KNOWLEDGE_MEMORY_TOKEN: MEM_TOKEN }) {
  const routes = new Map()
  const allRegistrations = []
  const effectDisposers = []
  const state = { unregisterCount: 0, effectCount: 0 }

  const ctx = {
    routes,
    allRegistrations,
    effectDisposers,
    state,
    get(name) {
      if (name === 'credentials') {
        return {
          async resolve(envName) {
            return tokens[envName] ? { value: tokens[envName] } : undefined
          },
        }
      }
      return undefined
    },
    connection: {
      fetch: {
        register(spec) {
          assert.equal(typeof spec.path, 'string')
          routes.set(spec.path, spec)
          allRegistrations.push(spec)
          let active = true
          return async () => {
            if (!active) return
            active = false
            state.unregisterCount++
            routes.delete(spec.path)
          }
        },
      },
    },
    effect(fn) {
      state.effectCount++
      const disposer = fn()
      effectDisposers.push(disposer)
      return async () => {
        if (typeof disposer === 'function') await disposer()
      }
    },
  }
  return ctx
}

async function runDisposers(ctx) {
  for (const d of ctx.effectDisposers) {
    if (typeof d === 'function') await d()
  }
}

async function callFetchRoute(ctx, op, body, init = {}) {
  const route = ctx.routes.get(`/api/knowledge-explorer/${op}`)
  assert.ok(route, `route registered for ${op}`)
  const headers = { 'content-type': 'application/json', ...(init.headers || {}) }
  const payload = body === undefined ? '' : (typeof body === 'string' ? body : JSON.stringify(body))
  const req = new Request(`http://localhost/api/knowledge-explorer/${op}`, {
    method: 'POST',
    headers,
    body: payload,
    signal: init.signal,
  })
  const res = await route.fetch(req)
  const json = await res.json()
  return { status: res.status, cacheControl: res.headers.get('cache-control'), json }
}

function makeTinyKb(dir) {
  const kbDir = path.join(dir, 'kb')
  fs.mkdirSync(kbDir, { recursive: true })
  const filePath = path.join(kbDir, 'hello.md')
  const raw = '---\ntitle: Hello\ntags: [world]\n---\n\n# Hello World\n\nHello knowledge broker body.\n'
  fs.writeFileSync(filePath, raw, 'utf8')
  const db = new DatabaseSync(path.join(kbDir, 'index.sqlite'))
  try {
    db.exec(`
      CREATE TABLE docs (id TEXT PRIMARY KEY, path TEXT NOT NULL, title TEXT NOT NULL, kind TEXT NOT NULL, tags TEXT NOT NULL DEFAULT '', aliases TEXT NOT NULL DEFAULT '', source TEXT, mtime REAL, sha256 TEXT);
      CREATE VIRTUAL TABLE docs_fts USING fts5(id UNINDEXED, title, tags, body, tokenize='porter unicode61');
      CREATE TABLE links (src TEXT NOT NULL, dst TEXT NOT NULL, label TEXT, kind TEXT, PRIMARY KEY (src, dst, label, kind));
      CREATE TABLE clusters (method TEXT NOT NULL, cluster_id TEXT NOT NULL, label TEXT, doc_id TEXT NOT NULL, PRIMARY KEY (method, cluster_id, doc_id));
      CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
    `)
    db.prepare('INSERT INTO docs (id, path, title, kind, tags, aliases, mtime) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .run('hello', filePath, 'Hello', 'note', 'world', 'hi', 1)
    db.prepare('INSERT INTO docs_fts (id, title, tags, body) VALUES (?, ?, ?, ?)')
      .run('hello', 'Hello', 'world', 'Hello World\n\nHello knowledge broker body.')
    db.prepare('INSERT INTO meta (key, value) VALUES (?, ?)').run('indexed_at', '2027-01-02T00:00:00+1100')
  } finally {
    db.close()
  }
  return kbDir
}

// ---------------------------------------------------------------------------
// Exports & activation guards

test('index.js exports named apply and inject=[connection], no default or Config export', () => {
  assert.equal(typeof plugin.apply, 'function')
  assert.deepEqual(plugin.inject, ['connection'])
  assert.equal('default' in plugin, false)
  assert.equal('Config' in plugin, false)
})

test('apply throws clear errors when connection.fetch.register or effect is missing', () => {
  assert.throws(() => plugin.apply({}, {}), /connection\.fetch\.register/)
  assert.throws(() => plugin.apply({ connection: { fetch: {} } }, {}), /connection\.fetch\.register/)
  assert.throws(() => plugin.apply({ connection: { fetch: { register() {} } } }, {}), /ctx\.effect/)
})

// ---------------------------------------------------------------------------
// Route registration shape & disposal

test('all 10 routes registered with exact POST buffered contract and dispose cleanly', (t) => {
  const ctx = makeFakePluginCtx()
  plugin.apply(ctx, { serviceUrl: 'http://127.0.0.1:1' })
  assert.equal(ctx.state.effectCount, 1)
  assert.equal(ctx.allRegistrations.length, 10)
  assert.equal(ctx.routes.size, 10)

  const seenPaths = new Set()
  for (const spec of ctx.allRegistrations) {
    assert.ok(spec.path.startsWith('/api/'))
    assert.match(spec.path, /^\/api\/[A-Za-z0-9_$.-]+(\/[A-Za-z0-9_$.-]+)*$/)
    assert.deepEqual(spec.methods, ['POST'])
    assert.equal(spec.requestBody, 'buffered')
    assert.equal(typeof spec.fetch, 'function')
    seenPaths.add(spec.path)
  }
  for (const op of EXPECTED_OPS) {
    assert.ok(seenPaths.has(`/api/knowledge-explorer/${op}`), `missing route op ${op}`)
  }

  t.after(() => runDisposers(ctx))
  // Disposing plugin effect unregisters every route
  return (async () => {
    await runDisposers(ctx)
    assert.equal(ctx.state.unregisterCount, 10)
    assert.equal(ctx.routes.size, 0)
    // Idempotent second dispose
    await runDisposers(ctx)
    assert.equal(ctx.state.unregisterCount, 10)
  })()
})

// ---------------------------------------------------------------------------
// Protocol tests: 400, 413, domain HTTP 200 envelopes, no token leaks, no throws

test('protocol validation: invalid JSON / non-object -> 400, >2 MiB -> 413, no-store headers', async (t) => {
  const ctx = makeFakePluginCtx()
  plugin.apply(ctx, { serviceUrl: 'http://127.0.0.1:1' })
  t.after(() => runDisposers(ctx))

  const badBodies = ['{not valid json', '', '{"a":', 'null', '[1,2,3]', '"string"', '123', 'true']
  for (const b of badBodies) {
    const r = await callFetchRoute(ctx, 'overview', b)
    assert.equal(r.status, 400, `HTTP 400 for body ${JSON.stringify(b)}`)
    assert.equal(r.cacheControl, 'no-store')
    assert.deepEqual(r.json, { ok: false, error: { code: 'bad_request', message: 'body must be JSON object' } })
  }

  // Oversized body (> 2 MiB actual JSON payload)
  const bigStr = 'x'.repeat(2 * 1024 * 1024 + 256)
  const big = await callFetchRoute(ctx, 'search', { query: bigStr })
  assert.equal(big.status, 413)
  assert.equal(big.json.ok, false)
  assert.equal(big.cacheControl, 'no-store')

  // Oversized Content-Length header fast path
  const clBig = await callFetchRoute(ctx, 'search', { query: 'ok' }, { headers: { 'content-length': String(3 * 1024 * 1024) } })
  assert.equal(clBig.status, 413)
  assert.equal(clBig.json.ok, false)
})

test('domain results (errors, not found, denied, conflict) return HTTP 200 ok:false and never throw', async (t) => {
  const server = await startFakeServer(t, (req) => {
    if (req.pathname === '/kb/v1/memory/wake') {
      return { status: 403, body: { error: { code: 'memory_not_permitted', message: 'memory forbidden' } } }
    }
    if (req.pathname.endsWith('/sync')) {
      return { status: 409, body: { error: { code: 'sync_in_progress', message: 'already syncing' } } }
    }
    if (req.pathname.endsWith('/search')) {
      return { status: 404, body: { error: { code: 'base_not_found', message: 'missing base xyz' } } }
    }
    return { status: 404, body: { error: { code: 'not_found', message: 'page does not exist' } } }
  })
  const dir = makeTempDir(t)
  const kbDir = makeTinyKb(dir)
  const ctx = makeFakePluginCtx()
  plugin.apply(ctx, { serviceUrl: server.serviceUrl, sharedKbDir: kbDir })
  t.after(() => runDisposers(ctx))

  // Empty query -> ok:false bad_query over HTTP 200
  const emptyQ = await callFetchRoute(ctx, 'search', { query: '   ' })
  assert.equal(emptyQ.status, 200)
  assert.equal(emptyQ.cacheControl, 'no-store')
  assert.equal(emptyQ.json.ok, false)
  assert.equal(emptyQ.json.error.code, 'bad_query')

  // Missing base scope search -> ok:true with per-group error (resilient UX)
  const baseSearchErr = await callFetchRoute(ctx, 'search', { query: 'alpha', scope: 'base', kbName: 'missing' })
  assert.equal(baseSearchErr.status, 200)
  assert.equal(baseSearchErr.json.ok, true)
  assert.equal(baseSearchErr.json.value.groups[0].error.code, 'base_not_found')

  // Page read not found from service -> HTTP 200 ok:false with service code & status
  const nfPage = await callFetchRoute(ctx, 'read', { ref: 'missing:page.md' })
  assert.equal(nfPage.status, 200)
  assert.equal(nfPage.json.ok, false)
  assert.equal(nfPage.json.error.code, 'not_found')
  assert.equal(nfPage.json.error.status, 404)
  assert.equal(typeof nfPage.json.error.message, 'string')

  // Path traversal read via route -> ok:false not_found, never reads /etc/passwd
  const trav = await callFetchRoute(ctx, 'read', { source: 'kb', id: '../../../../etc/passwd' })
  assert.equal(trav.status, 200)
  assert.equal(trav.json.ok, false)
  assert.equal(trav.json.error.code, 'not_found')
  assert.ok(!JSON.stringify(trav.json).includes('root:x:0'))

  // Unknown kb id by normal name -> not_found
  const kbNf = await callFetchRoute(ctx, 'read', { source: 'kb', id: 'definitely-missing-doc' })
  assert.equal(kbNf.status, 200)
  assert.equal(kbNf.json.ok, false)
  assert.equal(kbNf.json.error.code, 'not_found')

  // wake HTTP failure -> HTTP 200 ok:false with service code/message, tokens absent
  const w = await callFetchRoute(ctx, 'wake', {})
  assert.equal(w.status, 200)
  assert.equal(w.json.ok, false)
  assert.equal(w.json.error.code, 'memory_not_permitted')
  assert.ok(!JSON.stringify(w.json).includes(LIB_TOKEN))
  assert.ok(!JSON.stringify(w.json).includes(MEM_TOKEN))

  // sync 409 -> ok:false
  const sy = await callFetchRoute(ctx, 'sync', { kbName: 'foo', force: true })
  assert.equal(sy.status, 200)
  assert.equal(sy.json.ok, false)
  assert.equal(sy.json.error.code, 'sync_in_progress')

  // Unreachable socket -> HTTP 200 ok:false for read, never throws
  const deadCtx = makeFakePluginCtx()
  plugin.apply(deadCtx, { serviceUrl: `unix:${path.join(dir, 'nonexistent.sock')}`, sharedKbDir: kbDir })
  t.after(() => runDisposers(deadCtx))
  const unreachable = await callFetchRoute(deadCtx, 'read', { ref: 'foo:bar.md' })
  assert.equal(unreachable.status, 200)
  assert.equal(unreachable.json.ok, false)
  assert.equal(typeof unreachable.json.error.code, 'string')
  assert.equal(typeof unreachable.json.error.message, 'string')

  // overview still ok:true when unreachable
  const deadOv = await callFetchRoute(deadCtx, 'overview', {})
  assert.equal(deadOv.status, 200)
  assert.equal(deadOv.json.ok, true)
  assert.equal(deadOv.json.value.service.reachable, false)
  assert.equal(deadOv.json.value.sharedKb.available, true)

  // createRouteHandler with a throwing function never rejects fetch
  const custom = createRouteHandler(async () => { throw new Error('kaboom') })
  const customRes = await custom(new Request('http://localhost/api/x', { method: 'POST', body: '{}' }))
  assert.equal(customRes.status, 200)
  const customJson = await customRes.json()
  assert.deepEqual(customJson, { ok: false, error: { code: 'internal', message: 'kaboom' } })
})

// ---------------------------------------------------------------------------
// End-to-end routes + abort propagation

test('end-to-end routes: overview/search/read/kbCatalog and request.signal aborts upstream', async (t) => {
  let slowStarted = false
  const server = await startFakeServer(t, async (rec) => {
    if (rec.pathname === '/kb/v1/bases') {
      return { status: 200, body: { bases: [{ name: 'lib1', class: 'knowledge', boundaryType: 'shared', stats: { pageCount: 3, wordCount: 100 } }] } }
    }
    if (rec.pathname === '/kb/v1/status') {
      return { status: 200, body: { database: { state: 'ready' } } }
    }
    if (rec.pathname === '/kb/v1/projects') {
      return { status: 200, body: { projects: [] } }
    }
    if (rec.pathname === '/kb/v1/search') {
      const bt = rec.searchParams.get('boundaryType')
      return {
        status: 200,
        body: {
          groups: [{
            knowledgeBase: { name: bt === 'personal' ? 'sessions' : 'lib1' },
            results: [{
              class: bt === 'personal' ? 'memory' : 'knowledge',
              ref: bt === 'personal' ? 'agentos://memory/sessions/threads/t/turn-1' : 'agentos://knowledge/lib1/pages/a.md',
              path: bt === 'personal' ? 'threads/t/turn-1' : 'a.md',
              title: 'hit',
              score: -1,
              matches: ['hello'],
            }],
          }],
        },
      }
    }
    if (rec.pathname === '/kb/v1/refs/resolve') {
      return {
        status: 200,
        body: {
          class: 'knowledge', base: 'lib1', path: 'a.md', ref: 'agentos://knowledge/lib1/pages/a.md',
          contentRef: 'agentos://knowledge/lib1/pages/a.md~sha256:zz', title: 'A', content: '# A\n\nbody',
          headings: [{ level: 1, text: 'A', anchor: 'a' }],
        },
      }
    }
    if (rec.pathname === '/kb/v1/refs/hypertext') {
      return { status: 200, body: { links: [], backlinks: [] } }
    }
    if (rec.pathname === '/kb/v1/bases/slow/pages') {
      slowStarted = true
      // Never respond; rely on client abort destroying upstream socket
      return null
    }
    return { status: 200, body: {} }
  })

  const dir = makeTempDir(t)
  const kbDir = makeTinyKb(dir)
  const ctx = makeFakePluginCtx()
  plugin.apply(ctx, { serviceUrl: server.serviceUrl, sharedKbDir: kbDir })
  t.after(() => runDisposers(ctx))

  const ov = await callFetchRoute(ctx, 'overview', {})
  assert.equal(ov.status, 200)
  assert.equal(ov.json.ok, true)
  assert.equal(ov.json.value.service.reachable, true)
  assert.equal(ov.json.value.bases.length, 1)
  assert.equal(ov.json.value.sharedKb.available, true)
  assert.equal(ov.json.value.sharedKb.docCount, 1)

  const sr = await callFetchRoute(ctx, 'search', { source: 'all', query: 'hello', includeMemory: true })
  assert.equal(sr.json.ok, true)
  const kinds = new Set(sr.json.value.groups.map(g => g.kind))
  assert.ok(kinds.has('library'))
  assert.ok(kinds.has('memory'))
  assert.ok(kinds.has('kb'))

  const rd = await callFetchRoute(ctx, 'read', { ref: 'lib1:a.md' })
  assert.equal(rd.json.ok, true)
  assert.equal(rd.json.value.kind, 'page')
  assert.equal(rd.json.value.title, 'A')

  const cat = await callFetchRoute(ctx, 'kbCatalog', {})
  assert.equal(cat.json.ok, true)
  assert.equal(cat.json.value.available, true)
  assert.equal(cat.json.value.docs.length, 1)

  // Abort propagation: request.signal passed to http.request aborts in-flight upstream call
  const ac = new AbortController()
  const route = ctx.routes.get('/api/knowledge-explorer/pages')
  const req = new Request('http://localhost/api/knowledge-explorer/pages', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ kbName: 'slow' }),
    signal: ac.signal,
  })
  const fetchPromise = route.fetch(req)
  // Wait until fake server received upstream request
  const deadline = Date.now() + 2000
  while (!slowStarted && Date.now() < deadline) {
    await new Promise(r => setTimeout(r, 20))
  }
  assert.equal(slowStarted, true, 'upstream slow request started')
  const startAbort = Date.now()
  ac.abort()
  const abortedRes = await fetchPromise
  const elapsed = Date.now() - startAbort
  assert.ok(elapsed < 2000, `abort completed promptly (${elapsed}ms)`)
  assert.ok(abortedRes instanceof Response)
  // Ensure no lingering upstream response later
  for (const rec of server.requests) {
    if (rec.pathname === '/kb/v1/bases/slow/pages' && !rec.res.writableEnded) {
      try { rec.res.destroy() } catch { /* ignore */ }
    }
  }
})
