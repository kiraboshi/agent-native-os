/**
 * DSH integration for the agent-native-os Treasury bank service (treasuryd).
 *
 * Registers five native DSH tools calling treasuryd's HTTP/1.1 JSON API over a
 * Unix domain socket (or loopback http://127.0.0.1 / http://localhost URL), a
 * monotonic ctx.tools.guard restricting arguments to exact DTOs, and a short
 * `<treasury_service>` system prompt paragraph.
 *
 * Authority model: the account bearer token is read at call time from
 * process.env[cfg.tokenEnv] (tokenEnv is only the variable NAME). The token
 * VALUE is never in plugin config, never sent anywhere except the
 * `Authorization: Bearer <token>` header to treasuryd, and never logged,
 * printed, or returned in tool values/rendered text. `account_id`,
 * `principal_id`, `role` and similar authority claims are never sent — the
 * server hashes the bearer token and resolves the account from its token row.
 *
 * Like @local/dsh-knowledge, tool definitions are plain objects with JSON
 * Schema `parameters` and `output: { schema, render }` passed directly to
 * ctx.tools.register, so the bundle runs under `node --test` without importing
 * harness packages at runtime. Schemas use ONLY the keywords accepted by DSH
 * 0.3.0-rc.5's `assertSupportedJsonSchema` (type/oneOf/properties/required/
 * additionalProperties/items/enum/const + annotations); regex, range and XOR
 * rules are enforced strictly in `validateToolArgs` (and key sets in guard).
 */
import http from 'node:http'
import path from 'node:path'

export const name = 'treasury'

/** `tools` and `systemPrompt` are required, matching @local/dsh-knowledge. */
export const inject = ['tools', 'systemPrompt']

const DEFAULT_SERVICE_URL = 'unix:/run/agent-native-os/treasury/treasury.sock'
const DEFAULT_TOKEN_ENV = 'TREASURY_ACCOUNT_TOKEN'
const DEFAULT_MAX_RESULT_BYTES = 32768
const DEFAULT_TIMEOUT_MS = 20000

/** Max Unix socket path bytes we allow (conservative below Linux SUN_LEN=108). */
const MAX_SOCKET_PATH_BYTES = 100
const MAX_NOTE_CHARS = 160
const MAX_STATEMENT_CHARS = 1000
const MAX_PURPOSE_CHARS = 200

export const TOOL_NAMES = [
  'treasury_balance',
  'treasury_overview',
  'treasury_allocate',
  'treasury_pay',
  'treasury_attest',
]

const ALLOWED_KEYS = Object.freeze({
  treasury_balance: Object.freeze([]),
  treasury_overview: Object.freeze([]),
  treasury_allocate: Object.freeze([
    'child_ref',
    'child_account_id',
    'amount_sats',
    'idempotency_key',
    'ttl_seconds',
    'note',
    'create_missing',
  ]),
  treasury_pay: Object.freeze([
    'to_account_id',
    'to_address',
    'amount_sats',
    'idempotency_key',
    'note',
    'authorization_id',
  ]),
  treasury_attest: Object.freeze(['statement', 'amount_sats', 'purpose']),
})

/** Authority / signing-oracle fields called out explicitly for defense in depth. */
export const FORBIDDEN_AUTHORITY_KEYS = Object.freeze([
  'account_id',
  'principal_id',
  'role',
  'change_address',
  'sign_digest',
  'raw_digest',
  'private_key',
  'max_fee_sats',
])

const RE_IDEMPOTENCY = /^[A-Za-z0-9._:-]{8,128}$/
const RE_CHILD_REF = /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$/
const RE_ACCOUNT_ID = /^acct_[0-9a-f]{32}$/
const RE_AUTHORIZATION_ID = /^auth_[0-9a-f]{32}$/
const RE_BTC_ADDRESS = /^(bc1|tb1|bcrt1)[a-z0-9]{11,87}$/i
const RE_ENV_NAME = /^[A-Za-z_][A-Za-z0-9_]*$/
const RE_SAFE_CODE = /^[A-Za-z0-9_.-]{1,64}$/

const GUIDANCE_ORDER = 'MCP_SERVERS'

const PROMPT_SECTION = `<treasury_service>
Your session may have a Treasury bank account (treasuryd) with tools treasury_balance, treasury_overview, treasury_allocate, treasury_pay and treasury_attest. Identity and authority come ONLY from your session's bearer token (environment variable, never an argument): never pass account_id, principal_id, role or fee/change overrides, and never ask for or print tokens. Budgets (available vs reserved sats, per-tx, daily and auto-external limits, account expiry, direct-descendant scope, network and address checksums) are enforced atomically by treasuryd server-side — never claim a cap or balance you have not read. Read treasury_balance / treasury_overview before spending. For treasury_allocate and treasury_pay always supply a stable idempotency_key (8-128 chars of [A-Za-z0-9._:-]) and REUSE the exact same idempotency_key and fields if retrying after a timeout or transport error: a timeout means outcome unknown, never "not paid". treasury_allocate funds direct children from your available_sats (reserved_sats is untouchable); child tokens are issued out-of-band by the operator, never returned to you. Large external withdrawals return status pending_approval with an authorization_id: that is NOT a payment — never self-approve; wait for out-of-band human approval (treasuryctl admin approve <authorization_id>), then call treasury_pay with only {authorization_id, idempotency_key}. On-chain payments with confirmations===0 are only broadcast to mempool (unconfirmed), not final. treasury_attest signs a domain-separated statement commitment (not a raw-digest oracle). Token threat limit: on an unrestricted host shell running under your same OS UID, other processes of that UID could read environment secrets; server-side balances and caps still bound total spend even then. Always report ok:false honestly and never claim a payment or allocation happened when it did not.
</treasury_service>`

const GUIDANCE = {
  treasury_balance:
    'Reads your own treasury account (available/balance sats + BTC, taproot_address for direct on-chain funding, caps, status). Spendable budget is available_sats (reserved_sats is locked).',
  treasury_overview:
    'Reads your own treasury account tree (direct/descendant bank accounts in your subtree and total_balance_sats). Never exposes other roots or admin endpoints.',
  treasury_allocate:
    'Allocates sats from your available_sats to a DIRECT child bank account (child_ref XOR child_account_id, amount_sats, required stable idempotency_key, optional ttl_seconds/note/create_missing). Child tokens are issued out-of-band by the operator. Reuse the same idempotency_key on retry after timeout.',
  treasury_pay:
    'Pays internally to_account_id (0 fee) or on-chain to to_address within auto_external_limit_sats (pending_approval above it — needs out-of-band human approval, never self-approve). Execute an approved payment with ONLY {authorization_id, idempotency_key}. confirmations===0 means broadcast to mempool (unconfirmed).',
  treasury_attest:
    'Signs a domain-separated BIP-340 statement commitment with your account key (statement, optional amount_sats, optional purpose). Returns public fields and signature only — never a private key or raw-digest oracle.',
}

