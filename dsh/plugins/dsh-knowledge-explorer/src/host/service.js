/**
 * Host transport, configuration, and credential resolution for
 * `@local/dsh-knowledge-explorer`. Zero external npm dependencies.
 * Tokens are read at call time (never persisted or logged).
 */
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'

export const DEFAULT_TOKEN_ENV = 'DSH_KNOWLEDGE_TOKEN'
export const DEFAULT_MEMORY_TOKEN_ENV = 'DSH_KNOWLEDGE_MEMORY_TOKEN'
export const DEFAULT_TIMEOUT_MS = 20000
export const DEFAULT_MAX_RESPONSE_BYTES = 8 * 1024 * 1024

const RETRY_ERROR_CODES = new Set(['capability_required', 'memory_not_permitted', 'unauthorized'])

function nonEmptyString(v) {
  return typeof v === 'string' && v.trim() !== ''
}

export function defaultHomeSocketUrl() {
  return `unix:${os.homedir()}/.local/share/agentkb/kb/run/knowledge.sock`
}

export function defaultSharedKbDir() {
  return path.join(os.homedir(), '.agents', 'knowledge')
}

export function normalizeConfig(raw = {}) {
  const obj = raw && typeof raw === 'object' && !Array.isArray(raw) ? raw : {}
  const mem = obj.memory && typeof obj.memory === 'object' && !Array.isArray(obj.memory) ? obj.memory : {}
  const tokenEnv = nonEmptyString(obj.tokenEnv) ? obj.tokenEnv.trim() : DEFAULT_TOKEN_ENV
  const memoryTokenEnv = nonEmptyString(obj.memoryTokenEnv)
    ? obj.memoryTokenEnv.trim()
    : nonEmptyString(mem.tokenEnv) ? mem.tokenEnv.trim() : DEFAULT_MEMORY_TOKEN_ENV
  return {
    serviceUrl: nonEmptyString(obj.serviceUrl) ? obj.serviceUrl.trim() : undefined,
    tokenEnv,
    memoryTokenEnv,
    memory: { tokenEnv: memoryTokenEnv },
    projectId: nonEmptyString(obj.projectId) ? obj.projectId.trim() : undefined,
    sharedKbDir: nonEmptyString(obj.sharedKbDir) ? obj.sharedKbDir : defaultSharedKbDir(),
    sharedKbEnabled: obj.sharedKbEnabled !== false,
    timeoutMs: typeof obj.timeoutMs === 'number' && Number.isFinite(obj.timeoutMs) && obj.timeoutMs > 0
      ? obj.timeoutMs
      : DEFAULT_TIMEOUT_MS,
  }
}

function socketExists(url) {
  try {
    if (typeof url !== 'string' || !url.startsWith('unix:')) return false
    const p = socketPathFromUnix(url)
    return p !== '' && fs.existsSync(p)
  } catch {
    return false
  }
}

function socketPathFromUnix(serviceUrl) {
  let rest = serviceUrl.slice('unix:'.length)
  if (rest.startsWith('//')) rest = rest.slice(1)
  return rest
}

/**
 * Resolve agentkb base URL by priority:
 *  1. env.DSH_KNOWLEDGE_URL
 *  2. cfg.serviceUrl when http(s):// or an existing unix: socket path
 *  3. ~/.local/share/agentkb/kb/run/knowledge.sock when present
 *  4. /run/agent-native-os/knowledge/knowledge.sock when present
 *  5. cfg.serviceUrl when non-empty, else home socket fallback
 */
export function resolveServiceUrl(cfg = {}, env = process.env) {
  const envUrl = env?.DSH_KNOWLEDGE_URL
  if (nonEmptyString(envUrl)) return envUrl.trim()

  const cfgUrl = typeof cfg?.serviceUrl === 'string' ? cfg.serviceUrl.trim() : ''
  if (cfgUrl !== '') {
    if (cfgUrl.startsWith('http://') || cfgUrl.startsWith('https://')) return cfgUrl
    if (cfgUrl.startsWith('unix:') && socketExists(cfgUrl)) return cfgUrl
  }

  const homeSock = defaultHomeSocketUrl()
  if (socketExists(homeSock)) return homeSock

  const runSock = 'unix:/run/agent-native-os/knowledge/knowledge.sock'
  if (socketExists(runSock)) return runSock

  return cfgUrl !== '' ? cfgUrl : 'unix:/home/kirakira/.local/share/agentkb/kb/run/knowledge.sock'
}

