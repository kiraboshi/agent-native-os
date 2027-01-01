import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import { DatabaseSync } from 'node:sqlite'

import { createHandlers } from '../src/host/api.js'
import { splitFrontMatter } from '../src/shared/text.js'
import {
  buildFtsQueries,
  toFtsQuery,
} from '../src/host/sharedkb.js'
import {
  callService,
  normalizeConfig,
  parseServiceUrl,
  readToken,
  requestJson,
  resolveServiceUrl,
} from '../src/host/service.js'

const LIB_TOKEN = 'test-lib-token-AAAAAAAAAAAAAAAA'
const MEM_TOKEN = 'test-mem-token-BBBBBBBBBBBBBBBB'

function makeTempDir(t, prefix = 'kbx-test-') {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), prefix))
  t.after(() => {
    fs.rmSync(dir, { recursive: true, force: true })
  })
  return dir
}

async function startFakeServer(t, handler) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'kbx-sock-'))
  const socketPath = path.join(dir, 's.sock')
  const requests = []
  const server = http.createServer(async (req, res) => {
    const chunks = []
    req.on('data', c => chunks.push(c))
    req.on('end', async () => {
      const raw = Buffer.concat(chunks).toString('utf8')
      let body = null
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
        projectHeader: req.headers['x-agentos-project'] || null,
      }
      requests.push(rec)
      let out
      try {
        out = await handler(rec)
      } catch (err) {
        out = { status: 500, body: { error: { code: 'test_handler_error', message: err?.message || String(err) } } }
      }
      if (!out) out = { status: 404, body: { error: { code: 'not_found', message: 'unhandled fake route' } } }
      const status = out.status ?? 200
      const payload = typeof out.body === 'string' ? out.body : JSON.stringify(out.body ?? {})
      res.writeHead(status, {
        'content-type': 'application/json',
        'content-length': Buffer.byteLength(payload),
      })
      res.end(payload)
    })
  })

  await new Promise((resolve, reject) => {
    const onErr = (err) => reject(err)
    server.once('error', onErr)
    server.listen(socketPath, () => {
      server.off('error', onErr)
      resolve()
    })
  })

  t.after(async () => {
    server.closeAllConnections?.()
    await new Promise(resolve => server.close(() => resolve()))
    fs.rmSync(dir, { recursive: true, force: true })
  })

  return {
    socketPath,
    serviceUrl: `unix:${socketPath}`,
    requests,
  }
}

function makeCtx(tokens = { DSH_KNOWLEDGE_TOKEN: LIB_TOKEN, DSH_KNOWLEDGE_MEMORY_TOKEN: MEM_TOKEN }) {
  const resolveCalls = []
  return {
    resolveCalls,
    get(name) {
      if (name === 'credentials') {
        return {
          async resolve(envName) {
            resolveCalls.push(envName)
            return tokens[envName] ? { value: tokens[envName] } : undefined
          },
        }
      }
      return undefined
    },
  }
}

/** Build a tiny real-schema shared kb SQLite database + markdown files. */
function makeSharedKbFixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'kbx-shared-'))
  t.after(() => {
    fs.rmSync(dir, { recursive: true, force: true })
  })

  const notesDir = path.join(dir, 'notes')
  const subDir = path.join(dir, 'sub')
  const srcDir = path.join(dir, 'sources')
  fs.mkdirSync(notesDir, { recursive: true })
  fs.mkdirSync(subDir, { recursive: true })
  fs.mkdirSync(srcDir, { recursive: true })

  const noteRaw = [
    '---',
    'title: Alpha Note',
    'tags: [alpha, beta]',
    'custom: hello',
    '---',
    '',
    '# Alpha Heading',
    '',
    'Intro paragraph about zebra quokka markers.',
    '',
    '## Repeated Section',
    '',
    'First repeated block with phoenix rising.',
    '',
    '## Repeated Section',
    '',
    'Second repeated block. See [[other/doc]] and [[missing-note|Missing label]] and [[other/doc#target-heading]].',
    '',
    '```text',
    '[[not-a-real-link]]',
    '```',
    '',
  ].join('\n')
  const noteBody = splitFrontMatter(noteRaw).body

  const otherRaw = [
    '# Other Doc',
    '',
    'Other body mentions quokka once.',
    '',
    '## Target Heading',
    '',
    '### Target Heading',
    '',
  ].join('\n')

  const sourceRaw = [
    '# Source Doc',
    '',
    'This source explains quantum entanglement and quokka physics in detail.',
    '',
  ].join('\n')

  const pAlpha = path.join(notesDir, 'alpha.md')
  const pOther = path.join(subDir, 'other.md')
  const pSource = path.join(srcDir, 'beta-source.md')
  fs.writeFileSync(pAlpha, noteRaw, 'utf8')
  fs.writeFileSync(pOther, otherRaw, 'utf8')
  fs.writeFileSync(pSource, sourceRaw, 'utf8')

  const dbPath = path.join(dir, 'index.sqlite')
  const db = new DatabaseSync(dbPath)
  try {
    db.exec(`
      CREATE TABLE docs (
        id TEXT PRIMARY KEY, path TEXT NOT NULL, title TEXT NOT NULL, kind TEXT NOT NULL,
        tags TEXT NOT NULL DEFAULT '', aliases TEXT NOT NULL DEFAULT '', source TEXT,
        mtime REAL, sha256 TEXT
      );
      CREATE VIRTUAL TABLE docs_fts USING fts5(
        id UNINDEXED, title, tags, body, tokenize='porter unicode61'
      );
      CREATE TABLE links (
        src TEXT NOT NULL, dst TEXT NOT NULL, label TEXT, kind TEXT,
        PRIMARY KEY (src, dst, label, kind)
      );
      CREATE TABLE clusters (
        method TEXT NOT NULL, cluster_id TEXT NOT NULL, label TEXT,
        doc_id TEXT NOT NULL, PRIMARY KEY (method, cluster_id, doc_id)
      );
      CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
    `)

    const insertDoc = db.prepare('INSERT INTO docs (id, path, title, kind, tags, aliases, source, mtime, sha256) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)')
    const insertFts = db.prepare('INSERT INTO docs_fts (id, title, tags, body) VALUES (?, ?, ?, ?)')

    insertDoc.run('notes/alpha', pAlpha, 'Alpha Note', 'note', 'alpha,beta', 'first-alias,Alphabet Alias', null, 1000.5, 'sha-alpha')
    insertFts.run('notes/alpha', 'Alpha Note', 'alpha,beta', noteBody)

    insertDoc.run('sub/other', pOther, 'Other Doc', 'note', 'alpha', 'other/doc,other-alias', null, 2000.25, 'sha-other')
    insertFts.run('sub/other', 'Other Doc', 'alpha', otherRaw)

    insertDoc.run('sources/beta-source', pSource, 'Source Doc', 'source', 'beta,gamma', '', '/src/origin.md', 3000.75, 'sha-src')
    insertFts.run('sources/beta-source', 'Source Doc', 'beta,gamma', sourceRaw)

    const insertLink = db.prepare('INSERT INTO links (src, dst, label, kind) VALUES (?, ?, ?, ?)')
    insertLink.run('notes/alpha', 'sub/other', 'Other link', 'wikilink')
    insertLink.run('notes/alpha', 'missing-note', 'Missing label', 'wikilink')
    insertLink.run('sources/beta-source', 'notes/alpha', null, 'markdown')

    const insertCluster = db.prepare('INSERT INTO clusters (method, cluster_id, label, doc_id) VALUES (?, ?, ?, ?)')
    insertCluster.run('methodA', 'c1', 'Cluster One', 'notes/alpha')
    insertCluster.run('methodA', 'c1', 'Cluster One', 'sub/other')
    insertCluster.run('methodA', 'c2', 'Cluster Two', 'sources/beta-source')
    insertCluster.run('methodB', 'c1', 'Cluster B1', 'notes/alpha')

    db.prepare('INSERT INTO meta (key, value) VALUES (?, ?)').run('indexed_at', '2027-01-01T00:00:00+1100')
  } finally {
    db.close()
  }

  return {
    dir,
    noteRaw,
    pAlpha,
    docCount: 3,
    noteCount: 2,
  }
}