// ---------------------------------------------------------------------------
// Small pure helpers

function isPlainObject(v) {
  if (v === null || typeof v !== 'object' || Array.isArray(v)) return false
  const proto = Object.getPrototypeOf(v)
  return proto === Object.prototype || proto === null
}

function isPositiveSafeInt(v) {
  return typeof v === 'number' && Number.isSafeInteger(v) && v > 0
}

function isInt(v) {
  return typeof v === 'number' && Number.isSafeInteger(v) && !Object.is(v, -0)
}

/** Exact non-exponent BTC decimal (8 places) from integer sats, for display. */
export function formatBtc(sats) {
  if (!isInt(sats)) return 'n/a'
  const n = BigInt(sats)
  const neg = n < 0n
  const abs = neg ? -n : n
  const whole = abs / 100000000n
  const frac = (abs % 100000000n).toString().padStart(8, '0')
  return `${neg ? '-' : ''}${whole.toString()}.${frac}`
}

function formatSatsBtc(sats) {
  return isInt(sats) ? `${sats} sats (${formatBtc(sats)} BTC)` : 'n/a'
}

function badRequest(message) {
  return { ok: false, error: { code: 'bad_request', message } }
}

/** Replace any occurrence of the bearer token and Bearer-like headers. */
function redactSecrets(text, token) {
  let s = String(text ?? '')
  if (typeof token === 'string' && token.length >= 8) {
    s = s.split(token).join('[redacted]')
  }
  s = s.replace(/\bBearer\s+[A-Za-z0-9._~+/=-]+/gi, 'Bearer [redacted]')
  return s
}

/** Bounded single-line message that never echoes tokens or control chars. */
function cleanMessage(text, token, maxChars = 300) {
  const redacted = redactSecrets(text, token).replace(/[\u0000-\u001f\u007f-\u009f]+/g, ' ').trim()
  return redacted.slice(0, maxChars)
}

/** Clean string field for closed DTO projection (keeps printable layout). */
function cleanField(text, token, maxChars = 2048) {
  return redactSecrets(text, token).replace(/\u0000/g, '').slice(0, maxChars)
}

function pickStr(src, key, token, outKey = key) {
  return typeof src[key] === 'string' ? { [outKey]: cleanField(src[key], token) } : {}
}

function pickId(src, key, token, outKey = key) {
  if (typeof src[key] === 'string') return { [outKey]: cleanField(src[key], token) }
  if (isInt(src[key])) return { [outKey]: String(src[key]) }
  return {}
}

function pickInt(src, key, outKey = key) {
  return isInt(src[key]) ? { [outKey]: src[key] } : {}
}

function pickIntOrStr(src, key, token, outKey = key) {
  if (isInt(src[key])) return { [outKey]: src[key] }
  if (typeof src[key] === 'string') return { [outKey]: cleanField(src[key], token) }
  return {}
}

/** Hard-cut a note to <=160 chars, collapsing control whitespace. */
export function cleanNote(value) {
  const collapsed = value.replace(/[\u0000-\u001f\u007f-\u009f]+/g, ' ').trim()
  return collapsed.slice(0, MAX_NOTE_CHARS)
}

// ---------------------------------------------------------------------------
// Configuration

function positiveInt(value, field, fallback) {
  if (value === undefined || value === null) return fallback
  if (!Number.isSafeInteger(value) || value <= 0) throw new TypeError(`treasury: ${field} must be a positive integer`)
  return value
}

function validateUnixSocketPath(socketPath, allowTmpSocket) {
  if (typeof socketPath !== 'string' || socketPath === '') {
    throw new TypeError('treasury: serviceUrl unix: path must be a non-empty absolute path')
  }
  if (socketPath.includes('\0')) {
    throw new TypeError('treasury: socket path must not contain NUL bytes')
  }
  if (!socketPath.startsWith('/') || socketPath === '/') {
    throw new TypeError('treasury: socket path must be absolute and must not be "/"')
  }
  const segments = socketPath.split('/')
  if (segments.includes('..') || segments.includes('.')) {
    throw new TypeError('treasury: socket path must not contain "." or ".." segments')
  }
  if (socketPath.endsWith('/')) {
    throw new TypeError('treasury: socket path must name a socket file, not a directory (no trailing slash)')
  }
  const resolved = path.resolve(socketPath)
  if (resolved !== socketPath) {
    throw new TypeError('treasury: socket path must be normalized (no redundant slashes or dot segments)')
  }
  if (Buffer.byteLength(resolved, 'utf8') > MAX_SOCKET_PATH_BYTES) {
    throw new TypeError(`treasury: socket path exceeds ${MAX_SOCKET_PATH_BYTES} bytes (SUN_LEN safety)`)
  }
  if (resolved.startsWith('/tmp/') || resolved === '/tmp'
    || resolved.startsWith('/var/tmp/') || resolved === '/var/tmp') {
    if (allowTmpSocket !== true) {
      throw new TypeError('treasury: socket path under /tmp or /var/tmp is refused unless allowTmpSocket: true is set in plugin config')
    }
  }
  return resolved
}

export function parseServiceUrl(serviceUrl, allowTmpSocket = false) {
  if (typeof serviceUrl !== 'string' || serviceUrl.trim() === '') {
    throw new TypeError('treasury: serviceUrl must be a non-empty string')
  }
  const s = serviceUrl.trim()
  if (s.startsWith('unix:')) {
    const socketPath = validateUnixSocketPath(s.slice('unix:'.length), allowTmpSocket)
    return { kind: 'unix', socketPath }
  }
  let url
  try {
    url = new URL(s)
  } catch {
    throw new TypeError('treasury: serviceUrl must be unix:<absolute path> or http://127.0.0.1:<port> / http://localhost:<port>')
  }
  if (url.protocol === 'https:') {
    throw new TypeError('treasury: https:// service URLs are not supported; use unix:<socket> or loopback http://')
  }
  if (url.protocol !== 'http:') {
    throw new TypeError('treasury: unsupported serviceUrl scheme (only unix: and loopback http:// are supported)')
  }
  if (url.hostname !== '127.0.0.1' && url.hostname !== 'localhost') {
    throw new TypeError('treasury: http serviceUrl host must be loopback only (127.0.0.1 or localhost); non-loopback HTTP is refused')
  }
  if (url.username !== '' || url.password !== '') {
    throw new TypeError('treasury: serviceUrl must not embed credentials')
  }
  if (url.search !== '' || url.hash !== '' || (url.pathname !== '/' && url.pathname !== '')) {
    throw new TypeError('treasury: http serviceUrl must not include a path prefix, query or fragment')
  }
  const port = url.port === '' ? 80 : Number(url.port)
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new TypeError('treasury: serviceUrl port must be an integer between 1 and 65535')
  }
  return { kind: 'http', host: url.hostname, port }
}

