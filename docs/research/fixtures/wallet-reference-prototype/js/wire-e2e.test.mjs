import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
const { defineTool, validateJsonSchemaValue } = await import(process.env.DSH_TOOLS_ENTRY
  || 'file:///home/kirakira/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-tools/lib/index.js')
import { createUnixWalletTransport } from './wire-transport.mjs'
import { buildWalletTools } from './tools.mjs'
import { startMockWalletdUnix } from './mock-walletd.mjs'

const PAY_TO = '0x209693BC6Afc0C5328bA36FaF03C514EF312287C'

async function bootCase(approvalImpl) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'w-uds-test-'))
  const sock = path.join(dir, 'w.sock')
  const mock = await startMockWalletdUnix(sock)
  const transport = createUnixWalletTransport({ socketPath: sock, resolveToken: () => 'good-worker-token' })
  const ctx = { get: (name) => (name === 'approval' ? approvalImpl : undefined) }
  const [quoteTool, execTool] = buildWalletTools(defineTool, ctx, transport)
  const close = async () => {
    await new Promise((res) => mock.server.close(res))
    fs.rmSync(dir, { recursive: true, force: true })
  }
  return { dir, sock, mock, transport, quoteTool, execTool, close }
}

test('end-to-end over real Unix socket HTTP: auth scoped quotes, atomic idempotency under concurrent retries, decimal exact math', async () => {
  const allowImpl = { async request() { return 'allowed-once' } }
  const h = await bootCase(allowImpl)
  try {
    const q = await h.quoteTool.execute({ network: 'eip155:84532', asset: 'USDC', payTo: PAY_TO, amount_atomic: '1500000' }, { signal: AbortSignal.timeout(5000) })
    assert.deepEqual(validateJsonSchemaValue(h.quoteTool.output.schema, q, ''), [])
    assert.equal(q.formattedAmount, '1.500000 USDC')
    assert.deepEqual(validateJsonSchemaValue(h.quoteTool.output.schema, q, ''), [])

    const exec1 = { agent: { name: 'root' }, callId: 'call-auto', signal: AbortSignal.timeout(5_000) }
    const res1 = await h.execTool.execute({ quote_id: q.quoteId }, exec1)
    const resRetry = await h.execTool.execute({ quote_id: q.quoteId }, exec1)
    assert.equal(res1.state, 'SETTLED')
    assert.equal(res1.txHash, resRetry.txHash)
    assert.deepEqual(validateJsonSchemaValue(h.execTool.output.schema, res1, ''), [])

    // Concurrent duplicate calls on a brand-new auto quote -> server joins in-flight work -> one on-chain broadcast.
    const qConcurrent = await h.quoteTool.execute({ network: 'eip155:84532', asset: 'USDC', payTo: PAY_TO, amount_atomic: '2000000' }, {})
    const [parA, parB] = await Promise.all([
      h.execTool.execute({ quote_id: qConcurrent.quoteId }, exec1),
      h.execTool.execute({ quote_id: qConcurrent.quoteId }, exec1),
    ])
    assert.equal(parA.txHash, parB.txHash)
    assert.equal(h.mock.state.broadcasts, 2) // one broadcast for first quote + exactly one for concurrent quote!
  } finally {
    await h.close()
  }
})

test('human-required quote over Unix socket: subagent policy reject never broadcasts; human allowed-once broadcasts once', async () => {
  let policyBehavior = 'rejected'
  const h = await bootCase({ async request() { return policyBehavior } })
  try {
    const q = await h.quoteTool.execute({ network: 'eip155:84532', asset: 'USDC', payTo: PAY_TO, amount_atomic: '10000000' }, {})
    assert.equal(q.requiresHumanReview, true)
    const deny = await h.execTool.execute({ quote_id: q.quoteId }, { agent: { name: 'subagent' }, callId: 'c1', signal: AbortSignal.timeout(5_000) })
    assert.equal(deny.state, 'DENIED_APPROVAL_REJECTED')
    assert.equal(h.mock.state.broadcasts, 0) // never touched chain

    policyBehavior = 'allowed-once' // human interaction came via independent root confirmation
    const okOut = await h.execTool.execute({ quote_id: q.quoteId }, { agent: { name: 'root' }, callId: 'c2', signal: AbortSignal.timeout(5_000) })
    assert.equal(okOut.state, 'SETTLED')
    assert.ok(okOut.txHash.startsWith('0x') && okOut.txHash.length === 66)
    assert.equal(h.mock.state.broadcasts, 1)
    assert.deepEqual(validateJsonSchemaValue(h.execTool.output.schema, okOut, ''), [])
  } finally {
    await h.close()
  }
})

test('socket authentication is mandatory; foreign or unauthenticated curl-like calls fail with strict error code', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'w-auth-test-'))
  const sock = path.join(dir, 'w.sock')
  const mock = await startMockWalletdUnix(sock)
  try {
    const stranger = createUnixWalletTransport({ socketPath: sock, resolveToken: () => 'stolen-or-random-token' })
    await assert.rejects(
      stranger.getQuote('q-test-0001'),
      (err) => err.message === 'UNAUTHORIZED' && err.httpStatus === 401,
    )
    await assert.rejects(stranger.getQuote('../../etc/passwd'), /INVALID_QUOTE_ID_FORMAT/)
  } finally {
    await new Promise((r) => mock.server.close(r))
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
