import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import http from 'node:http'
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

function makeQuoteBody(id) {
  return {
    quote_id: id,
    quote_digest: 'd'.repeat(64),
    expires_at: new Date(Date.now() + 120_000).toISOString(),
    requires_human_review: false,
    network: 'eip155:84532',
    asset: 'USDC',
    pay_to: PAY_TO,
    amount_atomic: '1500000',
    formatted_amount: '1.500000 USDC',
    state: 'QUOTED',
    transaction_hash: '',
  }
}

async function bootFaultyWalletServer(handler) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'w-fault-test-'))
  const sock = path.join(dir, 'w.sock')
  const server = http.createServer(handler)
  await new Promise((resolve, reject) => {
    server.once('error', reject)
    server.listen(sock, resolve)
  })
  const close = async () => {
    await new Promise((res) => server.close(res))
    fs.rmSync(dir, { recursive: true, force: true })
  }
  const transport = createUnixWalletTransport({ socketPath: sock, resolveToken: () => 'good-worker-token' })
  const [, execTool] = buildWalletTools(defineTool, { get: () => undefined }, transport)
  return { sock, server, transport, execTool, close }
}

function sendJson(res, statusCode, obj) {
  const bytes = Buffer.from(JSON.stringify(obj), 'utf8')
  res.writeHead(statusCode, { 'content-type': 'application/json', 'content-length': String(bytes.length) })
  res.end(bytes)
}

test('ambiguous post-dispatch execute failures (socket drop after settle and HTTP 503) return schema-valid RECONCILING with quoteId and reconcile without double broadcast', async () => {
  let mode = 'drop'
  let broadcasts = 0
  let settled = false
  let serverTxHash = ''
  const base = makeQuoteBody('q-test-9001')
  const txHash = '0x' + 'a'.repeat(64)

  const h = await bootFaultyWalletServer(async (req, res) => {
    if (req.headers.authorization !== 'Bearer good-worker-token') return sendJson(res, 401, { code: 'UNAUTHORIZED' })
    const url = new URL(req.url || '/', 'http://wallet.internal.invalid')
    if (req.method === 'GET' && url.pathname === '/v1/quotes/q-test-9001') {
      return sendJson(res, 200, { ...base, state: settled ? 'SETTLED' : 'QUOTED', transaction_hash: settled ? txHash : '' })
    }
    if (req.method === 'POST' && url.pathname === '/v1/quotes/q-test-9001/execute') {
      req.resume()
      req.on('end', () => {
        if (!settled) {
          settled = true
          broadcasts += 1
          serverTxHash = txHash
        }
        if (mode === 'drop') {
          req.socket.destroy()
          return
        }
        if (mode === 'http503') {
          return sendJson(res, 503, { code: 'SETTLE_TIMEOUT_UPSTREAM' })
        }
        return sendJson(res, 200, { ...base, state: 'SETTLED', transaction_hash: serverTxHash })
      })
      return
    }
    sendJson(res, 404, { code: 'NOT_FOUND' })
  })
  try {
    const execCtx = { signal: AbortSignal.timeout(5_000) }
    const resDrop = await h.execTool.execute({ quote_id: 'q-test-9001' }, execCtx)
    assert.deepEqual(resDrop, { quoteId: 'q-test-9001', state: 'RECONCILING', txHash: '' })
    assert.deepEqual(validateJsonSchemaValue(h.execTool.output.schema, resDrop, ''), [])
    assert.equal(broadcasts, 1)

    mode = 'ok'
    const resRetry = await h.execTool.execute({ quote_id: 'q-test-9001' }, execCtx)
    assert.equal(resRetry.state, 'SETTLED')
    assert.equal(resRetry.txHash, txHash)
    assert.equal(broadcasts, 1)
    assert.deepEqual(validateJsonSchemaValue(h.execTool.output.schema, resRetry, ''), [])

    settled = false
    mode = 'http503'
    const res503 = await h.execTool.execute({ quote_id: 'q-test-9001' }, execCtx)
    assert.deepEqual(res503, { quoteId: 'q-test-9001', state: 'RECONCILING', txHash: '' })
    assert.deepEqual(validateJsonSchemaValue(h.execTool.output.schema, res503, ''), [])
    assert.equal(broadcasts, 2)
  } finally {
    await h.close()
  }
})

test('definitive 4xx execute rejections and pre-dispatch aborts are not masked as RECONCILING', async () => {
  let broadcasts = 0
  const base = makeQuoteBody('q-test-9002')
  const h = await bootFaultyWalletServer(async (req, res) => {
    const url = new URL(req.url || '/', 'http://wallet.internal.invalid')
    if (req.method === 'GET' && url.pathname === '/v1/quotes/q-test-9002') {
      return sendJson(res, 200, base)
    }
    if (req.method === 'POST' && url.pathname === '/v1/quotes/q-test-9002/execute') {
      req.resume()
      req.on('end', () => sendJson(res, 409, { code: 'QUOTE_DIGEST_MISMATCH' }))
      return
    }
    sendJson(res, 404, { code: 'NOT_FOUND' })
  })
  try {
    await assert.rejects(
      h.execTool.execute({ quote_id: 'q-test-9002' }, { signal: AbortSignal.timeout(5_000) }),
      (err) => err.message === 'QUOTE_DIGEST_MISMATCH' && err.httpStatus === 409,
    )
    await assert.rejects(
      h.transport.executeQuote('q-test-9002', base.quote_digest, AbortSignal.abort()),
      /ABORTED_BEFORE_SEND/,
    )
    assert.equal(broadcasts, 0)
  } finally {
    await h.close()
  }
})