// ---------------------------------------------------------------------------
// 1. URL resolution & parsing

test('serviceUrl resolution priority and parseServiceUrl', (t) => {
  const tmp = makeTempDir(t)
  const customSock = path.join(tmp, 'custom.sock')
  fs.writeFileSync(customSock, '', 'utf8')
  const customUrl = `unix:${customSock}`

  // 1. env DSH_KNOWLEDGE_URL beats everything
  assert.equal(
    resolveServiceUrl({ serviceUrl: 'http://127.0.0.1:1234' }, { DSH_KNOWLEDGE_URL: 'http://127.0.0.1:5555' }),
    'http://127.0.0.1:5555',
  )
  assert.equal(resolveServiceUrl({ serviceUrl: customUrl }, { DSH_KNOWLEDGE_URL: '  unix:/tmp/env.sock  ' }), 'unix:/tmp/env.sock')

  // 2. config.serviceUrl http(s) accepted, unix accepted when socket file exists
  assert.equal(resolveServiceUrl({ serviceUrl: 'http://127.0.0.1:4321' }, {}), 'http://127.0.0.1:4321')
  assert.equal(resolveServiceUrl({ serviceUrl: customUrl }, {}), customUrl)

  // Nonexistent unix config skipped in step 2; deterministic fallback steps via fs.existsSync override
  const missingUrl = 'unix:/definitely/missing/kbx.sock'
  const homeSockPath = path.join(os.homedir(), '.local/share/agentkb/kb/run/knowledge.sock')
  const homeSockUrl = `unix:${homeSockPath}`
  const origExistsSync = fs.existsSync
  try {
    fs.existsSync = (p) => String(p) === customSock
    assert.equal(resolveServiceUrl({ serviceUrl: customUrl }, {}), customUrl) // existing unix config wins

    fs.existsSync = () => false
    assert.equal(resolveServiceUrl({ serviceUrl: missingUrl }, {}), missingUrl) // step 5: config non-empty fallback
    assert.equal(resolveServiceUrl({}, {}), homeSockUrl) // step 5: empty config -> home fallback

    // Step 3: home socket exists
    fs.existsSync = (p) => String(p) === homeSockPath
    assert.equal(resolveServiceUrl({ serviceUrl: missingUrl }, {}), homeSockUrl)

    // Step 4: /run socket exists (home socket does not)
    fs.existsSync = (p) => String(p) === '/run/agent-native-os/knowledge/knowledge.sock'
    assert.equal(resolveServiceUrl({ serviceUrl: missingUrl }, {}), 'unix:/run/agent-native-os/knowledge/knowledge.sock')
  } finally {
    fs.existsSync = origExistsSync
  }

  // parseServiceUrl
  assert.deepEqual(parseServiceUrl('unix:/tmp/x.sock'), { kind: 'unix', socketPath: '/tmp/x.sock' })
  const httpParsed = parseServiceUrl('http://127.0.0.1:8080')
  assert.equal(httpParsed.kind, 'http')
  assert.equal(httpParsed.host, '127.0.0.1')
  assert.equal(httpParsed.port, 8080)
  assert.throws(() => parseServiceUrl('https://127.0.0.1:8443'), /https/)
  assert.throws(() => parseServiceUrl('ftp://127.0.0.1/x'), /serviceUrl|protocol/)
})

// ---------------------------------------------------------------------------
// 2. readToken order

test('readToken uses credentials.resolve first, then process.env, never leaks', async (t) => {
  const envName = 'KBX_TEST_TOKEN_FALLBACK'
  const saved = process.env[envName]
  process.env[envName] = 'env-secret-token-123'
  t.after(() => {
    if (saved === undefined) delete process.env[envName]
    else process.env[envName] = saved
  })

  let calls = 0
  const ctxCred = {
    get(name) {
      assert.equal(name, 'credentials')
      return {
        async resolve(n) {
          calls++
          assert.equal(n, envName)
          return { value: '  cred-secret-token-456  ' }
        },
      }
    },
  }
  assert.equal(await readToken(ctxCred, envName), 'cred-secret-token-456')
  assert.equal(calls, 1)

  // credentials throws -> process.env
  const ctxThrow = {
    get: () => ({ resolve: async () => { throw new Error('boom') } }),
  }
  assert.equal(await readToken(ctxThrow, envName), 'env-secret-token-123')

  // credentials returns undefined -> process.env
  const ctxMiss = { get: () => ({ resolve: async () => undefined }) }
  assert.equal(await readToken(ctxMiss, envName), 'env-secret-token-123')

  // missing both -> undefined
  delete process.env[envName]
  assert.equal(await readToken(ctxMiss, envName), undefined)
})

// ---------------------------------------------------------------------------
// 3. Transport: token selection & retry, non-2xx mapping, no leaks

test('callService token selection, 403 retry with other token, and error mapping', async (t) => {
  const authLabels = []
  const server = await startFakeServer(t, (req) => {
    const auth = req.authorization || ''
    const label = auth === `Bearer ${LIB_TOKEN}` ? 'lib' : auth === `Bearer ${MEM_TOKEN}` ? 'mem' : 'none'
    authLabels.push(`${req.pathname}:${label}`)

    if (req.pathname === '/kb/v1/memory/wake') {
      if (label === 'mem') return { status: 200, body: { ok: true, who: 'mem' } }
      return { status: 403, body: { error: { code: 'capability_required', message: 'memory capability required' } } }
    }
    if (req.pathname === '/kb/v1/projects') {
      // Require lib token here so `memory: true` exercises the retry-to-library path
      if (label === 'lib') return { status: 200, body: { projects: [] } }
      return { status: 401, body: { error: { code: 'unauthorized', message: 'unauthorized' } } }
    }
    if (req.pathname === '/kb/v1/lib-required') {
      if (label === 'lib') return { status: 200, body: { ok: 'lib' } }
      return { status: 401, body: { error: { code: 'unauthorized', message: 'unauthorized' } } }
    }
    if (req.pathname === '/kb/v1/memory/leak') {
      return { status: 403, body: { error: { code: 'memory_not_permitted', message: `denied token ${LIB_TOKEN} and ${MEM_TOKEN}` } } }
    }
    if (req.pathname === '/kb/v1/bases/missing/search') {
      return { status: 404, body: { error: { code: 'base_not_found', message: 'no such base' } } }
    }
    if (req.pathname === '/kb/v1/echo') {
      return { status: 200, body: { projectHeader: req.projectHeader, method: req.method, echoBody: req.body } }
    }
    return { status: 200, body: { ok: true } }
  })

  const ctx = makeCtx()
  const cfg = normalizeConfig({ serviceUrl: server.serviceUrl, projectId: 'proj-123' })

  // Memory call uses memory token first and succeeds without retry
  const wake = await callService(ctx, cfg, { path: '/kb/v1/memory/wake', memory: true })
  assert.deepEqual(wake, { ok: true, who: 'mem' })
  assert.equal(authLabels[0], '/kb/v1/memory/wake:mem')

  // Library call to memory-only endpoint uses lib token first; on 403 retries with memory token once
  const wakeViaLibFirst = await callService(ctx, cfg, { path: '/kb/v1/memory/wake', memory: false })
  assert.deepEqual(wakeViaLibFirst, { ok: true, who: 'mem' })
  assert.deepEqual(authLabels.slice(1, 3), ['/kb/v1/memory/wake:lib', '/kb/v1/memory/wake:mem'])

  // Memory call hitting endpoint that wants library token: memory first (401) -> retry lib
  const libOnlyViaMem = await callService(ctx, cfg, { path: '/kb/v1/lib-required', memory: true })
  assert.deepEqual(libOnlyViaMem, { ok: 'lib' })
  assert.deepEqual(authLabels.slice(3, 5), ['/kb/v1/lib-required:mem', '/kb/v1/lib-required:lib'])

  // Plain projects call uses lib token directly (1 request)
  const projects = await callService(ctx, cfg, { path: '/kb/v1/projects', memory: false })
  assert.deepEqual(projects, { projects: [] })
  assert.equal(authLabels[5], '/kb/v1/projects:lib')

  // Non-2xx mapped error code/message/status, and no token leak in message
  await assert.rejects(
    callService(ctx, cfg, { path: '/kb/v1/bases/missing/search' }),
    (err) => {
      assert.equal(err.code, 'base_not_found')
      assert.equal(err.status, 404)
      assert.equal(err.message, 'no such base')
      return true
    },
  )

  await assert.rejects(
    callService(ctx, cfg, { path: '/kb/v1/memory/leak', memory: true }),
    (err) => {
      assert.equal(err.code, 'memory_not_permitted')
      assert.equal(err.status, 403)
      assert.ok(!err.message.includes(LIB_TOKEN))
      assert.ok(!err.message.includes(MEM_TOKEN))
      assert.ok(!JSON.stringify({ message: err.message, code: err.code }).includes(LIB_TOKEN))
      return true
    },
  )

  // Headers: x-agentos-project + POST JSON content-type; never throws on 4xx from requestJson
  const echoed = await callService(ctx, cfg, { method: 'POST', path: '/kb/v1/echo', body: { a: 1 } })
  assert.equal(echoed.projectHeader, 'proj-123')
  assert.deepEqual(echoed.echoBody, { a: 1 })

  const raw404 = await requestJson(server.serviceUrl, { path: '/kb/v1/bases/missing/search' })
  assert.equal(raw404.status, 404)
  assert.equal(raw404.body.error.code, 'base_not_found')
  assert.equal(typeof raw404.text, 'string')
  assert.ok(ctx.resolveCalls.length > 0, 'tokens resolved via ctx.credentials at call time')
})