export function normalizeConfig(raw = {}) {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new TypeError('treasury config must be an object')
  }
  if (raw.allowTmpSocket !== undefined && typeof raw.allowTmpSocket !== 'boolean') {
    throw new TypeError('treasury: allowTmpSocket must be a boolean')
  }
  const allowTmpSocket = raw.allowTmpSocket === true
  const serviceUrl = typeof raw.serviceUrl === 'string' && raw.serviceUrl.trim() !== ''
    ? raw.serviceUrl.trim()
    : DEFAULT_SERVICE_URL
  parseServiceUrl(serviceUrl, allowTmpSocket)
  const tokenEnv = raw.tokenEnv === undefined || raw.tokenEnv === null || raw.tokenEnv === ''
    ? DEFAULT_TOKEN_ENV
    : raw.tokenEnv
  if (typeof tokenEnv !== 'string' || !RE_ENV_NAME.test(tokenEnv)) {
    throw new TypeError('treasury: tokenEnv must be an environment variable name matching ^[A-Za-z_][A-Za-z0-9_]*$')
  }
  return {
    serviceUrl,
    tokenEnv,
    maxResultBytes: positiveInt(raw.maxResultBytes, 'maxResultBytes', DEFAULT_MAX_RESULT_BYTES),
    timeoutMs: positiveInt(raw.timeoutMs, 'timeoutMs', DEFAULT_TIMEOUT_MS),
    allowTmpSocket,
  }
}

// ---------------------------------------------------------------------------
// Transport: HTTP/1.1 over Unix socket or loopback TCP. Never retries.

function transportError(code, message) {
  const e = new Error(message)
  e.code = code
  return e
}

/**
 * Perform one HTTP request. Resolves `{ status, text }` or rejects with an
 * Error carrying `.code` in treasury_timeout / treasury_aborted /
 * treasury_response_too_large / treasury_unreachable.
 * Never follows redirects and never retries.
 */
export function request(cfg, { method = 'GET', path: reqPath, headers = {}, body, token, timeoutMs, signal }) {
  const target = parseServiceUrl(cfg.serviceUrl, cfg.allowTmpSocket === true)
  const cap = Number.isSafeInteger(cfg.maxResultBytes) && cfg.maxResultBytes > 0
    ? cfg.maxResultBytes
    : DEFAULT_MAX_RESULT_BYTES
  const ms = Number.isSafeInteger(timeoutMs) && timeoutMs > 0 ? timeoutMs : DEFAULT_TIMEOUT_MS
  const payload = body === undefined ? undefined : Buffer.from(JSON.stringify(body), 'utf8')
  const reqHeaders = {
    Authorization: `Bearer ${token}`,
    'Content-Type': 'application/json',
    Accept: 'application/json',
    ...headers,
  }
  if (payload !== undefined) {
    reqHeaders['Content-Length'] = String(payload.length)
  }

  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(transportError('treasury_aborted', 'treasury request aborted before it was sent'))
      return
    }
    let settled = false
    let timer = null
    let resStream = null

    const cleanup = () => {
      if (timer !== null) clearTimeout(timer)
      signal?.removeEventListener('abort', onAbort)
    }
    const finishOk = (value) => {
      if (settled) return
      settled = true
      cleanup()
      resolve(value)
    }
    const finishErr = (err, destroyStream) => {
      if (settled) return
      settled = true
      cleanup()
      if (destroyStream) {
        try { resStream?.destroy() } catch { /* already destroyed */ }
      }
      try { req.destroy() } catch { /* already destroyed */ }
      reject(err)
    }

    const options = target.kind === 'unix'
      ? { socketPath: target.socketPath, method, path: reqPath, headers: reqHeaders, timeout: ms }
      : { host: target.host, port: target.port, method, path: reqPath, headers: reqHeaders, timeout: ms }

    const req = http.request(options, (res) => {
      resStream = res
      if (settled) {
        res.destroy()
        return
      }
      const contentLength = Number(res.headers['content-length'])
      if (Number.isFinite(contentLength) && contentLength > cap) {
        finishErr(
          transportError('treasury_response_too_large', `treasury response Content-Length ${contentLength} exceeds maxResultBytes ${cap}`),
          true,
        )
        return
      }
      const chunks = []
      let size = 0
      res.on('data', (chunk) => {
        if (settled) return
        size += chunk.length
        if (size > cap) {
          finishErr(
            transportError('treasury_response_too_large', `treasury response exceeded maxResultBytes ${cap}`),
            true,
          )
          return
        }
        chunks.push(chunk)
      })
      res.on('end', () => {
        finishOk({ status: res.statusCode ?? 0, text: Buffer.concat(chunks).toString('utf8') })
      })
      res.on('aborted', () => {
        finishErr(transportError('treasury_unreachable', 'treasury response stream ended prematurely (aborted)'), false)
      })
      res.on('error', (error) => {
        if (settled) return
        const code = typeof error?.code === 'string' ? error.code : 'transport_error'
        finishErr(transportError('treasury_unreachable', `treasury response error (${code})`), false)
      })
    })

    const onTimeout = () => {
      finishErr(
        transportError('treasury_timeout', `treasury request timed out after ${ms} ms`),
        true,
      )
    }
    const onAbort = () => {
      finishErr(transportError('treasury_aborted', 'treasury request aborted by caller'), true)
    }

    timer = setTimeout(onTimeout, ms)
    req.on('timeout', onTimeout)
    signal?.addEventListener('abort', onAbort, { once: true })

    req.on('error', (error) => {
      if (settled) return
      const code = typeof error?.code === 'string' ? error.code : 'transport_error'
      finishErr(transportError('treasury_unreachable', `treasury transport failed (${code})`), false)
    })

    if (payload !== undefined) req.end(payload)
    else req.end()
  })
}

// ---------------------------------------------------------------------------
// Strict local argument validation (runs inside execute; guard pre-filters keys)

