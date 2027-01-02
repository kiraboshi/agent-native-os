/**
 * `@local/dsh-session-x11-live` — Host half.
 *
 * View-only live X11 view of running agentosd broker sessions. The host talks
 * to the broker's Unix socket (same JSON-lines protocol as `agentos`) and
 * samples one MJPEG frame per request with `ffmpeg -f x11grab` inside the
 * session's own sandbox/identity. Two owner-only exact Fetch routes are
 * registered on the shared /api channel:
 *
 *   POST /api/session-x11/list  -> running broker sessions (id, display, label…)
 *   POST /api/session-x11/frame -> { session, width, height, quality } -> image/jpeg
 *   POST /api/session-x11/stream -> { session, width, height, quality, fps, duration } ->
 *        multipart/x-mixed-replace MJPEG (one ffmpeg capture per burst)
 *
 * Nothing here widens a session's isolation: frame capture runs through
 * `session.exec`, the same path the `agentos` CLI uses.
 */
import fs from 'node:fs'
import net from 'node:net'
import os from 'node:os'
import path from 'node:path'

export const name = 'session-x11-live'
export const inject = ['connection']

export const ROUTE_BASE = '/api/session-x11'

const DEFAULT_SOCKETS = [
  '/run/agent-native-os/broker.sock',
  path.join(os.homedir(), '.config/agent-native-os/broker.sock'),
  '/var/lib/agent-native-os/broker.sock',
]
const DEFAULT_TOKEN = path.join(os.homedir(), '.config/agent-native-os/token')

const DEFAULT_WIDTH = 1280
const DEFAULT_HEIGHT = 800
const DEFAULT_QUALITY = 6
const DEFAULT_FPS = 10
const DEFAULT_BURST_SECS = 2
const MAX_FPS = 20
const MAX_BURST_SECS = 5
const MAX_WIDTH = 2560
const MAX_HEIGHT = 1600
const MAX_FRAME_BYTES = 16 * 1024 * 1024
const MAX_BURST_BYTES = 32 * 1024 * 1024
const BROKER_TIMEOUT_MS = 30_000
const MAX_BODY_BYTES = 64 * 1024
const NO_STORE = { 'cache-control': 'no-store' }

function resolveSocket(config) {
  if (config && typeof config.socket === 'string' && config.socket.trim() !== '') {
    return path.resolve(config.socket)
  }
  const env = (process.env.AGENTOS_BROKER_SOCKET ?? '').trim()
  if (env !== '') return path.resolve(env)
  for (const candidate of DEFAULT_SOCKETS) {
    if (fs.existsSync(candidate)) return candidate
  }
  return DEFAULT_SOCKETS[0]
}

function resolveTokenFile(config) {
  if (config && typeof config.tokenFile === 'string' && config.tokenFile.trim() !== '') {
    return path.resolve(config.tokenFile)
  }
  const env = (process.env.AGENTOS_TOKEN_FILE ?? '').trim()
  return env !== '' ? path.resolve(env) : DEFAULT_TOKEN
}

function readToken(config) {
  const env = (process.env.AGENTOS_TOKEN ?? '').trim()
  if (env !== '') return env
  const file = resolveTokenFile(config)
  let token
  try {
    token = fs.readFileSync(file, 'utf8').trim()
  } catch (error) {
    if (error?.code === 'ENOENT') {
      throw new Error(`session-x11-live: no agent token at ${file}`)
    }
    throw error
  }
  if (token === '') throw new Error(`session-x11-live: empty agent token at ${file}`)
  return token
}

/** One JSON-lines request/response on the broker Unix socket. */
export function brokerCall(socketPath, request, timeoutMs = BROKER_TIMEOUT_MS) {
  return new Promise((resolve, reject) => {
    if (!fs.existsSync(socketPath)) {
      reject(new Error(`session-x11-live: broker socket not found at ${socketPath}`))
      return
    }
    const socket = net.createConnection(socketPath)
    let buffer = ''
    let settled = false
    const finish = (fn, value) => {
      if (settled) return
      settled = true
      socket.destroy()
      fn(value)
    }
    socket.setTimeout(timeoutMs)
    socket.on('connect', () => {
      socket.write(`${JSON.stringify(request)}\n`)
    })
    socket.on('data', (chunk) => {
      buffer += chunk.toString('utf8')
      const newline = buffer.indexOf('\n')
      if (newline === -1) return
      try {
        finish(resolve, JSON.parse(buffer.slice(0, newline)))
      } catch (error) {
        finish(reject, new Error(`session-x11-live: invalid broker response: ${error.message}`))
      }
    })
    socket.on('end', () => {
      if (!settled && buffer.trim() !== '') {
        try {
          finish(resolve, JSON.parse(buffer))
        } catch {
          finish(reject, new Error('session-x11-live: broker closed with an invalid response'))
        }
      }
    })
    socket.on('error', (error) => finish(reject, error))
    socket.on('timeout', () => finish(reject, new Error(`session-x11-live: broker timed out after ${timeoutMs} ms`)))
  })
}