export function parseServiceUrl(serviceUrl) {
  if (typeof serviceUrl !== 'string' || serviceUrl.trim() === '') {
    const err = new Error('knowledge serviceUrl must be a non-empty string (unix:<path> or http://<host>:<port>)')
    err.code = 'invalid_service_url'
    throw err
  }
  const s = serviceUrl.trim()
  if (s.startsWith('unix:')) {
    const socketPath = socketPathFromUnix(s)
    if (socketPath === '') {
      const err = new Error('knowledge unix serviceUrl is missing a socket path')
      err.code = 'invalid_service_url'
      throw err
    }
    return { kind: 'unix', socketPath }
  }
  let url
  try {
    url = new URL(s)
  } catch {
    const err = new Error('knowledge serviceUrl must be unix:<path> or http://<host>:<port>')
    err.code = 'invalid_service_url'
    throw err
  }
  if (url.protocol === 'https:') {
    const err = new Error('agentkb service URL must be loopback http:// or unix: (https:// is not supported)')
    err.code = 'invalid_service_url'
    throw err
  }
  if (url.protocol !== 'http:') {
    const err = new Error(`agentkb service URL protocol ${url.protocol} is not supported (use http:// or unix:)`)
    err.code = 'invalid_service_url'
    throw err
  }
  const host = url.hostname.replace(/^\[|\]$/g, '')
  const port = Number(url.port || 80)
  return { kind: 'http', host, port }
}

/**
 * One HTTP request over a Unix socket or loopback TCP.
 * Resolves `{ status, body, text }` for every HTTP status (4xx/5xx included).
 * Rejects only on transport errors, timeout, abort, or >8 MiB response.
 */
export function requestJson(serviceUrl, { method = 'GET', path: reqPath = '/', headers = {}, body, signal, timeoutMs = DEFAULT_TIMEOUT_MS } = {}) {
  let target
  try {
    target = parseServiceUrl(serviceUrl)
  } catch (err) {
    return Promise.reject(err)
  }
  const cap = DEFAULT_MAX_RESPONSE_BYTES
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      const err = new Error('request aborted')
      err.name = 'AbortError'
      err.code = 'aborted'
      reject(err)
      return
    }

    const payload = body === undefined
      ? undefined
      : Buffer.from(typeof body === 'string' ? body : JSON.stringify(body), 'utf8')
    const reqHeaders = { accept: 'application/json', connection: 'close', ...headers }
    if (target.kind === 'http' && target.host === 'localhost' && reqHeaders.host === undefined) {
      reqHeaders.host = '127.0.0.1'
    }
    if (payload !== undefined) {
      if (!Object.keys(reqHeaders).some(k => k.toLowerCase() === 'content-type')) {
        reqHeaders['content-type'] = 'application/json'
      }
      reqHeaders['content-length'] = String(payload.length)
    }

    const options = target.kind === 'unix'
      ? { socketPath: target.socketPath, path: reqPath, method, headers: reqHeaders, agent: false }
      : { host: target.host, port: target.port, path: reqPath, method, headers: reqHeaders, agent: false }

    let settled = false
    let timer = null
    const finish = (fn, value) => {
      if (settled) return
      settled = true
      if (timer !== null) clearTimeout(timer)
      signal?.removeEventListener?.('abort', onAbort)
      fn(value)
    }

    const req = http.request(options, (res) => {
      const chunks = []
      let size = 0
      let abortedByCap = false
      res.on('data', (chunk) => {
        if (abortedByCap) return
        size += chunk.length
        if (size > cap) {
          abortedByCap = true
          const err = new Error(`knowledge service response exceeded ${cap} bytes`)
          err.code = 'response_too_large'
          finish(reject, err)
          req.destroy(err)
          res.destroy()
          return
        }
        chunks.push(chunk)
      })
      res.on('error', (err) => {
        finish(reject, err)
      })
      res.on('aborted', () => {
        if (!abortedByCap) {
          const err = new Error('knowledge service response aborted')
          err.code = 'kb_aborted'
          finish(reject, err)
        }
      })
      res.on('end', () => {
        if (abortedByCap) return
        const text = Buffer.concat(chunks).toString('utf8')
        let parsed = text
        if (text === '') {
          parsed = null
        } else {
          try { parsed = JSON.parse(text) } catch { parsed = text }
        }
        finish(resolve, { status: res.statusCode ?? 0, body: parsed, text })
      })
    })

    const onAbort = () => {
      const err = new Error('request aborted')
      err.name = 'AbortError'
      err.code = 'aborted'
      finish(reject, err)
      req.destroy(err)
    }
    signal?.addEventListener?.('abort', onAbort, { once: true })

    timer = setTimeout(() => {
      const err = new Error(`knowledge service request timed out after ${timeoutMs} ms`)
      err.code = 'kb_timeout'
      finish(reject, err)
      req.destroy(err)
    }, timeoutMs)
    if (typeof timer.unref === 'function') timer.unref()

    req.on('error', (err) => {
      finish(reject, err)
    })

    if (payload !== undefined) req.write(payload)
    req.end()
  })
}

