import test from 'node:test'
import assert from 'node:assert/strict'
import http from 'node:http'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { createHandlers } from '../src/host/api.js'
import { buildAskPrompt } from '../src/client/format.js'

function makeFakeT() {
  const dict = {
    promptRoleLine: 'Pinned knowledge context:',
    promptCitationLabel: 'Citation (contentRef):',
    promptNavRefLabel: 'Navigation ref:',
    promptSourceLabel: 'Source page:',
    promptQuestionLead: 'Question / request:',
    promptEditIntro: 'Propose a Git PR edit.',
    promptEditLead: 'Proposed change:',
    promptDefaultEdit: 'Default edit instruction.',
    promptSelectionLead: 'Selected excerpt:',
    promptProvisionalNote: 'Memory is provisional.',
    promptDefaultAsk: 'Summarize key points. Cite the pinned contentRef in your answer.',
    promptKbIntro: 'Read this host kb note. It is NOT agentkb — do NOT call knowledge_read_ref on kb://. Use kb show <id> or read the file.',
    promptKbRefLabel: 'Host note ref:',
    promptKbShaLabel: 'Content sha256:',
    promptKbFileLabel: 'Markdown file path:',
    promptDefaultAskKb: 'Summarize this host kb note and cite its kb:// id.',
  }
  return (key, params) => {
    let s = dict[key] || key
    if (params) for (const [k, v] of Object.entries(params)) s = s.split(`{${k}}`).join(String(v))
    return s
  }
}

test('buildAskPrompt cites agentkb contentRef for agentkb pages/turns', () => {
  const t = makeFakeT()
  const p = buildAskPrompt(t, 'ask', {
    title: 'README',
    citeRef: 'agentos://knowledge/lib/pages/README.md~sha256:abc',
    navRef: 'agentos://knowledge/lib/pages/README.md',
    base: 'lib',
  }, '')
  assert.ok(p.includes('Citation (contentRef): agentos://knowledge/lib/pages/README.md~sha256:abc'))
  assert.ok(p.includes('Cite the pinned contentRef'))
  assert.ok(!p.includes('kb show'))
})

test('buildAskPrompt cites kb:// + sha256 + kb CLI for host kb notes and never contentRef', () => {
  const t = makeFakeT()
  const p = buildAskPrompt(t, 'ask', {
    isHostKb: true,
    title: 'Host note',
    citeRef: 'kb://notes/a',
    sha256: 'deadbeef1234',
    sourcePath: '/home/user/.agents/knowledge/notes/a.md',
  }, '')
  assert.ok(p.includes('Host note ref: kb://notes/a'))
  assert.ok(p.includes('Content sha256: deadbeef1234'))
  assert.ok(p.includes('Markdown file path: /home/user/.agents/knowledge/notes/a.md'))
  assert.ok(p.includes('kb show <id>'))
  assert.ok(p.includes('NOT agentkb'))
  assert.ok(!p.includes('contentRef'), 'kb prompt must not reference contentRef')
  assert.ok(p.includes('cite its kb:// id'))
  assert.ok(!p.includes('Cite the pinned contentRef'), 'kb default question must not demand contentRef citation')

  const sel = buildAskPrompt(t, 'selection', {
    isHostKb: true, citeRef: 'kb://notes/a', sha256: 'beef', selectionText: 'line1\nline2',
  }, 'what does this mean?')
  assert.ok(sel.includes('> line1\n> line2'))
  assert.ok(sel.includes('what does this mean?'))
})

async function startFakeServer(handler) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'kbx-p1-'))
  const sock = path.join(dir, 'kb.sock')
  const server = http.createServer((req, res) => {
    let raw = ''
    req.on('data', c => { raw += c })
    req.on('end', () => {
      const out = handler(req, raw) || { status: 404, body: { error: { code: 'not_found', message: 'nope' } } }
      res.writeHead(out.status || 200, { 'content-type': 'application/json' })
      res.end(JSON.stringify(out.body ?? null))
    })
  })
  await new Promise(r => server.listen(sock, r))
  return {
    url: `unix:${sock}`,
    close: async () => {
      await new Promise(r => server.close(r))
      fs.rmSync(dir, { recursive: true, force: true })
    },
  }
}

