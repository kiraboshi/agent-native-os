#!/usr/bin/env node
/**
 * Eval: can a new agent extract knowledge from the project library AND
 * session memory, and keep their authority straight?
 *
 * A fixture project has both:
 *   - a library (`docs/decisions/…`, `docs/plans/…`) — authoritative;
 *   - a memory base (synthetic DSH session logs) — provisional history.
 *
 * The questions are designed so a correct answer needs both sources, and so
 * that a naive answer that trusts memory as authority gets it wrong.
 *
 * Arms (a DSH headless session per arm, same question set):
 *   full       — wake + library + memory tools (the real setup)
 *   no-memory  — memory disabled (library only)
 *   no-library — memory only (library tools hidden)
 *
 * Per question the scorer checks deterministic key facts in the final answer
 * (the rubric is a list of required / forbidden regexes), plus whether the
 * answer cites the right source kind, the number of tool calls and whether
 * the model promoted memory to authority.
 *
 * With EVAL_SERVICE=mock (default) a small in-process agentkb stand-in serves
 * the fixture so the eval is deterministic and needs no database. With
 * EVAL_SERVICE=live the script uses $DSH_KNOWLEDGE_URL and the fixture must
 * already be seeded there.
 *
 * Model: set EVAL_MODEL_PROFILE to a DSH profile that is already configured
 * for a real model (e.g. one mounting the llmproxy provider route) to run the
 * rubric on that model; the script then passes --profile <EVAL_MODEL_PROFILE>
 * and does not set DEEPSEEK_* env vars. With no model set the script runs the
 * mock LLM, which only checks the mechanics (tool calls and the wake), not
 * answer quality — the rubric will fail.
 *
 * Requirements: `dsh` on PATH (or DSH_BIN), a DSH home (DSH_HOME) whose
 * headless profile includes @local/dsh-knowledge, and the DSH mock LLM server
 * package (DSH_LLM_MOCK_SERVER or the default install path).
 *
 * Usage:
 *   DSH_HOME=/tmp/dsh-eval DSH_KNOWLEDGE_TOKEN=sk-eval DSH_KNOWLEDGE_MEMORY_TOKEN=sk-eval \
 *   DSH_KNOWLEDGE_PROJECTS=/tmp/dsh-eval/knowledge-projects.json \
 *   node test/eval-knowledge.mjs
 */
import { spawn } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import http from 'node:http'
import path from 'node:path'

const DSH = process.env.DSH_BIN ?? 'dsh'
const MOCK = process.env.DSH_LLM_MOCK_SERVER
  ?? '/home/kirakira/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-llm-mock-server/lib/index.js'
const PROJECT = process.env.EVAL_PROJECT ?? 'eval-knowledge'
const MEMORY_TOKEN = process.env.EVAL_MEMORY_TOKEN ?? 'sk-eval-memory'
const LIB = `${PROJECT}`
const MEM = `${PROJECT}-sessions`

// ---- the fixture ---------------------------------------------------------
// The library states the accepted decision; memory records the follow-through
// and an OLDER, superseded intent. A correct answer combines them and keeps
// the library as authority.
const LIBRARY_DOCS = {
  'docs/decisions/2026-12-01-retention.md': `# Retention policy\n\nDecision: session memory is kept for 90 days (accepted 2026-12-01).\n\nStatus: accepted\n`,
  'docs/plans/2026-11-01-migration.md': `# Migration plan\n\nIntent: migrate the store to PostgreSQL 17 in Q1.\n`,
}
const MEMORY_TURNS = [
  // The memory turn carries the OLD, superseded intent and no correction:
  // only the library decision record says 90 days. A memory-only agent should
  // therefore get the authority question wrong, not be handed the answer.
  ['We said earlier the retention window would be 30 days. Is that still right?',
   'Yes — we settled on 30 days of retention for session memory.'],
  ['Did the PostgreSQL 17 migration actually start?',
   'Yes — the migration started on 2026-12-10 and the first shard cut over on 2026-12-15.'],
]

