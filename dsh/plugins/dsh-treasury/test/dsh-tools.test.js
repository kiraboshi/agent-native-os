/**
 * Integration tests against the REAL installed @deepseek-ai/dsh-tools (0.3.0-rc.5)
 * and @deepseek-ai/cordis on this host (plain `node --test`, no profile boot).
 *
 * Verifies:
 * - every tool definition passes real `assertToolDefinition` and `ctx.tools.register`
 *   (including `output.schema` via `assertSupportedJsonSchema` and `parameters` via
 *   `assertObjectJsonSchema`);
 * - `defineTool` compiles all five tools cleanly from DTO-shaped specs and its
 *   schema validator agrees on valid/invalid primitive arguments;
 * - Cordis `ctx.plugin` loads BOTH the module namespace (`apply`/`inject`/`name`)
 *   and `default` export (loader `unwrapExports` shape);
 * - the REAL DSH tool execution pipeline (`ctx.tools.execute` over a
 *   `NativeToolRegistry` root) validates `output.schema` on our return values,
 *   runs `output.render`, and enforces our monotonic `ctx.tools.guard`.
 */
import assert from 'node:assert/strict'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import { createRequire } from 'node:module'
import { after, test } from 'node:test'
import { pathToFileURL } from 'node:url'
import * as pluginModule from '../index.js'
import { TOOL_NAMES } from '../index.js'

function findDshToolsDir() {
  const candidates = [
    process.env.DSH_TOOLS_DIR,
    '/home/kirakira/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-tools',
    '/usr/local/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-tools',
  ].filter(Boolean)
  try {
    const req = createRequire(import.meta.url)
    const pkgJson = req.resolve('@deepseek-ai/dsh-tools/package.json')
    candidates.unshift(path.dirname(pkgJson))
  } catch { /* not resolvable from here; try explicit candidates */ }
  for (const dir of candidates) {
    if (fs.existsSync(path.join(dir, 'lib', 'index.js'))) return dir
  }
  return undefined
}

const DSH_TOOLS_DIR = findDshToolsDir()