function forbiddenOrExtraKey(args, toolName) {
  const allowed = ALLOWED_KEYS[toolName]
  const extra = Object.keys(args).filter((k) => !allowed.includes(k))
  if (extra.length === 0) return null
  const shown = extra.slice(0, 5).map((k) => k.replace(/[^\w.-]/g, '').slice(0, 40)).join(', ')
  const hasAuthority = extra.some((k) => FORBIDDEN_AUTHORITY_KEYS.includes(k))
  const why = hasAuthority
    ? 'account identity and authority come from the bearer token server-side, never from arguments'
    : 'field is outside this tool\'s allowed parameter schema'
  return badRequest(`unexpected field(s) [${shown}] — ${why}`)
}

function validatePositiveAmount(value, label = 'amount_sats') {
  if (!isPositiveSafeInt(value)) {
    return badRequest(`${label} must be a positive safe integer (type number, integer, > 0, <= ${Number.MAX_SAFE_INTEGER}; booleans, strings, floats and non-integers are rejected)`)
  }
  return null
}

function validateIdempotencyKey(value) {
  if (typeof value !== 'string' || !RE_IDEMPOTENCY.test(value)) {
    return badRequest('idempotency_key is required and must match ^[A-Za-z0-9._:-]{8,128}$ (8-128 chars; always supply your own stable key and reuse the SAME key on retry after timeout)')
  }
  return null
}

function validateOptionalNote(args, tokenOut) {
  if (args.note === undefined) return null
  if (typeof args.note !== 'string') return badRequest('note must be a string when provided')
  const cleaned = cleanNote(args.note)
  if (cleaned !== '') tokenOut.note = cleaned
  return null
}

/**
 * Validate exact argument set and return the canonical HTTP request for the
 * tool: `{ method, path, body, isMutation }` or an `{ ok:false, error }` result.
 */
export function buildTreasuryRequest(toolName, rawArgs = {}) {
  const args = rawArgs === undefined ? {} : rawArgs
  if (!isPlainObject(args)) return badRequest('arguments must be a plain JSON object')
  const extraErr = forbiddenOrExtraKey(args, toolName)
  if (extraErr !== null) return extraErr

  switch (toolName) {
    case 'treasury_balance':
      return { method: 'GET', path: '/v1/me', body: undefined, isMutation: false }

    case 'treasury_overview':
      return { method: 'GET', path: '/v1/subtree', body: undefined, isMutation: false }

    case 'treasury_allocate': {
      const hasRef = args.child_ref !== undefined
      const hasId = args.child_account_id !== undefined
      if (hasRef === hasId) {
        return badRequest('treasury_allocate requires exactly ONE of child_ref or child_account_id (not both, not neither)')
      }
      if (hasRef && (typeof args.child_ref !== 'string' || !RE_CHILD_REF.test(args.child_ref))) {
        return badRequest('child_ref must match ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$')
      }
      if (hasId && (typeof args.child_account_id !== 'string' || !RE_ACCOUNT_ID.test(args.child_account_id))) {
        return badRequest('child_account_id must match ^acct_[0-9a-f]{32}$')
      }
      const amtErr = validatePositiveAmount(args.amount_sats)
      if (amtErr !== null) return amtErr
      const idemErr = validateIdempotencyKey(args.idempotency_key)
      if (idemErr !== null) return idemErr
      if (args.ttl_seconds !== undefined) {
        const t = args.ttl_seconds
        if (typeof t !== 'number' || !Number.isInteger(t) || t < 60 || t > 2592000) {
          return badRequest('ttl_seconds must be an integer between 60 and 2592000 (30 days) when provided')
        }
      }
      if (args.create_missing !== undefined && typeof args.create_missing !== 'boolean') {
        return badRequest('create_missing must be a boolean when provided')
      }
      const body = {}
      if (hasRef) body.child_ref = args.child_ref
      else body.child_account_id = args.child_account_id
      body.amount_sats = args.amount_sats
      body.idempotency_key = args.idempotency_key
      if (args.ttl_seconds !== undefined) body.ttl_seconds = args.ttl_seconds
      const noteErr = validateOptionalNote(args, body)
      if (noteErr !== null) return noteErr
      if (args.create_missing !== undefined) body.create_missing = args.create_missing
      else if (hasRef) body.create_missing = true
      return { method: 'POST', path: '/v1/allocate', body, isMutation: true }
    }

    case 'treasury_pay': {
      const hasAuth = args.authorization_id !== undefined
      const idemErr = validateIdempotencyKey(args.idempotency_key)
      if (idemErr !== null) return idemErr

      if (hasAuth) {
        if (typeof args.authorization_id !== 'string' || !RE_AUTHORIZATION_ID.test(args.authorization_id)) {
          return badRequest('authorization_id must match ^auth_[0-9a-f]{32}$')
        }
        // Approval execution mode: ONLY authorization_id + idempotency_key.
        const forbiddenInExec = ['to_account_id', 'to_address', 'amount_sats', 'note'].filter((k) => args[k] !== undefined)
        if (forbiddenInExec.length > 0) {
          return badRequest(`approval execution mode accepts ONLY {authorization_id, idempotency_key}; remove ${forbiddenInExec.join(', ')} (server re-reads frozen approved values)`)
        }
        return {
          method: 'POST',
          path: '/v1/pay',
          body: { authorization_id: args.authorization_id, idempotency_key: args.idempotency_key },
          isMutation: true,
        }
      }

      const hasToId = args.to_account_id !== undefined
      const hasToAddr = args.to_address !== undefined
      if (hasToId === hasToAddr) {
        return badRequest('treasury_pay normal mode requires exactly ONE of to_account_id or to_address (and authorization_id alone for approved-payment execution)')
      }
      if (hasToId && (typeof args.to_account_id !== 'string' || !RE_ACCOUNT_ID.test(args.to_account_id))) {
        return badRequest('to_account_id must match ^acct_[0-9a-f]{32}$')
      }
      if (hasToAddr) {
        if (typeof args.to_address !== 'string' || !RE_BTC_ADDRESS.test(args.to_address)) {
          return badRequest('to_address must look like a bech32/bech32m BTC address matching ^(bc1|tb1|bcrt1)[a-z0-9]{11,87}$ (ETH/legacy/other-scheme addresses are refused client-side; network & checksum are verified by the server)')
        }
      }
      const amtErr = validatePositiveAmount(args.amount_sats)
      if (amtErr !== null) return amtErr
      const body = {}
      if (hasToId) body.to_account_id = args.to_account_id
      else body.to_address = args.to_address
      body.amount_sats = args.amount_sats
      body.idempotency_key = args.idempotency_key
      const noteErr = validateOptionalNote(args, body)
      if (noteErr !== null) return noteErr
      return { method: 'POST', path: '/v1/pay', body, isMutation: true }
    }

    case 'treasury_attest': {
      if (typeof args.statement !== 'string' || args.statement.trim() === '') {
        return badRequest('statement is required and must be a non-empty string')
      }
      if (args.statement.length > MAX_STATEMENT_CHARS) {
        return badRequest(`statement must be at most ${MAX_STATEMENT_CHARS} characters (attestations commit to exact text, so overlong statements are rejected rather than truncated)`)
      }
      if (args.amount_sats !== undefined) {
        const amtErr = validatePositiveAmount(args.amount_sats)
        if (amtErr !== null) return amtErr
      }
      if (args.purpose !== undefined) {
        if (typeof args.purpose !== 'string') return badRequest('purpose must be a string when provided')
        if (args.purpose.length > MAX_PURPOSE_CHARS) {
          return badRequest(`purpose must be at most ${MAX_PURPOSE_CHARS} characters`)
        }
      }
      const body = { statement: args.statement }
      if (args.amount_sats !== undefined) body.amount_sats = args.amount_sats
      if (args.purpose !== undefined) body.purpose = args.purpose
      return { method: 'POST', path: '/v1/attest', body, isMutation: true }
    }

    default:
      return badRequest(`unknown treasury tool ${String(toolName).slice(0, 64)}`)
  }
}