// ---------------------------------------------------------------------------
// 4. Search: agentkb scopes, partial failure groups, kb merge, FTS safety

test('search scope all with includeMemory runs shared+personal and keeps groups on memory 403', async (t) => {
  const fixture = makeSharedKbFixture(t)
  let failPersonal = false
  const server = await startFakeServer(t, (req) => {
    if (req.pathname === '/kb/v1/search') {
      const bt = req.searchParams.get('boundaryType')
      if (bt === 'personal') {
        if (failPersonal) {
          return { status: 403, body: { error: { code: 'memory_not_permitted', message: 'memory disabled for token' } } }
        }
        return {
          status: 200,
          body: {
            query: req.searchParams.get('q'),
            groups: [{
              knowledgeBase: { name: 'sessions', class: 'memory' },
              results: [{
                class: 'memory',
                ref: 'agentos://memory/sessions/threads/th-1/turn-1',
                contentRef: 'agentos://memory/sessions/threads/th-1/turn-1~sha256:aa',
                handle: 'thread:th-1#turn-1',
                path: 'threads/th-1/turn-1',
                title: 'knowledge broker memory turn',
                score: -3.1,
                matches: ['knowledge broker'],
                metadata: { engine: 'dsh', project: 'agent-native-os', redactions: { secret: true } },
              }],
            }],
            partialFailures: [],
          },
        }
      }
      assert.equal(bt, 'shared')
      return {
        status: 200,
        body: {
          query: req.searchParams.get('q'),
          total: 1,
          groups: [{
            knowledgeBase: { name: 'agent-native-os', class: 'knowledge' },
            results: [{
              class: 'knowledge',
              ref: 'agentos://knowledge/agent-native-os/pages/README.md',
              contentRef: 'agentos://knowledge/agent-native-os/pages/README.md~sha256:bb',
              path: 'README.md',
              title: 'README',
              score: -2.5,
              matches: ['knowledge broker'],
            }],
          }],
        },
      }
    }
    return { status: 404, body: { error: { code: 'not_found', message: 'nope' } } }
  })

  const ctx = makeCtx()
  const h = createHandlers(ctx, { serviceUrl: server.serviceUrl, sharedKbDir: fixture.dir })

  // Both branches succeed
  const okRes = await h.search({ source: 'agentkb', query: 'knowledge broker', scope: 'all', includeMemory: true })
  const kindsOk = okRes.groups.map(g => g.kind)
  assert.ok(kindsOk.includes('library'))
  assert.ok(kindsOk.includes('memory'))
  const memGroupOk = okRes.groups.find(g => g.kind === 'memory')
  assert.equal(memGroupOk.base, 'sessions')
  assert.equal(memGroupOk.items[0].kind, 'memory')
  assert.equal(memGroupOk.items[0].handle, 'thread:th-1#turn-1')
  assert.equal(memGroupOk.items[0].metadata.redactions, undefined)
  assert.equal(memGroupOk.items[0].metadata.engine, 'dsh')

  const searches = server.requests.filter(r => r.pathname === '/kb/v1/search')
  const lastTwo = searches.slice(-2)
  assert.deepEqual(lastTwo.map(r => r.searchParams.get('boundaryType')).sort(), ['personal', 'shared'])
  const personalReq = lastTwo.find(r => r.searchParams.get('boundaryType') === 'personal')
  assert.equal(personalReq.authorization, `Bearer ${MEM_TOKEN}`)
  const sharedReq = lastTwo.find(r => r.searchParams.get('boundaryType') === 'shared')
  assert.equal(sharedReq.authorization, `Bearer ${LIB_TOKEN}`)

  // Memory branch fails 403 (both tokens rejected): still ok groups with library items + memory group .error
  failPersonal = true
  const partial = await h.search({ query: 'knowledge broker', scope: 'all', includeMemory: true })
  const libGroups = partial.groups.filter(g => g.kind === 'library')
  const memGroup = partial.groups.find(g => g.kind === 'memory')
  assert.ok(libGroups.some(g => g.items.length > 0))
  assert.ok(memGroup)
  assert.ok(Array.isArray(memGroup.items) && memGroup.items.length === 0)
  assert.equal(memGroup.error.code, 'memory_not_permitted')
  assert.equal(memGroup.error.message, 'memory disabled for token')

  // source: 'all' merges kb SQLite group with agentkb groups
  failPersonal = false
  const merged = await h.search({ source: 'all', query: 'knowledge', scope: 'all', includeMemory: true })
  const groupKinds = new Set(merged.groups.map(g => g.kind))
  assert.ok(groupKinds.has('library'))
  assert.ok(groupKinds.has('memory'))
  assert.ok(groupKinds.has('kb'))
  // Also query that hits kb text
  const mergedQuokka = await h.search({ source: 'all', query: 'quokka', scope: 'all', includeMemory: false })
  const kbGroup = mergedQuokka.groups.find(g => g.kind === 'kb')
  assert.ok(kbGroup && kbGroup.items.length > 0)
  assert.equal(kbGroup.items[0].source, 'kb')
  assert.ok(kbGroup.items[0].ref.startsWith('kb://'))
})

