// Adapter: logical JS transport for tools.mjs -> walletd snake_case HTTP JSON over a Unix socket.
import { callUnixWalletJson } from './http-uds-json.mjs'

function cleanQuoteId(id) {
  if (typeof id !== 'string' || !/^[A-Za-z0-9_-]{1,64}$/.test(id)) {
    throw new Error('INVALID_QUOTE_ID_FORMAT')
  }
  return id
}

function toInternalQuote(w) {
  if (!w || typeof w !== 'object' || typeof w.quote_id !== 'string' || typeof w.quote_digest !== 'string') {
    throw new Error('MALFORMED_QUOTE_RESPONSE_FROM_WALLETD')
  }
  return {
    quoteId: w.quote_id,
    quoteDigest: w.quote_digest,
    expiresAt: String(w.expires_at),
    requiresHumanReview: w.requires_human_review === true,
    network: String(w.network),
    payTo: String(w.pay_to),
    amount_atomic: String(w.amount_atomic),
    formattedAmount: String(w.formatted_amount),
  }
}

export function createUnixWalletTransport({ socketPath, resolveToken }) {
  function isAmbiguousExecuteFailure(err) {
    if (!err || typeof err !== 'object') return false
    if (err.message === 'ABORTED_BEFORE_SEND' || err.message === 'WALLET_CALL_ABORTED'
      || err.message === 'WALLET_SOCKET_PATH_MUST_BE_ABSOLUTE' || err.message === 'INVALID_QUOTE_ID_FORMAT') {
      return false
    }
    if (typeof err.httpStatus === 'number' && err.httpStatus >= 400 && err.httpStatus < 500) {
      return false
    }
    return true
  }

  async function reqJson(method, path, body, signal, isExecute = false) {
    const token = typeof resolveToken === 'function' ? await resolveToken({ signal }) : String(resolveToken || '')
    return callUnixWalletJson({
      socketPath,
      bearerToken: token,
      method,
      path,
      body,
      signal,
      timeoutMs: isExecute ? 60_000 : 10_000,
    })
  }

  async function createQuote(body, signal) {
    const raw = await reqJson('POST', '/v1/quotes', {
      network: body.network,
      asset: body.asset,
      pay_to: body.payTo,
      amount_atomic: body.amountAtomic,
      ...(body.resourceUrl !== undefined ? { resource_url: body.resourceUrl } : {}),
    }, signal)
    return toInternalQuote(raw)
  }

  async function getQuote(quoteId, signal) {
    const id = cleanQuoteId(quoteId)
    const raw = await reqJson('GET', '/v1/quotes/' + id, undefined, signal)
    return toInternalQuote(raw)
  }

  async function executeQuote(quoteId, expectedDigest, signal) {
    const id = cleanQuoteId(quoteId)
    let raw
    try {
      raw = await reqJson('POST', '/v1/quotes/' + id + '/execute', {
        expected_quote_digest: expectedDigest,
      }, signal, true)
    } catch (err) {
      if (isAmbiguousExecuteFailure(err)) {
        return { quoteId: id, state: 'RECONCILING', txHash: '' }
      }
      throw err
    }
    return {
      quoteId: raw && typeof raw.quote_id === 'string' ? raw.quote_id : id,
      state: raw && typeof raw.state === 'string' ? raw.state : 'RECONCILING',
      txHash: raw && typeof raw.transaction_hash === 'string' ? raw.transaction_hash : '',
    }
  }

  return { createQuote, getQuote, executeQuote }
}