// ---------------------------------------------------------------------------
// Closed DTO projections (whitelist fields only; never spread server objects)

function projectResult(toolName, result, token) {
  const r = result
  switch (toolName) {
    case 'treasury_balance': {
      const src = isPlainObject(r.account) ? r.account : r
      return {
        ok: true,
        ...pickStr(src, 'account_id', token),
        ...pickStr(src, 'label', token),
        ...pickStr(src, 'parent_account_id', token),
        ...pickStr(src, 'pubkey_xonly', token),
        ...pickStr(src, 'taproot_address', token),
        ...pickInt(src, 'balance_sats'),
        ...pickInt(src, 'reserved_sats'),
        ...pickInt(src, 'available_sats'),
        ...pickStr(src, 'status', token),
        ...pickInt(src, 'per_tx_limit_sats'),
        ...pickInt(src, 'daily_limit_sats'),
        ...pickInt(src, 'auto_external_limit_sats'),
        ...pickIntOrStr(src, 'expires_at', token),
        ...pickStr(src, 'network', token),
      }
    }
    case 'treasury_overview': {
      const rawList = Array.isArray(r.accounts) ? r.accounts : (Array.isArray(r) ? r : [])
      const accounts = []
      let computedTotal = 0
      for (const item of rawList) {
        if (!isPlainObject(item)) continue
        const parent = item.parent !== undefined ? item.parent : item.parent_account_id
        const parentField = parent !== null && parent !== undefined
          ? (typeof parent === 'string' ? { parent: cleanField(parent, token) } : (isInt(parent) ? { parent: String(parent) } : {}))
          : {}
        const acc = {
          ...pickStr(item, 'account_id', token),
          ...parentField,
          ...pickStr(item, 'label', token),
          ...pickStr(item, 'status', token),
          ...pickInt(item, 'balance_sats'),
          ...pickInt(item, 'available_sats'),
          ...pickIntOrStr(item, 'expires_at', token),
        }
        accounts.push(acc)
        if (isInt(item.balance_sats)) computedTotal += item.balance_sats
      }
      const total = isInt(r.total_balance_sats) ? r.total_balance_sats : computedTotal
      return { ok: true, accounts, total_balance_sats: total }
    }
    case 'treasury_allocate':
      return {
        ok: true,
        ...pickId(r, 'to_account_id', token),
        ...pickStr(r, 'child_address', token),
        ...pickInt(r, 'balance_sats'),
        ...pickInt(r, 'parent_balance_sats'),
        ...pickId(r, 'transfer_id', token),
      }
    case 'treasury_pay': {
      const status = typeof r.status === 'string' && r.status !== '' ? r.status : 'executed'
      return {
        ok: true,
        status: cleanField(status, token, 64),
        ...pickId(r, 'transfer_id', token),
        ...pickStr(r, 'authorization_id', token),
        ...pickStr(r, 'intent_digest', token),
        ...pickInt(r, 'amount_sats'),
        ...pickInt(r, 'fee_sats'),
        ...pickStr(r, 'txid', token),
        ...pickInt(r, 'confirmations'),
        ...pickInt(r, 'balance_sats'),
        ...pickIntOrStr(r, 'expires_at', token),
      }
    }
    case 'treasury_attest':
      return {
        ok: true,
        ...pickStr(r, 'account_id', token),
        ...pickStr(r, 'pubkey_xonly', token),
        ...pickStr(r, 'statement', token),
        ...pickInt(r, 'amount_sats'),
        ...pickStr(r, 'purpose', token),
        ...pickInt(r, 'timestamp_unix_ms'),
        ...pickStr(r, 'nonce_hex', token),
        ...pickStr(r, 'digest_hex', token),
        ...pickStr(r, 'signature_hex', token),
        ...pickStr(r, 'domain', token),
      }
    default:
      return { ok: false, error: { code: 'treasury_bad_response', message: 'unknown treasury result projection' } }
  }
}

// ---------------------------------------------------------------------------
// Tool schemas (DSH assertSupportedJsonSchema subset ONLY — no pattern/minimum)

const S = (description) => (description ? { type: 'string', description } : { type: 'string' })
const I = (description) => (description ? { type: 'integer', description } : { type: 'integer' })
const B = (description) => (description ? { type: 'boolean', description } : { type: 'boolean' })
const IDEMPOTENCY_DESC =
  'Required idempotency key matching ^[A-Za-z0-9._:-]{8,128}$. Always supply a stable value; on timeout or transport error retry ONLY with the exact same idempotency_key and fields.'
const AMOUNT_DESC =
  'Positive safe integer satoshis (integer number 1..9007199254740991; booleans, floats, strings and 0 are rejected). Caps are enforced server-side.'

const ERROR_SCHEMA = {
  type: 'object',
  properties: { code: S('Stable error code.'), message: S('Bounded human-readable error message (never contains tokens).') },
  required: ['code', 'message'],
  additionalProperties: false,
}
const EXPIRES_SCHEMA = { oneOf: [{ type: 'integer' }, { type: 'string' }], description: 'Expiry as unix timestamp or timestamp string when set.' }