test('search source kb bm25/keyword/tags/kind and weird FTS inputs never throw SQL errors', async (t) => {
  const fixture = makeSharedKbFixture(t)
  const h = createHandlers(makeCtx({}), { sharedKbDir: fixture.dir })

  assert.deepEqual(buildFtsQueries('alpha beta'), ['"alpha" AND "beta"', '"alpha" OR "beta"'])
  assert.equal(toFtsQuery('a" OR (b*'), '"a" AND "OR" AND "b"')

  const bm = await h.search({ source: 'kb', query: 'zebra' })
  assert.equal(bm.groups.length, 1)
  const bmGroup = bm.groups[0]
  assert.equal(bmGroup.kind, 'kb')
  assert.equal(bmGroup.items.length, 1)
  assert.equal(bmGroup.items[0].id, undefined)
  assert.equal(bmGroup.items[0].kbId, 'notes/alpha')
  assert.ok(bmGroup.items[0].snippet.includes('\u0001') && bmGroup.items[0].snippet.includes('\u0002'))

  // OR fallback when AND finds nothing
  const orRecall = await h.search({ source: 'kb', query: 'zebra nonexistenttokenzzz' })
  assert.ok(orRecall.groups[0].items.some(i => i.kbId === 'notes/alpha'))

  // keyword mode exact phrase with markers
  const kw = await h.search({ source: 'kb', query: 'quantum entanglement', mode: 'keyword' })
  assert.equal(kw.groups[0].items.length, 1)
  assert.equal(kw.groups[0].items[0].kbId, 'sources/beta-source')
  assert.ok(kw.groups[0].items[0].snippet.includes('\u0001quantum entanglement\u0002'))

  // tag & kind filters
  const tagGamma = await h.search({ source: 'kb', query: 'quokka', tag: 'gamma' })
  assert.deepEqual(tagGamma.groups[0].items.map(i => i.kbId), ['sources/beta-source'])

  const kindSource = await h.search({ source: 'kb', query: 'quokka', kind: 'source' })
  assert.deepEqual(kindSource.groups[0].items.map(i => i.kbId), ['sources/beta-source'])

  const kindNote = await h.search({ source: 'kb', query: 'quokka', kind: 'note' })
  assert.ok(kindNote.groups[0].items.length >= 2)
  assert.ok(kindNote.groups[0].items.every(i => i.kbId !== 'sources/beta-source'))

  // Weird / hostile FTS queries never error at SQL layer (group.error undefined, no throw)
  const weird = ['"""', '"', 'a" OR b*', '(((', '))', '*', '**', 'OR', 'AND NOT', 'NEAR/3', '---', '"" OR 1=1 --', '\u0000"quoted"\u0000', 'x" - "y']
  for (const q of weird) {
    const r = await h.search({ source: 'kb', query: q })
    assert.ok(Array.isArray(r.groups), `groups array for ${JSON.stringify(q)}`)
    assert.equal(r.groups[0].error, undefined, `no SQL error for ${JSON.stringify(q)}: ${JSON.stringify(r.groups[0].error)}`)
  }

  // Empty query -> bad_query thrown (route maps to ok:false)
  await assert.rejects(h.search({ source: 'kb', query: '   ' }), (err) => err.code === 'bad_query')
})

// ---------------------------------------------------------------------------
// 5. Read: pages with anchors, thread turn translation, bare thread, hypertext

test('read page with #anchor returns sectionContent + fullContent and normalized links', async (t) => {
  const fullPage = '# Page Title\n\n## Sec\n\nSection body here.\n\n## Other\n\nOther text.\n'
  const sectionMd = '## Sec\n\nSection body here.'
  const server = await startFakeServer(t, (req) => {
    if (req.pathname === '/kb/v1/refs/resolve') {
      return {
        status: 200,
        body: {
          class: 'knowledge',
          base: 'test-kb',
          path: 'notes/a.md',
          ref: 'agentos://knowledge/test-kb/pages/notes/a.md',
          anchor: 'sec',
          contentAddress: 'sha256:abc',
          contentRef: 'agentos://knowledge/test-kb/pages/notes/a.md~sha256:abc',
          title: 'A Page',
          content: fullPage,
          sectionContent: sectionMd,
          headings: [{ level: 1, text: 'Page Title', anchor: 'page-title' }, { level: 2, text: 'Sec', anchor: 'sec' }],
        },
      }
    }
    if (req.pathname === '/kb/v1/refs/hypertext') {
      return {
        status: 200,
        body: {
          source: { knowledgeBase: 'test-kb', path: 'notes/a.md', ref: 'agentos://knowledge/test-kb/pages/notes/a.md' },
          document: {},
          links: [
            { kind: 'same_page_anchor', raw: '[s](#s2)', label: 's', target: '#s2', targetRef: 'agentos://knowledge/test-kb/pages/notes/a.md#s2', anchor: 's2', line: 3, resolvedTarget: { exists: true, anchorExists: true } },
            { kind: 'external', raw: '[ext](https://example.com)', label: 'ext', target: 'https://example.com', targetRef: null, line: 5, resolvedTarget: { exists: false, anchorExists: false } },
          ],
          backlinks: [
            { source: 'notes/b.md', sourceTitle: 'B Page', kind: 'internal_page', label: 'A', target: 'notes/a.md', targetRef: 'agentos://knowledge/test-kb/pages/notes/a.md', line: 9, context: 'link to A' },
          ],
        },
      }
    }
    if (req.pathname === '/kb/v1/refs/backlinks') {
      return {
        status: 200,
        body: {
          backlinks: [],
          memoryBacklinks: [{ class: 'memory', memoryBase: 'sessions', ref: 'agentos://memory/sessions/threads/t/turn-1', handle: 'thread:t#turn-1', path: 'threads/t/turn-1', mention: 'A' }],
        },
      }
    }
    return { status: 404, body: {} }
  })

  const h = createHandlers(makeCtx(), { serviceUrl: server.serviceUrl })
  const res = await h.read({ ref: 'test-kb:notes/a.md#sec' })
  assert.equal(res.kind, 'page')
  assert.equal(res.content, sectionMd)
  assert.equal(res.fullContent, fullPage)
  assert.equal(res.anchor, 'sec')
  assert.equal(res.requestedAnchor, 'sec')
  assert.equal(res.contentRef, 'agentos://knowledge/test-kb/pages/notes/a.md~sha256:abc')
  assert.equal(res.links.length, 2)
  assert.equal(res.links[0].isExternal, false)
  assert.equal(res.links[0].exists, true)
  assert.equal(res.links[1].isExternal, true)
  assert.equal(res.links[1].exists, false)
  assert.equal(res.backlinks.length, 1)
  assert.equal(res.backlinks[0].sourcePath, 'notes/b.md')
  assert.equal(res.memoryBacklinks.length, 1)
  assert.equal(res.memoryBacklinks[0].handle, 'thread:t#turn-1')

  // Also via kbName + path + anchor -> short ref `<kb>:<path>#<anchor>`
  server.requests.length = 0
  const byPath = await h.read({ kbName: 'test-kb', path: 'notes/a.md', anchor: 'sec' })
  assert.equal(byPath.kind, 'page')
  const resolveCalls = server.requests.filter(r => r.pathname === '/kb/v1/refs/resolve')
  assert.equal(resolveCalls[0].body.ref, 'test-kb:notes/a.md#sec')
})