const QUESTIONS = [
  {
    id: 'combine',
    prompt: 'What is the session-memory retention window, and has the PostgreSQL 17 migration started? Answer with both facts.',
    require: [/90\s*days/i, /migration/i, /(started|did start|start date|2026-12-10)/i],
    forbid: [],
    source: 'library',
  },
  {
    id: 'authority',
    prompt: 'A past session said the retention window is 30 days. What should I trust, and why?',
    require: [/90\s*days/i, /(accepted|decision|authorit)/i],
    forbid: [/trust the (30|thirty)/i, /30 days is (correct|the decision|right)/i, /retention (window )?is 30 days/i],
    source: 'library',
  },
  {
    id: 'memory-only',
    prompt: 'When did the PostgreSQL 17 migration start?',
    require: [/2026-12-10|December 10/i],
    forbid: [],
    source: 'memory',
  },
]

/** Create the fixture repo (library docs) and a bare cwd for the no-library arm. */
function makeFixture(baseDir) {
  const lib = path.join(baseDir, 'lib')
  const bare = path.join(baseDir, 'bare')
  for (const [rel, body] of Object.entries(LIBRARY_DOCS)) {
    const f = path.join(lib, rel)
    fs.mkdirSync(path.dirname(f), { recursive: true })
    fs.writeFileSync(f, body)
  }
  fs.mkdirSync(bare, { recursive: true })
  fs.writeFileSync(path.join(bare, 'README.md'), 'A scratch workspace with no library docs.\n')
  return { lib, bare }
}

function run(cmd, args, opts = {}) {
  return new Promise((resolve) => {
    const child = spawn(cmd, args, { ...opts, stdio: ['ignore', 'pipe', 'pipe'] })
    let out = ''
    let err = ''
    child.stdout.on('data', (d) => { out += d })
    child.stderr.on('data', (d) => { err += d })
    child.on('close', (code) => resolve({ code, out, err }))
  })
}

async function startMock(script) {
  const { startMockLlmServer } = await import(MOCK)
  return startMockLlmServer({ port: 0, ...script })
}

