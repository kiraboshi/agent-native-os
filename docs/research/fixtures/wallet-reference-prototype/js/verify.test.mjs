import test from 'node:test'
import assert from 'node:assert/strict'
const { defineTool, validateJsonSchemaValue } = await import(process.env.DSH_TOOLS_ENTRY
  || 'file:///home/kirakira/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-tools/lib/index.js')
import { guardDecision } from './guard.mjs'
import { buildWalletTools } from './tools.mjs'

const VALID_TO = '0x209693BC6Afc0C5328bA36FaF03C514EF312287C'
const FUTURE = () => new Date(Date.now() + 120_000).toISOString()

function makeHarness({ outcome = 'allowed-once', approvalMissing = false, overrideQuotes = {} } = {}) {
  const quotes = Object.assign({
    'q-auto': { quoteId: 'q-auto', quoteDigest: 'a'.repeat(64), expiresAt: FUTURE(), formattedAmount: '1.00', payer: '0x1111111111111111111111111111111111111111', network: 'eip155:84532', payTo: VALID_TO, amount_atomic: '1000000', requiresHumanReview: false },
    'q-human': { quoteId: 'q-human', quoteDigest: 'b'.repeat(64), expiresAt: FUTURE(), formattedAmount: '25.00', payer: '0x1111111111111111111111111111111111111111', network: 'eip155:84532', payTo: VALID_TO, amount_atomic: '25000000', requiresHumanReview: true },
  }, overrideQuotes)
  const stats = { createQuote: 0, getQuote: 0, settle: 0, approval: 0 }
  const approval = {
    async request(req) {
      stats.approval++
      assert.equal(req.toolName, 'wallet_execute_payment')
      assert.equal(req.callId, 'call-42')
      assert.ok(req.signal && typeof req.signal.aborted === 'boolean')
      return outcome
    },
  }
  const transport = {
    async createQuote(body, _sig) {
      stats.createQuote++
      for (const k of Object.keys(body)) assert.ok(['network', 'asset', 'payTo', 'amountAtomic', 'resourceUrl'].includes(k))
      return quotes['q-human']
    },
    async getQuote(id, _sig) { stats.getQuote++; return structuredClone(quotes[id]) },
    async executeQuote(id, digest, _sig) {
      stats.settle++
      return { quoteId: id, state: 'SETTLED', txHash: '0x' + digest.slice(0, 16).padEnd(64, '0') }
    },
  }
  const ctx = { get: (k) => (!approvalMissing && k === 'approval' ? approval : undefined) }
  const tools = buildWalletTools(defineTool, ctx, transport)
  return { quoteTool: tools[0], execTool: tools[1], stats, approval, transport, ctx }
}

test('guard blocks shell widening, PTC nested payment calls, and unknown MCP wallet tools', () => {
  assert.equal(guardDecision({ name: 'bash', arguments: {} }), undefined)
  const dShell = guardDecision({ name: 'bash', arguments: { sandbox_permissions: 'danger-full-access' } })
  assert.equal(dShell.info.code, 'SHELL_SANDBOX_WIDENING_FORBIDDEN')
  const ptc = guardDecision({ name: 'wallet_execute_payment', arguments: { quote_id: 'q' }, parent: { token: {}, host: undefined } })
  assert.equal(ptc.info.code, 'PTC_PAYMENT_EXECUTION_FORBIDDEN')
  const mcpBad = guardDecision({ name: 'mcp__wallet__admin_reinitialize_keys', arguments: {} }, { allowMcp: true })
  assert.equal(mcpBad.info.code, 'MCP_WALLET_TOOL_NOT_ALLOWLISTED')
  const mcpGood = guardDecision({ name: 'mcp__wallet__wallet_payment_status', arguments: {} }, { allowMcp: true })
  assert.equal(mcpGood, undefined)
  assert.equal(guardDecision({ name: 'mcp__wallet__wallet_payment_status', arguments: {} }, { allowMcp: false }).info.code, 'MCP_WALLET_TOOL_NOT_ALLOWLISTED')
})

test('quote tool uses closed key check, ignores NO extra root keys, and builds exact DTO', async () => {
  const h = makeHarness()
  const quoted = await h.quoteTool.execute({ network: 'eip155:84532', asset: 'USDC', payTo: VALID_TO, amount_atomic: '1000000' }, {})
  assert.deepEqual(validateJsonSchemaValue(h.quoteTool.output.schema, quoted, ''), [])
  assert.deepEqual(Object.keys(quoted).sort(), ['amountAtomic', 'expiresAt', 'formattedAmount', 'network', 'payTo', 'quoteDigest', 'quoteId', 'requiresHumanReview'].sort())
  await assert.rejects(h.quoteTool.execute({ network: 'eip155:84532', asset: 'USDC', payTo: VALID_TO, amount_atomic: '10000', principal_id: 'attacker' }, {}), /UNEXPECTED_ARGUMENT_KEY_principal_id/)
  await assert.rejects(h.quoteTool.execute({ network: 'eip155:84532', asset: 'USDC', payTo: VALID_TO, amount_atomic: '1e3' }, {}), /INVALID_AMOUNT_ATOMIC/)
  assert.equal(h.stats.createQuote, 1)
})

