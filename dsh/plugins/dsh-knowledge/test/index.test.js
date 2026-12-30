import assert from 'node:assert/strict'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'
import {
  MEMORY_TOOL,
  TOOL_NAMES,
  apply,
  buildRequest,
  buildWakeRequest,
  isAdminCall,
  isMemoryCall,
  isMemoryBase,
  normalizeConfig,
  parseSkill,
  renderWake,
  truncateText,
} from '../index.js'

const PKG_DIR = path.dirname(path.dirname(fileURLToPath(import.meta.url)))
const REPO_SKILL = path.resolve(PKG_DIR, '../../../skills/knowledge')

// ---------------------------------------------------------------------------
// Fake service: a loopback HTTP server recording requests.

function fakeService(handler) {
  const requests = []
  const server = http.createServer((req, res) => {
    const chunks = []
    req.on('data', (c) => chunks.push(c))
    req.on('end', () => {
      const text = Buffer.concat(chunks).toString('utf8')
      let body
      try { body = text === '' ? undefined : JSON.parse(text) } catch { body = text }
      const record = { method: req.method, url: req.url, headers: req.headers, body }
      requests.push(record)
      const out = handler ? handler(record) : { status: 200, body: { ok: true } }
      res.writeHead(out.status ?? 200, { 'content-type': 'application/json' })
      res.end(out.raw ?? JSON.stringify(out.body ?? {}))
    })
  })
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      const { port } = server.address()
      resolve({
        url: `http://127.0.0.1:${port}`,
        requests,
        close: () => new Promise((r) => server.close(r)),
      })
    })
  })
}

// ---------------------------------------------------------------------------
// Fake DSH ctx: tools.register / tools.guard / systemPrompt / skills / on.

function fakeCtx() {
  const tools = new Map()
  const guards = []
  const sections = []
  const contexts = []
  const skills = []
  const listeners = []
  const injected = []
  const ctx = {
    tools: {
      register(def) { tools.set(def.name, def); return () => tools.delete(def.name) },
      guard(fn) { guards.push(fn); return () => guards.splice(guards.indexOf(fn), 1) },
    },
    systemPrompt: {
      getSectionOrder(name) { return { MCP_SERVERS: 3100 }[name] ?? 0 },
      getContextOrder(name) { return { HARNESS_SOURCE: 200 }[name] ?? 0 },
      section(s) { sections.push(s); return () => {} },
      context(c) { contexts.push(c); return () => {} },
    },
    skills: {
      register(s) { skills.push(s); return () => {} },
    },
    on(event, fn) { listeners.push({ event, fn }); return () => {} },
    inject(services, fn) {
      // Cordis passes a scoped context whose inject set holds the requested
      // services (the outer ctx would throw on ctx.skills).
      injected.push({ services, fn })
      const scoped = { skills: ctx.skills }
      fn(scoped)
    },
    get() { return undefined },
  }
  return { ctx, tools, guards, sections, contexts, skills, listeners, injected }
}

function mount(config, env = {}) {
  const f = fakeCtx()
  const saved = {}
  for (const [k, v] of Object.entries(env)) {
    saved[k] = process.env[k]
    process.env[k] = v
  }
  apply(f.ctx, config)
  const restore = () => {
    for (const [k, v] of Object.entries(saved)) {
      if (v === undefined) delete process.env[k]
      else process.env[k] = v
    }
  }
  return { ...f, restore }
}

/** Run a tool through the guards then the body, like the DSH pipeline does. */
async function runTool(f, name, args, extra = {}) {
  const exec = { name, arguments: args, ...extra }
  for (const guard of f.guards) {
    const denial = guard(exec)
    if (denial !== undefined) {
      const err = new Error(typeof denial === 'string' ? denial : denial.reason)
      err.code = 'GUARD_DENIED'
      throw err
    }
  }
  const def = f.tools.get(name)
  assert.ok(def, `tool ${name} is registered`)
  return def.execute(args, exec)
}