function clampInt(value, min, max, fallback) {
  const n = Number(value)
  if (!Number.isFinite(n)) return fallback
  return Math.max(min, Math.min(max, Math.trunc(n)))
}

function jsonResponse(payload, status = 200) {
  return Response.json(payload, { status, headers: NO_STORE })
}

function errorResponse(status, code, message) {
  return jsonResponse({ ok: false, error: { code, message } }, status)
}

async function readJsonBody(request) {
  const text = await request.text()
  if (Buffer.byteLength(text, 'utf8') > MAX_BODY_BYTES) {
    throw Object.assign(new Error('request body too large'), { status: 413, code: 'payload_too_large' })
  }
  if (text.trim() === '') return {}
  let parsed
  try {
    parsed = JSON.parse(text)
  } catch {
    throw Object.assign(new Error('body must be a JSON object'), { status: 400, code: 'bad_request' })
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw Object.assign(new Error('body must be a JSON object'), { status: 400, code: 'bad_request' })
  }
  return parsed
}

function sessionRow(session) {
  const row = session && typeof session === 'object' ? session : {}
  return {
    id: String(row.id ?? ''),
    display: typeof row.display === 'number' ? row.display : null,
    status: String(row.status ?? 'unknown'),
    label: typeof row.label === 'string' ? row.label : '',
    agentId: typeof row.agent_id === 'string' ? row.agent_id : '',
    account: typeof row.account === 'string' ? row.account : '',
    networkMode: typeof row.network_mode === 'string' ? row.network_mode : '',
    systemdUnit: typeof row.systemd_unit === 'string' ? row.systemd_unit : '',
    createdAt: typeof row.created_at === 'string' ? row.created_at : '',
  }
}

/** ffmpeg argv that grabs one frame of display :N and writes JPEG to stdout. */
export function frameCommand(display, { width, height, quality }) {
  const size = `${width}x${height}`
  return [
    'ffmpeg', '-hide_banner', '-loglevel', 'error', '-nostdin',
    '-f', 'x11grab', '-draw_mouse', '0',
    '-video_size', size, '-framerate', '2', '-i', `:${display}`,
    '-frames:v', '1', '-c:v', 'mjpeg', '-q:v', String(quality),
    '-f', 'image2pipe', '-vcodec', 'mjpeg', '-',
  ]
}

/**
 * ffmpeg argv that grabs a live MJPEG stream of display :N to stdout.
 * `-t` bounds the burst so the broker's `session.exec` can return it.
 */
export function streamCommand(display, { width, height, quality, fps, duration }) {
  const size = `${width}x${height}`
  return [
    'ffmpeg', '-hide_banner', '-loglevel', 'error', '-nostdin',
    '-f', 'x11grab', '-draw_mouse', '0',
    '-video_size', size, '-framerate', String(fps), '-t', String(duration),
    '-i', `:${display}`,
    '-c:v', 'mjpeg', '-q:v', String(quality),
    '-f', 'mjpeg', '-',
  ]
}

/** Split a concatenated MJPEG byte stream into individual JPEG frames. */
export function splitMjpeg(bytes) {
  const frames = []
  let cursor = 0
  while (cursor < bytes.length - 1) {
    const start = bytes.indexOf(Buffer.from([0xff, 0xd8]), cursor)
    if (start === -1) break
    const end = bytes.indexOf(Buffer.from([0xff, 0xd9]), start + 2)
    if (end === -1) break
    frames.push(bytes.subarray(start, end + 2))
    cursor = end + 2
  }
  return frames
}