function outputSchema(successProps) {
  return {
    type: 'object',
    properties: {
      ok: B('true on success, false on local/server/transport failure (inspect error.code).'),
      error: ERROR_SCHEMA,
      ...successProps,
    },
    required: ['ok'],
    additionalProperties: false,
  }
}

const PARAMETERS_BY_TOOL = {
  treasury_balance: { type: 'object', properties: {}, additionalProperties: false },
  treasury_overview: { type: 'object', properties: {}, additionalProperties: false },
  treasury_allocate: {
    type: 'object',
    properties: {
      child_ref: S('Child reference matching ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$. Exactly ONE of child_ref or child_account_id is required.'),
      child_account_id: S('Existing child account id matching ^acct_[0-9a-f]{32}$. Exactly ONE of child_ref or child_account_id is required.'),
      amount_sats: I(AMOUNT_DESC),
      idempotency_key: S(IDEMPOTENCY_DESC),
      ttl_seconds: I('Optional child budget TTL in seconds: integer 60..2592000 (60s to 30 days).'),
      note: S('Optional memo, stripped of control chars and hard-cut to 160 chars.'),
      create_missing: B('Optional: create child_ref account if missing (boolean, defaults to true when child_ref is used).'),
    },
    required: ['amount_sats', 'idempotency_key'],
    additionalProperties: false,
  },
  treasury_pay: {
    type: 'object',
    properties: {
      to_account_id: S('Internal payment recipient matching ^acct_[0-9a-f]{32}$ (0-fee internal ledger transfer). Exactly one of to_account_id or to_address in normal mode.'),
      to_address: S('On-chain withdrawal BTC bech32/bech32m address matching ^(bc1|tb1|bcrt1)[a-z0-9]{11,87}$. Network and checksum verified by server.'),
      amount_sats: I(`${AMOUNT_DESC} Required in normal mode; MUST be omitted when executing an approved authorization_id.`),
      idempotency_key: S(IDEMPOTENCY_DESC),
      note: S('Optional payment note, stripped of control chars and hard-cut to 160 chars (normal mode only).'),
      authorization_id: S('Approved authorization id matching ^auth_[0-9a-f]{32}$. When present, pass ONLY authorization_id and idempotency_key (no amount/address/note).'),
    },
    required: ['idempotency_key'],
    additionalProperties: false,
  },
  treasury_attest: {
    type: 'object',
    properties: {
      statement: S('Commitment/invoice statement to sign, non-empty string up to 1000 chars (exact text committed; not truncated).'),
      amount_sats: I('Optional positive integer satoshi commitment amount (e.g. invoice price).'),
      purpose: S('Optional purpose label string, at most 200 chars (key is purpose only).'),
    },
    required: ['statement'],
    additionalProperties: false,
  },
}

const TOOL_DEFS_META = [
  {
    name: 'treasury_balance',
    description:
      'Read-only: fetch your own Treasury bank account from treasuryd (GET /v1/me). Takes no parameters (no account_id — identity is resolved from your bearer token). Returns available_sats (spendable), balance_sats, reserved_sats (locked, cannot be spent), taproot_address (share it to fund this account directly on-chain), limits (per_tx_limit_sats, daily_limit_sats, auto_external_limit_sats), status, network and expiry.',
    output: outputSchema({
      account_id: S(), label: S(), parent_account_id: S(), pubkey_xonly: S(), taproot_address: S(),
      balance_sats: I(), reserved_sats: I(), available_sats: I(), status: S(),
      per_tx_limit_sats: I(), daily_limit_sats: I(), auto_external_limit_sats: I(),
      expires_at: EXPIRES_SCHEMA, network: S(),
    }),
  },
  {
    name: 'treasury_overview',
    description:
      'Read-only: fetch your own bank account and its subtree from treasuryd (GET /v1/subtree). Takes no parameters. Returns accounts (account_id, parent, label, status, balance_sats, available_sats, expires_at) and total_balance_sats. Never queries admin endpoints and never sees accounts outside your subtree.',
    output: outputSchema({
      accounts: {
        type: 'array',
        items: {
          type: 'object',
          properties: {
            account_id: S(), parent: S(), label: S(), status: S(),
            balance_sats: I(), available_sats: I(), expires_at: EXPIRES_SCHEMA,
          },
          additionalProperties: false,
        },
      },
      total_balance_sats: I(),
    }),
  },
  {
    name: 'treasury_allocate',
    description:
      'Write: allocate budget in satoshis from your own available_sats into a DIRECT child bank account (recursion primitive; POST /v1/allocate). Requires exactly ONE of child_ref or child_account_id, positive integer amount_sats, and an explicit idempotency_key matching ^[A-Za-z0-9._:-]{8,128}$. Optional ttl_seconds (60..2592000), note (<=160 chars, hard-cut), create_missing (default true for child_ref). You cannot allocate for or move funds of non-descendant accounts, and reserved_sats can never be eaten — treasuryd enforces caps atomically. A child bearer token is NEVER returned: child tokens are issued out-of-band by the operator (treasuryctl admin create-token). On timeout/transport error retry with the SAME idempotency_key.',
    output: outputSchema({
      to_account_id: S(), child_address: S(), balance_sats: I(), parent_balance_sats: I(), transfer_id: S(),
    }),
  },
  {
    name: 'treasury_pay',
    description:
      'Write: pay via treasuryd (POST /v1/pay). NORMAL MODE: exactly ONE of to_account_id (acct_ + 32 hex, internal 0-fee transfer) or to_address (bech32/bech32m bc1/tb1/bcrt1 address; network/checksum checked by server, wrong_network_address surfaced as ok:false), plus positive integer amount_sats, required idempotency_key, optional note (<=160 chars). External withdrawals within auto_external_limit_sats execute immediately; larger ones return status pending_approval with authorization_id — NOT paid! NEVER self-approve: await out-of-band human approval (treasuryctl admin approve <authorization_id>), then use APPROVAL EXECUTION MODE: call treasury_pay with ONLY {authorization_id, idempotency_key} (no amount/address/note — server re-reads frozen approved values). Reuse the SAME idempotency_key after timeout. confirmations===0 is broadcast to mempool (unconfirmed), never final.',
    output: outputSchema({
      status: S('executed, pending_approval, or server status string.'),
      transfer_id: S(), authorization_id: S(), intent_digest: S(), amount_sats: I(),
      fee_sats: I(), txid: S(), confirmations: I(), balance_sats: I(), expires_at: EXPIRES_SCHEMA,
    }),
  },
  {
    name: 'treasury_attest',
    description:
      'Commitment signing: sign a domain-separated BIP-340 statement with your account\'s own daemon-held key (POST /v1/attest) — NOT a generic hash/raw-digest signing oracle and never returns a private key. Params: statement (non-empty string, max 1000 chars), optional amount_sats (positive integer commitment, e.g. invoice price), optional purpose (string max 200 chars — key name is purpose). Returns account_id, pubkey_xonly, statement, amount_sats, purpose, timestamp_unix_ms, nonce_hex, digest_hex, signature_hex, domain so another agent can verify the commitment against your public key.',
    output: outputSchema({
      account_id: S(), pubkey_xonly: S(), statement: S(), amount_sats: I(), purpose: S(),
      timestamp_unix_ms: I(), nonce_hex: S(), digest_hex: S(), signature_hex: S(), domain: S(),
    }),
  },
]