// ---------------------------------------------------------------------------

test('config defaults and validation', () => {
  const c = normalizeConfig({})
  assert.equal(c.serviceUrl, 'unix:/run/agent-native-os/knowledge/knowledge.sock')
  assert.equal(c.tokenEnv, 'DSH_KNOWLEDGE_TOKEN')
  assert.equal(c.memory.enabled, false)
  assert.equal(c.memory.tokenEnv, 'DSH_KNOWLEDGE_MEMORY_TOKEN')
  assert.equal(c.ingest.pushOnTurnEnd, true)
  assert.equal(c.ingest.pushMemoryOnTurnEnd, true)
  assert.equal(c.ingest.memorySyncMinSeconds, 60)
  assert.deepEqual(c.wake, { enabled: true, maxLines: 24, maxBytes: 8000, verbatimLines: 6 })
  assert.throws(() => normalizeConfig({ wake: { enabled: 'yes' } }), /wake\.enabled/)
  assert.throws(() => normalizeConfig({ wake: { maxLines: 0 } }), /wake\.maxLines/)
  assert.throws(() => normalizeConfig({ wake: { verbatimLines: -1 } }), /wake\.verbatimLines/)
  assert.equal(c.maxResultBytes, 32768)
  assert.throws(() => normalizeConfig({ serviceUrl: 'ftp://x' }), /serviceUrl/)
  assert.throws(() => normalizeConfig({ tokenEnv: 'bad name' }), /tokenEnv/)
  assert.throws(() => normalizeConfig({ memory: { enabled: 'yes' } }), /memory\.enabled/)
  assert.throws(() => normalizeConfig({ maxResultBytes: 0 }), /maxResultBytes/)
  assert.deepEqual(normalizeConfig({ tools: { include: ['a', 'a', 'b'] } }).tools.include, ['a', 'b'])
})

test('registers the eight tools, prompt section and skill; memory off by default', async () => {
  const f = mount({})
  assert.deepEqual([...f.tools.keys()].sort(), TOOL_NAMES.filter((n) => n !== MEMORY_TOOL).sort())
  assert.ok(!f.tools.has(MEMORY_TOOL), 'memory tool is not registered without memory.enabled')
  assert.equal(f.guards.length, 1)
  const section = f.sections.find((s) => s.name === 'knowledge')
  assert.ok(section)
  assert.equal(section.interpolate, false)
  assert.ok(section.order > 3100)
  assert.match(section.text, /contentRef/)
  assert.match(section.text, /knowledge.*skill/)
  // skill registered through ctx.inject(['skills'], (scoped) => ...)
  assert.equal(f.injected.length, 1)
  assert.deepEqual(f.injected[0].services, ['skills'])
  assert.equal(f.skills.length, 1)
  assert.equal(f.skills[0].name, 'knowledge')
  assert.ok(f.skills[0].description.length > 20)
  assert.ok(f.skills[0].description.length <= 400)
  assert.match(f.skills[0].content, /knowledge_search/)
  assert.equal(f.skills[0].resourceBase.kind, 'directory')
  // each tool carries one guidance line with the shared section and placement
  for (const def of f.tools.values()) {
    assert.equal(def.guidance.section, undefined, 'each tool uses the default tool:<name> section')
    assert.equal(def.guidance.order, 'MCP_SERVERS')
    assert.ok(def.guidance.retirement.length > 0)
    assert.ok(def.guidance.text.length > 10)
  }
  assert.match(f.tools.get('knowledge_search').guidance.text, /contentRef/)
  assert.match(f.tools.get('knowledge_read_ref').guidance.text, /contentRef/)
  assert.ok(!/Session memory/.test(f.tools.get('knowledge_search').guidance.text), 'no memory guidance without memory.enabled')
})