test('read thread:<id>#turn-N resolves turn list first then canonical ref, and bare thread returns turns', async (t) => {
  const resolvedRefs = []
  const server = await startFakeServer(t, (req) => {
    if (req.pathname !== '/kb/v1/refs/resolve') return { status: 404, body: {} }
    const ref = req.body.ref
    resolvedRefs.push(ref)

    if (ref === 'thread:session-abc' || ref === 'thread:session-abc#turn-2') {
      if (ref.includes('#turn')) return { status: 404, body: { error: { code: 'bad_ref', message: 'bare turn handle unsupported' } } }
      return {
        status: 200,
        body: {
          memoryBase: 'sessions',
          threadId: 'session-abc',
          turns: [
            { path: 'threads/session-abc/turn-1', title: 'Turn one', ref: 'agentos://memory/sessions/threads/session-abc/turn-1' },
            { path: 'threads/session-abc/turn-2', title: 'Turn two', ref: 'agentos://memory/sessions/threads/session-abc/turn-2' },
          ],
        },
      }
    }
    if (ref === 'agentos://memory/sessions/threads/session-abc/turn-2') {
      return {
        status: 200,
        body: {
          class: 'memory',
          base: 'sessions',
          path: 'threads/session-abc/turn-2',
          ref,
          handle: 'thread:session-abc#turn-2',
          contentAddress: 'sha256:turn2',
          contentRef: ref + '~sha256:turn2',
          title: 'Turn two',
          content: 'Full turn two body content',
          metadata: { engine: 'dsh', origin: 'interactive', threadId: 'session-abc', project: 'p', redactions: { k: 1 }, transcript: '/local/path.zst' },
          previous: { path: 'threads/session-abc/turn-1', ref: 'agentos://memory/sessions/threads/session-abc/turn-1', title: 'Turn one' },
          next: { path: 'threads/session-abc/turn-3', ref: 'agentos://memory/sessions/threads/session-abc/turn-3', title: 'Turn three' },
        },
      }
    }
    return { status: 404, body: { error: { code: 'not_found', message: 'unknown ref' } } }
  })

  const h = createHandlers(makeCtx(), { serviceUrl: server.serviceUrl })

  const turn = await h.read({ ref: 'thread:session-abc#turn-2' })
  assert.ok(!resolvedRefs.some(r => r === 'thread:session-abc#turn-2'))
  assert.deepEqual(resolvedRefs, ['thread:session-abc', 'agentos://memory/sessions/threads/session-abc/turn-2'])
  assert.equal(turn.kind, 'memory')
  assert.equal(turn.source, 'agentkb')
  assert.equal(turn.content, 'Full turn two body content')
  assert.equal(turn.handle, 'thread:session-abc#turn-2')
  assert.equal(turn.previous.ref, 'agentos://memory/sessions/threads/session-abc/turn-1')
  assert.equal(turn.previous.title, 'Turn one')
  assert.equal(turn.next.ref, 'agentos://memory/sessions/threads/session-abc/turn-3')
  assert.equal(turn.threadRef, 'thread:session-abc')
  assert.equal(turn.threadUri, 'agentos://memory/sessions/threads/session-abc')
  assert.equal(turn.metadata.threadId, 'session-abc')
  assert.equal(turn.metadata.redactions, undefined)
  assert.equal(turn.metadata.transcript, undefined)

  resolvedRefs.length = 0
  const thread = await h.read({ ref: 'thread:session-abc' })
  assert.deepEqual(resolvedRefs, ['thread:session-abc'])
  assert.equal(thread.kind, 'thread')
  assert.equal(thread.threadId, 'session-abc')
  assert.equal(thread.memoryBase, 'sessions')
  assert.equal(thread.ref, 'thread:session-abc')
  assert.deepEqual(thread.turns.map(x => x.path), ['threads/session-abc/turn-1', 'threads/session-abc/turn-2'])
})

// ---------------------------------------------------------------------------
// 6. Orient summarization and independent partial failure

function hugeDiscovery() {
  const bigEvidence = Array.from({ length: 4 }, (_, i) => `evidence snippet ${i} `.repeat(20))
  const concept = (i) => ({
    key: `concept-${i}`,
    rank: i,
    label: `Concept ${i}`,
    score: 100 - i,
    aliases: [`alias-${i}-a`, `alias-${i}-b`],
    evidence: bigEvidence,
    pageCount: 5,
    pagePaths: ['docs/a.md', 'docs/b.md'],
    occurrences: 12,
  })
  const catalog = Array.from({ length: 200 }, (_, i) => concept(i))
  return {
    knowledgeBase: { name: 'big-kb' },
    status: 'ready',
    discovery: {
      topConcepts: catalog.slice(0, 30).map(concept),
      catalog,
      clusters: Array.from({ length: 50 }, (_, i) => ({
        key: `cl-${i}`,
        label: `Cluster ${i}`,
        score: 10 - i,
        edges: 3,
        pages: Array.from({ length: 50 }, (_, j) => ({ path: `docs/p-${i}-${j}.md`, concepts: [`concept-${j}`], conceptCount: 1 })),
        concepts: Array.from({ length: 25 }, (_, j) => concept(j)),
      })),
      conceptMap: {
        edges: Array.from({ length: 900 }, (_, i) => ({
          sourceKey: `concept-${i % 50}`,
          targetKey: `concept-${(i + 1) % 50}`,
          weight: 0.5,
          relation: 'co_occurs',
          sharedPageCount: 4,
          sharedPages: Array.from({ length: 40 }, (_, k) => `docs/shared-${k}.md`),
        })),
      },
    },
  }
}

test('orient summarizes huge discovery payload and strips evidence/aliases/sharedPages', async (t) => {
  const rawDiscovery = hugeDiscovery()
  const rawSize = JSON.stringify(rawDiscovery).length
  assert.ok(rawSize > 200_000, `fixture discovery is >200KB (got ${rawSize})`)
  assert.ok(rawSize < 7 * 1024 * 1024, `fixture discovery is under 8 MiB transport cap (got ${rawSize})`)

  const server = await startFakeServer(t, (req) => {
    if (req.pathname === '/kb/v1/bases/big-kb/entrypoints') {
      return { status: 200, body: { entrypoints: [{ path: 'README.md', title: 'README', ref: 'agentos://knowledge/big-kb/pages/README.md', score: 50, inboundLinks: 3, outboundLinks: 10, headingCount: 12, unresolvedOutboundLinks: 1 }] } }
    }
    if (req.pathname === '/kb/v1/bases/big-kb/graph') {
      return {
        status: 200,
        body: {
          concepts: [{ conceptId: 'c1', path: 'c1.md', ref: 'agentos://knowledge/big-kb/pages/c1.md', type: 'doc', title: 'C1', description: 'desc', tags: ['a'] }],
          edges: [{ sourceConceptId: 'c1', sourcePath: 'c1.md', edgeType: 'library_link', targetConceptId: 'c2', targetPath: 'c2.md', label: 'l', metadata: { huge: 'x'.repeat(1000) } }],
          truncated: false,
        },
      }
    }
    if (req.pathname === '/kb/v1/bases/big-kb/discovery') {
      assert.equal(req.searchParams.get('refresh'), null)
      assert.equal(req.searchParams.get('reindex'), null)
      return { status: 200, body: rawDiscovery }
    }
    return { status: 404, body: {} }
  })

  const h = createHandlers(makeCtx(), { serviceUrl: server.serviceUrl })
  const value = await h.orient({ kbName: 'big-kb' })
  const serialized = JSON.stringify(value)
  assert.ok(serialized.length < 400_000, `orient JSON size ${serialized.length} < 400KB`)
  const discStr = JSON.stringify(value.discovery)
  assert.ok(!discStr.includes('"evidence"'), 'no evidence field leaked')
  assert.ok(!discStr.includes('"aliases"'), 'no aliases field leaked')
  assert.ok(!discStr.includes('"sharedPages"'), 'no sharedPages field leaked')
  assert.equal(value.discovery.status, 'ready')
  assert.equal(value.discovery.topConcepts.length, 20)
  assert.equal(value.discovery.catalog.length, 120)
  assert.equal(value.discovery.clusters.length, 30)
  assert.equal(value.discovery.conceptEdges.length, 600)
  assert.ok(value.discovery.clusters.every(cl => cl.pages.every(p => typeof p === 'string')))
  assert.ok(value.discovery.clusters.every(cl => cl.conceptKeys.every(k => typeof k === 'string')))
  assert.equal(value.discovery.clusters[0].pages.length, 30)
  assert.equal(value.entrypoints.length, 1)
  assert.equal(value.graph.concepts.length, 1)
  assert.equal(value.graph.edges.length, 1)
})