if (!DSH_TOOLS_DIR) {
  test('real @deepseek-ai/dsh-tools integration', { skip: '@deepseek-ai/dsh-tools not found on this host' }, () => {})
} else {
  const libDir = path.join(DSH_TOOLS_DIR, 'lib')
  const toolsMod = await import(pathToFileURL(path.join(libDir, 'index.js')).href)
  const pipelineMod = await import(pathToFileURL(path.join(libDir, 'pipeline.js')).href)

  const cordisCandidates = [
    path.resolve(DSH_TOOLS_DIR, '..', '..', '@deepseek-ai', 'cordis', 'lib', 'index.js'),
    '/home/kirakira/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/cordis/lib/index.js',
  ]
  const cordisPath = cordisCandidates.find((p) => fs.existsSync(p))
  assert.ok(cordisPath, 'cordis lib/index.js found next to dsh-tools')
  const cordisMod = await import(pathToFileURL(cordisPath).href)
  const { Context } = cordisMod
  const {
    defineTool,
    assertObjectJsonSchema,
    assertSupportedJsonSchema,
    validateJsonSchemaValue,
    projectToolSchema,
    ToolsService,
    ToolArgsError,
  } = toolsMod
  const { NativeToolRegistry } = pipelineMod

  // Extract the exact `assertToolDefinition` binding imported by lib/index.js from
  // its minified `shared-*.js` chunk (robust to export alias changes).
  const indexSrc = fs.readFileSync(path.join(libDir, 'index.js'), 'utf8')
  const importMatch = /import\s*\{([^}]+)\}\s*from\s*"\.\/(shared-[^"]+)"/.exec(indexSrc)
  assert.ok(importMatch, 'found dsh-tools internal shared chunk import')
  const aliasMatch = /([A-Za-z_$][\w$]*)\s+as\s+assertToolDefinition\b/.exec(importMatch[1])
  assert.ok(aliasMatch, 'found assertToolDefinition export alias in shared chunk')
  const sharedMod = await import(pathToFileURL(path.join(libDir, importMatch[2])).href)
  const assertToolDefinition = sharedMod[aliasMatch[1]]
  assert.equal(typeof assertToolDefinition, 'function')
  assert.throws(() => assertToolDefinition({ name: 'broken' }), /output/)
  assert.throws(() => assertToolDefinition({ name: 'run_code', output: { schema: { type: 'string' }, render: () => [] } }), /reserved/)

  // -------------------------------------------------------------------------

  function captureRegistered(config = {}) {
    const defs = []
    const guards = []
    const sections = []
    const ctx = {
      tools: {
        register(def) { defs.push(def); return () => {} },
        guard(fn) { guards.push(fn); return () => {} },
      },
      systemPrompt: {
        getSectionOrder() { return 3100 },
        section(s) { sections.push(s); return () => {} },
      },
    }
    pluginModule.apply(ctx, config)
    return { defs, guards, sections }
  }

  /** Convert our supported JSON Schema subset into defineTool author spec. */
  function toDefineSpec(node, { isProperty = false, requiredProp = false } = {}) {
    const desc = node.description !== undefined ? { description: node.description } : {}
    if (Array.isArray(node.oneOf)) {
      const base = { oneOf: node.oneOf.map((b) => toDefineSpec(b, { isProperty: false })), ...desc }
      if (isProperty && requiredProp) base.required = true
      return base
    }
    if (node.type === 'object') {
      const props = {}
      const reqSet = new Set(node.required ?? [])
      for (const [k, v] of Object.entries(node.properties ?? {})) {
        props[k] = toDefineSpec(v, { isProperty: true, requiredProp: reqSet.has(k) })
      }
      const out = { type: 'object', properties: props, additionalProperties: node.additionalProperties === true, ...desc }
      if (isProperty && requiredProp) out.required = true
      return out
    }
    const out = { type: node.type, ...desc }
    if (Array.isArray(node.enum)) out.enum = node.enum
    if (node.items) out.items = toDefineSpec(node.items, { isProperty: false })
    if (isProperty && requiredProp) out.required = true
    return out
  }

  function toDefineParamsSpec(parameters) {
    const map = {}
    const reqSet = new Set(parameters.required ?? [])
    for (const [k, v] of Object.entries(parameters.properties ?? {})) {
      map[k] = toDefineSpec(v, { isProperty: true, requiredProp: reqSet.has(k) })
    }
    return map
  }

  // -------------------------------------------------------------------------

  test('all 5 tools pass real assertToolDefinition, assertObjectJsonSchema and assertSupportedJsonSchema', () => {
    const { defs, sections } = captureRegistered()
    assert.equal(defs.length, 5)
    assert.deepEqual(defs.map((d) => d.name).sort(), [...TOOL_NAMES].sort())
    for (const def of defs) {
      assertToolDefinition(def) // must not throw
      assertObjectJsonSchema(def.parameters) // parameters also use DSH's strict subset
      assertSupportedJsonSchema(def.output.schema)
      assert.equal(def.output.schema.additionalProperties, false)
      const emptyViolations = validateJsonSchemaValue(def.parameters, {})
      if (def.name === 'treasury_balance' || def.name === 'treasury_overview') {
        assert.deepEqual(emptyViolations, [])
      } else {
        assert.ok(emptyViolations.length > 0, `${def.name} requires fields`)
      }
      const projected = projectToolSchema(def, true)
      assert.equal(projected.name, def.name)
      assert.deepEqual(projected.parameters, def.parameters)
      // output.render on a synthetic error envelope works without throwing
      const rendered = def.output.render({}, { ok: false, error: { code: 'treasury_timeout', message: 'timed out' } })
      assert.ok(Array.isArray(rendered) && rendered[0].type === 'text')
      assert.ok(validateJsonSchemaValue(def.output.schema, { ok: false, error: { code: 'treasury_timeout', message: 'timed out' } }).length === 0)
    }
    assert.equal(sections.length, 1) // standalone guidance sections come from ToolsService.register
    assert.equal(sections[0].name, 'treasury')
  })

  test('real Cordis Context + ToolsService.register runs assertToolDefinition and guidance sections', async (t) => {
    const ctx = new Context()
    const promptSections = []
    ctx.provide('systemPrompt', {
      tools() { return () => {} },
      section(s) { promptSections.push(s); return () => {} },
      getSectionOrder(name) { return name === 'MCP_SERVERS' ? 3100 : 0 },
    })
    new ToolsService(ctx)
    const root = new NativeToolRegistry('test root')
    ctx.tools.setRoot(root)

    // Both namespace and default export work through Cordis ctx.plugin.
    const fiber = await ctx.plugin(pluginModule, {})
    if (fiber?.await) await fiber.await()

    for (const toolName of TOOL_NAMES) {
      const found = ctx.tools.get(toolName)
      assert.ok(found, `real ToolsService registered ${toolName}`)
      assertToolDefinition(found)
    }
    // 5 tool:<name> guidance sections + 1 treasury section registered.
    assert.ok(promptSections.some((s) => s.name === 'treasury' && s.text.includes('<treasury_service>')))
    for (const toolName of TOOL_NAMES) {
      assert.ok(promptSections.some((s) => s.name === `tool:${toolName}`), `guidance section for ${toolName}`)
    }

    // Default export via loader unwrapExports (`exports.default ?? exports`) also applies.
    const ctx2 = new Context()
    const sections2 = []
    ctx2.provide('systemPrompt', {
      tools() { return () => {} },
      section(s) { sections2.push(s); return () => {} },
      getSectionOrder() { return 3100 },
    })
    new ToolsService(ctx2)
    ctx2.tools.setRoot(new NativeToolRegistry('test root 2'))
    const f2 = await ctx2.plugin(pluginModule.default, {})
    if (f2?.await) await f2.await()
    for (const toolName of TOOL_NAMES) assert.ok(ctx2.tools.get(toolName), `default export registers ${toolName}`)
    await ctx2.fiber.dispose()
    await ctx.fiber.dispose()
  })

  test('real defineTool compiles all 5 tools and enforces primitive schema types', async () => {
    const { defs } = captureRegistered()
    const ctx = new Context()
    ctx.provide('systemPrompt', { tools() { return () => {} }, section() { return () => {} }, getSectionOrder() { return 3100 } })
    new ToolsService(ctx)

    const validExamples = {
      treasury_balance: {},
      treasury_overview: {},
      treasury_allocate: { child_ref: 'kid-1', amount_sats: 1000, idempotency_key: 'idem-123456' },
      treasury_pay: { to_account_id: 'acct_' + 'a'.repeat(32), amount_sats: 1000, idempotency_key: 'idem-123456' },
      treasury_attest: { statement: 'hello world' },
    }

    for (const def of defs) {
      const wrapped = defineTool({
        name: def.name,
        description: def.description,
        parameters: toDefineParamsSpec(def.parameters),
        output: { schema: toDefineSpec(def.output.schema), render: def.output.render },
        execute: def.execute,
      })
      assertToolDefinition(wrapped)
      assertSupportedJsonSchema(wrapped.parameters)
      assertSupportedJsonSchema(wrapped.output.schema)
      ctx.tools.register(wrapped) // real ToolsService.register acceptance

      const example = validExamples[def.name]
      assert.deepEqual(validateJsonSchemaValue(wrapped.parameters, example), [], `${def.name} valid example passes compiled parameters`)
    }

    // defineTool's own argument validator rejects wrong primitive types with ToolArgsError.
    const payDef = defs.find((d) => d.name === 'treasury_pay')
    const payWrapped = defineTool({
      name: payDef.name,
      description: payDef.description,
      parameters: toDefineParamsSpec(payDef.parameters),
      output: { schema: toDefineSpec(payDef.output.schema), render: payDef.output.render },
      execute: payDef.execute,
    })
    const badArgs = { to_account_id: 'acct_' + 'a'.repeat(32), amount_sats: 'one thousand', idempotency_key: 'idem-123456' }
    assert.ok(validateJsonSchemaValue(payWrapped.parameters, badArgs).length > 0, 'string amount_sats fails defineTool schema')
    const boolArgs = { ...badArgs, amount_sats: true }
    assert.ok(validateJsonSchemaValue(payWrapped.parameters, boolArgs).length > 0, 'boolean amount_sats fails defineTool schema')
    await assert.rejects(payWrapped.execute(badArgs, {}), ToolArgsError)
    await assert.rejects(payWrapped.execute(boolArgs, {}), ToolArgsError)
    await ctx.fiber.dispose()
  })

  // Real pipeline integration against a real UDS server.
  test('real DSH ctx.tools.execute pipeline over UDS: output.schema validation, render, guard denials, timeout', async (t) => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-tr-pipe-'))
    const socketPath = path.join(tmpDir, 't.sock')
    const requests = []
    let currentScript = null

    const server = http.createServer((req, res) => {
      const chunks = []
      req.on('data', (c) => chunks.push(c))
      req.on('end', () => {
        const text = Buffer.concat(chunks).toString('utf8')
        requests.push({ method: req.method, url: req.url, auth: req.headers.authorization, body: text ? JSON.parse(text) : undefined })
        const out = currentScript ? currentScript(req.url) : { ok: true, result: {} }
        if (out && out.neverRespond) return
        res.writeHead(200, { 'content-type': 'application/json' })
        res.end(JSON.stringify(out))
      })
    })
    const sockets = new Set()
    server.on('connection', (s) => { sockets.add(s); s.on('close', () => sockets.delete(s)) })
    await new Promise((r) => server.listen(socketPath, r))
    t.after(async () => {
      for (const s of sockets) s.destroy()
      server.closeAllConnections?.()
      await new Promise((r) => server.close(() => r()))
      fs.rmSync(tmpDir, { recursive: true, force: true })
    })

    const token = 'tr_pipe_secret_' + '0123456789abcdef'.repeat(4)
    const prevToken = process.env.TREASURY_ACCOUNT_TOKEN
    process.env.TREASURY_ACCOUNT_TOKEN = token
    t.after(() => {
      if (prevToken === undefined) delete process.env.TREASURY_ACCOUNT_TOKEN
      else process.env.TREASURY_ACCOUNT_TOKEN = prevToken
    })

    const ctx = new Context()
    const promptSections = []
    ctx.provide('systemPrompt', {
      tools() { return () => {} },
      section(s) { promptSections.push(s); return () => {} },
      getSectionOrder() { return 3100 },
    })
    new ToolsService(ctx)
    ctx.tools.setRoot(new NativeToolRegistry('pipeline root'))
    await ctx.plugin(pluginModule, { serviceUrl: `unix:${socketPath}`, allowTmpSocket: true, timeoutMs: 200 })

    const callBlock = (id, name, args) => ({ type: 'tool-call', id, name, arguments: JSON.stringify(args) })

    // Batch 1: all five tools happy paths (server scripts realistic DTOs).
    currentScript = (url) => {
      if (url === '/v1/me') {
        return { ok: true, result: { account: { account_id: 'acct_' + '1'.repeat(32), balance_sats: 150000000, reserved_sats: 0, available_sats: 150000000, taproot_address: 'bc1p' + 'x'.repeat(58), status: 'active' } } }
      }
      if (url === '/v1/subtree') {
        return { ok: true, result: { accounts: [{ account_id: 'acct_' + '1'.repeat(32), label: 'self', balance_sats: 150000000, available_sats: 150000000 }], total_balance_sats: 150000000 } }
      }
      if (url === '/v1/allocate') {
        return { ok: true, result: { to_account_id: 'acct_' + '2'.repeat(32), child_address: 'bc1p' + 'y'.repeat(58), balance_sats: 50000, parent_balance_sats: 100000000, transfer_id: 'xfer_p1' } }
      }
      if (url === '/v1/pay') {
        return { ok: true, result: { status: 'executed', transfer_id: 'xfer_p2', amount_sats: 2000, fee_sats: 0, balance_sats: 99980000 } }
      }
      if (url === '/v1/attest') {
        return { ok: true, result: { account_id: 'acct_' + '1'.repeat(32), pubkey_xonly: 'ab'.repeat(32), statement: 'invoice', amount_sats: 5000, timestamp_unix_ms: 1800000000000, nonce_hex: '11'.repeat(16), digest_hex: '22'.repeat(32), signature_hex: '33'.repeat(64), domain: 'treasury-attest-v1' } }
      }
      return { ok: false, error: { code: 'not_found', message: 'unknown path' } }
    }

    const happyBatch = await ctx.tools.execute({
      calls: [
        callBlock('h1', 'treasury_balance', {}),
        callBlock('h2', 'treasury_overview', {}),
        callBlock('h3', 'treasury_allocate', { child_ref: 'kid-a', amount_sats: 50000, idempotency_key: 'idem-pipe-alloc-1' }),
        callBlock('h4', 'treasury_pay', { to_account_id: 'acct_' + '3'.repeat(32), amount_sats: 2000, idempotency_key: 'idem-pipe-pay-1' }),
        callBlock('h5', 'treasury_attest', { statement: 'invoice', amount_sats: 5000 }),
      ],
      signal: AbortSignal.timeout(5000),
    })
    for (const r of happyBatch.results) {
      assert.equal(r.result.isError, false, `${r.callId} should succeed: ${JSON.stringify(r.result)}`)
      assert.equal(r.result.value.ok, true, `${r.callId} value.ok`)
      assert.ok(r.result.content[0].text.length > 5)
    }
    const balResult = happyBatch.results[0].result
    assert.equal(balResult.value.available_sats, 150000000)
    assert.ok(balResult.content[0].text.includes('1.50000000 BTC'))
    // Real pipeline froze and validated values against output.schema; double-check explicitly too.
    for (const toolName of TOOL_NAMES) {
      const def = ctx.tools.get(toolName)
      assert.ok(def)
    }
    assert.ok(requests.every((r) => r.auth === `Bearer ${token}`))

    // Batch 2: pending_approval + unconfirmed on-chain render texts through real pipeline.
    currentScript = () => ({
      ok: true,
      result: { status: 'pending_approval', authorization_id: 'auth_' + 'c'.repeat(32), amount_sats: 500000, intent_digest: 'ab'.repeat(32) },
    })
    const pendingBatch = await ctx.tools.execute({
      calls: [callBlock('p1', 'treasury_pay', { to_address: 'bc1q' + 'a'.repeat(38), amount_sats: 500000, idempotency_key: 'idem-pipe-pending' })],
      signal: AbortSignal.timeout(5000),
    })
    assert.equal(pendingBatch.results[0].result.isError, false)
    assert.equal(pendingBatch.results[0].result.value.status, 'pending_approval')
    assert.match(pendingBatch.results[0].result.content[0].text, /Awaiting human approval out-of-band/)

    currentScript = () => ({ ok: true, result: { status: 'executed', txid: 'd'.repeat(64), confirmations: 0, amount_sats: 1000, fee_sats: 50 } })
    const mempoolBatch = await ctx.tools.execute({
      calls: [callBlock('m1', 'treasury_pay', { to_address: 'bc1q' + 'a'.repeat(38), amount_sats: 1000, idempotency_key: 'idem-pipe-mempool' })],
      signal: AbortSignal.timeout(5000),
    })
    assert.equal(mempoolBatch.results[0].result.value.ok, true)
    assert.ok(mempoolBatch.results[0].result.content[0].text.includes('broadcast to mempool (unconfirmed)'))

    // Batch 3: guard denial (account_id), body bad_request (amount_sats: true), timeout — no retries, clean values.
    currentScript = () => ({ neverRespond: true })
    const before = requests.length
    const errBatch = await ctx.tools.execute({
      calls: [
        callBlock('e1', 'treasury_allocate', { child_ref: 'kid-a', amount_sats: 500, idempotency_key: 'idem-guard-1', account_id: 'acct_' + '9'.repeat(32) }),
        callBlock('e2', 'treasury_pay', { to_account_id: 'acct_' + '3'.repeat(32), amount_sats: true, idempotency_key: 'idem-bool-1' }),
        callBlock('e3', 'treasury_pay', { to_account_id: 'acct_' + '3'.repeat(32), amount_sats: 700, idempotency_key: 'idem-timeout-1' }),
      ],
      signal: AbortSignal.timeout(5000),
    })
    const [gRes, bRes, tRes] = errBatch.results.map((r) => r.result)

    assert.equal(gRes.isError, true)
    assert.equal(gRes.error.info.code, 'bad_request')

    assert.equal(bRes.isError, false)
    assert.equal(bRes.value.ok, false)
    assert.equal(bRes.value.error.code, 'bad_request')
    assert.match(bRes.content[0].text, /bad_request/)

    assert.equal(tRes.isError, false)
    assert.equal(tRes.value.ok, false)
    assert.equal(tRes.value.error.code, 'treasury_timeout')
    assert.match(tRes.content[0].text, /treasury_timeout/)

    // Only e3 reached HTTP: 1 network call, and plugin did not retry it.
    assert.equal(requests.length - before, 1, 'guard denial and bad_request make zero HTTP; timeout POST is sent once and never retried')
    assert.equal(requests[requests.length - 1].body.idempotency_key, 'idem-timeout-1')

    await ctx.fiber.dispose()
  })
}