test('skill in the bundle matches skills/knowledge (single source)', () => {
  const bundled = parseSkill(path.join(PKG_DIR, 'skills', 'knowledge'))
  const source = parseSkill(REPO_SKILL)
  assert.equal(bundled.content, source.content)
  assert.equal(bundled.description, source.description)
  const files = (dir) => {
    const out = []
    const walk = (d) => {
      for (const e of fs.readdirSync(d, { withFileTypes: true })) {
        const p = path.join(d, e.name)
        if (e.isDirectory()) walk(p)
        else out.push(path.relative(dir, p))
      }
    }
    walk(dir)
    return out.sort()
  }
  assert.deepEqual(files(path.join(PKG_DIR, 'skills', 'knowledge')), files(REPO_SKILL))
  for (const rel of files(REPO_SKILL)) {
    assert.deepEqual(
      fs.readFileSync(path.join(PKG_DIR, 'skills', 'knowledge', rel)),
      fs.readFileSync(path.join(REPO_SKILL, rel)),
      `bundle copy of ${rel} differs from skills/knowledge`,
    )
  }
  assert.match(source.content, /agentos:\/\//)
  assert.match(fs.readFileSync(path.join(REPO_SKILL, 'references', 'refs.md'), 'utf8'), /decodex:\/\//)
})

test('memory detection', () => {
  assert.equal(isMemoryBase('agent-native-os-sessions'), true)
  assert.equal(isMemoryBase('agent-native-os'), false)
  assert.equal(isMemoryCall('knowledge_search', { kbName: 'x-sessions', query: 'q' }), true)
  assert.equal(isMemoryCall('knowledge_search', { kbName: 'x', query: 'q' }), false)
  assert.equal(isMemoryCall('knowledge_read_ref', { ref: 'thread:abc#turn-2' }), true)
  assert.equal(isMemoryCall('knowledge_read_ref', { ref: 'agentos://memory/x-sessions/threads/t/turn-1' }), true)
  assert.equal(isMemoryCall('knowledge_read_ref', { ref: 'decodex://memory/x-sessions/threads/t/turn-1' }), true)
  assert.equal(isMemoryCall('knowledge_read_ref', { ref: 'agentos://knowledge/x/pages/a.md' }), false)
  assert.equal(isMemoryCall('knowledge_search_all', { query: 'q', boundaryType: 'personal' }), true)
  assert.equal(isMemoryCall('knowledge_search_all', { query: 'q', sourceMode: 'session' }), true)
  assert.equal(isMemoryCall('knowledge_search_all', { query: 'q' }), false)
  assert.equal(isMemoryCall(MEMORY_TOOL, { query: 'q' }), true)
  assert.equal(isAdminCall('knowledge_discovery', { kbName: 'x', refresh: true }), true)
  assert.equal(isAdminCall('knowledge_discovery', { kbName: 'x' }), false)
})

test('request mapping covers every tool', () => {
  assert.deepEqual(buildRequest('knowledge_list', {}), { method: 'GET', path: '/kb/v1/bases', headers: {} })
  assert.deepEqual(
    buildRequest('knowledge_search', { kbName: 'kb', query: 'a b', limit: 5 }),
    { method: 'GET', path: '/kb/v1/bases/kb/search?q=a%20b&limit=5', headers: {} },
  )
  assert.equal(
    buildRequest('knowledge_search_all', { query: 'q', boundaryType: 'personal', sourceMode: 'session', perKbLimit: 8 }).path,
    '/kb/v1/search?q=q&perKbLimit=8&boundaryType=personal&sourceMode=session',
  )
  assert.deepEqual(
    buildRequest('knowledge_read_ref', { ref: 'kb:a.md#x', maxBytes: 2048 }),
    { method: 'POST', path: '/kb/v1/refs/resolve', body: { ref: 'kb:a.md#x', maxBytes: 2048 }, headers: {} },
  )
  assert.deepEqual(buildRequest('knowledge_links_ref', { ref: 'kb:a.md', resolve: true }),
    { method: 'POST', path: '/kb/v1/refs/links', body: { ref: 'kb:a.md', resolve: true }, headers: {} })
  assert.deepEqual(buildRequest('knowledge_backlinks_ref', { ref: 'kb:a.md', limit: 5 }),
    { method: 'POST', path: '/kb/v1/refs/backlinks', body: { ref: 'kb:a.md', limit: 5 }, headers: {} })
  assert.equal(buildRequest('knowledge_pages_list', { kbName: 'kb', path: 'plans' }).path, '/kb/v1/bases/kb/pages?path=plans')
  assert.equal(buildRequest('knowledge_discovery', { kbName: 'kb', refresh: true }).path, '/kb/v1/bases/kb/discovery?refresh=true')
  assert.deepEqual(buildRequest('knowledge_entrypoints', { kbName: 'kb', limit: 5 }), { method: 'GET', path: '/kb/v1/bases/kb/entrypoints?limit=5', headers: {} })
  assert.equal(buildRequest('knowledge_entrypoints', { kbName: 'kb' }).path, '/kb/v1/bases/kb/entrypoints')
  assert.equal(buildRequest('knowledge_graph', { kbName: 'kb', type: 'decision' }).path, '/kb/v1/bases/kb/graph?type=decision')
  assert.deepEqual(buildRequest('knowledge_hypertext_ref', { ref: 'kb:a.md' }), { method: 'POST', path: '/kb/v1/refs/hypertext', body: { ref: 'kb:a.md' }, headers: {} })
  assert.equal(buildRequest(MEMORY_TOOL, { query: 'q' }).path, '/kb/v1/search?q=q&boundaryType=personal')
  assert.deepEqual(buildRequest('knowledge_list', {}, { projectId: 'proj' }).headers, { 'x-agentos-project': 'proj' })
})

test('calls the service with the bearer token read at call time', async () => {
  const svc = await fakeService((req) => {
    if (req.url.startsWith('/kb/v1/bases/kb/search')) {
      return { status: 200, body: { query: 'q', total: 1, backend: 'bm25', results: [{ path: 'a.md', contentRef: 'agentos://knowledge/kb/pages/a.md~sha256:00#h' }] } }
    }
    return { status: 200, body: { ok: true, url: req.url } }
  })
  const f = mount({ serviceUrl: svc.url }, { DSH_KNOWLEDGE_TOKEN: 'sk-kb-test1' })
  try {
    const out = await runTool(f, 'knowledge_search', { kbName: 'kb', query: 'q', limit: 3 })
    assert.equal(JSON.parse(out).total, 1)
    const req = svc.requests[0]
    assert.equal(req.method, 'GET')
    assert.equal(req.url, '/kb/v1/bases/kb/search?q=q&limit=3')
    assert.equal(req.headers.authorization, 'Bearer sk-kb-test1')
    // token is read at call time: rotate the env var, the next call uses it
    process.env.DSH_KNOWLEDGE_TOKEN = 'sk-kb-test2'
    await runTool(f, 'knowledge_list', {})
    assert.equal(svc.requests[1].headers.authorization, 'Bearer sk-kb-test2')
    await runTool(f, 'knowledge_read_ref', { ref: 'kb:a.md' })
    assert.equal(svc.requests[2].method, 'POST')
    assert.deepEqual(svc.requests[2].body, { ref: 'kb:a.md' })
  } finally {
    f.restore()
    await svc.close()
  }
})

test('missing token is a named error, service errors keep the kb_error code', async () => {
  const svc = await fakeService(() => ({ status: 404, body: { error: { message: 'no such base', type: 'kb_error', code: 'not_found' } } }))
  const f = mount({ serviceUrl: svc.url }, { DSH_KNOWLEDGE_TOKEN: '' })
  try {
    await assert.rejects(runTool(f, 'knowledge_list', {}), /token is not configured.*DSH_KNOWLEDGE_TOKEN/)
    process.env.DSH_KNOWLEDGE_TOKEN = 'sk-kb-x'
    await assert.rejects(runTool(f, 'knowledge_search', { kbName: 'nope', query: 'q' }), (e) => e.code === 'not_found' && e.status === 404)
  } finally {
    f.restore()
    await svc.close()
  }
})

test('unreachable service is a named error', async () => {
  const f = mount({ serviceUrl: 'http://127.0.0.1:1', timeoutMs: 500 }, { DSH_KNOWLEDGE_TOKEN: 'sk-kb-x' })
  try {
    await assert.rejects(runTool(f, 'knowledge_list', {}), (e) => e.code === 'unreachable' && /unreachable/.test(e.message))
  } finally {
    f.restore()
  }
})

test('discovery refresh/reindex are admin writes: denied without the admin capability', async () => {
  const svc = await fakeService()
  const f = mount({ serviceUrl: svc.url }, { DSH_KNOWLEDGE_TOKEN: 'sk-kb-read', DSH_KNOWLEDGE_MEMORY_TOKEN: 'sk-kb-mem' })
  try {
    for (const args of [{ kbName: 'proj', refresh: true }, { kbName: 'proj', reindex: true }]) {
      await assert.rejects(runTool(f, 'knowledge_discovery', args), (e) => e.code === 'GUARD_DENIED' && /admin capability/.test(e.message))
    }
    assert.equal(svc.requests.length, 0, 'no admin write reached the service')
    // the read-only snapshot is allowed
    await runTool(f, 'knowledge_discovery', { kbName: 'proj' })
    assert.equal(svc.requests.length, 1)
  } finally {
    f.restore()
    await svc.close()
  }
})

test('memory is denied without memory.enabled (guard and body)', async () => {
  const svc = await fakeService()
  const f = mount({ serviceUrl: svc.url }, { DSH_KNOWLEDGE_TOKEN: 'sk-kb-read', DSH_KNOWLEDGE_MEMORY_TOKEN: 'sk-kb-mem' })
  try {
    for (const [name, args] of [
      ['knowledge_search', { kbName: 'proj-sessions', query: 'q' }],
      ['knowledge_read_ref', { ref: 'thread:t1#turn-1' }],
      ['knowledge_search_all', { query: 'q', boundaryType: 'personal' }],
      ['knowledge_search_all', { query: 'q', sourceMode: 'session' }],
    ]) {
      await assert.rejects(runTool(f, name, args), (e) => e.code === 'GUARD_DENIED' && /memory is not permitted/.test(e.message))
    }
    // the memory tool does not exist at all
    assert.equal(f.tools.has(MEMORY_TOOL), false)
    assert.equal(svc.requests.length, 0, 'no request reached the service')
  } finally {
    f.restore()
    await svc.close()
  }
})

test('memory works only when enabled and a memory token is present', async () => {
  const svc = await fakeService(() => ({ status: 200, body: { query: 'q', searched: 1, groups: [], partialFailures: [] } }))
  const f = mount({ serviceUrl: svc.url, memory: { enabled: true } }, { DSH_KNOWLEDGE_TOKEN: 'sk-kb-read' })
  try {
    assert.equal(f.tools.has(MEMORY_TOOL), true)
    // enabled but no memory token: the body refuses
    await assert.rejects(runTool(f, MEMORY_TOOL, { query: 'q' }), /no memory token in \$DSH_KNOWLEDGE_MEMORY_TOKEN/)
    await assert.rejects(runTool(f, 'knowledge_search', { kbName: 'proj-sessions', query: 'q' }), /no memory token/)
    process.env.DSH_KNOWLEDGE_MEMORY_TOKEN = 'sk-kb-mem'
    await runTool(f, MEMORY_TOOL, { query: 'q' })
    assert.equal(svc.requests[0].headers.authorization, 'Bearer sk-kb-mem')
    assert.equal(svc.requests[0].url, '/kb/v1/search?q=q&boundaryType=personal')
    await runTool(f, 'knowledge_search', { kbName: 'proj-sessions', query: 'q' })
    assert.equal(svc.requests[1].headers.authorization, 'Bearer sk-kb-mem')
    // a library call still uses the read token
    await runTool(f, 'knowledge_search', { kbName: 'proj', query: 'q' })
    assert.equal(svc.requests[2].headers.authorization, 'Bearer sk-kb-read')
    // guidance now mentions memory
    const g = f.tools.get('knowledge_search').guidance.text
    assert.match(g, /Session memory/)
  } finally {
    f.restore()
    await svc.close()
  }
})

test('tools.include filters the registered tools', () => {
  const f = mount({ tools: { include: ['knowledge_search', 'knowledge_list'] } })
  assert.deepEqual([...f.tools.keys()].sort(), ['knowledge_list', 'knowledge_search'])
})

test('truncates long results with an explicit marker', () => {
  const long = 'a'.repeat(100)
  assert.equal(truncateText(long, 200), long)
  const cut = truncateText(long, 10)
  assert.ok(cut.startsWith('aaaaaaaaaa'))
  assert.match(cut, /"truncated":true/)
  assert.match(cut, /"byteLength":100/)
  // does not split a multi-byte character
  const utf8 = truncateText('é'.repeat(10), 5)
  assert.ok(!utf8.includes('\uFFFD'))
})

test('turn/end nudges the project sync when a project matches the cwd', async () => {
  const svc = await fakeService(() => ({ status: 200, body: { knowledgeBase: 'proj', synced: false } }))
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'kb-reg-'))
  const reg = path.join(tmp, 'knowledge-projects.json')
  fs.writeFileSync(reg, JSON.stringify({ projects: [{ slug: 'proj', root: '/home/u/code/proj' }] }))
  const f = mount(
    { serviceUrl: svc.url, ingest: { pushOnTurnEnd: true } },
    { DSH_KNOWLEDGE_TOKEN: 'sk-kb-admin', DSH_KNOWLEDGE_PROJECTS: reg },
  )
  try {
    assert.equal(f.listeners.length, 1)
    assert.equal(f.listeners[0].event, 'session/event')
    const listener = f.listeners[0].fn
    listener({ header: { cwd: '/home/u/code/proj/sub' } }, { type: 'turn/end' })
    await new Promise((r) => setTimeout(r, 100))
    assert.equal(svc.requests.length, 1)
    assert.equal(svc.requests[0].method, 'POST')
    assert.equal(svc.requests[0].url, '/kb/v1/bases/proj/sync')
    assert.equal(svc.requests[0].headers.authorization, 'Bearer sk-kb-admin')
    // unmapped cwd: no request; non turn/end events: ignored
    listener({ header: { cwd: '/elsewhere' } }, { type: 'turn/end' })
    listener({ header: { cwd: '/home/u/code/proj' } }, { type: 'turn/start' })
    await new Promise((r) => setTimeout(r, 50))
    assert.equal(svc.requests.length, 1)
  } finally {
    f.restore()
    await svc.close()
    fs.rmSync(tmp, { recursive: true, force: true })
  }
})