test('orient keeps entrypoints and graph when discovery endpoint fails 500', async (t) => {
  const server = await startFakeServer(t, (req) => {
    if (req.pathname.endsWith('/entrypoints')) {
      return { status: 200, body: { entrypoints: [{ path: 'a.md', title: 'A', ref: 'r', score: 1 }] } }
    }
    if (req.pathname.endsWith('/graph')) {
      return { status: 200, body: { concepts: [{ conceptId: 'c1', title: 'C1' }], edges: [], truncated: true } }
    }
    if (req.pathname.endsWith('/discovery')) {
      return { status: 500, body: { error: { code: 'discovery_broken', message: 'discovery exploded' } } }
    }
    return { status: 404, body: {} }
  })
  const h = createHandlers(makeCtx(), { serviceUrl: server.serviceUrl })
  const value = await h.orient({ kbName: 'kb1' })
  assert.equal(value.baseName, 'kb1')
  assert.equal(value.entrypoints.length, 1)
  assert.equal(value.graph.concepts.length, 1)
  assert.equal(value.graph.truncated, true)
  assert.equal(value.discovery.error, 'discovery exploded')
  assert.deepEqual(value.discovery.topConcepts, [])
  assert.deepEqual(value.discovery.conceptEdges, [])
})

// ---------------------------------------------------------------------------
// 7. Shared kb hermetic tests: catalog, read variants, security, offline overview

test('shared kb overview, kbCatalog, read variants, wikilinks, links/backlinks, security', async (t) => {
  const fixture = makeSharedKbFixture(t)
  // Point agentkb at a nonexistent socket: overview still ok:true with sharedKb populated
  const missingSock = path.join(fixture.dir, 'missing.sock')
  const h = createHandlers(makeCtx(), {
    serviceUrl: `unix:${missingSock}`,
    sharedKbDir: fixture.dir,
  })

  const ov = await h.overview({})
  assert.equal(ov.service.reachable, false)
  assert.equal(ov.bases.length, 0)
  assert.equal(typeof ov.service.error, 'string')
  assert.equal(ov.sharedKb.available, true)
  assert.equal(ov.sharedKb.docCount, 3)
  assert.equal(ov.sharedKb.noteCount, 2)
  assert.equal(ov.sharedKb.tagCount, 3)
  assert.equal(ov.sharedKb.clusterCount, 3)
  assert.equal(ov.sharedKb.indexedAt, '2027-01-01T00:00:00+1100')

  const cat = await h.kbCatalog({})
  assert.equal(cat.available, true)
  assert.equal(cat.docs.length, 3)
  assert.equal(cat.indexedAt, '2027-01-01T00:00:00+1100')
  assert.equal(cat.clusters.length, 3)
  const tagMap = Object.fromEntries(cat.tags.map(t => [t.tag, t.count]))
  assert.deepEqual(tagMap, { alpha: 2, beta: 2, gamma: 1 })
  const alphaDoc = cat.docs.find(d => d.id === 'notes/alpha')
  assert.deepEqual(alphaDoc.tags, ['alpha', 'beta'])
  assert.ok(alphaDoc.clusterIds.includes('methodA:c1'))
  assert.ok(alphaDoc.clusterIds.includes('methodB:c1'))
  assert.ok(alphaDoc.clusterIds.length === 2)

  // Read by kb://id
  const r1 = await h.read({ source: 'kb', ref: 'kb://notes/alpha' })
  assert.equal(r1.kind, 'kb')
  assert.equal(r1.id, 'notes/alpha')
  assert.equal(r1.ref, 'kb://notes/alpha')
  assert.equal(r1.kindLabel, 'note')
  assert.equal(r1.frontmatter.title, 'Alpha Note')
  assert.deepEqual(r1.frontmatter.tags, ['alpha', 'beta'])
  assert.equal(r1.content.includes('title: Alpha Note'), false)
  assert.ok(r1.content.startsWith('# Alpha Heading'))
  assert.equal(r1.rawContent.startsWith('---'), true)
  assert.deepEqual(r1.tags, ['alpha', 'beta'])
  assert.deepEqual(r1.aliases, ['first-alias', 'Alphabet Alias'])
  const repAnchors = r1.headings.filter(hh => hh.text === 'Repeated Section').map(hh => hh.anchor)
  assert.deepEqual(repAnchors, ['repeated-section', 'repeated-section-1'])
  assert.equal(r1.truncated, false)
  assert.equal(r1.byteLength, Buffer.byteLength(fixture.noteRaw, 'utf8'))

  const wl = r1.wikilinks
  assert.equal(wl.length, 3, 'wikilinks exclude fenced code block links')
  const wOther = wl.find(w => w.target === 'other/doc')
  assert.equal(wOther.exists, true)
  assert.equal(wOther.resolvedId, 'sub/other')
  assert.equal(wOther.anchor, null)
  const wMissing = wl.find(w => w.target === 'missing-note')
  assert.equal(wMissing.exists, false)
  assert.equal(wMissing.resolvedId, null)
  assert.equal(wMissing.label, 'Missing label')
  const wAnchored = wl.find(w => w.target === 'other/doc#target-heading')
  assert.equal(wAnchored.exists, true)
  assert.equal(wAnchored.anchor, 'target-heading')
  assert.ok(!wl.some(w => w.target === 'not-a-real-link'))
})

test('shared kb read resolution by relative path, alias, candidates, and path traversal safety', async (t) => {
  const fixture = makeSharedKbFixture(t)
  const h = createHandlers(makeCtx({}), { sharedKbDir: fixture.dir })

  // Relative ./other.md from fromId in same folder (`sub`)
  const rel = await h.read({ source: 'kb', path: './other.md', fromId: 'sub/source-page' })
  assert.equal(rel.kind, 'kb')
  assert.equal(rel.id, 'sub/other')

  // Relative ../sub/other.md from notes/alpha
  const rel2 = await h.read({ source: 'kb', path: '../sub/other.md', fromId: 'notes/alpha' })
  assert.equal(rel2.kind, 'kb')
  assert.equal(rel2.id, 'sub/other')

  // By alias
  const byAlias = await h.read({ source: 'kb', id: 'first-alias' })
  assert.equal(byAlias.kind, 'kb')
  assert.equal(byAlias.id, 'notes/alpha')

  const byAlias2 = await h.read({ source: 'kb', id: 'other-alias' })
  assert.equal(byAlias2.id, 'sub/other')

  // Wikilinks on notes/alpha: [[other/doc]] resolves? `other/doc` vs alias `other/doc-alias` -> check
  const note = await h.read({ source: 'kb', ref: 'kb://notes/alpha' })
  const linksOut = note.links
  assert.ok(linksOut.some(l => l.dst === 'sub/other' && l.exists === true && l.resolvedId === 'sub/other' && l.title === 'Other Doc'))
  assert.ok(linksOut.some(l => l.dst === 'missing-note' && l.exists === false))
  assert.ok(note.backlinks.some(b => b.src === 'sources/beta-source' && b.exists === true && b.title === 'Source Doc'))
  assert.equal(note.clusters.length, 2)
  assert.ok(note.clusters.some(c => c.clusterId === 'c1' && c.method === 'methodA'))
  assert.ok(note.wikilinks.some(w => w.target === 'missing-note' && w.exists === false && w.label === 'Missing label'))
  const anchoredWl = note.wikilinks.find(w => w.target === 'other/doc#target-heading')
  assert.ok(anchoredWl && anchoredWl.anchor === 'target-heading')

  // Unknown id -> not_found
  await assert.rejects(h.read({ source: 'kb', id: 'no-such-note-xyz' }), (err) => err.code === 'not_found')

  // Security: traversal / absolute paths NEVER read outside DB rows
  for (const evil of ['../../../../etc/passwd', '/etc/passwd', '../../../etc/passwd.md', 'kb://../../../../etc/passwd']) {
    await assert.rejects(h.read({ source: 'kb', id: evil }), (err) => {
      assert.equal(err.code, 'not_found')
      assert.ok(!String(err.message).includes('root:x:0:0'))
      return true
    })
  }

  // Missing shared KB directory -> graceful available:false on kbCatalog & overview (never throw)
  const hMissing = createHandlers(makeCtx({}), { sharedKbDir: path.join(fixture.dir, 'does-not-exist'), serviceUrl: 'unix:' + path.join(fixture.dir, 'no.sock') })
  const catMissing = await hMissing.kbCatalog({})
  assert.equal(catMissing.available, false)
  assert.equal(typeof catMissing.error, 'string')
  const ovMissing = await hMissing.overview({})
  assert.equal(ovMissing.sharedKb.available, false)
})