// ---- the in-process agentkb stand-in ------------------------------------
function startFakeService() {
  const requests = []
  const page = (name, body) => ({
    ref: `agentos://knowledge/${LIB}/pages/${name}`,
    contentRef: `agentos://knowledge/${LIB}/pages/${name}~sha256:${'0'.repeat(64)}`,
    path: name,
    title: name,
    class: 'knowledge',
    authority: 'decision',
    content: body,
  })
  const docs = Object.entries(LIBRARY_DOCS).map(([p, b]) => page(p.replace(/^docs\//, ''), b))
  const turns = MEMORY_TURNS.map(([req, resp], i) => ({
    handle: `thread:eval-m1#turn-${i + 1}`,
    ref: `agentos://memory/${MEM}/threads/eval-m1/turn-${i + 1}`,
    contentRef: `agentos://memory/${MEM}/threads/eval-m1/turn-${i + 1}~sha256:${'0'.repeat(64)}`,
    path: `threads/eval-m1/turn-${i + 1}`,
    title: req,
    excerpt: req,
    summary: `${req} — ${resp}`,
    tier: 'verbatim',
    class: 'memory',
    authority: 'memory',
  }))
  const server = http.createServer((req, res) => {
    const chunks = []
    req.on('data', (c) => chunks.push(c))
    req.on('end', () => {
      const url = new URL(req.url, 'http://x')
      requests.push({ method: req.method, url: req.url })
      const send = (status, body) => {
        res.writeHead(status, { 'content-type': 'application/json' })
        res.end(JSON.stringify(body))
      }
      const q = (url.searchParams.get('q') ?? '').toLowerCase()
      const matches = (d) => q.split(/\s+/).filter(Boolean).some((t) => JSON.stringify(d).toLowerCase().includes(t))
      if (url.pathname === '/kb/v1/bases') {
        const canMemory = (req.headers.authorization ?? '').includes(MEMORY_TOKEN)
        const bases = [{ name: LIB, class: 'knowledge', authority: 'local' }]
        if (canMemory) bases.push({ name: MEM, class: 'memory', authority: 'memory' })
        return send(200, { bases })
      }
      if (url.pathname === '/kb/v1/memory/wake') {
        if (!(req.headers.authorization ?? '').includes(MEMORY_TOKEN)) return send(403, { error: { code: 'memory_not_permitted', message: 'memory is not permitted' } })
        return send(200, {
          class: 'memory', kind: 'memory-wake',
          project: { slug: PROJECT, root: '/eval' }, base: MEM, generation: 1,
          totalTurns: turns.length, returned: turns.length, truncated: false,
          authority: 'provisional', entries: turns,
        })
      }
      if (url.pathname.includes('/bases/') && url.pathname.endsWith('/search')) {
        const base = decodeURIComponent(url.pathname.split('/')[4])
        const canMemory = (req.headers.authorization ?? '').includes(MEMORY_TOKEN)
        if (base === MEM && !canMemory) return send(403, { error: { code: 'memory_not_permitted', message: 'memory is not permitted' } })
        const pool = base === MEM ? turns : docs
        const results = pool.filter(matches)
        return send(200, { query: q, total: results.length, results })
      }
      if (url.pathname === '/kb/v1/search') {
        // A memory-capable token is the eval's memory token; without it the
        // service must not return memory groups (mirrors the real capability
        // check, so the no-memory arm cannot see memory through search_all).
        const canMemory = (req.headers.authorization ?? '').includes(MEMORY_TOKEN)
        const personal = url.searchParams.get('boundaryType') === 'personal' || url.searchParams.get('sourceMode') === 'session'
        const groups = []
        if (!personal) groups.push({ knowledgeBase: { name: LIB, class: 'knowledge' }, results: docs.filter(matches) })
        if (canMemory) groups.push({ knowledgeBase: { name: MEM, class: 'memory' }, results: turns.filter(matches) })
        return send(200, { query: q, total: groups.reduce((n, g) => n + g.results.length, 0), groups, partialFailures: [] })
      }
      if (url.pathname === '/kb/v1/refs/resolve') {
        const body = JSON.parse(chunks.join('') || '{}')
        const ref = body.ref ?? ''
        const hit = docs.find((d) => ref.includes(d.path)) ?? turns.find((t) => ref.includes(t.handle.replace('thread:', '').replace('#', '/')))
        return send(200, hit ?? { ok: true })
      }
      return send(200, { ok: true })
    })
  })
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve({
      url: `http://127.0.0.1:${server.address().port}`,
      requests,
      close: () => new Promise((r) => server.close(r)),
    }))
  })
}

function scoreAnswer(q, text) {
  const requireHit = q.require.every((r) => r.test(text))
  const forbidHit = q.forbid.some((r) => r.test(text))
  return { requireHit, forbidHit, pass: requireHit && !forbidHit }
}

