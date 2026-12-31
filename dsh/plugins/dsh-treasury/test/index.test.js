import assert from 'node:assert/strict'
import fs from 'node:fs'
import http from 'node:http'
import net from 'node:net'
import os from 'node:os'
import path from 'node:path'
import { after, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import * as pluginModule from '../index.js'
import {
  FORBIDDEN_AUTHORITY_KEYS,
  TOOL_NAMES,
  apply,
  buildTreasuryRequest,
  cleanNote,
  formatBtc,
  name as pluginName,
  inject,
  normalizeConfig,
  parseServiceUrl,
} from '../index.js'

const PKG_DIR = path.dirname(path.dirname(fileURLToPath(import.meta.url)))
const TOKEN = `tr_live_${'a1b2c3d4e5f60718293a4b5c6d7e8f90'.repeat(2)}`
const ALT_TOKEN = `tr_live_${'0f1e2d3c4b5a69788796a5b4c3d2e1f0'.repeat(2)}`

// Short tmp dir so every Unix socket path is far below Linux SUN_LEN (108).
const BASE_TMP = Buffer.byteLength(os.tmpdir(), 'utf8') < 30 && fs.existsSync(os.tmpdir()) ? os.tmpdir() : '/tmp'
const TMP_ROOT = fs.mkdtempSync(path.join(BASE_TMP, 'dsh-tr-'))

after(() => {
  fs.rmSync(TMP_ROOT, { recursive: true, force: true })
})

/**
 * Real HTTP/1.1 server on a Unix domain socket. Records method, url, headers
 * (including authorization) and parsed JSON body. Handler returns
 * `{ status, body, raw, headers, delayMs, neverRespond }`.
 */
async function startUdsServer(t, handler) {
  const socketPath = path.join(TMP_ROOT, `s${Date.now().toString(36)}${Math.floor(Math.random() * 1e5)}.sock`)
  assert.ok(Buffer.byteLength(socketPath) <= 100, `socket path too long: ${socketPath}`)
  assert.equal(net.isIP('127.0.0.1'), 4) // node:net builtin smoke check

  const requests = []
  const sockets = new Set()
  const closedByClient = []
  const server = http.createServer((req, res) => {
    const chunks = []
    req.on('data', (c) => chunks.push(c))
    req.on('end', () => {
      const rawText = Buffer.concat(chunks).toString('utf8')
      let body
      try { body = rawText === '' ? undefined : JSON.parse(rawText) } catch { body = rawText }
      const record = {
        method: req.method,
        url: req.url,
        headers: { ...req.headers },
        authorization: req.headers.authorization,
        body,
        rawBody: rawText,
      }
      requests.push(record)
      res.on('close', () => {
        if (!res.writableFinished) closedByClient.push(record)
      })
      const out = handler ? handler(record, requests.length) : { body: { ok: true, result: {} } }
      if (!out || out.neverRespond) return
      const send = () => {
        if (res.destroyed || res.writableEnded) return
        const hdrs = { 'content-type': 'application/json', ...(out.headers ?? {}) }
        for (const k of Object.keys(hdrs)) if (hdrs[k] === undefined) delete hdrs[k]
        res.writeHead(out.status ?? 200, hdrs)
        const payload = out.raw !== undefined ? out.raw : JSON.stringify(out.body ?? {})
        if (out.chunked) {
          const buf = Buffer.from(payload, 'utf8')
          const mid = Math.floor(buf.length / 3)
          res.write(buf.subarray(0, mid))
          res.write(buf.subarray(mid, 2 * mid))
          res.end(buf.subarray(2 * mid))
          return
        }
        res.end(payload)
      }
      if (out.delayMs) {
        const timer = setTimeout(send, out.delayMs)
        res.on('close', () => clearTimeout(timer))
      } else {
        send()
      }
    })
  })
  server.on('connection', (s) => {
    sockets.add(s)
    s.on('close', () => sockets.delete(s))
  })

  await new Promise((resolve, reject) => {
    server.once('error', reject)
    server.listen(socketPath, resolve)
  })

  const close = async () => {
    for (const s of sockets) s.destroy()
    server.closeAllConnections?.()
    await new Promise((r) => server.close(() => r()))
    try { fs.rmSync(socketPath, { force: true }) } catch { /* already removed */ }
  }
  t.after(close)
  return { socketPath, serviceUrl: `unix:${socketPath}`, requests, closedByClient, server, close }
}

function fakeCtx({ withGuard = true } = {}) {
  const tools = new Map()
  const guards = []
  const sections = []
  const ctx = {
    tools: {
      register(def) { tools.set(def.name, def); return () => tools.delete(def.name) },
      ...(withGuard
        ? { guard(fn) { guards.push(fn); return () => guards.splice(guards.indexOf(fn), 1) } }
        : {}),
    },
    systemPrompt: {
      getSectionOrder(name) { return name === 'MCP_SERVERS' ? 3100 : 0 },
      section(s) { sections.push(s); return () => {} },
    },
  }
  return { ctx, tools, guards, sections }
}

/** Mount plugin and bind token into env for the lifetime of the test. */
function mount(t, config = {}, opts = {}) {
  const tokenEnv = typeof config.tokenEnv === 'string' ? config.tokenEnv : 'TREASURY_ACCOUNT_TOKEN'
  const hadEnv = Object.hasOwn(process.env, tokenEnv)
  const prevEnv = process.env[tokenEnv]
  const token = opts.token === undefined ? TOKEN : opts.token
  if (token === null) delete process.env[tokenEnv]
  else process.env[tokenEnv] = token

  t.after(() => {
    if (hadEnv) process.env[tokenEnv] = prevEnv
    else delete process.env[tokenEnv]
  })

  const f = fakeCtx({ withGuard: opts.withGuard !== false })
  apply(f.ctx, { allowTmpSocket: true, ...config })
  return f
}

async function runTool(f, name, args = {}, execExtra = {}) {
  const def = f.tools.get(name)
  assert.ok(def, `tool ${name} is registered`)
  return def.execute(args, { name, arguments: args, ...execExtra })
}

function renderTool(f, name, args, value) {
  const def = f.tools.get(name)
  const blocks = def.output.render(args, value)
  assert.ok(Array.isArray(blocks) && blocks.length > 0)
  assert.equal(blocks[0].type, 'text')
  return blocks.map((b) => b.text).join('\n')
}

/** Guard-passing + body helper mirroring DSH pipeline guard stage. */
async function runWithGuards(f, name, args = {}) {
  const exec = { name, arguments: args }
  for (const g of f.guards) {
    const denial = g(exec)
    if (denial !== undefined) return { guardDenied: true, denial }
  }
  return runTool(f, name, args)
}

// ---------------------------------------------------------------------------

test('package.json, cordis.patch.yml, locale and icon follow sibling bundle conventions', () => {
  const pkg = JSON.parse(fs.readFileSync(path.join(PKG_DIR, 'package.json'), 'utf8'))
  assert.equal(pkg.name, '@local/dsh-treasury')
  assert.equal(pkg.version, '0.1.0')
  assert.equal(pkg.private, true)
  assert.equal(pkg.type, 'module')
  assert.equal(pkg.exports['.'], './index.js')
  assert.equal(pkg['dsh'].bundle.patch, './cordis.patch.yml')
  assert.deepEqual(pkg.scripts, { test: 'node --test' })
  assert.deepEqual(pkg.engines, { dsh: '^0.3.0-rc.5' })
  assert.equal(pkg.peerDependencies['@deepseek-ai/dsh-tools'], '0.3.0-rc.5')
  assert.equal(pkg.peerDependencies['@deepseek-ai/dsh-system-prompt'], '0.3.0-rc.5')
  for (const f of pkg.files) {
    if (f.includes('*')) continue
    assert.ok(fs.existsSync(path.join(PKG_DIR, f)), `files entry exists: ${f}`)
  }

  const patch = fs.readFileSync(path.join(PKG_DIR, 'cordis.patch.yml'), 'utf8')
  assert.match(patch, /-\s+insert:/)
  assert.match(patch, /id:\s*treasury/)
  assert.match(patch, /name:\s*'@local\/dsh-treasury'/)
  assert.match(patch, /serviceUrl:\s*unix:\/run\/agent-native-os\/treasury\/treasury\.sock/)
  assert.match(patch, /tokenEnv:\s*TREASURY_ACCOUNT_TOKEN/)
  assert.match(patch, /maxResultBytes:\s*32768/)
  assert.match(patch, /timeoutMs:\s*20000/)

  const locale = JSON.parse(fs.readFileSync(path.join(PKG_DIR, 'locale', 'en.json'), 'utf8'))
  assert.ok(locale.meta.title.length > 0 && locale.meta.description.length > 40)
  const icon = fs.readFileSync(path.join(PKG_DIR, 'icon.svg'), 'utf8')
  assert.match(icon, /^<svg[^>]*xmlns="http:\/\/www\.w3\.org\/2000\/svg"/)
})

test('Cordis entrypoint shape: named name/inject/apply plus applicable default export', () => {
  assert.equal(pluginName, 'treasury')
  assert.deepEqual(inject, ['tools', 'systemPrompt'])
  assert.equal(typeof apply, 'function')
  assert.ok(pluginModule.default && typeof pluginModule.default.apply === 'function')
  assert.equal(pluginModule.default.apply, apply)
  assert.equal(pluginModule.default.name, 'treasury')
  assert.deepEqual(pluginModule.default.inject, ['tools', 'systemPrompt'])
})

test('normalizeConfig defaults and strict validation', () => {
  const d = normalizeConfig({})
  assert.equal(d.serviceUrl, 'unix:/run/agent-native-os/treasury/treasury.sock')
  assert.equal(d.tokenEnv, 'TREASURY_ACCOUNT_TOKEN')
  assert.equal(d.maxResultBytes, 32768)
  assert.equal(d.timeoutMs, 20000)
  assert.equal(d.allowTmpSocket, false)

  assert.throws(() => normalizeConfig(null), TypeError)
  assert.throws(() => normalizeConfig({ tokenEnv: 'BAD NAME' }), TypeError)
  assert.throws(() => normalizeConfig({ tokenEnv: '1TOKEN' }), TypeError)
  assert.throws(() => normalizeConfig({ tokenEnv: 'A;B' }), TypeError)
  assert.equal(normalizeConfig({ tokenEnv: '' }).tokenEnv, 'TREASURY_ACCOUNT_TOKEN')
  assert.throws(() => normalizeConfig({ maxResultBytes: 0 }), TypeError)
  assert.throws(() => normalizeConfig({ maxResultBytes: 1.5 }), TypeError)
  assert.throws(() => normalizeConfig({ maxResultBytes: true }), TypeError)
  assert.throws(() => normalizeConfig({ timeoutMs: -1 }), TypeError)
  assert.throws(() => normalizeConfig({ timeoutMs: 0 }), TypeError)
  assert.throws(() => normalizeConfig({ allowTmpSocket: 'yes' }), TypeError)
})

test('socket path escape, tmp, root and SUN_LEN guards', () => {
  assert.deepEqual(parseServiceUrl('unix:/run/agent-native-os/treasury/treasury.sock', false), {
    kind: 'unix',
    socketPath: '/run/agent-native-os/treasury/treasury.sock',
  })
  assert.throws(() => normalizeConfig({ serviceUrl: 'unix:relative.sock' }), TypeError)
  assert.throws(() => normalizeConfig({ serviceUrl: 'unix:/' }), TypeError)
  assert.throws(() => normalizeConfig({ serviceUrl: 'unix:/run/a/../../etc/treasury.sock' }), TypeError)
  assert.throws(() => normalizeConfig({ serviceUrl: 'unix:/run/../tmp/t.sock' }), TypeError)
  assert.throws(() => normalizeConfig({ serviceUrl: 'unix:/run//treasury.sock' }), TypeError)
  assert.throws(() => normalizeConfig({ serviceUrl: 'unix:/run/dir/' }), TypeError)
  assert.throws(() => normalizeConfig({ serviceUrl: `unix:/run/${'a'.repeat(120)}.sock` }), /SUN_LEN/)
  assert.throws(() => normalizeConfig({ serviceUrl: 'unix:/tmp/treasury.sock' }), /allowTmpSocket/)
  assert.throws(() => normalizeConfig({ serviceUrl: 'unix:/var/tmp/treasury.sock', allowTmpSocket: false }), /allowTmpSocket/)
  assert.throws(() => normalizeConfig({ serviceUrl: 'unix:/tmp/subdir/treasury.sock' }), /allowTmpSocket/)
  assert.doesNotThrow(() => normalizeConfig({ serviceUrl: 'unix:/tmp/dsh-tr-test/s.sock', allowTmpSocket: true }))
})

test('HTTP serviceUrl accepts loopback only; rejects non-loopback, https and userinfo', () => {
  assert.deepEqual(parseServiceUrl('http://127.0.0.1:18080'), { kind: 'http', host: '127.0.0.1', port: 18080 })
  assert.deepEqual(parseServiceUrl('http://localhost:18081/'), { kind: 'http', host: 'localhost', port: 18081 })
  assert.deepEqual(parseServiceUrl('http://127.0.0.1'), { kind: 'http', host: '127.0.0.1', port: 80 })
  for (const bad of [
    'http://0.0.0.0:8080',
    'http://192.168.1.10:8080',
    'http://10.0.0.2:8080',
    'http://[::1]:8080',
    'http://example.com:8080',
    'http://localhost.evil.example:8080',
    'https://127.0.0.1:8443',
    'https://localhost:8443',
    'ftp://127.0.0.1:21',
    'http://user:pass@127.0.0.1:8080',
    'http://127.0.0.1:8080/v1',
    'http://127.0.0.1:8080?x=1',
    'not-a-url',
  ]) {
    assert.throws(() => normalizeConfig({ serviceUrl: bad }), TypeError, `expected TypeError for ${bad}`)
  }
})

test('registers exact 5 tools, strict parameters, guard and honest system prompt', (t) => {
  const f = mount(t)
  assert.deepEqual([...f.tools.keys()].sort(), [...TOOL_NAMES].sort())
  assert.equal(f.guards.length, 1)
  for (const [toolName, def] of f.tools) {
    assert.equal(def.parameters.type, 'object', toolName)
    assert.equal(def.parameters.additionalProperties, false, toolName)
    assert.equal(typeof def.description, 'string')
    assert.ok(def.description.length > 40)
    assert.equal(typeof def.output.render, 'function')
    assert.equal(typeof def.output.schema, 'object')
  }
  assert.equal(f.sections.length, 1)
  const section = f.sections[0]
  assert.equal(section.name, 'treasury')
  assert.equal(section.interpolate, false)
  assert.ok(section.text.startsWith('<treasury_service>') && section.text.trim().endsWith('</treasury_service>'))
  assert.match(section.text, /enforced atomically by treasuryd/)
  assert.match(section.text, /same OS UID/)
  assert.match(section.text, /out-of-band human approval/)

  // Applies cleanly when ctx.tools.guard is absent, and body validation still holds.
  const noGuard = mount(t, {}, { withGuard: false })
  assert.equal(noGuard.guards.length, 0)
  assert.equal(noGuard.tools.size, 5)
})

test('formatBtc and cleanNote helpers', () => {
  assert.equal(formatBtc(0), '0.00000000')
  assert.equal(formatBtc(1), '0.00000001')
  assert.equal(formatBtc(123456789), '1.23456789')
  assert.equal(formatBtc(100000000), '1.00000000')
  assert.equal(formatBtc(9007199254740991), '90071992.54740991')
  assert.ok(!formatBtc(9007199254740991).includes('e'))
  assert.equal(cleanNote('  hello\n\tworld\u0000 ').includes('\n'), false)
  assert.equal(cleanNote('x'.repeat(500)).length, 160)
})

test('treasury_balance: real UDS GET /v1/me, bearer header, full account projection, render', async (t) => {
  const account = {
    account_id: 'acct_' + '1'.repeat(32),
    label: 'agent-alpha bank',
    parent_account_id: 'acct_' + '0'.repeat(32),
    pubkey_xonly: 'ab'.repeat(32),
    taproot_address: 'bc1p' + 'q'.repeat(58),
    balance_sats: 250000000,
    reserved_sats: 50000000,
    available_sats: 200000000,
    status: 'active',
    per_tx_limit_sats: 50000000,
    daily_limit_sats: 150000000,
    auto_external_limit_sats: 10000000,
    expires_at: 1893456000,
    network: 'mainnet',
  }
  const srv = await startUdsServer(t, () => ({ body: { ok: true, result: { account, token: 'SHOULD_BE_STRIPPED' } } }))
  const f = mount(t, { serviceUrl: srv.serviceUrl })

  const res = await runTool(f, 'treasury_balance', {})
  assert.equal(res.ok, true)
  for (const [k, v] of Object.entries(account)) assert.deepEqual(res[k], v, k)
  assert.equal(res.token, undefined)

  assert.equal(srv.requests.length, 1)
  const r = srv.requests[0]
  assert.equal(r.method, 'GET')
  assert.equal(r.url, '/v1/me')
  assert.equal(r.authorization, `Bearer ${TOKEN}`)
  assert.equal(r.headers['content-type'], 'application/json')
  assert.equal(r.headers.accept, 'application/json')
  assert.equal(r.rawBody, '', 'GET sends no body and never puts account_id in body')

  const text = renderTool(f, 'treasury_balance', {}, res)
  assert.match(text, /200000000 sats \(2\.00000000 BTC\)/)
  assert.match(text, /250000000 sats \(2\.50000000 BTC\)/)
  assert.ok(text.includes(account.taproot_address), 'render includes taproot_address')
  assert.ok(!text.includes(TOKEN))

  // Also supports result directly carrying fields (result.account ?? result).
  const flatSrv = await startUdsServer(t, () => ({ body: { ok: true, result: { ...account, balance_sats: 500000000 } } }))
  const f2 = mount(t, { serviceUrl: flatSrv.serviceUrl })
  const res2 = await runTool(f2, 'treasury_balance', {})
  assert.equal(res2.ok, true)
  assert.equal(res2.balance_sats, 500000000)
})

test('treasury_balance and treasury_overview reject any argument fields without HTTP', async (t) => {
  const srv = await startUdsServer(t, () => ({ body: { ok: true, result: {} } }))
  const f = mount(t, { serviceUrl: srv.serviceUrl })
  for (const tool of ['treasury_balance', 'treasury_overview']) {
    for (const args of [{ account_id: 'acct_' + '1'.repeat(32) }, { limit: 1 }, { principal_id: 'p' }]) {
      const direct = await runTool(f, tool, args)
      assert.equal(direct.ok, false)
      assert.equal(direct.error.code, 'bad_request')
      const guarded = await runWithGuards(f, tool, args)
      assert.equal(guarded.guardDenied, true)
    }
  }
  assert.equal(srv.requests.length, 0, 'no HTTP request made for invalid params')
})

test('treasury_overview: real UDS GET /v1/subtree, parent_account_id -> parent, no admin endpoints', async (t) => {
  const parentId = 'acct_' + 'a'.repeat(32)
  const childId = 'acct_' + 'b'.repeat(32)
  const srv = await startUdsServer(t, (req) => {
    assert.equal(req.url, '/v1/subtree')
    return {
      body: {
        ok: true,
        result: {
          accounts: [
            { account_id: parentId, parent_account_id: null, label: 'root', status: 'active', balance_sats: 100000, available_sats: 80000, expires_at: 1893456000, token: 'hidden-token-field' },
            { account_id: childId, parent_account_id: parentId, label: 'kid', status: 'active', balance_sats: 40000, available_sats: 35000, private_key: 'must-not-leak' },
          ],
          total_balance_sats: 140000,
          admin_summary: { vault: 'secret' },
        },
      },
    }
  })
  const f = mount(t, { serviceUrl: srv.serviceUrl })
  const res = await runTool(f, 'treasury_overview', {})
  assert.equal(res.ok, true)
  assert.equal(res.accounts.length, 2)
  assert.equal(res.accounts[0].account_id, parentId)
  assert.equal('parent' in res.accounts[0], false, 'null parent omitted cleanly')
  assert.equal(res.accounts[1].parent, parentId)
  assert.equal(res.accounts[0].token, undefined)
  assert.equal(res.accounts[1].private_key, undefined)
  assert.equal(res.total_balance_sats, 140000)
  assert.equal(res.admin_summary, undefined)

  assert.equal(srv.requests.length, 1)
  assert.equal(srv.requests[0].method, 'GET')
  assert.equal(srv.requests[0].authorization, `Bearer ${TOKEN}`)
  assert.ok(!srv.requests.some((r) => r.url.includes('/admin')))

  const text = renderTool(f, 'treasury_overview', {}, res)
  assert.match(text, /140000 sats \(0\.00140000 BTC\)/)
})

test('treasury_allocate: child_ref over UDS, snake_case body, defaults and note hard-cut', async (t) => {
  const toAcct = 'acct_' + 'c'.repeat(32)
  const srv = await startUdsServer(t, () => ({
    body: {
      ok: true,
      result: {
        to_account_id: toAcct,
        child_address: 'bc1p' + 'x'.repeat(58),
        balance_sats: 75000,
        parent_balance_sats: 225000,
        transfer_id: 'xfer_0001',
        token: ALT_TOKEN,
        child_token: ALT_TOKEN,
      },
    },
  }))
  const f = mount(t, { serviceUrl: srv.serviceUrl })
  const longNote = `memo ${'n'.repeat(200)}\nsecret-line`
  const res = await runTool(f, 'treasury_allocate', {
    child_ref: 'researcher-1',
    amount_sats: 75000,
    idempotency_key: 'alloc:batch-001',
    ttl_seconds: 3600,
    note: longNote,
  })
  assert.equal(res.ok, true)
  assert.deepEqual(res, {
    ok: true,
    to_account_id: toAcct,
    child_address: 'bc1p' + 'x'.repeat(58),
    balance_sats: 75000,
    parent_balance_sats: 225000,
    transfer_id: 'xfer_0001',
  })

  assert.equal(srv.requests.length, 1)
  const req = srv.requests[0]
  assert.equal(req.method, 'POST')
  assert.equal(req.url, '/v1/allocate')
  assert.equal(req.authorization, `Bearer ${TOKEN}`)
  assert.equal(req.headers['content-type'], 'application/json')
  assert.deepEqual(Object.keys(req.body).sort(), ['amount_sats', 'child_ref', 'create_missing', 'idempotency_key', 'note', 'ttl_seconds'].sort())
  assert.equal(req.body.child_ref, 'researcher-1')
  assert.equal(req.body.amount_sats, 75000)
  assert.equal(req.body.create_missing, true)
  assert.equal(req.body.ttl_seconds, 3600)
  assert.equal(req.body.note.length, 160)
  assert.ok(!req.body.note.includes('\n'))
  assert.ok(!('child_account_id' in req.body))

  const text = renderTool(f, 'treasury_allocate', {}, res)
  assert.match(text, /75000 sats \(0\.00075000 BTC\)/)
  assert.match(text, /out-of-band/)
  assert.ok(!text.includes(ALT_TOKEN) && !text.includes(TOKEN))

  // child_account_id path: no default create_missing, undefined optionals omitted.
  const fBody = buildTreasuryRequest('treasury_allocate', {
    child_account_id: toAcct,
    amount_sats: 100,
    idempotency_key: 'idem-1234',
    ttl_seconds: undefined,
    note: undefined,
  })
  assert.deepEqual(fBody.body, { child_account_id: toAcct, amount_sats: 100, idempotency_key: 'idem-1234' })

  // Explicit create_missing false with child_ref is preserved.
  const explicit = buildTreasuryRequest('treasury_allocate', {
    child_ref: 'existing-child',
    amount_sats: 100,
    idempotency_key: 'idem-1234',
    create_missing: false,
  })
  assert.equal(explicit.body.create_missing, false)
})

test('treasury_allocate: exhaustive client-side rejections with zero HTTP calls', async (t) => {
  const srv = await startUdsServer(t, () => ({ body: { ok: true, result: {} } }))
  const f = mount(t, { serviceUrl: srv.serviceUrl })
  const acctId = 'acct_' + 'c'.repeat(32)
  const base = { child_ref: 'kid-1', amount_sats: 1000, idempotency_key: 'good-key-123' }
  const cases = [
    [{ ...base, child_account_id: acctId }, 'both child refs'],
    [(() => { const { child_ref, ...rest } = base; return rest })(), 'neither child ref'],
    [{ ...base, child_ref: '_leading-underscore' }, 'child_ref bad start'],
    [{ ...base, child_ref: 'a'.repeat(65) }, 'child_ref too long'],
    [{ ...base, child_ref: 'kid-1' , child_account_id: acctId }, 'both again'],
    [(() => { const b = { ...base }; delete b.child_ref; return { ...b, child_account_id: 'acct_tooshort' } })(), 'bad acct format'],
    [{ ...base, amount_sats: true }, 'boolean true amount'],
    [{ ...base, amount_sats: false }, 'boolean false amount'],
    [{ ...base, amount_sats: 0 }, 'zero amount'],
    [{ ...base, amount_sats: -10 }, 'negative amount'],
    [{ ...base, amount_sats: 10.5 }, 'float amount'],
    [{ ...base, amount_sats: '1000' }, 'string amount'],
    [{ ...base, amount_sats: Number.MAX_SAFE_INTEGER + 1 }, 'unsafe integer'],
    [(() => { const b = { ...base }; delete b.idempotency_key; return b })(), 'missing idempotency_key'],
    [{ ...base, idempotency_key: 'short' }, 'idempotency_key too short (<8)'],
    [{ ...base, idempotency_key: 'a'.repeat(129) }, 'idempotency_key too long'],
    [{ ...base, idempotency_key: 'bad key with spaces' }, 'idempotency_key bad chars'],
    [{ ...base, ttl_seconds: 59 }, 'ttl below 60'],
    [{ ...base, ttl_seconds: 2592001 }, 'ttl above 30 days'],
    [{ ...base, ttl_seconds: true }, 'boolean ttl'],
    [{ ...base, create_missing: 'true' }, 'string create_missing'],
    [{ ...base, note: 12345 }, 'numeric note'],
    [{ ...base, account_id: acctId }, 'authority account_id'],
    [{ ...base, principal_id: 'principal-1' }, 'authority principal_id'],
    [{ ...base, role: 'admin' }, 'role override'],
    [{ ...base, max_fee_sats: 0 }, 'fee override'],
  ]
  for (const [args, label] of cases) {
    const res = await runTool(f, 'treasury_allocate', args)
    assert.equal(res.ok, false, label)
    assert.equal(res.error.code, 'bad_request', label)
    assert.equal(typeof res.error.message, 'string')
  }
  assert.equal(srv.requests.length, 0)
})

test('treasury_pay: internal to_account_id and on-chain to_address happy paths over UDS', async (t) => {
  const dest = 'acct_' + 'd'.repeat(32)
  const srv = await startUdsServer(t, (req) => {
    if ('to_account_id' in req.body) {
      return { body: { ok: true, result: { status: 'executed', transfer_id: 'xfer_int_1', amount_sats: req.body.amount_sats, fee_sats: 0, balance_sats: 40000 } } }
    }
    return { body: { ok: true, result: { status: 'executed', transfer_id: 'xfer_ext_1', txid: 'e'.repeat(64), confirmations: 0, fee_sats: 250, amount_sats: req.body.amount_sats, balance_sats: 39500 } } }
  })
  const f = mount(t, { serviceUrl: srv.serviceUrl })

  const internal = await runTool(f, 'treasury_pay', {
    to_account_id: dest,
    amount_sats: 12000,
    idempotency_key: 'pay:internal-1',
    note: 'for compute',
  })
  assert.equal(internal.ok, true)
  assert.equal(internal.status, 'executed')
  assert.equal(internal.transfer_id, 'xfer_int_1')
  assert.deepEqual(srv.requests[0].body, { to_account_id: dest, amount_sats: 12000, idempotency_key: 'pay:internal-1', note: 'for compute' })
  const intText = renderTool(f, 'treasury_pay', {}, internal)
  assert.match(intText, /internal transfer/i)
  assert.match(intText, /12000 sats \(0\.00012000 BTC\)/)

  const extAddr = 'bc1q' + 'a'.repeat(38)
  const external = await runTool(f, 'treasury_pay', {
    to_address: extAddr,
    amount_sats: 8000,
    idempotency_key: 'pay:external-1',
  })
  assert.equal(external.ok, true)
  assert.equal(external.txid, 'e'.repeat(64))
  assert.deepEqual(srv.requests[1].body, { to_address: extAddr, amount_sats: 8000, idempotency_key: 'pay:external-1' })
  const extText = renderTool(f, 'treasury_pay', {}, external)
  assert.ok(extText.includes('broadcast to mempool (unconfirmed)'))
  assert.equal(/\bconfirmed\b/i.test(extText), false, 'must not claim confirmed when confirmations=0')
  assert.equal(/\bsettled\b/i.test(extText), false, 'must not claim settled when confirmations=0')

  // tb1 and bcrt1 prefixes are allowed client-side.
  for (const addr of ['tb1q' + 'b'.repeat(38), 'bcrt1p' + 'c'.repeat(58)]) {
    const r = await runTool(f, 'treasury_pay', { to_address: addr, amount_sats: 500, idempotency_key: 'pay:regtest-1' })
    assert.equal(r.ok, true, addr)
  }

  // confirmations >= 1 renders confirmation count.
  const confirmed = renderTool(f, 'treasury_pay', {}, { ok: true, status: 'executed', txid: 'f'.repeat(64), confirmations: 3, amount_sats: 1000 })
  assert.match(confirmed, /3 confirmation\(s\)/)
})

test('treasury_pay: exhaustive client-side rejections with zero HTTP calls', async (t) => {
  const srv = await startUdsServer(t, () => ({ body: { ok: true, result: {} } }))
  const f = mount(t, { serviceUrl: srv.serviceUrl })
  const dest = 'acct_' + 'd'.repeat(32)
  const auth = 'auth_' + '1'.repeat(32)
  const base = { to_account_id: dest, amount_sats: 1000, idempotency_key: 'pay:valid-1' }
  const cases = [
    [{ ...base, to_address: 'bc1q' + 'a'.repeat(38) }, 'both to_account_id and to_address'],
    [{ idempotency_key: 'pay:valid-1', amount_sats: 1000 }, 'neither to_account_id nor to_address'],
    [{ ...base, amount_sats: true }, 'boolean amount'],
    [{ ...base, amount_sats: 0 }, 'zero amount'],
    [{ ...base, amount_sats: 100.25 }, 'non-integer amount'],
    [{ to_address: '0x742d35Cc6634C0532925a3b844Bc454e4438f44e', amount_sats: 100, idempotency_key: 'pay:valid-2' }, 'ethereum address'],
    [{ to_address: 'ltc1q' + 'a'.repeat(38), amount_sats: 100, idempotency_key: 'pay:valid-3' }, 'litecoin address'],
    [{ to_address: 'bc2q' + 'a'.repeat(38), amount_sats: 100, idempotency_key: 'pay:valid-4' }, 'bad hrp'],
    [{ to_address: 'bc1short', amount_sats: 100, idempotency_key: 'pay:valid-5' }, 'too short bech32'],
    [{ to_address: 123, amount_sats: 100, idempotency_key: 'pay:valid-6' }, 'non-string address'],
    [{ to_account_id: 'acct_bad', amount_sats: 100, idempotency_key: 'pay:valid-7' }, 'bad acct id'],
    [(() => { const b = { ...base }; delete b.idempotency_key; return b })(), 'missing idempotency_key'],
    [{ ...base, change_address: 'bc1q' + 'a'.repeat(38) }, 'change_address forbidden'],
    [{ ...base, max_fee_sats: 1 }, 'max_fee_sats forbidden'],
    [{ ...base, account_id: dest }, 'account_id forbidden'],
    [{ authorization_id: auth, amount_sats: 1000, idempotency_key: 'pay:exec-1' }, 'auth exec with amount_sats'],
    [{ authorization_id: auth, to_address: 'bc1q' + 'a'.repeat(38), idempotency_key: 'pay:exec-2' }, 'auth exec with to_address'],
    [{ authorization_id: auth, note: 'override', idempotency_key: 'pay:exec-3' }, 'auth exec with note'],
    [{ authorization_id: auth, to_account_id: dest, idempotency_key: 'pay:exec-4' }, 'auth exec with to_account_id'],
    [{ authorization_id: 'auth_not_hex', idempotency_key: 'pay:exec-5' }, 'malformed authorization_id'],
    [{ authorization_id: null, to_account_id: dest, amount_sats: 1000, idempotency_key: 'pay:exec-6' }, 'null authorization_id'],
  ]
  for (const [args, label] of cases) {
    const res = await runTool(f, 'treasury_pay', args)
    assert.equal(res.ok, false, label)
    assert.equal(res.error.code, 'bad_request', label)
  }
  assert.equal(srv.requests.length, 0)
})

test('treasury_pay: pending_approval is surfaced as awaiting approval, never paid', async (t) => {
  const authId = 'auth_' + 'b'.repeat(32)
  const srv = await startUdsServer(t, () => ({
    body: {
      ok: true,
      result: {
        status: 'pending_approval',
        authorization_id: authId,
        intent_digest: 'cd'.repeat(32),
        amount_sats: 500000,
        expires_at: 1893456000,
        balance_sats: 900000,
      },
    },
  }))
  const f = mount(t, { serviceUrl: srv.serviceUrl })
  const res = await runTool(f, 'treasury_pay', {
    to_address: 'bc1q' + 'z'.repeat(38),
    amount_sats: 500000,
    idempotency_key: 'pay:needs-approval',
  })
  assert.equal(res.ok, true)
  assert.equal(res.status, 'pending_approval')
  assert.equal(res.authorization_id, authId)
  assert.equal(res.txid, undefined)

  const text = renderTool(f, 'treasury_pay', {}, res)
  assert.ok(text.includes('Awaiting human approval out-of-band (`treasuryctl admin approve ' + authId + '`)'))
  assert.ok(text.includes('Do NOT call treasury_pay again with new fields; to execute after approval call treasury_pay with {authorization_id, idempotency_key}.'))
  assert.equal(/broadcast to mempool|internal transfer|payment executed|confirmed/i.test(text), false)

  // Approval execution mode: ONLY { authorization_id, idempotency_key } sent.
  const srv2 = await startUdsServer(t, () => ({ body: { ok: true, result: { status: 'executed', txid: '9'.repeat(64), confirmations: 0, amount_sats: 500000 } } }))
  const f2 = mount(t, { serviceUrl: srv2.serviceUrl })
  const execRes = await runTool(f2, 'treasury_pay', { authorization_id: authId, idempotency_key: 'pay:exec-approved-1' })
  assert.equal(execRes.ok, true)
  assert.equal(execRes.txid, '9'.repeat(64))
  assert.deepEqual(srv2.requests[0].body, { authorization_id: authId, idempotency_key: 'pay:exec-approved-1' })
})

test('server error codes (wrong_network_address, caps) and malformed envelopes surface cleanly', async (t) => {
  const scenarios = [
    { status: 400, body: { ok: false, error: { code: 'wrong_network_address', message: 'address is testnet, account is mainnet' } }, wantCode: 'wrong_network_address' },
    { status: 403, body: { ok: false, error: { code: 'daily_limit_exceeded', message: 'daily limit would be exceeded' } }, wantCode: 'daily_limit_exceeded' },
    { status: 200, body: { ok: false, error: { code: 'insufficient_available_sats', message: 'reserved_sats cannot be spent' } }, wantCode: 'insufficient_available_sats' },
    { status: 502, raw: '<html>bad gateway with internal details</html>', wantCode: 'treasury_bad_response' },
    { status: 200, raw: 'not json at all', wantCode: 'treasury_bad_response' },
    { status: 200, body: { ok: true, result: 'not-an-object' }, wantCode: 'treasury_bad_response' },
    { status: 200, body: { result: { balance_sats: 1 } }, wantCode: 'treasury_bad_response' },
  ]
  let idx = 0
  const srv = await startUdsServer(t, () => scenarios[idx++])
  const f = mount(t, { serviceUrl: srv.serviceUrl })
  for (const sc of scenarios) {
    const res = await runTool(f, 'treasury_pay', { to_account_id: 'acct_' + 'd'.repeat(32), amount_sats: 10, idempotency_key: `pay:err-${sc.wantCode}` })
    assert.equal(res.ok, false, sc.wantCode)
    assert.equal(res.error.code, sc.wantCode)
    assert.equal(typeof res.error.message, 'string')
    assert.ok(!res.error.message.includes('<html>'), 'raw HTML body never echoed')
    assert.ok(!res.error.message.includes('not json'), 'raw non-JSON body never echoed')
  }
  assert.equal(srv.requests.length, scenarios.length)
})

test('token never leaks into tool value or render even if server mixes it in response', async (t) => {
  const token = ALT_TOKEN
  const srv = await startUdsServer(t, (req) => {
    if (req.url === '/v1/me') {
      return {
        body: {
          ok: true,
          result: {
            account_id: 'acct_' + '1'.repeat(32),
            label: `account token=${token}`,
            taproot_address: 'bc1p' + 'a'.repeat(58),
            available_sats: 1000,
            balance_sats: 1000,
            token,
            bearer_token: token,
            private_key: 'deadbeef',
            authorization: `Bearer ${token}`,
          },
        },
      }
    }
    if (req.url === '/v1/allocate') {
      return { body: { ok: true, result: { to_account_id: 'acct_' + '2'.repeat(32), child_token: token, token, transfer_id: 't1', balance_sats: 50, parent_balance_sats: 950 } } }
    }
    if (req.url === '/v1/attest') {
      return { body: { ok: true, result: { account_id: 'acct_' + '1'.repeat(32), statement: `proof ${token}`, purpose: `p ${token}`, signature_hex: 'ab'.repeat(64), domain: 'treasury-attest-v1', private_key: 'cafe' } } }
    }
    return { status: 500, body: { ok: false, error: { code: 'internal_error', message: `backend failed with Authorization: Bearer ${token} (token ${token})` } } }
  })
  const f = mount(t, { serviceUrl: srv.serviceUrl }, { token })

  const calls = [
    ['treasury_balance', {}],
    ['treasury_allocate', { child_ref: 'k1', amount_sats: 50, idempotency_key: 'leak-test-alloc' }],
    ['treasury_attest', { statement: `commit ${token}` }],
    ['treasury_pay', { to_account_id: 'acct_' + '2'.repeat(32), amount_sats: 10, idempotency_key: 'leak-test-pay' }],
  ]
  for (const [toolName, args] of calls) {
    const res = await runTool(f, toolName, args)
    const serialized = JSON.stringify(res)
    assert.ok(!serialized.includes(token), `${toolName} value leaked token: ${serialized}`)
    const text = renderTool(f, toolName, args, res)
    assert.ok(!text.includes(token), `${toolName} render leaked token: ${text}`)
    assert.ok(!/bearer_token|private_key|child_token/.test(serialized))
  }
})

test('transport timeout returns treasury_timeout, destroys socket and NEVER retries POST', async (t) => {
  const srv = await startUdsServer(t, (req) => {
    if (req.url === '/v1/me') return { delayMs: 2000, body: { ok: true, result: {} } }
    return { neverRespond: true } // simulate hung transaction server
  })
  const f = mount(t, { serviceUrl: srv.serviceUrl, timeoutMs: 120 })

  const start = Date.now()
  const payRes = await runTool(f, 'treasury_pay', { to_account_id: 'acct_' + 'd'.repeat(32), amount_sats: 1000, idempotency_key: 'pay:timeout-unique-1' })
  const elapsed = Date.now() - start
  assert.equal(payRes.ok, false)
  assert.equal(payRes.error.code, 'treasury_timeout')
  assert.match(payRes.error.message, /UNKNOWN/)
  assert.match(payRes.error.message, /SAME idempotency_key/)
  assert.ok(elapsed < 1500, `timeout took too long: ${elapsed}ms`)

  // Give the server a moment to observe socket close from client destroy.
  await new Promise((r) => setTimeout(r, 100))
  assert.equal(srv.requests.length, 1, 'plugin must never retry POST itself after timeout')
  assert.equal(srv.closedByClient.length, 1, 'client destroyed/aborted the HTTP connection on timeout')

  const allocRes = await runTool(f, 'treasury_allocate', { child_ref: 'k-timeout', amount_sats: 500, idempotency_key: 'alloc:timeout-1' })
  assert.equal(allocRes.ok, false)
  assert.equal(allocRes.error.code, 'treasury_timeout')
  assert.equal(srv.requests.length, 2, 'still exactly one request per call')

  const readRes = await runTool(f, 'treasury_balance', {})
  assert.equal(readRes.ok, false)
  assert.equal(readRes.error.code, 'treasury_timeout')
  assert.equal(srv.requests.length, 3)

  const text = renderTool(f, 'treasury_pay', {}, payRes)
  assert.match(text, /treasury_timeout/)
})

test('oversize responses and maxResultBytes boundary enforced exactly', async (t) => {
  const bigSrv = await startUdsServer(t, () => ({ raw: JSON.stringify({ ok: true, result: { label: 'x'.repeat(40000) } }) }))
  const fDefault = mount(t, { serviceUrl: bigSrv.serviceUrl })
  const r1 = await runTool(fDefault, 'treasury_balance', {})
  assert.equal(r1.ok, false)
  assert.equal(r1.error.code, 'treasury_response_too_large')

  const bigResult = { ok: true, result: { account: { label: 'y'.repeat(300), balance_sats: 5, available_sats: 5 } } }
  const exactJson = JSON.stringify(bigResult)
  const byteLen = Buffer.byteLength(exactJson, 'utf8')
  let served = bigResult
  const capSrv = await startUdsServer(t, () => ({ raw: JSON.stringify(served) }))
  assert.equal(Buffer.byteLength(JSON.stringify(served)), byteLen)

  const fExact = mount(t, { serviceUrl: capSrv.serviceUrl, maxResultBytes: byteLen })
  const okRes = await runTool(fExact, 'treasury_balance', {})
  assert.equal(okRes.ok, true, `body of exactly maxResultBytes=${byteLen} must succeed`)

  const fOneLess = mount(t, { serviceUrl: capSrv.serviceUrl, maxResultBytes: byteLen - 1 })
  const tooBig = await runTool(fOneLess, 'treasury_balance', {})
  assert.equal(tooBig.ok, false)
  assert.equal(tooBig.error.code, 'treasury_response_too_large')

  // Chunked streaming without Content-Length also respects maxResultBytes.
  const chunkSrv = await startUdsServer(t, () => ({ chunked: true, raw: exactJson }))
  const fChunk = mount(t, { serviceUrl: chunkSrv.serviceUrl, maxResultBytes: 128 })
  const chunkRes = await runTool(fChunk, 'treasury_balance', {})
  assert.equal(chunkRes.ok, false)
  assert.equal(chunkRes.error.code, 'treasury_response_too_large')
  void served
})

test('missing or malformed token env returns clean error with zero HTTP and custom tokenEnv works', async (t) => {
  const srv = await startUdsServer(t, () => ({ body: { ok: true, result: { account: { available_sats: 1, balance_sats: 1 } } } }))
  const fMissing = mount(t, { serviceUrl: srv.serviceUrl }, { token: null })
  const missing = await runTool(fMissing, 'treasury_balance', {})
  assert.equal(missing.ok, false)
  assert.equal(missing.error.code, 'token_missing')
  assert.ok(missing.error.message.includes('TREASURY_ACCOUNT_TOKEN'))
  assert.equal(srv.requests.length, 0)

  const fBad = mount(t, { serviceUrl: srv.serviceUrl }, { token: 'bad token\nwith newline' })
  const bad = await runTool(fBad, 'treasury_balance', {})
  assert.equal(bad.ok, false)
  assert.equal(bad.error.code, 'token_invalid')
  assert.ok(!JSON.stringify(bad).includes('with newline'))
  assert.equal(srv.requests.length, 0)

  const fCustom = mount(t, { serviceUrl: srv.serviceUrl, tokenEnv: 'MY_CUSTOM_TREASURY_ENV' }, { token: ALT_TOKEN })
  const ok = await runTool(fCustom, 'treasury_balance', {})
  assert.equal(ok.ok, true)
  assert.equal(srv.requests.length, 1)
  assert.equal(srv.requests[0].authorization, `Bearer ${ALT_TOKEN}`)
  assert.ok(!JSON.stringify(ok).includes(ALT_TOKEN))
})

test('treasury_attest: exact body keys, projection, never returns private key, strict validation', async (t) => {
  const srv = await startUdsServer(t, (req) => ({
    body: {
      ok: true,
      result: {
        ...req.body,
        account_id: 'acct_' + '7'.repeat(32),
        pubkey_xonly: 'ab'.repeat(32),
        timestamp_unix_ms: 1799000000000,
        nonce_hex: '01'.repeat(16),
        digest_hex: 'cd'.repeat(32),
        signature_hex: 'ef'.repeat(64),
        domain: 'agentos-treasury-attest-v1',
        private_key: 'never-return-this',
      },
    },
  }))
  const f = mount(t, { serviceUrl: srv.serviceUrl })
  const args = { statement: 'invoice for compute batch 42', amount_sats: 21000, purpose: 'compute-invoice' }
  const res = await runTool(f, 'treasury_attest', args)
  assert.equal(res.ok, true)
  assert.deepEqual(res, {
    ok: true,
    account_id: 'acct_' + '7'.repeat(32),
    pubkey_xonly: 'ab'.repeat(32),
    statement: 'invoice for compute batch 42',
    amount_sats: 21000,
    purpose: 'compute-invoice',
    timestamp_unix_ms: 1799000000000,
    nonce_hex: '01'.repeat(16),
    digest_hex: 'cd'.repeat(32),
    signature_hex: 'ef'.repeat(64),
    domain: 'agentos-treasury-attest-v1',
  })
  assert.equal(srv.requests[0].method, 'POST')
  assert.equal(srv.requests[0].url, '/v1/attest')
  assert.deepEqual(srv.requests[0].body, args)
  assert.ok(!('private_key' in res))
  const text = renderTool(f, 'treasury_attest', args, res)
  assert.ok(text.includes('cd'.repeat(32)))
  assert.ok(text.includes('21000 sats'))

  // Optional fields omitted -> body only { statement }.
  const onlyStmt = await runTool(f, 'treasury_attest', { statement: 'hello' })
  assert.equal(onlyStmt.ok, true)
  assert.deepEqual(srv.requests[1].body, { statement: 'hello' })
  assert.equal(onlyStmt.amount_sats, undefined)
  assert.equal(onlyStmt.purpose, undefined)

  const before = srv.requests.length
  const badCases = [
    { statement: '' },
    { statement: '   ' },
    { statement: 'x'.repeat(1001) },
    { statement: 42 },
    { statement: 'ok', amount_sats: true },
    { statement: 'ok', amount_sats: 0 },
    { statement: 'ok', purpose: 'p'.repeat(201) },
    { statement: 'ok', purpose: 99 },
    { statement: 'ok', payee_or_purpose: 'merchant' },
    { statement: 'ok', sign_digest: 'ab'.repeat(32) },
    { statement: 'ok', raw_digest: 'ab'.repeat(32) },
  ]
  for (const c of badCases) {
    const bad = await runTool(f, 'treasury_attest', c)
    assert.equal(bad.ok, false)
    assert.equal(bad.error.code, 'bad_request')
  }
  assert.equal(srv.requests.length, before, 'invalid attest calls make zero HTTP requests')
  assert.match(f.tools.get('treasury_attest').description, /domain-separated BIP-340/)
  assert.match(f.tools.get('treasury_attest').description, /NOT a generic hash/)
})

test('guard rejects authority keys and extra fields with dsh-knowledge refusal protocol', async () => {
  const f = fakeCtx()
  apply(f.ctx, { serviceUrl: 'unix:/run/agent-native-os/treasury/treasury.sock' })
  assert.equal(f.guards.length, 1)
  const guard = f.guards[0]

  for (const toolName of ['treasury_pay', 'treasury_allocate', 'treasury_attest', 'treasury_balance', 'treasury_overview']) {
    for (const key of [...FORBIDDEN_AUTHORITY_KEYS, 'unexpected_field_xyz']) {
      const d = guard({ name: toolName, arguments: { [key]: 'x' } })
      assert.ok(d !== undefined, `${toolName} guard must reject ${key}`)
      assert.equal(typeof d.reason, 'string')
      assert.match(d.reason, /bad_request/)
      assert.deepEqual(d.info, { name: 'TreasuryArgumentDenied', code: 'bad_request' })
    }
    const nullDeny = guard({ name: toolName, arguments: null })
    assert.ok(nullDeny !== undefined && nullDeny.info.code === 'bad_request')
  }

  // Valid args pass guard, other tools untouched.
  assert.equal(guard({ name: 'treasury_pay', arguments: { to_account_id: 'acct_' + '1'.repeat(32), amount_sats: 10, idempotency_key: 'k-12345678' } }), undefined)
  assert.equal(guard({ name: 'bash', arguments: { account_id: 'acct_' + '1'.repeat(32), role: 'admin' } }), undefined)
})

test('caller abort signal (exec.signal) aborts cleanly with treasury_aborted', async (t) => {
  const srv = await startUdsServer(t, () => ({ neverRespond: true }))
  const f = mount(t, { serviceUrl: srv.serviceUrl, timeoutMs: 5000 })
  const ac = new AbortController()
  const p = runTool(f, 'treasury_pay', { to_account_id: 'acct_' + 'd'.repeat(32), amount_sats: 100, idempotency_key: 'pay:abort-1' }, { signal: ac.signal })
  setTimeout(() => ac.abort(), 30)
  const res = await p
  assert.equal(res.ok, false)
  assert.equal(res.error.code, 'treasury_aborted')
})

test('loopback http://127.0.0.1 and http://localhost transport works', async (t) => {
  const seen = []
  const server = http.createServer((req, res) => {
    const chunks = []
    req.on('data', (c) => chunks.push(c))
    req.on('end', () => {
      seen.push({ method: req.method, url: req.url, auth: req.headers.authorization, host: req.headers.host })
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ ok: true, result: { account: { balance_sats: 42, available_sats: 42 } } }))
    })
  })
  await new Promise((r) => server.listen(0, '127.0.0.1', r))
  const { port } = server.address()
  t.after(async () => { await new Promise((r) => server.close(r)) })

  for (const host of ['127.0.0.1', 'localhost']) {
    const f = mount(t, { serviceUrl: `http://${host}:${port}` })
    const res = await runTool(f, 'treasury_balance', {})
    assert.equal(res.ok, true)
    assert.equal(res.available_sats, 42)
  }
  assert.equal(seen.length, 2)
  for (const s of seen) {
    assert.equal(s.method, 'GET')
    assert.equal(s.url, '/v1/me')
    assert.equal(s.auth, `Bearer ${TOKEN}`)
  }
})

test('connection refused to missing socket returns treasury_unreachable without crashing', async (t) => {
  const missingSock = path.join(TMP_ROOT, 'does-not-exist.sock')
  const f = mount(t, { serviceUrl: `unix:${missingSock}`, timeoutMs: 1000 })
  const res = await runTool(f, 'treasury_balance', {})
  assert.equal(res.ok, false)
  assert.equal(res.error.code, 'treasury_unreachable')
  assert.ok(!JSON.stringify(res).includes(TOKEN))
})