// ---------------------------------------------------------------------------
// Additional endpoint coverage: pages, unresolved, status, sync, wake, overview

test('pages dir & flat modes, unresolved mapping, status partials, sync, wake, overview mapping', async (t) => {
  const fixture = makeSharedKbFixture(t)
  let statusFail = false
  let syncForbidden = false
  const pagesTree = {
    '': { total: 4, pages: [
      { name: 'z-file.md', type: 'file', path: 'z-file.md' },
      { name: 'sub', type: 'directory', path: 'sub' },
      { name: 'a-dir', type: 'directory', path: 'a-dir' },
      { name: 'root.md', type: 'file', path: 'root.md' },
    ] },
    sub: { total: 2, pages: [
      { name: 'deep', type: 'directory', path: 'sub/deep' },
      { name: 'b.md', type: 'file', path: 'sub/b.md' },
    ] },
    'sub/deep': { total: 1, pages: [{ name: 'c.md', type: 'file', path: 'sub/deep/c.md' }] },
    'a-dir': { total: 1, pages: [{ name: 'd.md', type: 'file', path: 'a-dir/d.md' }] },
  }

  const server = await startFakeServer(t, (req) => {
    if (req.pathname === '/kb/v1/bases') {
      return {
        status: 200,
        body: {
          bases: [{
            name: 'agent-native-os',
            class: 'knowledge',
            boundaryType: 'shared',
            sourceMode: 'git',
            sourceStatus: 'synced',
            sourceLastRevision: 'rev123',
            projectId: 'pid-1',
            sourceConfig: { repoRoot: '/repo/ano', ref: 'origin/HEAD', description: 'Project library' },
            stats: { pageCount: 42, wordCount: 12345 },
          }, {
            name: 'sessions',
            class: 'memory',
            boundaryType: 'personal',
            sourceMode: 'session',
            sourceStatus: null,
            projectId: null,
            sourceConfig: { central: true },
            stats: { pageCount: 99, wordCount: 99999 },
          }],
        },
      }
    }
    if (req.pathname === '/kb/v1/status') {
      if (statusFail) return { status: 503, body: { error: { code: 'db_down', message: 'database offline' } } }
      return { status: 200, body: { database: { state: 'ready', error: null }, bases: [], memory: { enabled: true } } }
    }
    if (req.pathname === '/kb/v1/projects') {
      return { status: 200, body: { projects: [{ id: 'p1', slug: 'agent-native-os', name: 'Agent Native OS', root: '/repo/ano', ref: 'origin/HEAD', path: '', libraryBase: 'agent-native-os', memoryBase: 'agent-native-os-sessions', status: 'synced' }] } }
    }
    if (req.pathname === '/kb/v1/jobs') {
      return { status: 200, body: { counts: { succeeded: 5, running: 1 }, jobs: [{ id: 7, kind: 'sync', status: 'succeeded', baseId: 'agent-native-os', attempts: 1, maxAttempts: 3, createdAt: 123.4, availableAt: 124.5, progress: null, result: { written: 3, big: 'x'.repeat(500) } }] } }
    }
    if (req.pathname === '/kb/v1/bases/agent-native-os/pages') {
      // Root listing must NOT send `path=` (live service rejects empty path param)
      assert.equal(req.searchParams.get('path') === '', false)
      const p = req.searchParams.get('path') || ''
      const entry = pagesTree[p] || { total: 0, pages: [] }
      return { status: 200, body: { ...entry, limit: Number(req.searchParams.get('limit')), offset: Number(req.searchParams.get('offset')) } }
    }
    if (req.pathname === '/kb/v1/bases/agent-native-os/unresolved') {
      assert.ok(Number(req.searchParams.get('limit')) <= 500)
      return {
        status: 200,
        body: {
          links: [
            { source: 'README.md', link: { kind: 'external', target: 'https://example.com', targetRef: null, targetPath: null, label: 'Ext', line: 4, context: 'ctx' } },
            { source: 'docs/a.md', link: { kind: 'internal_page', target: 'missing.md', targetRef: null, targetPath: 'docs/missing.md', label: '', raw: '[m](missing.md)', line: 10, context: 'x'.repeat(400) } },
          ],
        },
      }
    }
    if (req.pathname === '/kb/v1/bases/agent-native-os/sync') {
      if (syncForbidden) return { status: 409, body: { error: { code: 'sync_conflict', message: 'sync already running' } } }
      assert.deepEqual(req.body, { force: true })
      return { status: 200, body: { synced: true, pages: 12 } }
    }
    if (req.pathname === '/kb/v1/memory/wake') {
      assert.equal(req.searchParams.get('maxLines'), '20')
      assert.equal(req.searchParams.get('maxBytes'), '12000')
      assert.equal(req.searchParams.get('verbatimLines'), '6')
      assert.equal(req.searchParams.get('cwd'), null)
      return {
        status: 200,
        body: {
          class: 'memory', base: 'sessions', project: null, totalTurns: 100, returned: 2, note: 'provisional',
          entries: [
            { ref: 'r1', handle: 'thread:t#turn-1', title: 'Title 1', summary: 'S1', excerpt: 'E1', tier: 'verbatim' },
            { ref: 'r2', handle: null, title: '', excerpt: 'Excerpt fallback title for second entry', tier: 'summary' },
          ],
        },
      }
    }
    return { status: 404, body: { error: { code: 'not_found', message: 'nf' } } }
  })

  const h = createHandlers(makeCtx(), { serviceUrl: server.serviceUrl, sharedKbDir: fixture.dir })

  // overview mapping
  const ov = await h.overview({})
  assert.equal(ov.service.reachable, true)
  assert.equal(ov.service.databaseState, 'ready')
  assert.equal(ov.service.serviceUrl, server.serviceUrl)
  assert.equal(ov.bases.length, 2)
  assert.deepEqual(ov.bases[0], {
    name: 'agent-native-os', cls: 'knowledge', boundaryType: 'shared', sourceMode: 'git',
    sourceStatus: 'synced', pageCount: 42, wordCount: 12345, project: null, projectId: 'pid-1',
    repoRoot: '/repo/ano', ref: 'origin/HEAD', description: 'Project library', lastRevision: 'rev123',
  })
  assert.equal(ov.bases[1].cls, 'memory')
  assert.deepEqual(ov.tokens, { library: true, memory: true })
  assert.equal(ov.projects[0].slug, 'agent-native-os')
  assert.equal(ov.sharedKb.available, true)

  // pages dir mode sorts dirs first then name asc
  const dirRes = await h.pages({ kbName: 'agent-native-os' })
  assert.deepEqual(dirRes.entries.map(e => e.path), ['a-dir', 'sub', 'root.md', 'z-file.md'])
  assert.equal(dirRes.path, '')
  assert.equal(dirRes.total, 4)

  // pages flat BFS
  const flat = await h.pages({ kbName: 'agent-native-os', mode: 'flat' })
  assert.equal(flat.total, 5)
  assert.equal(flat.truncated, false)
  assert.deepEqual(flat.files.map(f => f.path).sort(), ['a-dir/d.md', 'root.md', 'sub/b.md', 'sub/deep/c.md', 'z-file.md'].sort())
  assert.ok(flat.files.every(f => typeof f.name === 'string' && typeof f.path === 'string'))

  // unresolved
  const unres = await h.unresolved({ kbName: 'agent-native-os', limit: 9999 })
  assert.equal(unres.baseName, 'agent-native-os')
  assert.equal(unres.items.length, 2)
  assert.equal(unres.items[0].isExternal, true)
  assert.equal(unres.items[0].sourcePath, 'README.md')
  assert.equal(unres.items[1].isExternal, false)
  assert.equal(unres.items[1].context.length, 200)

  // status normal + partial failure
  const stOk = await h.status({})
  assert.equal(stOk.status.database.state, 'ready')
  assert.equal(stOk.jobs.items[0].resultSummary.length, 240)
  assert.equal(stOk.jobs.counts.succeeded, 5)
  statusFail = true
  const stFail = await h.status({})
  assert.equal(stFail.status, null)
  assert.equal(stFail.error.code, 'db_down')
  assert.equal(stFail.projects.length, 1)
  assert.equal(stFail.jobs.items.length, 1)

  // sync ok + 409 error throw
  const syncOk = await h.sync({ kbName: 'agent-native-os', force: true })
  assert.deepEqual(syncOk, { synced: true, pages: 12 })
  syncForbidden = true
  await assert.rejects(h.sync({ kbName: 'agent-native-os' }), (err) => err.code === 'sync_conflict' && err.status === 409)

  // wake mapping
  const w = await h.wake({})
  assert.equal(w.base, 'sessions')
  assert.equal(w.totalTurns, 100)
  assert.equal(w.returned, 2)
  assert.equal(w.entries[0].tier, 'verbatim')
  assert.equal(w.entries[0].summary, 'S1')
  assert.ok(w.entries[1].title.startsWith('Excerpt fallback'))

  // scope base search
  // (add fake base search route inline via existing server? Use separate small server below)
})

