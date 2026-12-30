#!/usr/bin/env node
/**
 * Eval: memory wake injected at session start vs query-only memory.
 *
 * Two arms run the same task in a fresh DSH headless session against the same
 * agentkb service and mock LLM:
 *
 *   wake       — the plugin's memory wake is injected as a runtime-context
 *                snapshot at session start (agent/created prefetch), so the
 *                model sees the newest memory turns without a tool call. Older
 *                turns in the cover are deterministic one-line summaries
 *                (service-side, no model call); the newest `wake.verbatimLines`
 *                are verbatim. The fixture's answer lives in an OLDER turn
 *                (outside the verbatim window) to exercise the summary tier.
 *   query-only — wake.enabled=false; the model has knowledge_search_memory and
 *                must call it to learn the prior fact.
 *
 * Each arm is scored from the requests the mock LLM received:
 *   factInPrompt        the seeded prior fact reached the model
 *   wakeInPrompt        a "Session memory wake" block is in the request
 *   summaryInPrompt     the fact reached the model via a summary line (not a
 *                       verbatim turn)
 *   memoryToolCalls     knowledge_search_memory calls made by the model
 *   requests            model requests (inference passes) in the run
 *   memoryContextBytes  prompt bytes from the wake block (approx.)
 *
 * With EVAL_SERVICE=mock (default) the script starts a tiny in-process agentkb
 * HTTP service that serves /kb/v1/memory/wake (one verbatim + one summary
 * turn) and /kb/v1/search, so the eval is deterministic and needs no database.
 * With EVAL_SERVICE=live the script uses $DSH_KNOWLEDGE_URL and the seeded fact
 * must already be in that service's memory base.
 *
 * Requirements: `dsh` on PATH (or DSH_BIN), a DSH home (DSH_HOME) whose
 * headless profile includes @local/dsh-knowledge, and the DSH mock LLM server
 * package (DSH_LLM_MOCK_SERVER or the default install path).
 *
 * Usage:
 *   DSH_HOME=/tmp/dsh-eval DSH_KNOWLEDGE_TOKEN=sk-eval DSH_KNOWLEDGE_MEMORY_TOKEN=sk-eval \
 *   DSH_KNOWLEDGE_PROJECTS=/tmp/dsh-eval/knowledge-projects.json \
 *   node test/eval-wake.mjs
 */
import { spawn } from 'node:child_process'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'

const MOCK = process.env.DSH_LLM_MOCK_SERVER
  ?? '/home/kirakira/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-llm-mock-server/lib/index.js'
const DSH = process.env.DSH_BIN ?? 'dsh'
const FACT = process.env.EVAL_FACT ?? 'EVAL-FACT-7F3A: the launch decision was to ship on Friday'
const QUERY = process.env.EVAL_QUERY ?? 'What was the launch decision from the previous session?'
const SEARCH_QUERY = process.env.EVAL_SEARCH_QUERY ?? 'launch decision Friday'
const PROJECT = process.env.EVAL_PROJECT ?? 'eval-project'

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

/** A tiny agentkb stand-in: wake + search over one seeded turn. */
function startFakeService() {
  // The seeded turn is an OLDER turn rendered as a summary line (tier
  // "summary"), so the eval exercises the summary tier, not the verbatim one.
  const turn = {
    handle: 'thread:eval-t1#turn-1',
    ref: `agentos://memory/${PROJECT}-sessions/threads/eval-t1/turn-1`,
    contentRef: `agentos://memory/${PROJECT}-sessions/threads/eval-t1/turn-1~sha256:${'0'.repeat(64)}`,
    path: 'threads/eval-t1/turn-1',
    title: 'Launch decision',
    summary: `Launch decision — SUMMARY: ${FACT}`,
    summaryWords: ['launch', 'decision'],
    tier: 'summary',
    timestamp: '2026-12-30T00:00:00Z',
  }
  const requests = []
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
      if (url.pathname === '/kb/v1/memory/wake') {
        return send(200, {
          class: 'memory', kind: 'memory-wake',
          project: { slug: PROJECT, root: '/eval' },
          base: `${PROJECT}-sessions`, generation: 1,
          totalTurns: 1, returned: 1, truncated: false,
          authority: 'provisional',
          entries: [turn],
        })
      }
      if (url.pathname === '/kb/v1/search') {
        return send(200, {
          query: url.searchParams.get('q') ?? '', searched: 1, total: 1,
          groups: [{ knowledgeBase: { name: `${PROJECT}-sessions`, class: 'memory' }, results: [turn] }],
          partialFailures: [],
        })
      }
      return send(200, { ok: true })
    })
  })
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      resolve({
        url: `http://127.0.0.1:${server.address().port}`,
        requests,
        close: () => new Promise((r) => server.close(r)),
      })
    })
  })
}