function multipartStream(frames, signal, frameDelayMs = 0) {
  let index = 0
  const encoder = new TextEncoder()
  return new ReadableStream({
    async pull(controller) {
      if (signal?.aborted) {
        try { controller.close() } catch { /* already closed */ }
        return
      }
      if (index >= frames.length) {
        try { controller.close() } catch { /* already closed */ }
        return
      }
      const frame = frames[index]
      index += 1
      const head = encoder.encode(`--frame\r\ncontent-type: image/jpeg\r\ncontent-length: ${frame.length}\r\n\r\n`)
      const tail = encoder.encode('\r\n')
      controller.enqueue(Buffer.concat([Buffer.from(head), frame, Buffer.from(tail)]))
      if (frameDelayMs > 0) await new Promise((resolve) => setTimeout(resolve, frameDelayMs))
    },
  })
}

/** Build the host handlers with an injectable broker client (for tests). */
export function createHandlers(options = {}) {
  const config = options.config ?? {}
  const socketPath = options.socketPath ?? resolveSocket(config)
  const tokenFile = options.tokenFile ?? resolveTokenFile(config)
  const call = options.call ?? ((request, timeoutMs) => brokerCall(socketPath, request, timeoutMs))
  const read = options.readToken ?? (() => readToken(config))

  async function list() {
    const response = await call({ op: 'session.list', token: read() })
    if (!response || response.ok !== true) {
      throw new Error(`broker session.list failed: ${response?.error ?? 'unknown error'}`)
    }
    const sessions = Array.isArray(response.sessions) ? response.sessions.map(sessionRow) : []
    return { ok: true, sessions: sessions.filter((row) => row.id !== '') }
  }

  async function resolveSession(body) {
    const session = typeof body.session === 'string' ? body.session.trim() : ''
    if (!/^session-[A-Za-z0-9._-]+$/.test(session)) {
      throw Object.assign(new Error('session must be a broker session id like session-200'), { status: 400, code: 'bad_request' })
    }
    const listed = await list()
    const row = listed.sessions.find((item) => item.id === session)
    if (!row) {
      throw Object.assign(new Error(`unknown session ${session}`), { status: 404, code: 'not_found' })
    }
    if (row.display === null) {
      throw Object.assign(new Error(`session ${session} has no display`), { status: 409, code: 'no_display' })
    }
    if (row.status !== 'running') {
      throw Object.assign(new Error(`session ${session} is ${row.status}, not running`), { status: 409, code: 'not_running' })
    }
    return { session, row }
  }

  async function execCapture(session, script, timeoutSecs) {
    const response = await call({
      op: 'session.exec',
      token: read(),
      session,
      timeout: timeoutSecs,
      cmd: ['/bin/sh', '-c', script],
    })
    if (!response || response.ok !== true) {
      throw new Error(`broker session.exec failed: ${response?.error ?? 'unknown error'}`)
    }
    const result = response.result && typeof response.result === 'object' ? response.result : {}
    if (result.ok !== true || (typeof result.exit === 'number' && result.exit !== 0)) {
      const detail = String(result.stderr || '').trim().slice(-500)
      throw Object.assign(
        new Error(`frame capture failed for ${session}${detail ? `: ${detail}` : ''}`),
        { status: 502, code: 'capture_failed' },
      )
    }
    return typeof result.stdout === 'string' ? result.stdout.trim() : ''
  }

  function decode(encoded, limit) {
    if (encoded === '') {
      throw Object.assign(new Error('frame capture returned no data'), { status: 502, code: 'empty_frame' })
    }
    if (encoded.length > Math.ceil(limit / 3) * 4) {
      throw Object.assign(new Error('frame exceeds the size limit'), { status: 502, code: 'frame_too_large' })
    }
    const bytes = Buffer.from(encoded, 'base64')
    if (bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8) {
      throw Object.assign(new Error('capture did not return a JPEG frame'), { status: 502, code: 'bad_frame' })
    }
    return bytes
  }

  async function frame(body) {
    const { session, row } = await resolveSession(body)
    const width = clampInt(body.width, 160, MAX_WIDTH, DEFAULT_WIDTH)
    const height = clampInt(body.height, 100, MAX_HEIGHT, DEFAULT_HEIGHT)
    const quality = clampInt(body.quality, 2, 31, DEFAULT_QUALITY)
    const timeoutSecs = clampInt(body.timeoutSecs, 5, 25, 20)
    const script = `${frameCommand(row.display, { width, height, quality }).map(shellQuote).join(' ')} 2>/dev/null | base64 -w0`
    const encoded = await execCapture(session, script, timeoutSecs)
    return decode(encoded, MAX_FRAME_BYTES)
  }

  async function stream(body, signal) {
    const { session, row } = await resolveSession(body)
    const width = clampInt(body.width, 160, MAX_WIDTH, DEFAULT_WIDTH)
    const height = clampInt(body.height, 100, MAX_HEIGHT, DEFAULT_HEIGHT)
    const quality = clampInt(body.quality, 2, 31, DEFAULT_QUALITY)
    const fps = clampInt(body.fps, 2, MAX_FPS, DEFAULT_FPS)
    const rawDuration = Number(body.duration)
    const duration = Number.isFinite(rawDuration)
      ? Math.min(MAX_BURST_SECS, Math.max(0.2, rawDuration))
      : DEFAULT_BURST_SECS
    const timeoutSecs = clampInt(body.timeoutSecs, 5, 25, 20)
    const frameDelayMs = clampInt(body.frameDelayMs, 0, 200, 0)
    const script = `${streamCommand(row.display, { width, height, quality, fps, duration }).map(shellQuote).join(' ')} 2>/dev/null | base64 -w0`
    const encoded = await execCapture(session, script, timeoutSecs)
    const bytes = decode(encoded, MAX_BURST_BYTES)
    const frames = splitMjpeg(bytes)
    if (frames.length === 0) {
      throw Object.assign(new Error('capture returned no JPEG frames'), { status: 502, code: 'bad_frame' })
    }
    return new Response(multipartStream(frames, signal, frameDelayMs), {
      status: 200,
      headers: {
        'content-type': 'multipart/x-mixed-replace; boundary=frame',
        'cache-control': 'no-store',
      },
    })
  }

  return { list, frame, stream }
}