// ---------------------------------------------------------------------------
// Renderers: concise readable summaries with sats integer + 8-decimal BTC

function renderError(prefix, value) {
  const code = typeof value?.error?.code === 'string' ? value.error.code : 'treasury_error'
  const msg = typeof value?.error?.message === 'string' ? value.error.message : 'unknown error'
  return `${prefix} failed (ok:false, code: ${code}): ${msg}`
}

function renderToolValue(toolName, _args, value) {
  if (!isPlainObject(value)) return `${toolName}: no result`
  if (!value.ok) {
    const label = toolName === 'treasury_pay' ? 'treasury_pay' : toolName
    return renderError(label, value)
  }
  switch (toolName) {
    case 'treasury_balance': {
      const lines = [
        `Treasury balance (account ${value.account_id ?? 'unknown'}, status ${value.status ?? 'unknown'}${value.network ? `, network ${value.network}` : ''}):`,
        `- available_sats (spendable): ${formatSatsBtc(value.available_sats)}`,
        `- balance_sats: ${formatSatsBtc(value.balance_sats)}; reserved_sats (locked): ${formatSatsBtc(value.reserved_sats)}`,
        `- limits sats: per_tx=${value.per_tx_limit_sats ?? 'n/a'}, daily=${value.daily_limit_sats ?? 'n/a'}, auto_external=${value.auto_external_limit_sats ?? 'n/a'}`,
      ]
      if (value.taproot_address) {
        lines.push(`- taproot_address: ${value.taproot_address} (fund this account directly on-chain at this address)`)
      }
      if (value.expires_at !== undefined) lines.push(`- expires_at: ${value.expires_at}`)
      return lines.join('\n')
    }
    case 'treasury_overview': {
      const count = Array.isArray(value.accounts) ? value.accounts.length : 0
      const lines = [
        `Treasury subtree: ${count} account(s), total_balance_sats ${formatSatsBtc(value.total_balance_sats)}.`,
      ]
      for (const a of (value.accounts ?? []).slice(0, 50)) {
        lines.push(`- ${a.account_id ?? '?'}${a.parent !== undefined ? ` (parent ${a.parent})` : ''} ${a.label ?? ''} [${a.status ?? '?'}]: balance ${formatSatsBtc(a.balance_sats)}, available ${formatSatsBtc(a.available_sats)}`)
      }
      if (count > 50) lines.push(`... ${count - 50} more account(s) omitted from text summary (all returned in value.accounts).`)
      return lines.join('\n')
    }
    case 'treasury_allocate': {
      return [
        `Allocated budget to child account ${value.to_account_id ?? 'unknown'} (transfer ${value.transfer_id ?? 'n/a'}).`,
        `- child new balance: ${formatSatsBtc(value.balance_sats)}`,
        `- your remaining parent balance_sats: ${formatSatsBtc(value.parent_balance_sats)} (spendable available_sats may also reflect reserved funds; check treasury_balance)`,
        value.child_address ? `- child_address: ${value.child_address}` : null,
        'Child bearer token is not returned here; the operator issues child tokens out-of-band (treasuryctl admin create-token / issue-token).',
      ].filter(Boolean).join('\n')
    }
    case 'treasury_pay': {
      if (value.status === 'pending_approval') {
        const lines = [
          `Payment NOT executed: status pending_approval. Awaiting human approval out-of-band (\`treasuryctl admin approve ${value.authorization_id ?? '<authorization_id>'}\`). Do NOT call treasury_pay again with new fields; to execute after approval call treasury_pay with {authorization_id, idempotency_key}.`,
          `- authorization_id: ${value.authorization_id ?? 'n/a'}`,
          `- intent_digest: ${value.intent_digest ?? 'n/a'}`,
          `- amount: ${formatSatsBtc(value.amount_sats)}`,
        ]
        if (value.expires_at !== undefined) lines.push(`- authorization expires_at: ${value.expires_at}`)
        return lines.join('\n')
      }
      if (value.txid) {
        // Never call a 0-confirmation transaction confirmed or settled.
        const chainLine = value.confirmations === 0 || value.confirmations === undefined
          ? 'Status: broadcast to mempool (unconfirmed). Not yet included in a block; do not treat this transaction as final.'
          : `Chain inclusion: ${value.confirmations} confirmation(s) on-chain (check required confirmations before treating high-value transfers as final).`
        return [
          `treasury_pay on-chain transaction ${value.txid}`,
          `- ${chainLine}`,
          `- amount: ${formatSatsBtc(value.amount_sats)}${isInt(value.fee_sats) ? `, fee: ${value.fee_sats} sats (${formatBtc(value.fee_sats)} BTC)` : ''}`,
          isInt(value.balance_sats) ? `- balance_sats after: ${formatSatsBtc(value.balance_sats)}` : null,
        ].filter(Boolean).join('\n')
      }
      return [
        `treasury_pay executed internal transfer (0-fee ledger movement${value.transfer_id ? `, transfer_id ${value.transfer_id}` : ''}).`,
        `- amount: ${formatSatsBtc(value.amount_sats)}`,
        isInt(value.balance_sats) ? `- balance_sats after: ${formatSatsBtc(value.balance_sats)}` : null,
      ].filter(Boolean).join('\n')
    }
    case 'treasury_attest': {
      return [
        `Signed treasury commitment (domain ${value.domain ?? 'n/a'}) for account ${value.account_id ?? 'unknown'} at ${value.timestamp_unix_ms ?? 'n/a'} ms:`,
        value.purpose !== undefined ? `- purpose: ${value.purpose}` : null,
        isInt(value.amount_sats) ? `- amount_sats: ${formatSatsBtc(value.amount_sats)}` : null,
        `- digest_hex: ${value.digest_hex ?? 'n/a'}`,
        `- signature_hex: ${value.signature_hex ?? 'n/a'}`,
        `- pubkey_xonly: ${value.pubkey_xonly ?? 'n/a'}`,
      ].filter(Boolean).join('\n')
    }
    default:
      return JSON.stringify(value)
  }
}