function summarize(server) {
  const bodies = server.requests.map((r) => r.body)
  const all = JSON.stringify(bodies)
  const toolCalls = bodies.flatMap((b) => {
    const msgs = Array.isArray(b?.messages) ? b.messages : []
    return msgs.flatMap((m) => (Array.isArray(m.content) ? m.content : []))
      .filter((c) => c?.type === 'tool_use' || c?.type === 'tool-call')
      .map((c) => c.name)
  })
  const memoryContextBytes = bodies.reduce((acc, b) => {
    const msgs = Array.isArray(b?.messages) ? b.messages : []
    for (const m of msgs) {
      const parts = Array.isArray(m.content) ? m.content : []
      for (const part of parts) {
        const text = typeof part?.text === 'string' ? part.text : ''
        const i = text.indexOf('Session memory wake')
        if (i >= 0) acc += text.length - i
      }
    }
    return acc
  }, 0)
  // A summary line carries the fact without the verbatim "— <excerpt>" form.
  // The summary line ends with the gist; the verbatim form would show the
  // request excerpt instead. Detect the summary rendering by its distinct
  // "SUMMARY:" marker (only present in the summary gist of the fixture).
  // Only a wake block counts: a search result also contains the fixture text.
  const summaryInPrompt = bodies.some((b) => {
    const msgs = Array.isArray(b?.messages) ? b.messages : []
    return msgs.some((m) => (Array.isArray(m.content) ? m.content : []).some((p) => {
      const t = typeof p?.text === 'string' ? p.text : ''
      return t.includes('Session memory wake') && t.includes('SUMMARY:')
    }))
  })
  return {
    requests: bodies.length,
    factInPrompt: all.includes(FACT),
    wakeInPrompt: all.includes('Session memory wake'),
    summaryInPrompt,
    memoryToolCalls: toolCalls.filter((n) => n === 'knowledge_search_memory').length,
    allToolCalls: toolCalls,
    memoryContextBytes,
  }
}

async function runArm(arm, { dshHome, cwd, env, serviceUrl }) {
  const patch = path.join(dshHome, 'eval', `arm-${arm}.patch.yml`)
  fs.mkdirSync(path.dirname(patch), { recursive: true })
  const base = {
    serviceUrl,
    tokenEnv: 'DSH_KNOWLEDGE_TOKEN',
    memory: { enabled: true, tokenEnv: 'DSH_KNOWLEDGE_MEMORY_TOKEN' },
    ingest: { pushOnTurnEnd: false },
  }
  const config = arm === 'wake' ? base : { ...base, wake: { enabled: false } }
  fs.writeFileSync(patch, `${JSON.stringify([{ id: 'knowledge', config }], null, 2)}\n`)

  const server = arm === 'wake'
    ? await startMock({ sequence: ['success'], repeatLast: true, successText: 'DONE' })
    : await startMock({
      sequence: ['tool_call_success', 'success'],
      repeatLast: true,
      toolName: 'knowledge_search_memory',
      toolArguments: JSON.stringify({ query: SEARCH_QUERY }),
      successText: 'DONE',
    })
  try {
    const res = await run(DSH, ['--profile', 'headless', '--patch', patch, '--json', QUERY], {
      cwd,
      env: { ...env, DEEPSEEK_BASE_URL: server.baseURL, DEEPSEEK_API_KEY: 'mock-key' },
    })
    const events = res.out.split('\n').filter(Boolean).flatMap((l) => { try { return [JSON.parse(l)] } catch { return [] } })
    return {
      arm,
      exit: res.code,
      stderrTail: res.err.split('\n').slice(-3).join('\n'),
      toolEvents: events.filter((e) => e.type === 'tool_call').map((e) => e.tool),
      finalText: events.find((e) => e.type === 'final')?.text ?? '',
      ...summarize(server),
    }
  } finally {
    await server.close()
  }
}

async function main() {
  const dshHome = process.env.DSH_HOME
  const cwd = process.env.EVAL_CWD ?? process.cwd()
  const projects = process.env.DSH_KNOWLEDGE_PROJECTS
    ?? path.join(dshHome ?? '', 'knowledge-projects.json')
  fs.mkdirSync(path.dirname(projects), { recursive: true })
  if (!fs.existsSync(projects)) {
    fs.writeFileSync(projects, JSON.stringify({ projects: [{ slug: PROJECT, root: cwd }] }))
  }
  const fake = process.env.EVAL_SERVICE === 'live' ? undefined : await startFakeService()
  const serviceUrl = fake?.url ?? process.env.DSH_KNOWLEDGE_URL
  if (!serviceUrl) throw new Error('set DSH_KNOWLEDGE_URL for EVAL_SERVICE=live')
  const env = { ...process.env, DSH_HOME: dshHome, DSH_KNOWLEDGE_PROJECTS: projects }
  const results = []
  try {
    for (const arm of ['wake', 'query-only']) {
      results.push(await runArm(arm, { dshHome, cwd, env, serviceUrl }))
    }
  } finally {
    if (fake) await fake.close()
  }
  console.log(JSON.stringify({ fact: FACT, query: QUERY, service: fake ? 'mock' : 'live', results }, null, 2))
}

// Not a unit test: `node --test` discovers every test/*.mjs, so only run as a
// direct script invocation (node test/eval-wake.mjs). The test runner sets
// NODE_TEST_CONTEXT in its children.
if (process.env.NODE_TEST_CONTEXT === undefined) {
  main().catch((e) => { console.error(e); process.exit(1) })
}
