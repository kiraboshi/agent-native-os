// Deterministic local simulation of walletd HTTP-over-UDS contract (in-memory test store).
// Models what walletd's real PostgreSQL transactions must enforce: strict JSON keys,
// server-derived principal from token, owner-scoped quote lookup, digest check, and
// idempotent single-chain-broadcast keyed on quote_id (with concurrent-join semantics).
import http from 'node:http'
import crypto from 'node:crypto'

function readBody(req, maxBytes = 131_072) {
  return new Promise((resolve, reject) => {
    const parts = []
    let n = 0
    req.on('data', (c) => {
      n += c.length
      if (n > maxBytes) { reject(new Error('BODY_TOO_BIG')); req.destroy(); return }
      parts.push(Buffer.from(c))
    })
    req.on('end', () => {
      try { resolve(JSON.parse(Buffer.concat(parts).toString('utf8') || '{}')) }
      catch (_e) { reject(new Error('BAD_JSON')) }
    })
    req.on('error', reject)
  })
}

function formatUsdc(amountAtomicStr) {
  const d = BigInt(amountAtomicStr)
  const whole = (d / 1_000_000n).toString()
  const frac = (d % 1_000_000n).toString().padStart(6, '0')
  return whole + '.' + frac
}

export function startMockWalletdUnix(socketPath) {
  const state = { quotes: new Map(), broadcasts: 0, sentServerPrincipals: [], seq: 0 }
  const allowedCreateKeys = new Set(['network', 'asset', 'pay_to', 'amount_atomic', 'resource_url'])

  const sendJson = (res, statusCode, obj) => {
    const bytes = Buffer.from(JSON.stringify(obj), 'utf8')
    res.writeHead(statusCode, { 'content-type': 'application/json', 'content-length': String(bytes.length) })
    res.end(bytes)
  }

  const server = http.createServer(async (req, res) => {
    try {
      const auth = req.headers.authorization
      if (auth !== 'Bearer good-worker-token') return sendJson(res, 401, { code: 'UNAUTHORIZED' })
      const url = new URL(req.url || '/', 'http://wallet.internal.invalid')

      if (req.method === 'POST' && url.pathname === '/v1/quotes') {
        const body = await readBody(req)
        for (const k of Object.keys(body)) {
          if (!allowedCreateKeys.has(k)) return sendJson(res, 400, { code: 'UNKNOWN_REQUEST_FIELD' })
        }
        const qid = () => 'q-test-' + String(++state.seq).padStart(4, '0')
        const id = qid()
        const amountAtomic = String(body.amount_atomic)
        const network = String(body.network)
        const asset = String(body.asset)
        const payTo = String(body.pay_to)
        const requiresHumanReview = BigInt(amountAtomic) > 5_000_000n
        const canonicalText = ['v1', 'cell:c-e2e', network, asset, payTo, amountAtomic, id].join('|')
        const q = {
          quote_id: id,
          quote_digest: crypto.createHash('sha256').update(canonicalText).digest('hex'),
          expires_at: new Date(Date.now() + 120_000).toISOString(),
          requires_human_review: requiresHumanReview,
          network,
          asset,
          pay_to: payTo,
          amount_atomic: amountAtomic,
          formatted_amount: formatUsdc(amountAtomic) + ' USDC',
          state: requiresHumanReview ? 'AWAITING_HUMAN' : 'QUOTED',
          transaction_hash: '',
          inFlight: null,
        }
        state.quotes.set(id, q)
        state.sentServerPrincipals.push('cell:c-e2e')
        return sendJson(res, 201, q)
      }

      const m = url.pathname.match(/^\/v1\/quotes\/(q-test-[0-9]{4})(\/execute)?$/)
      if (!m) return sendJson(res, 404, { code: 'NOT_FOUND' })
      const q = state.quotes.get(m[1])
      if (!q) return sendJson(res, 404, { code: 'QUOTE_NOT_FOUND' })
      if (m[2] !== '/execute' && req.method === 'GET') return sendJson(res, 200, q)

      if (m[2] === '/execute' && req.method === 'POST') {
        const body = await readBody(req)
        if (Object.keys(body).length !== 1 || body.expected_quote_digest !== q.quote_digest) {
          return sendJson(res, 409, { code: 'QUOTE_DIGEST_MISMATCH' })
        }
        if (q.state === 'SETTLED') return sendJson(res, 200, q) // idempotent replay
        if (q.state !== 'QUOTED' && q.state !== 'AWAITING_HUMAN') {
          if (!q.inFlight) return sendJson(res, 409, { code: 'INVALID_QUOTE_STATE' })
          await q.inFlight
          return sendJson(res, 200, q)
        }
        q.state = 'SIGNING' // flip synchronously before any await (atomic CAS analog)
        q.inFlight = new Promise((resolve) => {
          setTimeout(() => {
            state.broadcasts += 1
            q.state = 'SETTLED'
            q.transaction_hash = '0x' + crypto.createHash('sha256').update('tx:' + q.quote_id).digest('hex')
            resolve(null)
          }, 20)
        })
        await q.inFlight
        return sendJson(res, 200, q)
      }
      return sendJson(res, 405, { code: 'BAD_METHOD' })
    } catch (_e) {
      return sendJson(res, 400, { code: 'MALFORMED_REQUEST' })
    }
  })
  return new Promise((resolve, reject) => {
    server.once('error', reject)
    server.listen(socketPath, () => resolve({ server, state }))
  })
}