test('pushOnTurnEnd and pushMemoryOnTurnEnd: false registers no listener', () => {
  const f = mount({ ingest: { pushOnTurnEnd: false, pushMemoryOnTurnEnd: false } })
  assert.equal(f.listeners.length, 0)
})

test('turn/end nudges a memory sync when memory is enabled (throttled)', async () => {
  const svc = await fakeService((req) => {
    if (req.url === '/kb/v1/memory/sync') return { status: 200, body: { jobId: 1, kind: 'memory-sync' } }
    return { status: 200, body: { knowledgeBase: 'proj', synced: false } }
  })
  const f = mount(
    { serviceUrl: svc.url, memory: { enabled: true }, ingest: { pushOnTurnEnd: false, memorySyncMinSeconds: 60 } },
    { DSH_KNOWLEDGE_MEMORY_TOKEN: 'sk-kb-mem' },
  )
  try {
    // With memory enabled there are two session/event listeners (wake
    // refresh + ingest/memory-sync nudge); call them all like the harness does.
    const listeners = f.listeners.filter((l) => l.event === 'session/event').map((l) => l.fn)
    assert.equal(listeners.length, 2)
    for (const fn of listeners) fn({ header: { cwd: '/elsewhere' } }, { type: 'turn/end' })
    await new Promise((r) => setTimeout(r, 100))
    assert.equal(svc.requests.length, 1)
    assert.equal(svc.requests[0].method, 'POST')
    assert.equal(svc.requests[0].url, '/kb/v1/memory/sync')
    assert.equal(svc.requests[0].headers.authorization, 'Bearer sk-kb-mem')
    // throttled: a second turn/end inside the window sends nothing
    for (const fn of listeners) fn({ header: { cwd: '/elsewhere' } }, { type: 'turn/end' })
    await new Promise((r) => setTimeout(r, 50))
    assert.equal(svc.requests.length, 1)
    // non turn/end events are ignored
    for (const fn of listeners) fn({ header: { cwd: '/elsewhere' } }, { type: 'turn/start' })
    await new Promise((r) => setTimeout(r, 50))
    assert.equal(svc.requests.length, 1)
  } finally {
    f.restore()
    await svc.close()
  }
})