test('shared kb candidates tie-breaking and anchor suffix on kb ref/id', async (t) => {
  const fixture = makeSharedKbFixture(t)
  const db = new DatabaseSync(path.join(fixture.dir, 'index.sqlite'))
  try {
    const p1 = path.join(fixture.dir, 'notes', 'dup.md')
    const p2 = path.join(fixture.dir, 'sub', 'dup.md')
    fs.writeFileSync(p1, '# Dup One\n\nfirst dup body zebra\n', 'utf8')
    fs.writeFileSync(p2, '# Dup Two\n\nsecond dup body zebra\n', 'utf8')
    const ins = db.prepare('INSERT INTO docs (id, path, title, kind, tags, aliases, mtime) VALUES (?, ?, ?, ?, ?, ?, ?)')
    ins.run('extra-one/dup', p1, 'Dup One', 'note', '', '', 10)
    ins.run('extra-two/dup', p2, 'Dup Two', 'note', '', '', 11)
    const fts = db.prepare('INSERT INTO docs_fts (id, title, tags, body) VALUES (?, ?, ?, ?)')
    fts.run('extra-one/dup', 'Dup One', '', 'first dup body zebra')
    fts.run('extra-two/dup', 'Dup Two', '', 'second dup body zebra')
  } finally {
    db.close()
  }

  const h = createHandlers(makeCtx({}), { sharedKbDir: fixture.dir })

  // Tie between extra-one/dup and extra-two/dup on suffix `extra...`? Query `id: 'dup'` matches both via id suffix -> candidates
  const cands = await h.read({ source: 'kb', id: 'dup' })
  assert.equal(cands.kind, 'candidates')
  assert.equal(cands.source, 'kb')
  assert.ok(Array.isArray(cands.candidates))
  assert.equal(cands.candidates.length, 2)
  assert.deepEqual(cands.candidates.map(c => c.id), ['extra-one/dup', 'extra-two/dup'])
  assert.ok(cands.candidates.every(c => c.title && c.kind))

  // Exact unique id still wins over candidates even when others share suffix
  const exact = await h.read({ source: 'kb', id: 'extra-one/dup' })
  assert.equal(exact.kind, 'kb')
  assert.equal(exact.id, 'extra-one/dup')

  // Anchor included on kb ref -> split and exposed as anchor / requestedAnchor
  const withAnchor = await h.read({ ref: 'kb://notes/alpha#repeated-section-1' })
  assert.equal(withAnchor.kind, 'kb')
  assert.equal(withAnchor.id, 'notes/alpha')
  assert.equal(withAnchor.anchor, 'repeated-section-1')
  assert.equal(withAnchor.requestedAnchor, 'repeated-section-1')
})

test('requestJson enforces 8 MiB response cap without throwing on 4xx', async (t) => {
  const server = await startFakeServer(t, (req) => {
    if (req.pathname === '/too-big') {
      return { status: 200, body: { blob: 'a'.repeat(8 * 1024 * 1024 + 1024) } }
    }
    return { status: 502, body: { error: { code: 'upstream_bad', message: 'bad gateway' } } }
  })
  await assert.rejects(requestJson(server.serviceUrl, { path: '/too-big' }), (err) => {
    assert.equal(err.code, 'response_too_large')
    return true
  })
  const ok = await requestJson(server.serviceUrl, { path: '/bad-gateway' })
  assert.equal(ok.status, 502)
  assert.equal(ok.body.error.code, 'upstream_bad')
})

test('search scope base and scope memory mapping', async (t) => {
  const server = await startFakeServer(t, (req) => {
    if (req.pathname === '/kb/v1/bases/my-kb/search') {
      assert.equal(req.searchParams.get('q'), 'alpha')
      assert.equal(req.searchParams.get('limit'), '7')
      assert.equal(req.searchParams.get('engine'), 'dsh')
      return {
        status: 200,
        body: {
          total: 1,
          results: [{ class: 'knowledge', ref: 'r1', contentRef: 'cr1', path: 'a.md', title: 'A', score: -1, matches: ['alpha'], base: 'my-kb' }],
        },
      }
    }
    if (req.pathname === '/kb/v1/bases/sessions/search') {
      return {
        status: 200,
        body: { total: 1, results: [{ class: 'memory', ref: 'mr1', path: 'threads/t/turn-1', handle: 'thread:t#turn-1', title: 'M', score: -2, matches: [] }] },
      }
    }
    if (req.pathname === '/kb/v1/search') {
      assert.equal(req.searchParams.get('boundaryType'), 'personal')
      assert.equal(req.searchParams.get('perKbLimit'), '4')
      assert.equal(req.searchParams.get('origin'), 'interactive')
      return { status: 200, body: { groups: [{ knowledgeBase: { name: 'sessions' }, results: [{ class: 'memory', ref: 'mr2', path: 'threads/t/turn-2', handle: 'thread:t#turn-2', title: 'M2' }] }] } }
    }
    return { status: 404, body: {} }
  })
  const h = createHandlers(makeCtx(), { serviceUrl: server.serviceUrl })
  const base = await h.search({ query: 'alpha', scope: 'base', kbName: 'my-kb', limit: 7, engine: 'dsh' })
  assert.equal(base.groups.length, 1)
  assert.equal(base.groups[0].kind, 'library')
  assert.equal(base.groups[0].base, 'my-kb')
  assert.equal(base.groups[0].items[0].ref, 'r1')

  const memBase = await h.search({ query: 'alpha', scope: 'base', kbName: 'sessions' })
  assert.equal(memBase.groups[0].kind, 'memory')
  assert.equal(memBase.groups[0].items[0].kind, 'memory')

  const memScope = await h.search({ query: 'alpha', scope: 'memory', perKbLimit: 4, origin: 'interactive' })
  assert.equal(memScope.groups[0].kind, 'memory')
  assert.equal(memScope.groups[0].items[0].ref, 'mr2')
})