// ---------------------------------------------------------------------------
// Service call

async function executeTreasuryCall(cfg, toolName, args, exec, env) {
  const built = buildTreasuryRequest(toolName, args)
  if (built.ok === false) return built

  const rawToken = env?.[cfg.tokenEnv]
  if (typeof rawToken !== 'string' || rawToken.trim() === '') {
    return {
      ok: false,
      error: {
        code: 'token_missing',
        message: `treasury bearer token is not set in environment variable ${cfg.tokenEnv}; an operator must issue it out-of-band and export it for this session`,
      },
    }
  }
  const token = rawToken.trim()
  if (/[\s\u0000-\u001f\u007f]/.test(token)) {
    return {
      ok: false,
      error: {
        code: 'token_invalid',
        message: `bearer token in environment variable ${cfg.tokenEnv} contains whitespace or control characters`,
      },
    }
  }

  let res
  try {
    res = await request(cfg, {
      method: built.method,
      path: built.path,
      body: built.body,
      token,
      timeoutMs: cfg.timeoutMs,
      signal: exec?.signal,
    })
  } catch (error) {
    const code = typeof error?.code === 'string' ? error.code : 'treasury_unreachable'
    if (code === 'treasury_timeout') {
      const hint = built.isMutation
        ? `outcome is UNKNOWN (the payment/allocation may or may not have taken effect). Do NOT assume it failed and never switch keys: verify with treasury_balance/treasury_overview and, if retrying, use the SAME idempotency_key and identical fields.`
        : 'read-only request timed out; check treasuryd availability and retry.'
      return {
        ok: false,
        error: { code: 'treasury_timeout', message: `treasuryd did not respond within ${cfg.timeoutMs} ms; ${hint}` },
      }
    }
    if (code === 'treasury_aborted') {
      return { ok: false, error: { code: 'treasury_aborted', message: 'treasury call was cancelled before a result was received (outcome may be uncertain for writes)' } }
    }
    if (code === 'treasury_response_too_large') {
      return {
        ok: false,
        error: { code: 'treasury_response_too_large', message: `treasuryd response exceeded maxResultBytes (${cfg.maxResultBytes} bytes); response was discarded unread` },
      }
    }
    const detail = cleanMessage(error?.message ?? 'connection failed', token, 160)
    const hint = built.isMutation
      ? 'outcome may be uncertain if the request reached treasuryd — check treasury_balance before retrying with the SAME idempotency_key'
      : 'treasuryd may be down or socket path wrong'
    return { ok: false, error: { code: 'treasury_unreachable', message: `treasuryd transport error: ${detail} (${hint})` } }
  }

  let parsed
  try {
    parsed = res.text === '' ? null : JSON.parse(res.text)
  } catch {
    parsed = null
  }
  if (!isPlainObject(parsed)) {
    return {
      ok: false,
      error: { code: 'treasury_bad_response', message: `treasuryd returned a non-object or non-JSON response (HTTP ${res.status})` },
    }
  }

  if (parsed.ok === false) {
    const rawCode = parsed.error && typeof parsed.error === 'object' ? parsed.error.code : undefined
    const code = typeof rawCode === 'string' && RE_SAFE_CODE.test(rawCode) ? rawCode : 'treasury_error'
    const rawMsg = parsed.error && typeof parsed.error === 'object' ? parsed.error.message : undefined
    const message = typeof rawMsg === 'string' && rawMsg.trim() !== ''
      ? cleanMessage(rawMsg, token, 300)
      : `treasuryd refused the request (HTTP ${res.status}, code ${code})`
    return { ok: false, error: { code, message } }
  }

  if (parsed.ok !== true) {
    return {
      ok: false,
      error: { code: 'treasury_bad_response', message: `treasuryd response envelope must be {ok:true,result:{...}} or {ok:false,error:{...}} (HTTP ${res.status})` },
    }
  }
  if (res.status < 200 || res.status >= 300 || !isPlainObject(parsed.result)) {
    return {
      ok: false,
      error: { code: 'treasury_bad_response', message: `treasuryd returned ok:true with invalid result or unexpected HTTP ${res.status}` },
    }
  }

  return projectResult(toolName, parsed.result, token)
}

// ---------------------------------------------------------------------------
// Plugin entry (Cordis named `{ name, inject, apply }` + default object)

export function apply(ctx, rawConfig = {}) {
  const cfg = normalizeConfig(rawConfig)
  const env = process.env

  if (typeof ctx.tools.guard === 'function') {
    ctx.tools.guard((exec) => {
      const toolName = exec?.name
      if (!TOOL_NAMES.includes(toolName)) return undefined
      const args = exec?.arguments === undefined ? {} : exec.arguments
      if (!isPlainObject(args)) {
        return {
          reason: 'bad_request: treasury tool arguments must be a JSON object',
          info: { name: 'TreasuryArgumentDenied', code: 'bad_request' },
        }
      }
      const extraErr = forbiddenOrExtraKey(args, toolName)
      if (extraErr !== null) {
        return {
          reason: `bad_request: ${extraErr.error.message}`,
          info: { name: 'TreasuryArgumentDenied', code: 'bad_request' },
        }
      }
      return undefined
    })
  }

  for (const meta of TOOL_DEFS_META) {
    ctx.tools.register({
      name: meta.name,
      description: meta.description,
      parameters: PARAMETERS_BY_TOOL[meta.name],
      output: {
        schema: meta.output,
        render: (args, value) => [{ type: 'text', text: renderToolValue(meta.name, args, value) }],
      },
      guidance: {
        order: GUIDANCE_ORDER,
        text: GUIDANCE[meta.name],
        retirement: 'The treasury bank account tools are no longer available. Their guidance no longer applies.',
      },
      async execute(args, exec) {
        return executeTreasuryCall(cfg, meta.name, args, exec, env)
      },
    })
  }

  if (ctx.systemPrompt && typeof ctx.systemPrompt.section === 'function') {
    const baseOrder = typeof ctx.systemPrompt.getSectionOrder === 'function'
      ? ctx.systemPrompt.getSectionOrder(GUIDANCE_ORDER)
      : 3100
    ctx.systemPrompt.section({
      name: 'treasury',
      order: baseOrder + 5,
      text: PROMPT_SECTION,
      interpolate: false,
      retirement: 'The treasury bank account tools guidance no longer applies.',
    })
  }
}

export default { name, inject, apply }