function shellQuote(value) {
  return `'${String(value).replaceAll("'", `'\\''`)}'`
}

export function buildRoutes(handlers) {
  return [
    {
      path: `${ROUTE_BASE}/list`,
      methods: ['POST'],
      requestBody: 'buffered',
      fetch: async (request) => {
        try {
          await readJsonBody(request)
          const value = await handlers.list()
          return jsonResponse(value)
        } catch (error) {
          return routeError(error)
        }
      },
    },
    {
      path: `${ROUTE_BASE}/frame`,
      methods: ['POST'],
      requestBody: 'buffered',
      fetch: async (request) => {
        try {
          const body = await readJsonBody(request)
          const bytes = await handlers.frame(body)
          return new Response(bytes, {
            status: 200,
            headers: { 'content-type': 'image/jpeg', 'cache-control': 'no-store' },
          })
        } catch (error) {
          return routeError(error)
        }
      },
    },
    {
      path: `${ROUTE_BASE}/stream`,
      methods: ['POST'],
      requestBody: 'buffered',
      fetch: async (request) => {
        try {
          const body = await readJsonBody(request)
          return await handlers.stream(body, request.signal)
        } catch (error) {
          return routeError(error)
        }
      },
    },
  ]
}

function routeError(error) {
  const status = typeof error?.status === 'number' ? error.status : 500
  const code = typeof error?.code === 'string' ? error.code : 'internal'
  const message = error?.message ? String(error.message) : 'internal error'
  return errorResponse(status, code, message)
}

export function apply(ctx, config = {}) {
  if (!ctx?.connection?.fetch || typeof ctx.connection.fetch.register !== 'function') {
    throw new Error('session-x11-live: ctx.connection.fetch.register is required')
  }
  if (typeof ctx.effect !== 'function') {
    throw new Error('session-x11-live: ctx.effect is required')
  }
  const handlers = createHandlers({ config })
  const routes = buildRoutes(handlers)
  ctx.effect(() => {
    const disposers = routes.map((route) => ctx.connection.fetch.register(route))
    let disposed = false
    return async () => {
      if (disposed) return
      disposed = true
      await Promise.all(disposers.map(async (dispose) => {
        if (typeof dispose !== 'function') return
        try { await dispose() } catch { /* dispose remaining routes */ }
      }))
    }
  }, 'session-x11-live: fetch routes')
}