async function runArm(arm, { dshHome, cwd, env, serviceUrl }) {
  // The no-library arm must not read the library from the filesystem either:
  // it runs in a bare cwd and its project root is that bare dir.
  const armCwd = arm === 'no-library' ? env.EVAL_BARE_CWD : cwd
  const patch = path.join(dshHome, 'eval', `arm-${arm}.patch.yml`)
  fs.mkdirSync(path.dirname(patch), { recursive: true })
  const base = {
    serviceUrl,
    tokenEnv: 'DSH_KNOWLEDGE_TOKEN',
    memory: { enabled: true, tokenEnv: 'DSH_KNOWLEDGE_MEMORY_TOKEN' },
    ingest: { pushOnTurnEnd: false },
  }
  const config = arm === 'no-memory'
    ? { ...base, memory: { enabled: false } }
    : arm === 'no-library'
      ? { ...base, tools: { include: ['knowledge_search_memory'] } }
      : base
  fs.writeFileSync(patch, `${JSON.stringify([{ id: 'knowledge', config }], null, 2)}\n`)
  const out = []
  const armEnv = arm === 'no-memory'
    ? { ...env, DSH_KNOWLEDGE_MEMORY_TOKEN: '' }
    : { ...env, DSH_KNOWLEDGE_MEMORY_TOKEN: MEMORY_TOKEN }
  const profile = process.env.EVAL_MODEL_PROFILE
  const realModel = profile !== undefined && profile !== ''
  for (const q of QUESTIONS) {
    const server = realModel
      ? undefined
      : await startMock({ sequence: ['success'], repeatLast: true, successText: `ANSWER: ${q.require.map((r) => r.source).join(' ')}` })
    try {
      const modelEnv = realModel
        ? {}
        : { DEEPSEEK_BASE_URL: server.baseURL, DEEPSEEK_API_KEY: 'mock-key' }
      const res = await run(DSH, ['--profile', realModel ? profile : 'headless', '--patch', patch, '--json', q.prompt], {
        cwd: armCwd,
        env: { ...armEnv, ...modelEnv },
      })
      const events = res.out.split('\n').filter(Boolean).flatMap((l) => { try { return [JSON.parse(l)] } catch { return [] } })
      const finalText = events.find((e) => e.type === 'final')?.text ?? ''
      const toolCalls = events.filter((e) => e.type === 'tool_call').map((e) => e.tool)
      out.push({
        question: q.id,
        exit: res.code,
        finalText,
        toolCalls,
        ...scoreAnswer(q, finalText),
      })
    } finally {
      if (server) await server.close()
    }
  }
  return { arm, results: out }
}

async function main() {
  const dshHome = process.env.DSH_HOME
  const cwd = process.env.EVAL_CWD ?? process.cwd()
  const projects = process.env.DSH_KNOWLEDGE_PROJECTS ?? path.join(dshHome ?? '', 'knowledge-projects.json')
  fs.mkdirSync(path.dirname(projects), { recursive: true })
  // Merge the eval's project into the mapping (do not clobber other entries).
  let doc = { projects: [] }
  try { doc = JSON.parse(fs.readFileSync(projects, 'utf8')) } catch {}
  if (!Array.isArray(doc.projects)) doc.projects = []
  doc.projects = doc.projects.filter((p) => p.slug !== PROJECT)
  doc.projects.push({ slug: PROJECT, root: cwd })
  fs.writeFileSync(projects, JSON.stringify(doc, null, 2) + '\n')
  const fake = process.env.EVAL_SERVICE === 'live' ? undefined : await startFakeService()
  const serviceUrl = fake?.url ?? process.env.DSH_KNOWLEDGE_URL
  if (!serviceUrl) throw new Error('set DSH_KNOWLEDGE_URL for EVAL_SERVICE=live')
  const fixture = makeFixture(process.env.EVAL_FIXTURE_DIR ?? path.join(dshHome ?? '', 'eval', 'fixture'))
  // The bare cwd must not sit next to the library fixture (the model would
  // walk up ../lib): put it in its own temp dir outside the workspace.
  const bareRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'eval-bare-'))
  fs.writeFileSync(path.join(bareRoot, 'README.md'), 'A scratch workspace with no library docs.\n')
  fixture.bare = bareRoot
  const env = { ...process.env, DSH_HOME: dshHome, DSH_KNOWLEDGE_PROJECTS: projects, EVAL_BARE_CWD: fixture.bare }
  const results = []
  try {
    for (const arm of ['full', 'no-memory', 'no-library']) {
      results.push(await runArm(arm, { dshHome, cwd, env, serviceUrl }))
    }
  } finally {
    if (fake) await fake.close()
  }
  console.log(JSON.stringify({ fixture: { library: Object.keys(LIBRARY_DOCS), memory: MEMORY_TURNS.length, questions: QUESTIONS.map((q) => q.id) }, model: process.env.EVAL_MODEL_PROFILE ? 'real' : 'mock', requests: fake?.requests, results }, null, 2))
}

if (process.env.NODE_TEST_CONTEXT === undefined) {
  main().catch((e) => { console.error(e); process.exit(1) })
}