test('wallet_execute_payment rejects any recipient/amount override even though DSH param root is open', async () => {
  const h = makeHarness()
  await assert.rejects(h.execTool.execute({ quote_id: 'q-auto', amount_atomic: '999999999', payTo: VALID_TO }, {}), /UNEXPECTED_ARGUMENT_KEY_/)
  assert.equal(h.stats.getQuote, 0)
  assert.equal(h.stats.settle, 0)
})

test('auto-executed pre-approved allowance skips human prompt and returns schema-valid status', async () => {
  const h = makeHarness()
  const out = await h.execTool.execute({ quote_id: 'q-auto' }, { signal: AbortSignal.timeout(5000) })
  assert.equal(h.stats.approval, 0)
  assert.equal(h.stats.settle, 1)
  assert.equal(out.state, 'SETTLED')
  assert.deepEqual(validateJsonSchemaValue(h.execTool.output.schema, out, ''), [])
})

test('human-approval allowed-once settles exact server quoteDigest and passes full digest to UI reason', async () => {
  let seenReason = ''
  let seenDisplay = ''
  const h = makeHarness()
  const custom = makeHarness({ outcome: 'allowed-once' })
  custom.ctx.get = (k) => k === 'approval' ? {
    async request(req) { seenReason = req.reason; seenDisplay = req.displayReason.en; return 'allowed-once' },
  } : undefined
  // Build fresh tools bound to custom get('approval')
  const { buildWalletTools: build } = await import('./tools.mjs')
  const [, t] = build(defineTool, custom.ctx, custom.transport)
  const out = await t.execute({ quote_id: 'q-human' }, { agent: { name: 'root' }, callId: 'call-42', signal: AbortSignal.timeout(10_000) })
  assert.ok(seenReason.includes('b'.repeat(64)) && seenReason.includes(VALID_TO))
  assert.ok(seenDisplay.includes(VALID_TO))
  assert.equal(custom.stats.settle, 1)
  assert.equal(out.state, 'SETTLED')
  assert.deepEqual(validateJsonSchemaValue(t.output.schema, out, ''), [])
  void h
})

test('subagent/never-policy reject, unavailable answerer, cancel, rogue answer, missing service, and no-agent all fail closed without settling', async () => {
  for (const badOutcome of ['rejected', 'unavailable', 'cancelled', 'approved']) {
    const h = makeHarness({ outcome: badOutcome })
    const args = { quote_id: 'q-human' }
    const exec = { agent: { name: 'subagent-pinned-never' }, callId: 'call-42', signal: AbortSignal.timeout(5000) }
    const out = await h.execTool.execute(args, exec)
    assert.equal(h.stats.settle, 0, `outcome ${badOutcome} must not settle`)
    assert.equal(out.txHash, '')
    assert.ok(out.state.startsWith('DENIED_APPROVAL_'))
    assert.deepEqual(validateJsonSchemaValue(h.execTool.output.schema, out, ''), [])
  }
  const noService = makeHarness({ approvalMissing: true })
  const outNo = await noService.execTool.execute({ quote_id: 'q-human' }, { agent: { name: 'root' }, signal: AbortSignal.timeout(5000) })
  assert.equal(noService.stats.settle, 0)
  assert.equal(outNo.state, 'APPROVAL_SERVICE_UNAVAILABLE')
  const hThrew = makeHarness()
  const exTool = buildThrowingTool(hThrew)
  const outThrew = await exTool.execute({ quote_id: 'q-human' }, { agent: { name: 'root' }, signal: AbortSignal.timeout(5000) })
  assert.equal(hThrew.stats.settle, 0)
  assert.equal(outThrew.state, 'DENIED_APPROVAL_UNAVAILABLE')
  const noAgent = makeHarness()
  const outNone = await noAgent.execTool.execute({ quote_id: 'q-human' }, { signal: AbortSignal.timeout(5000) })
  assert.equal(noAgent.stats.settle, 0)
  assert.equal(outNone.state, 'HUMAN_REQUIRED_WITHOUT_AGENT')
})

function buildThrowingTool(h) {
  const stored = {
    quoteId: 'q-human', quoteDigest: 'b'.repeat(64), expiresAt: FUTURE(),
    formattedAmount: '25.00', network: 'eip155:84532', amount_atomic: '25000000',
    payTo: VALID_TO, requiresHumanReview: true,
  }
  const clientTransport = {
    async createQuote() { h.stats.createQuote++; return structuredClone(stored) },
    async getQuote() { h.stats.getQuote++; return structuredClone(stored) },
    async executeQuote(id) {
      h.stats.settle++
      return { quoteId: id, state: 'SETTLED', txHash: '0x' + 'e'.repeat(64) }
    },
  }
  const ctxThrow = {
    get: (name) => name === 'approval' ? {
      async request() { throw new Error('no turn open or audit append failed') },
    } : undefined,
  }
  const tools = buildWalletTools(defineTool, ctxThrow, clientTransport)
  return tools[1]
}