/**
 * Resolve a token by env-var name from ctx.credentials at call time, falling
 * back to process.env. Never throws and never logs token values.
 */
export async function readToken(ctx, envName, env = process.env) {
  if (typeof envName !== 'string' || envName === '') return undefined
  let credentials
  try {
    credentials = typeof ctx?.get === 'function' ? ctx.get('credentials') : ctx?.credentials
  } catch {
    credentials = undefined
  }
  if (credentials && typeof credentials.resolve === 'function') {
    try {
      const hit = await credentials.resolve(envName)
      if (typeof hit?.value === 'string' && hit.value.trim() !== '') return hit.value.trim()
    } catch {
      // fall through to process.env
    }
  }
  const v = env?.[envName]
  return typeof v === 'string' && v.trim() !== '' ? v.trim() : undefined
}

function redactTokens(text, tokens) {
  let s = String(text)
  for (const t of tokens) {
    if (typeof t === 'string' && t.length >= 4) s = s.split(t).join('[redacted]')
  }
  return s
}

function isRetryableAuthFailure(status, body) {
  if (status === 401 || status === 403) return true
  const code = body && typeof body === 'object' && body.error && typeof body.error === 'object'
    ? body.error.code
    : undefined
  return typeof code === 'string' && RETRY_ERROR_CODES.has(code)
}

/**
 * Call an agentkb HTTP endpoint with token selection and one-shot retry on the
 * alternate token for auth/capability errors. Resolves parsed JSON body on 2xx;
 * throws Error `{ code, message, status }` otherwise.
 */
export async function callService(ctx, cfg, { method = 'GET', path: reqPath, body, signal, memory = false, timeoutMs, headers: extraHeaders } = {}) {
  const config = cfg && cfg.tokenEnv ? cfg : normalizeConfig(cfg || {})
  const serviceUrl = resolveServiceUrl(config)
  const tokenEnv = config.tokenEnv || DEFAULT_TOKEN_ENV
  const memoryTokenEnv = config.memoryTokenEnv || config.memory?.tokenEnv || DEFAULT_MEMORY_TOKEN_ENV

  const libTok = await readToken(ctx, tokenEnv)
  const memTok = await readToken(ctx, memoryTokenEnv)
  const primary = memory ? (memTok || libTok) : (libTok || memTok)
  const other = memory ? libTok : memTok

  const makeHeaders = (tok) => {
    const h = { accept: 'application/json', ...extraHeaders }
    if (tok) h.authorization = `Bearer ${tok}`
    if (body !== undefined) h['content-type'] = 'application/json'
    if (config.projectId) h['x-agentos-project'] = String(config.projectId)
    return h
  }

  const effectiveTimeout = typeof timeoutMs === 'number' && timeoutMs > 0
    ? timeoutMs
    : (config.timeoutMs || DEFAULT_TIMEOUT_MS)

  let usedToken = primary
  let res = await requestJson(serviceUrl, {
    method,
    path: reqPath,
    headers: makeHeaders(usedToken),
    body,
    signal,
    timeoutMs: effectiveTimeout,
  })

  if (isRetryableAuthFailure(res.status, res.body) && other && other !== usedToken) {
    usedToken = other
    res = await requestJson(serviceUrl, {
      method,
      path: reqPath,
      headers: makeHeaders(usedToken),
      body,
      signal,
      timeoutMs: effectiveTimeout,
    })
  }

  if (res.status < 200 || res.status >= 300) {
    const b = res.body && typeof res.body === 'object' ? res.body : null
    const rawCode = b?.error?.code
    const code = typeof rawCode === 'string' && rawCode !== '' ? rawCode : `kb_http_${res.status}`
    const rawMsg = b?.error?.message
    const msg = typeof rawMsg === 'string' && rawMsg !== ''
      ? rawMsg
      : (res.status === 0 ? 'knowledge service returned no HTTP status' : `knowledge service HTTP ${res.status}`)
    const err = new Error(redactTokens(msg, [libTok, memTok]))
    err.code = code
    err.status = res.status
    throw err
  }

  return res.body
}

export function toErrorInfo(err, fallbackCode = 'internal') {
  const code = err && typeof err.code === 'string' && err.code !== '' ? err.code : fallbackCode
  const message = err && typeof err.message === 'string' && err.message !== ''
    ? err.message
    : String(err ?? 'unknown error')
  const out = { code, message }
  if (err && typeof err.status === 'number') out.status = err.status
  return out
}

export function domainError(code, message, status) {
  const err = new Error(message)
  err.code = code
  if (status !== undefined) err.status = status
  return err
}
