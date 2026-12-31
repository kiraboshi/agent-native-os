// HTTP-over-Unix-domain-socket JSON client for calling walletd from a DSH plugin.
// Never binds to TCP 127.0.0.1, never connects over the network, and never trusts
// untrusted response text as model content (errors surface only strict error codes).
import http from 'node:http'

export function callUnixWalletJson({ socketPath, bearerToken, method, path, body, signal, timeoutMs = 10_000 }) {
  if (typeof socketPath !== 'string' || !socketPath.startsWith('/')) {
    throw new Error('WALLET_SOCKET_PATH_MUST_BE_ABSOLUTE')
  }
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(new Error('ABORTED_BEFORE_SEND'))
      return
    }
    const payload = body === undefined ? undefined : Buffer.from(JSON.stringify(body), 'utf8')
    const headers = { accept: 'application/json', 'accept-encoding': 'identity' }
    if (payload !== undefined) {
      headers['content-type'] = 'application/json'
      headers['content-length'] = String(payload.length)
    }
    if (bearerToken) headers.authorization = 'Bearer ' + bearerToken

    let req = null
    let done = false
    let timer = null
    const cleanup = () => {
      if (timer !== null) clearTimeout(timer)
      timer = null
      if (signal) signal.removeEventListener('abort', onAbort)
    }
    const finish = (fn, value) => {
      if (done) return
      done = true
      cleanup()
      fn(value)
    }
    const onAbort = () => {
      if (req) req.destroy()
      finish(reject, new Error('WALLET_CALL_ABORTED'))
    }

    timer = setTimeout(() => {
      if (req) req.destroy()
      finish(reject, new Error('WALLET_HTTP_DEADLINE_EXCEEDED'))
    }, timeoutMs)

    try {
      req = http.request({ socketPath, method, path, headers }, (res) => {
        if (res.statusCode === 204) {
          res.resume()
          finish(resolve, null)
          return
        }
        const chunks = []
        let total = 0
        res.on('data', (chunk) => {
          const buf = Buffer.from(chunk)
          total += buf.length
          if (total > 262_144) {
            finish(reject, new Error('WALLET_RESPONSE_TOO_LARGE'))
            res.destroy()
            if (req) req.destroy()
            return
          }
          chunks.push(buf)
        })
        res.on('error', (err) => finish(reject, err))
        res.on('end', () => resolveEnd(res.statusCode || 0, chunks, (v) => finish(resolve, v), (e) => finish(reject, e)))
      })
    } catch (err) {
      finish(reject, err)
      return
    }

    req.on('error', (err) => finish(reject, err))
    if (signal) signal.addEventListener('abort', onAbort, { once: true })
    if (signal?.aborted) onAbort()
    if (payload !== undefined && !done) req.write(payload)
    if (!done) req.end()
  })
}

function resolveEnd(statusCode, chunks, ok, fail) {
  let parsed
  try {
    const text = Buffer.concat(chunks).toString('utf8')
    parsed = text.length === 0 ? {} : JSON.parse(text)
  } catch (_err) {
    fail(new Error('WALLET_INVALID_JSON_RESPONSE_HTTP_' + statusCode))
    return
  }
  if (statusCode < 200 || statusCode >= 300) {
    const code = parsed && typeof parsed.code === 'string'
      && /^[A-Z0-9_]{1,64}$/.test(parsed.code) ? parsed.code : 'WALLET_HTTP_' + statusCode
    const err = new Error(code)
    err.httpStatus = statusCode
    fail(err)
    return
  }
  ok(parsed)
}