test('turn/end sends no memory sync without memory.enabled', async () => {
  const svc = await fakeService(() => ({ status: 200, body: {} }))
  const f = mount({ serviceUrl: svc.url, ingest: { pushOnTurnEnd: false } }, { DSH_KNOWLEDGE_TOKEN: 'sk-kb' })
  try {
    f.listeners[0].fn({ header: { cwd: '/elsewhere' } }, { type: 'turn/end' })
    await new Promise((r) => setTimeout(r, 50))
    assert.equal(svc.requests.length, 0)
  } finally {
    f.restore()
    await svc.close()
  }
})


test('buildWakeRequest encodes project, cwd and budgets', () => {
  assert.equal(
    buildWakeRequest({ project: 'demo', cwd: '/x/y', maxLines: 10, maxBytes: 2048 }),
    '/kb/v1/memory/wake?project=demo&cwd=%2Fx%2Fy&maxLines=10&maxBytes=2048',
  )
  assert.equal(buildWakeRequest({}), '/kb/v1/memory/wake')
  assert.equal(buildWakeRequest({ project: 'demo', verbatimLines: 0 }), '/kb/v1/memory/wake?project=demo&verbatimLines=0')
})

test('renderWake prints handles, titles, excerpts and the provisional rule', () => {
  assert.equal(renderWake(null), '')
  assert.equal(renderWake({ entries: [] }), '')
  const text = renderWake({
    project: { slug: 'demo' }, base: 'demo-sessions', returned: 2, totalTurns: 3,
    entries: [
      { handle: 'thread:t1#turn-3', title: 'Decision', excerpt: 'we chose X', tier: 'verbatim' },
      { handle: 'thread:t1#turn-1', title: 'old', summary: 'old gist', tier: 'summary' },
    ],
  })
  assert.match(text, /demo-sessions/)
  assert.match(text, /2 of 3 turns/)
  assert.match(text, /Provisional history, never authority/)
  assert.match(text, /thread:t1#turn-3 Decision — we chose X/)
  assert.match(text, /thread:t1#turn-1 old gist/)
  assert.doesNotMatch(text, /thread:t1#turn-1 old —/)
})

test('memory wake is registered only with memory enabled and is fetched on agent/created', async () => {
  const svc = await fakeService((req) => {
    if (req.url.startsWith('/kb/v1/memory/wake')) {
      return { status: 200, body: { project: { slug: 'proj' }, base: 'proj-sessions', returned: 1, totalTurns: 1, entries: [{ handle: 'thread:t1#turn-1', title: 'T', excerpt: 'E' }] } }
    }
    return { status: 200, body: { ok: true } }
  })
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'kb-wake-'))
  const reg = path.join(tmp, 'knowledge-projects.json')
  fs.writeFileSync(reg, JSON.stringify({ projects: [{ slug: 'proj', root: '/home/u/code/proj' }] }))
  const f = mount(
    { serviceUrl: svc.url, memory: { enabled: true } },
    { DSH_KNOWLEDGE_MEMORY_TOKEN: 'sk-kb-mem', DSH_KNOWLEDGE_PROJECTS: reg },
  )
  try {
    assert.equal(f.contexts.length, 1)
    const ctxDef = f.contexts[0]
    assert.equal(ctxDef.name, 'knowledge:memory-wake')
    assert.equal(ctxDef.interpolate, false)
    assert.ok(ctxDef.order > 200)
    const session = { id: 's1', header: { cwd: '/home/u/code/proj/sub' } }
    assert.equal(ctxDef.text({ agent: { session } }), '')
    const created = f.listeners.find((l) => l.event === 'agent/created')
    assert.ok(created)
    created.fn({ agent: { session } })
    await new Promise((r) => setTimeout(r, 100))
    assert.equal(svc.requests.length, 1)
    assert.equal(svc.requests[0].method, 'GET')
    assert.match(svc.requests[0].url, /^\/kb\/v1\/memory\/wake\?project=proj/)
    assert.equal(svc.requests[0].headers.authorization, 'Bearer sk-kb-mem')
    assert.match(ctxDef.text({ agent: { session } }), /Session memory wake/)
  } finally {
    f.restore()
    await svc.close()
    fs.rmSync(tmp, { recursive: true, force: true })
  }
})

test('no wake context without memory.enabled', () => {
  const f = mount({})
  assert.equal(f.contexts.length, 0)
  assert.deepEqual(f.listeners.map((l) => l.event), ['session/event'])
})


test('wake refreshes on turn/end and compaction/end for a changed memory cover', async () => {
  let n = 0
  const svc = await fakeService((req) => {
    if (req.url.startsWith('/kb/v1/memory/wake')) {
      n += 1
      return { status: 200, body: { project: { slug: 'proj' }, base: 'proj-sessions', returned: 1, totalTurns: n, entries: [{ handle: 'thread:t1#turn-1', title: `T${n}`, excerpt: 'E' }] } }
    }
    return { status: 200, body: { ok: true } }
  })
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'kb-wake2-'))
  const reg = path.join(tmp, 'knowledge-projects.json')
  fs.writeFileSync(reg, JSON.stringify({ projects: [{ slug: 'proj', root: '/home/u/code/proj' }] }))
  const f = mount(
    { serviceUrl: svc.url, memory: { enabled: true }, ingest: { pushOnTurnEnd: false } },
    { DSH_KNOWLEDGE_MEMORY_TOKEN: 'sk-kb-mem', DSH_KNOWLEDGE_PROJECTS: reg },
  )
  try {
    const ctxDef = f.contexts[0]
    const session = { id: 's1', header: { cwd: '/home/u/code/proj' } }
    const created = f.listeners.find((l) => l.event === 'agent/created')
    await created.fn({ agent: { session } })
    assert.match(ctxDef.text({ agent: { session } }), /T1/)
    const onEvent = f.listeners.find((l) => l.event === 'session/event')
    onEvent.fn(session, { type: 'turn/end' })
    await new Promise((r) => setTimeout(r, 100))
    assert.match(ctxDef.text({ agent: { session } }), /T2/)
    onEvent.fn(session, { type: 'compaction/end' })
    await new Promise((r) => setTimeout(r, 100))
    assert.match(ctxDef.text({ agent: { session } }), /T3/)
  } finally {
    f.restore()
    await svc.close()
    fs.rmSync(tmp, { recursive: true, force: true })
  }
})
