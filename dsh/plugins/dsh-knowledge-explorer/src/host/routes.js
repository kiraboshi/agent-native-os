/**
 * Exact Fetch route registration on `ctx.connection.fetch` and the
 * `{ ok, value | error }` envelope protocol.
 */
export const ROUTE_BASE = '/api/knowledge-explorer'
export const ROUTE_OPS = [
  'overview',
  'search',
  'pages',
  'read',
  'orient',
  'unresolved',
  'status',
  'sync',
  'wake',
  'kbCatalog',
]
export const MAX_BODY_BYTES = 2 * 1024 * 1024
const NO_STORE_HEADERS = { 'cache-control': 'no-store' }

function jsonResponse(payload, status = 200) {
  return Response.json(payload, { status, headers: NO_STORE_HEADERS })
}

function badJsonResponse() {
  return jsonResponse({ ok: false, error: { code: 'bad_request', message: 'body must be JSON object' } }, 400)
}

function payloadTooLargeResponse() {
  return jsonResponse({ ok: false, error: { code: 'payload_too_large', message: 'request body exceeds 2 MiB limit' } }, 413)
}

function domainErrorEnvelope(err) {
  const code = err && typeof err.code === 'string' && err.code !== '' ? err.code : 'internal'
  const message = err && typeof err.message === 'string' && err.message !== '' ? err.message : String(err)
  const error = { code, message }
  if (err && typeof err.status === 'number' && Number.isFinite(err.status)) error.status = err.status
  return { ok: false, error }
}

/**
 * Wrap a domain handler `(body, signal) => Promise<value>` into a Fetch handler
 * that never throws and always answers JSON with `cache-control: no-store`.
 */
export function createRouteHandler(fn) {
  return async function fetchHandler(request) {
    try {
      // Fast-path Content-Length check when present
      const clHeader = request?.headers?.get?.('content-length')
      if (clHeader !== null && clHeader !== undefined && clHeader !== '') {
        const cl = Number(clHeader)
        if (Number.isFinite(cl) && cl > MAX_BODY_BYTES) return payloadTooLargeResponse()
      }

      let parsed
      if (typeof request?.text === 'function') {
        let text
        try {
          text = await request.text()
        } catch {
          return badJsonResponse()
        }
        if (Buffer.byteLength(text, 'utf8') > MAX_BODY_BYTES) return payloadTooLargeResponse()
        try {
          parsed = JSON.parse(text)
        } catch {
          return badJsonResponse()
        }
      } else if (typeof request?.json === 'function') {
        try {
          parsed = await request.json()
        } catch {
          return badJsonResponse()
        }
        try {
          if (Buffer.byteLength(JSON.stringify(parsed) ?? '', 'utf8') > MAX_BODY_BYTES) {
            return payloadTooLargeResponse()
          }
        } catch {
          return badJsonResponse()
        }
      } else {
        return badJsonResponse()
      }

      if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
        return badJsonResponse()
      }

      let value
      try {
        value = await fn(parsed, request?.signal)
      } catch (err) {
        return jsonResponse(domainErrorEnvelope(err), 200)
      }
      return jsonResponse({ ok: true, value }, 200)
    } catch (outerErr) {
      try {
        return jsonResponse(domainErrorEnvelope(outerErr), 200)
      } catch {
        return new Response('{"ok":false,"error":{"code":"internal","message":"internal error"}}', {
          status: 200,
          headers: { 'content-type': 'application/json', ...NO_STORE_HEADERS },
        })
      }
    }
  }
}

export function buildRoutes(handlers) {
  return ROUTE_OPS.map(op => {
    const fn = handlers[op]
    if (typeof fn !== 'function') throw new Error(`knowledge-explorer: missing handler for ${op}`)
    return {
      path: `${ROUTE_BASE}/${op}`,
      methods: ['POST'],
      requestBody: 'buffered',
      fetch: createRouteHandler(fn),
    }
  })
}

/** Register all 10 exact Fetch routes inside a single `ctx.effect`. */
export function registerRoutes(ctx, handlers) {
  if (!ctx?.connection?.fetch || typeof ctx.connection.fetch.register !== 'function') {
    throw new Error('knowledge-explorer: ctx.connection.fetch.register is required')
  }
  if (typeof ctx.effect !== 'function') {
    throw new Error('knowledge-explorer: ctx.effect is required')
  }

  const routes = buildRoutes(handlers)
  return ctx.effect(() => {
    const disposers = routes.map(route => ctx.connection.fetch.register(route))
    let disposed = false
    return async () => {
      if (disposed) return
      disposed = true
      await Promise.all(disposers.map(async dispose => {
        if (typeof dispose !== 'function') return
        try { await dispose() } catch { /* dispose remaining routes */ }
      }))
    }
  }, 'knowledge-explorer: fetch routes')
}