test('agentkb read filters self-page/same_page_anchor backlinks and normalizes memoryBacklinks for clicks', async (t) => {
  const srv = await startFakeServer((req, raw) => {
    const u = new URL(req.url, 'http://localhost')
    if (u.pathname === '/kb/v1/refs/resolve') {
      return { status: 200, body: {
        class: 'knowledge', base: 'lib', path: 'docs/a.md',
        ref: 'agentos://knowledge/lib/pages/docs/a.md',
        contentRef: 'agentos://knowledge/lib/pages/docs/a.md~sha256:111',
        contentAddress: 'sha256:111', title: 'A', content: '# A\n', anchor: null,
        headings: [{ level: 1, text: 'A', anchor: 'a' }],
      } }
    }
    if (u.pathname === '/kb/v1/refs/hypertext') {
      return { status: 200, body: {
        links: [], document: { headings: [] },
        backlinks: [
          { source: 'docs/a.md', sourceTitle: 'A', kind: 'same_page_anchor', label: 'self', line: 3, context: 'self link' },
          { source: 'docs/b.md', sourceTitle: 'B Page', kind: 'internal_page', label: 'B to A', line: 8, context: 'see A' },
        ],
      } }
    }
    if (u.pathname === '/kb/v1/refs/backlinks') {
      return { status: 200, body: {
        backlinks: [],
        memoryBacklinks: [{ ref: 'agentos://memory/sessions/threads/s1/turn-3', handle: 'thread:s1#turn-3', path: 'threads/s1/turn-3', title: 'Mentioning turn', mention: 'A is discussed here' }],
      } }
    }
    return { status: 404, body: { error: { code: 'not_found', message: u.pathname } } }
  })
  t.after(() => srv.close())

  const h = createHandlers({ get: () => ({ resolve: async () => ({ value: 'tok' }) }) }, { serviceUrl: srv.url })
  const page = await h.read({ source: 'agentkb', ref: 'lib:docs/a.md' })
  assert.equal(page.backlinks.length, 1)
  assert.equal(page.backlinks[0].source, 'docs/b.md')
  assert.equal(page.memoryBacklinks.length, 1)
  assert.equal(page.memoryBacklinks[0].targetRef, 'agentos://memory/sessions/threads/s1/turn-3')
  assert.equal(page.memoryBacklinks[0].sourceTitle, 'Mentioning turn')
  assert.equal(page.memoryBacklinks[0].context, 'A is discussed here')
})

test('sharedKbEnabled: false disables shared kb cleanly without throwing', async (t) => {
  const srv = await startFakeServer((req) => {
    const u = new URL(req.url, 'http://localhost')
    if (u.pathname === '/kb/v1/bases') return { status: 200, body: { bases: [] } }
    if (u.pathname === '/kb/v1/search') return { status: 200, body: { groups: [], partialFailures: [] } }
    return { status: 200, body: {} }
  })
  t.after(() => srv.close())
  const h = createHandlers({ get: () => undefined }, { serviceUrl: srv.url, sharedKbEnabled: false })

  const cat = await h.kbCatalog({})
  assert.equal(cat.available, false)
  const srch = await h.search({ source: 'kb', query: 'foo' })
  assert.equal(srch.groups[0].error.code, 'shared_kb_disabled')
  const allSrch = await h.search({ source: 'all', query: 'foo', includeMemory: false })
  assert.ok(allSrch.groups.every(g => g.kind !== 'kb'))
  await assert.rejects(() => h.read({ source: 'kb', id: 'anything' }), (err) => err?.code === 'shared_kb_disabled')
})

test('locale dictionaries match in key set and every t(...) string key exists in both', () => {
  const dir = path.resolve(import.meta.dirname, '../src/client')
  const src = fs.readFileSync(path.join(dir, 'locales.ts'), 'utf8')
  // Parse en and zh key lists from the two exported dictionaries
  const keyLines = [...src.matchAll(/^  ([a-zA-Z][a-zA-Z0-9]*): /gm)].map(m => m[1])
  // en and zh have identical count and each half has identical key order/set
  const half = keyLines.length / 2
  assert.ok(Number.isInteger(half) && half > 100, `unexpected keyLines count ${keyLines.length}`)
  const enKeys = new Set(keyLines.slice(0, half))
  const zhKeys = new Set(keyLines.slice(half))
  assert.equal(enKeys.size, half, 'duplicate keys within en dictionary block')
  assert.equal(zhKeys.size, half, 'duplicate keys within zh dictionary block')
  assert.deepEqual([...enKeys].sort(), [...zhKeys].sort())

  // Scan all .ts/.tsx files in src/client for t(...) calls and verify string literal args are valid keys
  const files = fs.readdirSync(dir).filter(f => f.endsWith('.tsx') || f.endsWith('.ts'))
  const missing = new Set()
  for (const f of files) {
    if (f === 'locales.ts') continue
    const text = fs.readFileSync(path.join(dir, f), 'utf8')
    for (const m of text.matchAll(/\bt\(([^()]*)\)/g)) {
      for (const sm of m[1].matchAll(/['"]([a-z][a-zA-Z0-9]*)['"]/g)) {
        const key = sm[1]
        // Skip non-key string args (none expected inside t(...) other than keys)
        if (!enKeys.has(key)) missing.add(`${f}:${key}`)
      }
    }
  }
  assert.deepEqual([...missing], [], 'unknown locale keys used in t(...) calls')
})
