/**
 * DSH integration for the agentos knowledge service (agentkb).
 *
 * Registers the knowledge tools as native DSH tools calling the service's
 * HTTP API (/kb/v1) over its local Unix socket (or a loopback URL), a short
 * system-prompt paragraph, and the `knowledge` skill from this bundle.
 *
 * Tool names follow the Decodex contract (`knowledge_*`). The eight tools the
 * skill teaches are registered here; `knowledge_search_memory` is an
 * additional, memory-only tool (registered but refused and without guidance
 * unless memory is enabled with a memory token).
 *
 * Tokens are read at call time from the environment (or `ctx.credentials`
 * when present), never from configuration. A memory call — a
 * the central `sessions` base (every transcript; project is a metadata
 * dimension, filter with project/engine/origin), a `thread:` or memory-URI ref,
 * `boundaryType: "personal"`, `sourceMode: "session"`, or the memory tool —
 * is denied by `ctx.tools.guard` unless `memory.enabled` is true and the
 * memory token env var holds a token; discovery refresh/reindex and turn-end
 * ingest nudges are admin writes. The service enforces the capability
 * server-side from the token scope; this gate is the UX layer.
 */
import fs from 'node:fs'
import http from 'node:http'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

export const name = 'knowledge'

/**
 * `tools` and `systemPrompt` are required; `skills` is optional (wrapped in
 * ctx.inject so a profile without the skill registry still gets the tools).
 */
export const inject = ['tools', 'systemPrompt']

const PACKAGE_DIR = path.dirname(fileURLToPath(import.meta.url))
const SKILL_DIR = path.join(PACKAGE_DIR, 'skills', 'knowledge')
const DEFAULT_SERVICE_URL = 'unix:/run/agent-native-os/knowledge/knowledge.sock'
const DEFAULT_TOKEN_ENV = 'DSH_KNOWLEDGE_TOKEN'
const DEFAULT_MEMORY_TOKEN_ENV = 'DSH_KNOWLEDGE_MEMORY_TOKEN'
const DEFAULT_MAX_RESULT_BYTES = 32768
const DEFAULT_TIMEOUT_MS = 20000

/** The tool names this bundle registers. */
export const TOOL_NAMES = [
  'knowledge_list',
  'knowledge_search',
  'knowledge_search_all',
  'knowledge_read_ref',
  'knowledge_links_ref',
  'knowledge_backlinks_ref',
  'knowledge_pages_list',
  'knowledge_discovery',
  'knowledge_entrypoints',
  'knowledge_graph',
  'knowledge_hypertext_ref',
  'knowledge_search_memory',
]

/** The memory-only tool; denied unless memory is enabled with a token. */
export const MEMORY_TOOL = 'knowledge_search_memory'

/** Guidance placement for the knowledge tools (each gets its own `tool:<name>` section). */
const GUIDANCE_ORDER = 'MCP_SERVERS'

const PROMPT_SECTION = `<knowledge_service>
The agentos knowledge service holds project libraries (curated docs: plans, decisions, evaluations, docs) and personal session memory (the central \`sessions\` base; project/engine/origin are metadata dimensions you can filter on). Reach for the project's library first when learning about this project: before grepping the repo, reading the web, or answering from memory, when the question is why, what was decided, what was measured, or what a term means. A search that returns nothing is usually phrasing, not absence: retry with two or three exact tokens from the domain (identifiers, product names, headings). Orient with knowledge_discovery in an unfamiliar base; when its snapshot is empty (small corpus), use knowledge_entrypoints or knowledge_pages_list; read by reference with knowledge_read_ref; follow structure with knowledge_links_ref and knowledge_backlinks_ref (or knowledge_hypertext_ref for a page's whole hypertext document, knowledge_graph for typed structure). Cite what you use by its ref; for evidence, decisions and provenance cite the returned contentRef (the ref pinned with ~sha256:<hex>), which names the exact content and fails closed if it changed. BM25 retrieval is recall, not authority: plans are intent, evaluations are evidence, accepted decision records bind within their scope. Session memory (the central \`sessions\` base, class memory) is provisional history, never authority. A memory wake (the newest turns of this project's session memory) is injected at session start when memory is enabled: the newest turns verbatim, older ones as one-line summaries; it is a bounded cover, not a full history. Use knowledge_search_memory for targeted recall beyond the cover (search when the prompt names a past PR, issue, branch or component), cite turns by their thread: handle, and confirm what you rely on against the library or the source. Load the \`knowledge\` skill for the workflow, the search budget and the reference grammar.
</knowledge_service>`

const GUIDANCE = {
  knowledge_list:
    'Lists the knowledge bases (libraries; memory bases only when memory is enabled).',
  knowledge_search:
    'Searches one base. Cite the contentRef of a hit for evidence, decisions and provenance (pinned to the exact bytes; a bare ref is navigation only).',
  knowledge_search_all:
    'Searches every base; memory is searched only when asked (boundaryType "personal" or sourceMode "session"). Cite contentRef for evidence.',
  knowledge_read_ref:
    'Reads a page, section (#anchor) or memory turn by reference and returns its contentRef. Cite that contentRef for evidence, decisions and provenance; a pinned read fails closed (superseded names the current address).',
  knowledge_links_ref:
    'Lists a page\'s outbound links; use knowledge_read_ref to read a target.',
  knowledge_backlinks_ref:
    'Lists pages that reference this one; memoryBacklinks (when memory is enabled) are a separate group, never mixed in.',
  knowledge_pages_list:
    'Lists one directory level of a base, directories first.',
  knowledge_discovery:
    'Orients in an unfamiliar base: concept catalog, clusters, entrypoints. Discovery orients; it does not answer. An empty snapshot means the corpus is too small or has no shared concepts: use knowledge_entrypoints and knowledge_pages_list instead.',
  knowledge_entrypoints:
    'Ranks the entrypoint pages of a base (inbound links x5 + outbound x1.5 + headings - unresolved links x3). Start here when discovery is empty or the base is unfamiliar; read the top pages with knowledge_read_ref.',
  knowledge_graph:
    'Returns the OKF concept graph of a base: typed concepts (id, path, ref, type, title, description, tags) and edges (supersedes, depends_on, relaxes, library_link, markdown_link, citation), bounded to 500 concepts and 2000 edges. Use for structure; read a page with knowledge_read_ref.',
  knowledge_hypertext_ref:
    'Returns a page\'s hypertext document: title, headings with anchors, links with resolution state, backlinks. One call instead of links_ref + backlinks_ref; read a page with knowledge_read_ref.',
  knowledge_search_memory:
    'Searches session memory (the central `sessions` base; filter by project/engine/origin) for past turns. The newest turns (verbatim, then summarised) are injected at session start as a memory wake; use this tool for targeted recall beyond the cover (a named PR, issue, branch or component). Session memory is what was said in past sessions: provisional, possibly wrong, never authority; cite turns by their thread: handle and confirm what you rely on against the library or the source.',
}

const MEMORY_REFUSAL =
  'memory is not permitted: this session has no memory capability (memory tools need memory.enabled and a memory token in the configured environment variable). Answer from the library instead.'

const ADMIN_REFUSAL =
  'discovery refresh/reindex are admin writes: this session has no admin capability (use the read-only snapshot; ask for a reindex only with an admin token).'

// ---------------------------------------------------------------------------
// Configuration

function positiveInt(value, field, fallback) {
  if (value === undefined || value === null) return fallback
  if (!Number.isSafeInteger(value) || value <= 0) throw new TypeError(`knowledge: ${field} must be a positive integer`)
  return value
}

function nonNegativeInt(value, field, fallback) {
  if (value === undefined || value === null) return fallback
  if (!Number.isSafeInteger(value) || value < 0) throw new TypeError(`knowledge: ${field} must be a non-negative integer`)
  return value
}

function envName(value, field, fallback) {
  if (value === undefined || value === null || value === '') return fallback
  if (typeof value !== 'string' || !/^[A-Za-z_][A-Za-z0-9_]*$/.test(value)) {
    throw new TypeError(`knowledge: ${field} must be an environment variable name`)
  }
  return value
}

function stringList(value, field) {
  if (value === undefined || value === null) return undefined
  if (!Array.isArray(value) || value.some((v) => typeof v !== 'string')) {
    throw new TypeError(`knowledge: ${field} must be an array of strings`)
  }
  return [...new Set(value)]
}

export function normalizeConfig(raw = {}) {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new TypeError('knowledge config must be an object')
  }
  const serviceUrl = typeof raw.serviceUrl === 'string' && raw.serviceUrl.trim() !== ''
    ? raw.serviceUrl.trim()
    : DEFAULT_SERVICE_URL
  if (!/^(unix:\/|https?:\/\/)/.test(serviceUrl)) {
    throw new TypeError('knowledge: serviceUrl must be unix:<path> or http(s)://<host>:<port>')
  }
  const memory = raw.memory ?? {}
  if (memory === null || typeof memory !== 'object' || Array.isArray(memory)) {
    throw new TypeError('knowledge: memory must be an object')
  }
  const tools = raw.tools ?? {}
  if (tools === null || typeof tools !== 'object' || Array.isArray(tools)) {
    throw new TypeError('knowledge: tools must be an object')
  }
  const ingest = raw.ingest ?? {}
  if (ingest === null || typeof ingest !== 'object' || Array.isArray(ingest)) {
    throw new TypeError('knowledge: ingest must be an object')
  }
  if (memory.enabled !== undefined && typeof memory.enabled !== 'boolean') {
    throw new TypeError('knowledge: memory.enabled must be a boolean')
  }
  if (ingest.pushOnTurnEnd !== undefined && typeof ingest.pushOnTurnEnd !== 'boolean') {
    throw new TypeError('knowledge: ingest.pushOnTurnEnd must be a boolean')
  }
  if (ingest.pushMemoryOnTurnEnd !== undefined && typeof ingest.pushMemoryOnTurnEnd !== 'boolean') {
    throw new TypeError('knowledge: ingest.pushMemoryOnTurnEnd must be a boolean')
  }
  if (ingest.memorySyncMinSeconds !== undefined
    && (typeof ingest.memorySyncMinSeconds !== 'number' || !Number.isFinite(ingest.memorySyncMinSeconds) || ingest.memorySyncMinSeconds < 0)) {
    throw new TypeError('knowledge: ingest.memorySyncMinSeconds must be a non-negative number')
  }
  const wake = raw.wake ?? {}
  if (wake === null || typeof wake !== 'object' || Array.isArray(wake)) {
    throw new TypeError('knowledge: wake must be an object')
  }
  if (wake.enabled !== undefined && typeof wake.enabled !== 'boolean') {
    throw new TypeError('knowledge: wake.enabled must be a boolean')
  }
  return {
    serviceUrl,
    tokenEnv: envName(raw.tokenEnv, 'tokenEnv', DEFAULT_TOKEN_ENV),
    memory: {
      enabled: memory.enabled === true,
      tokenEnv: envName(memory.tokenEnv, 'memory.tokenEnv', DEFAULT_MEMORY_TOKEN_ENV),
    },
    projectId: typeof raw.projectId === 'string' && raw.projectId.trim() !== '' ? raw.projectId.trim() : undefined,
    tools: { include: stringList(tools.include, 'tools.include') },
    ingest: {
      pushOnTurnEnd: ingest.pushOnTurnEnd !== false,
      pushMemoryOnTurnEnd: ingest.pushMemoryOnTurnEnd !== false,
      memorySyncMinSeconds: typeof ingest.memorySyncMinSeconds === 'number' ? ingest.memorySyncMinSeconds : 60,
    },
    wake: {
      enabled: wake.enabled !== false,
      maxLines: positiveInt(wake.maxLines, 'wake.maxLines', 24),
      maxBytes: positiveInt(wake.maxBytes, 'wake.maxBytes', 8000),
      verbatimLines: nonNegativeInt(wake.verbatimLines, 'wake.verbatimLines', 6),
    },
    maxResultBytes: positiveInt(raw.maxResultBytes, 'maxResultBytes', DEFAULT_MAX_RESULT_BYTES),
    timeoutMs: positiveInt(raw.timeoutMs, 'timeoutMs', DEFAULT_TIMEOUT_MS),
  }
}

// ---------------------------------------------------------------------------
// Transport: HTTP over a Unix socket or a loopback URL

export function parseServiceUrl(serviceUrl) {
  if (serviceUrl.startsWith('unix:')) {
    return { kind: 'unix', socketPath: serviceUrl.slice('unix:'.length) }
  }
  const url = new URL(serviceUrl)
  if (url.protocol !== 'http:') {
    throw new TypeError('knowledge: only http:// service URLs are supported (loopback only)')
  }
  return { kind: 'http', host: url.hostname, port: Number(url.port || 80) }
}

/**
 * One HTTP request. Returns { status, body, text } where body is the parsed
 * JSON (or raw text when not JSON). Rejects on transport errors or timeout.
 */
export function request(serviceUrl, { method = 'GET', path: reqPath, headers = {}, body, signal, timeoutMs = DEFAULT_TIMEOUT_MS }) {
  const target = parseServiceUrl(serviceUrl)
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(signal.reason instanceof Error ? signal.reason : new Error('aborted'))
      return
    }
    const payload = body === undefined ? undefined : Buffer.from(JSON.stringify(body), 'utf8')
    const reqHeaders = { accept: 'application/json', ...headers }
    if (payload !== undefined) {
      reqHeaders['content-type'] = 'application/json'
      reqHeaders['content-length'] = String(payload.length)
    }
    const options = target.kind === 'unix'
      ? { socketPath: target.socketPath, path: reqPath, method, headers: reqHeaders }
      : { host: target.host, port: target.port, path: reqPath, method, headers: reqHeaders }
    let settled = false
    const finish = (fn, value) => {
      if (settled) return
      settled = true
      fn(value)
    }
    const req = http.request(options, (res) => {
      const chunks = []
      let size = 0
      const cap = 4 * 1024 * 1024
      res.on('data', (chunk) => {
        size += chunk.length
        if (size > cap) {
          req.destroy(new Error('knowledge service response too large'))
          return
        }
        chunks.push(chunk)
      })
      res.on('end', () => {
        cleanup()
        const text = Buffer.concat(chunks).toString('utf8')
        let parsed = text
        try {
          parsed = text === '' ? null : JSON.parse(text)
        } catch {
          // keep the raw text
        }
        finish(resolve, { status: res.statusCode ?? 0, body: parsed, text })
      })
    })
    const timer = setTimeout(() => req.destroy(new Error(`knowledge service request timed out after ${timeoutMs} ms`)), timeoutMs)
    const onAbort = () => req.destroy(new Error('aborted'))
    const cleanup = () => {
      clearTimeout(timer)
      signal?.removeEventListener('abort', onAbort)
    }
    signal?.addEventListener('abort', onAbort, { once: true })
    req.on('error', (error) => {
      cleanup()
      finish(reject, error)
    })
    if (payload !== undefined) req.write(payload)
    req.end()
  })
}

function errorEnvelope(body) {
  const e = body && typeof body === 'object' && body.error && typeof body.error === 'object' ? body.error : undefined
  if (e === undefined) return undefined
  return {
    message: typeof e.message === 'string' ? e.message : 'knowledge service error',
    type: typeof e.type === 'string' ? e.type : 'kb_error',
    code: typeof e.code === 'string' ? e.code : 'internal',
  }
}

/** Turn a non-2xx response into an Error naming the service's error code. */
export function serviceError(status, body, text) {
  const env = errorEnvelope(body)
  if (env !== undefined) {
    const err = new Error(`${env.code}: ${env.message}`)
    err.code = env.code
    err.status = status
    err.kbError = env
    return err
  }
  const err = new Error(`knowledge service returned HTTP ${status}${text ? `: ${String(text).slice(0, 200)}` : ''}`)
  err.code = 'unreachable'
  err.status = status
  return err
}

// ---------------------------------------------------------------------------
// Memory detection (Decodex knowledgeAccess model)

/** A base name that names a memory base (`<project>-sessions`). */
export function isMemoryBase(base) {
  return typeof base === 'string' && base.endsWith('-sessions')
}

/**
 * Whether a call is a memory call: the memory tool, a kbName/knowledgeBase
 * naming a memory base, a `thread:`/memory-URI ref, or boundaryType personal /
 * sourceMode session. Discovery refresh/reindex are admin writes (not memory
 * calls); they need an admin token and are checked separately.
 */
export function isMemoryCall(toolName, args) {
  if (toolName === MEMORY_TOOL) return true
  if (args === null || typeof args !== 'object') return false
  if (typeof args.kbName === 'string' && isMemoryBase(args.kbName)) return true
  if (typeof args.knowledgeBase === 'string' && isMemoryBase(args.knowledgeBase)) return true
  if (typeof args.ref === 'string') {
    const ref = args.ref.trim()
    if (ref.startsWith('thread:')) return true
    if (/^(agentos|decodex):\/\/memory\//.test(ref)) return true
  }
  if (args.boundaryType === 'personal') return true
  if (args.sourceMode === 'session') return true
  return false
}

/** Discovery refresh/reindex are admin writes. */
export function isAdminCall(toolName, args) {
  return toolName === 'knowledge_discovery' && args !== null && typeof args === 'object'
    && (args.refresh === true || args.reindex === true)
}

/** Map tool arguments to the HTTP request (method, path, body, extra headers). */
export function buildRequest(toolName, args, { projectId } = {}) {
  const enc = encodeURIComponent
  const query = (params) => {
    const parts = []
    for (const [k, v] of Object.entries(params)) {
      if (v === undefined || v === null) continue
      parts.push(`${enc(k)}=${enc(String(v))}`)
    }
    return parts.length === 0 ? '' : `?${parts.join('&')}`
  }
  const headers = projectId ? { 'x-agentos-project': projectId } : {}
  switch (toolName) {
    case 'knowledge_list':
      return { method: 'GET', path: '/kb/v1/bases', headers }
    case 'knowledge_search':
      return {
        method: 'GET',
        path: `/kb/v1/bases/${enc(args.kbName)}/search${query({ q: args.query, limit: args.limit, project: args.project, engine: args.engine, origin: args.origin })}`,
        headers,
      }
    case 'knowledge_search_all':
      return {
        method: 'GET',
        path: `/kb/v1/search${query({ q: args.query, limit: args.limit, perKbLimit: args.perKbLimit, boundaryType: args.boundaryType, sourceMode: args.sourceMode, project: args.project, engine: args.engine, origin: args.origin })}`,
        headers,
      }
    case MEMORY_TOOL:
      // The memory path of search_all: session bases only, personal boundary.
      return {
        method: 'GET',
        path: `/kb/v1/search${query({ q: args.query, limit: args.limit, perKbLimit: args.perKbLimit, boundaryType: 'personal', project: args.project, engine: args.engine, origin: args.origin })}`,
        headers,
      }
    case 'knowledge_read_ref': {
      const body = { ref: args.ref }
      if (args.maxBytes !== undefined) body.maxBytes = args.maxBytes
      return { method: 'POST', path: '/kb/v1/refs/resolve', body, headers }
    }
    case 'knowledge_links_ref': {
      const body = { ref: args.ref }
      if (args.resolve !== undefined) body.resolve = args.resolve
      return { method: 'POST', path: '/kb/v1/refs/links', body, headers }
    }
    case 'knowledge_backlinks_ref': {
      const body = { ref: args.ref }
      if (args.limit !== undefined) body.limit = args.limit
      return { method: 'POST', path: '/kb/v1/refs/backlinks', body, headers }
    }
    case 'knowledge_graph':
      return {
        method: 'GET',
        path: `/kb/v1/bases/${enc(args.kbName)}/graph${query({ type: args.type })}`,
        headers,
      }
    case 'knowledge_hypertext_ref':
      return { method: 'POST', path: '/kb/v1/refs/hypertext', body: { ref: args.ref }, headers }
    case 'knowledge_pages_list':
      return {
        method: 'GET',
        path: `/kb/v1/bases/${enc(args.kbName)}/pages${query({ path: args.path, limit: args.limit, offset: args.offset })}`,
        headers,
      }
    case 'knowledge_discovery':
      return {
        method: 'GET',
        path: `/kb/v1/bases/${enc(args.kbName)}/discovery${query({ refresh: args.refresh === true ? 'true' : undefined, reindex: args.reindex === true ? 'true' : undefined })}`,
        headers,
      }
    case 'knowledge_entrypoints':
      return {
        method: 'GET',
        path: `/kb/v1/bases/${enc(args.kbName)}/entrypoints${query({ limit: args.limit })}`,
        headers,
      }
    default:
      throw new Error(`knowledge: unknown tool ${toolName}`)
  }
}

// ---------------------------------------------------------------------------
// Tool definitions (plain JSON Schema parameters; the DSH tool registry
// validates and executes them as registered, and the bundle runs without
// importing @deepseek-ai/dsh-tools).

const REF_DESCRIPTION =
  'Reference: agentos://knowledge/<kb>/pages/<path>[~sha256:<hex>][#anchor], <kb>:<path>[#anchor], a kind handle (plan:<slug>), thread:<id>#turn-<n> or agentos://memory/<base>/threads/<id>/turn-<n>. decodex:// is accepted as an alias.'

/** Cut a result to maxBytes on a UTF-8 boundary and mark the truncation. */
export function truncateText(text, maxBytes) {
  const buf = Buffer.from(text, 'utf8')
  if (buf.length <= maxBytes) return text
  let cut = buf.subarray(0, maxBytes).toString('utf8').replace(/\uFFFD+$/, '')
  const marker = JSON.stringify({
    truncated: true,
    byteLength: buf.length,
    note: 'result cut at maxResultBytes; narrow the query or read a section',
  })
  return `${cut}\n${marker}`
}

function toolDefs(isMemoryPermitted) {
  // One guidance section per tool (`tool:<name>`, the dsh-tools default), so a
  // restricted tool loses its prompt text with its schema and the texts never
  // overwrite each other.
  const g = (tool) => ({
    order: GUIDANCE_ORDER,
    text: GUIDANCE[tool],
    retirement: 'The knowledge tools are no longer available. Their guidance no longer applies.',
  })
  const base = [
    {
      name: 'knowledge_list',
      description: 'List the knowledge bases (libraries; memory bases only when memory is enabled). Returns each base manifest (name, class, revision, generation, stats).',
      parameters: { type: 'object', properties: {}, additionalProperties: false },
      guidance: g('knowledge_list'),
    },
    {
      name: 'knowledge_search',
      description: 'Search one knowledge base with BM25. Query with two or three exact corpus tokens (identifiers, product names, headings), not prose. Hits carry path, title, score (lower is better), matching lines and contentRef; cite contentRef for evidence. limit default 10, max 100.',
      parameters: {
        type: 'object',
        properties: {
          kbName: { type: 'string', description: 'Knowledge base name (the project library slug, or sessions for memory).' },
          query: { type: 'string', description: 'Search query: exact corpus tokens.' },
          limit: { type: 'integer', description: 'Maximum hits, 1..100. Default 10.' },
          project: { type: 'string', description: 'Filter memory turns by project slug (metadata dimension).' },
          engine: { type: 'string', description: 'Filter memory turns by harness engine (dsh, codex, pi, omp).' },
          origin: { type: 'string', description: 'Filter memory turns by origin (interactive, automated, subagent, ...).' },
        },
        required: ['kbName', 'query'],
        additionalProperties: false,
      },
      guidance: g('knowledge_search'),
    },
    {
      name: 'knowledge_search_all',
      description: 'Search every base when the base is unknown or the question spans projects. Results are grouped per base and interleaved by per-base rank; partialFailures names bases that failed. Memory bases are searched only with boundaryType "personal" or sourceMode "session". limit default 50, perKbLimit default 5.',
      parameters: {
        type: 'object',
        properties: {
          query: { type: 'string', description: 'Search query: exact corpus tokens.' },
          limit: { type: 'integer', description: 'Merged hit limit, 1..100.' },
          perKbLimit: { type: 'integer', description: 'Hits per base, 1..50.' },
          boundaryType: { type: 'string', enum: ['shared', 'personal'], description: '"personal" includes session memory (needs the memory capability).' },
          sourceMode: { type: 'string', enum: ['git', 'session'], description: '"session" includes session memory (needs the memory capability).' },
          project: { type: 'string', description: 'Filter memory turns by project slug (metadata dimension).' },
          engine: { type: 'string', description: 'Filter memory turns by harness engine (dsh, codex, pi, omp).' },
          origin: { type: 'string', description: 'Filter memory turns by origin (interactive, automated, subagent, ...).' },
        },
        required: ['query'],
        additionalProperties: false,
      },
      guidance: g('knowledge_search_all'),
    },
    {
      name: 'knowledge_read_ref',
      description: 'Read a page, a section (#anchor) or a memory turn by reference. Returns the canonical ref, headings/anchors, contentAddress, sectionAddress (with an anchor) and contentRef. A pinned ref (~sha256:<hex>) returns exactly the cited content or fails closed (superseded names the current address).',
      parameters: {
        type: 'object',
        properties: {
          ref: { type: 'string', description: REF_DESCRIPTION },
          maxBytes: { type: 'integer', description: 'Content cap, 1024..524288. Default 49152.' },
        },
        required: ['ref'],
        additionalProperties: false,
      },
      guidance: g('knowledge_read_ref'),
    },
    {
      name: 'knowledge_links_ref',
      description: 'List a page\'s outbound links (target, targetRef, anchor, line); resolve: true adds resolvedTarget for internal page links.',
      parameters: {
        type: 'object',
        properties: {
          ref: { type: 'string', description: REF_DESCRIPTION },
          resolve: { type: 'boolean', description: 'Resolve internal targets.' },
        },
        required: ['ref'],
        additionalProperties: false,
      },
      guidance: g('knowledge_links_ref'),
    },
    {
      name: 'knowledge_backlinks_ref',
      description: 'List pages that reference this page. memoryBacklinks (when memory is enabled) is a separate group of session turns that mention the page.',
      parameters: {
        type: 'object',
        properties: {
          ref: { type: 'string', description: REF_DESCRIPTION },
          limit: { type: 'integer', description: 'Maximum backlinks, 1..100.' },
        },
        required: ['ref'],
        additionalProperties: false,
      },
      guidance: g('knowledge_backlinks_ref'),
    },
    {
      name: 'knowledge_pages_list',
      description: 'List one directory level of a base (directories first). Returns name, type and path for each entry.',
      parameters: {
        type: 'object',
        properties: {
          kbName: { type: 'string', description: 'Knowledge base name.' },
          path: { type: 'string', description: 'Directory path inside the base; omit for the root.' },
          limit: { type: 'integer', description: 'Maximum entries, 1..300.' },
          offset: { type: 'integer', description: 'Entry offset.' },
        },
        required: ['kbName'],
        additionalProperties: false,
      },
      guidance: g('knowledge_pages_list'),
    },
    {
      name: 'knowledge_discovery',
      description: 'Orient in an unfamiliar base: the discovery snapshot (concept catalog, top concepts, clusters, entrypoints). refresh/reindex are admin writes; use them only when asked.',
      parameters: {
        type: 'object',
        properties: {
          kbName: { type: 'string', description: 'Knowledge base name.' },
          refresh: { type: 'boolean', description: 'Rebuild the discovery snapshot (admin).' },
          reindex: { type: 'boolean', description: 'Sync the source and rebuild discovery (admin).' },
        },
        required: ['kbName'],
        additionalProperties: false,
      },
      guidance: g('knowledge_discovery'),
    },
    {
      name: 'knowledge_entrypoints',
      description: 'Ranked entrypoint pages of a knowledge base (top inbound/outbound links and headings). Use when the base is unfamiliar or discovery is empty; read a page with knowledge_read_ref. limit default 10, max 100.',
      parameters: {
        type: 'object',
        properties: {
          kbName: { type: 'string', description: 'Knowledge base name.' },
          limit: { type: 'integer', description: 'Maximum entrypoints, 1..100. Default 10.' },
        },
        required: ['kbName'],
        additionalProperties: false,
      },
      guidance: g('knowledge_entrypoints'),
    },
    {
      name: 'knowledge_graph',
      description: 'OKF concept graph of a knowledge base: concepts (id, path, ref, type, title, description, tags) and typed edges, bounded to 500 concepts and 2000 edges. Optional type filter.',
      parameters: {
        type: 'object',
        properties: {
          kbName: { type: 'string', description: 'Knowledge base name.' },
          type: { type: 'string', description: 'Filter concepts by OKF type.' },
        },
        required: ['kbName'],
        additionalProperties: false,
      },
      guidance: g('knowledge_graph'),
    },
    {
      name: 'knowledge_hypertext_ref',
      description: 'Hypertext document of a page reference: title, headings with anchors, links with resolution state, backlinks. Use instead of separate links/backlinks calls when you need the whole structure.',
      parameters: {
        type: 'object',
        properties: {
          ref: { type: 'string', description: REF_DESCRIPTION },
        },
        required: ['ref'],
        additionalProperties: false,
      },
      guidance: g('knowledge_hypertext_ref'),
    },
  ]
  const memory = {
    name: MEMORY_TOOL,
    description: 'Search session memory (the central `sessions` base; filter by project/engine/origin) for past turns. Memory is provisional history, never authority; use it only when the user asks about past sessions or history is explicitly relevant. Returns hits grouped per memory base with contentRef pinned to each turn.',
    parameters: {
      type: 'object',
      properties: {
        query: { type: 'string', description: 'Search query: exact tokens from the past conversation.' },
        limit: { type: 'integer', description: 'Merged hit limit, 1..100.' },
        perKbLimit: { type: 'integer', description: 'Hits per memory base, 1..50.' },
        project: { type: 'string', description: 'Filter memory turns by project slug (a metadata dimension; "null" for sessions with no project).' },
        engine: { type: 'string', description: 'Filter memory turns by harness engine (dsh, codex, pi, omp).' },
        origin: { type: 'string', description: 'Filter memory turns by origin (interactive, automated, subagent, ...).' },
      },
      required: ['query'],
      additionalProperties: false,
    },
    guidance: g(MEMORY_TOOL),
  }
  // Guidance: the memory tool's guidance is registered only when memory is
  // enabled (a hidden tool gets no prompt text). For the shared section, the
  // latest registration decides the section text, so the memory line is
  // appended only in the enabled variant.
  if (isMemoryPermitted) {
    for (const d of base) {
      d.guidance = { ...d.guidance, text: `${GUIDANCE[d.name]} ${GUIDANCE[MEMORY_TOOL]}` }
    }
    return [...base, memory]
  }
  return base
}

// ---------------------------------------------------------------------------
// Skill loading (from this bundle's skills/knowledge)

export function parseSkill(skillDir = SKILL_DIR) {
  const md = fs.readFileSync(path.join(skillDir, 'SKILL.md'), 'utf8')
  const m = /^---\r?\n([\s\S]*?)\r?\n---\r?\n?([\s\S]*)$/.exec(md)
  if (!m) throw new Error(`knowledge: ${path.join(skillDir, 'SKILL.md')} has no frontmatter`)
  const meta = {}
  for (const line of m[1].split(/\r?\n/)) {
    const kv = /^([A-Za-z0-9_-]+):\s*(.*)$/.exec(line)
    if (!kv) continue
    let v = kv[2].trim()
    if ((v.startsWith('"') && v.endsWith('"')) || (v.startsWith("'") && v.endsWith("'"))) {
      v = v.slice(1, -1).replace(/\\"/g, '"')
    }
    meta[kv[1]] = v
  }
  if (typeof meta.name !== 'string' || !/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(meta.name)) {
    throw new Error('knowledge: SKILL.md needs a kebab-case name')
  }
  if (typeof meta.description !== 'string' || meta.description.length === 0) {
    throw new Error('knowledge: SKILL.md needs a non-empty description')
  }
  return {
    name: meta.name,
    description: meta.description,
    source: 'runtime',
    provider: 'dsh-knowledge',
    content: `${m[2].trim()}\n`,
    resourceBase: { kind: 'directory', path: skillDir },
  }
}

// ---------------------------------------------------------------------------
// Token resolution (read at call time; never stored)

async function readToken(ctx, envNameValue, env) {
  const credentials = typeof ctx.get === 'function' ? ctx.get('credentials') : undefined
  if (credentials !== undefined && typeof credentials.resolve === 'function') {
    try {
      const hit = await credentials.resolve(envNameValue)
      if (hit?.value) return hit.value
    } catch {
      // fall through to the environment
    }
  }
  const v = env?.[envNameValue]
  return typeof v === 'string' && v.trim() !== '' ? v.trim() : undefined
}

function serviceUrlFor(cfg, env) {
  const override = env.DSH_KNOWLEDGE_URL
  return typeof override === 'string' && override.trim() !== '' ? override.trim() : cfg.serviceUrl
}

// ---------------------------------------------------------------------------
// Project registry (cwd -> project slug) for the ingest nudge

function resolveProject(cwd, env) {
  if (typeof cwd !== 'string' || cwd === '') return undefined
  const reg = env.DSH_KNOWLEDGE_PROJECTS
    ?? path.join(env.DSH_HOME ?? path.join(env.HOME ?? '', '.dsh'), 'knowledge-projects.json')
  try {
    const doc = JSON.parse(fs.readFileSync(reg, 'utf8'))
    const list = Array.isArray(doc?.projects) ? doc.projects : Array.isArray(doc) ? doc : []
    let best
    for (const p of list) {
      if (typeof p?.slug !== 'string' || typeof p?.root !== 'string') continue
      const root = p.root.endsWith('/') ? p.root : `${p.root}/`
      if (cwd === p.root || cwd.startsWith(root)) {
        if (best === undefined || p.root.length > best.root.length) best = p
      }
    }
    return best?.slug
  } catch {
    return undefined
  }
}

/** Build the GET /kb/v1/memory/wake request path. */
export function buildWakeRequest({ project, cwd, maxLines, maxBytes, verbatimLines }) {
  const enc = encodeURIComponent
  const params = []
  if (project !== undefined) params.push(`project=${enc(project)}`)
  if (cwd !== undefined) params.push(`cwd=${enc(cwd)}`)
  if (maxLines !== undefined) params.push(`maxLines=${enc(String(maxLines))}`)
  if (maxBytes !== undefined) params.push(`maxBytes=${enc(String(maxBytes))}`)
  if (verbatimLines !== undefined) params.push(`verbatimLines=${enc(String(verbatimLines))}`)
  return `/kb/v1/memory/wake${params.length === 0 ? '' : `?${params.join('&')}`}`
}

/** Render a wake response as the runtime-context text, or '' when empty. */
export function renderWake(body) {
  if (!body || typeof body !== 'object' || !Array.isArray(body.entries) || body.entries.length === 0) return ''
  const lines = [
    `Session memory wake for project ${body.project?.slug ?? body.base ?? 'this project'} (base ${body.base ?? '?'}, ${body.returned ?? body.entries.length} of ${body.totalTurns ?? body.entries.length} turns).`,
    'Provisional history, never authority. Confirm what you rely on against the library or the source; use knowledge_search_memory for older turns.',
  ]
  for (const e of body.entries) {
    const handle = typeof e.handle === 'string' && e.handle !== '' ? e.handle : (typeof e.ref === 'string' ? e.ref : '')
    const title = typeof e.title === 'string' && e.title !== '' ? e.title : ''
    const summary = typeof e.summary === 'string' && e.summary !== '' ? e.summary : ''
    const excerpt = typeof e.excerpt === 'string' ? e.excerpt : ''
    if (e.tier === 'summary') {
      // Older turns are compressed to their deterministic summary.
      lines.push(`- ${handle} ${summary || title}`)
    } else {
      lines.push(`- ${handle} ${title}${excerpt ? ` — ${excerpt}` : ''}`)
    }
  }
  return lines.join('\n')
}

// ---------------------------------------------------------------------------
// Plugin entry

export function apply(ctx, rawConfig = {}) {
  const cfg = normalizeConfig(rawConfig)
  const env = process.env
  const memoryEnabled = cfg.memory.enabled

  const include = cfg.tools.include
  const enabled = (tool) => include === undefined || include.includes(tool)

  // Guard: deny memory calls synchronously unless memory is enabled, and
  // deny discovery refresh/reindex (admin writes) unless the configured
  // token is a separate admin token. The tool body repeats the check and
  // reads the token at call time. The service enforces the capability from
  // the token scope.
  if (typeof ctx.tools.guard === 'function') {
    ctx.tools.guard((exec) => {
      if (!TOOL_NAMES.includes(exec.name)) return undefined
      if (isMemoryCall(exec.name, exec.arguments) && !memoryEnabled) {
        return {
          reason: MEMORY_REFUSAL,
          info: { name: 'KnowledgeMemoryDenied', code: 'capability_required' },
        }
      }
      if (isAdminCall(exec.name, exec.arguments)) {
        return {
          reason: ADMIN_REFUSAL,
          info: { name: 'KnowledgeAdminDenied', code: 'capability_required' },
        }
      }
      return undefined
    })
  }

  async function callService(toolName, args, exec) {
    const memory = isMemoryCall(toolName, args)
    if (isAdminCall(toolName, args)) {
      // Admin writes are refused in the UX layer unless the memory token env
      // carries an admin token (memory.enabled + memory token is the admin
      // capability); the service enforces the capability server-side.
      if (!memoryEnabled) throw new Error(ADMIN_REFUSAL)
      const admin = await readToken(ctx, cfg.memory.tokenEnv, env)
      if (admin === undefined) throw new Error(`admin capability is not configured: set $${cfg.memory.tokenEnv} to an admin token`)
    }
    let token
    if (memory) {
      if (!memoryEnabled) throw new Error(MEMORY_REFUSAL)
      token = await readToken(ctx, cfg.memory.tokenEnv, env)
      if (token === undefined) {
        throw new Error(`memory is not permitted: no memory token in $${cfg.memory.tokenEnv}; set memory.enabled only with a memory-capable token`)
      }
    } else {
      token = await readToken(ctx, cfg.tokenEnv, env)
      if (token === undefined) {
        throw new Error(`knowledge service token is not configured: set $${cfg.tokenEnv} (the launcher mints one per session)`)
      }
    }
    const req = buildRequest(toolName, args, { projectId: cfg.projectId })
    let res
    try {
      res = await request(serviceUrlFor(cfg, env), {
        ...req,
        headers: { ...req.headers, authorization: `Bearer ${token}` },
        signal: exec?.signal,
        timeoutMs: cfg.timeoutMs,
      })
    } catch (error) {
      const e = new Error(`knowledge service is unreachable: ${error?.message ?? error}`)
      e.code = 'unreachable'
      throw e
    }
    if (res.status < 200 || res.status >= 300) throw serviceError(res.status, res.body, res.text)
    return res.text === '' ? '{}' : res.text
  }

  const defs = toolDefs(memoryEnabled)
  for (const d of defs) {
    if (!enabled(d.name)) continue
    // The memory tool is registered only when memory is enabled, so a session
    // without the capability never sees its schema or its guidance.
    if (d.name === MEMORY_TOOL && !memoryEnabled) continue
    ctx.tools.register({
      name: d.name,
      description: d.description,
      parameters: d.parameters,
      output: {
        schema: { type: 'string' },
        render: (_args, value) => [{ type: 'text', text: String(value) }],
      },
      guidance: d.guidance,
      async execute(args, exec) {
        const raw = await callService(d.name, args, exec)
        return truncateText(raw, cfg.maxResultBytes)
      },
    })
  }

  // System prompt paragraph (service name, citation rule, skill pointer).
  ctx.systemPrompt.section({
    name: 'knowledge',
    order: ctx.systemPrompt.getSectionOrder('MCP_SERVERS') + 5,
    text: PROMPT_SECTION,
    interpolate: false,
    retirement: 'The agentos knowledge service guidance no longer applies.',
  })

  // The knowledge skill, registered at runtime from the bundle. Inside the
  // inject callback, use the callback's own context: the outer `ctx` does not
  // declare `skills` in its inject set, so reading `ctx.skills` there throws
  // ("cannot get property without inject") and cordis drops the callback.
  if (typeof ctx.inject === 'function') {
    ctx.inject(['skills'], (skillsCtx) => {
      if (typeof skillsCtx.skills?.register === 'function') {
        skillsCtx.skills.register(parseSkill(SKILL_DIR))
      }
    })
  } else if (typeof ctx.skills?.register === 'function') {
    ctx.skills.register(parseSkill(SKILL_DIR))
  }

  // Memory wake: a bounded cover of this project's session memory injected
  // at session start as a runtime-context snapshot (systemPrompt.context).
  // The provider is synchronous, so the wake is prefetched into a cache:
  //   - agent/created (new, resumed, cleared, compacted agents) prefetches
  //     before the first pre-step, so a new session gets it on its first
  //     prompt;
  //   - turn/end and compaction/end refresh it, so the next assembly after a
  //     turn or after context compaction re-emits a changed snapshot (the
  //     projection replaces earlier versions, including summaries).
  // Memory is optional: a failure or missing token yields no wake and never
  // throws into the harness.
  const wakeCache = new Map()
  const wakeInFlight = new Map()
  const wakeEnabled = memoryEnabled && cfg.wake.enabled

  async function fetchWake(session) {
    const token = await readToken(ctx, cfg.memory.tokenEnv, env)
    if (token === undefined) return ''
    const cwd = session?.header?.cwd
    const project = resolveProject(cwd, env) ?? cfg.projectId
    if (project === undefined && (typeof cwd !== 'string' || cwd === '')) return ''
    const req = {
      method: 'GET',
      path: buildWakeRequest({ project, cwd, maxLines: cfg.wake.maxLines, maxBytes: cfg.wake.maxBytes, verbatimLines: cfg.wake.verbatimLines }),
      headers: { authorization: `Bearer ${token}`, ...(project !== undefined ? { 'x-agentos-project': project } : {}) },
      timeoutMs: Math.min(cfg.timeoutMs, 5000),
    }
    try {
      const res = await request(serviceUrlFor(cfg, env), req)
      if (res.status < 200 || res.status >= 300) return ''
      return renderWake(res.body)
    } catch {
      return ''
    }
  }

  function wakeFor(session) {
    if (!wakeEnabled || session === undefined) return ''
    const id = session.id
    if (id === undefined) return ''
    return wakeCache.get(id) ?? ''
  }

  function refreshWake(session) {
    if (!wakeEnabled || session === undefined) return Promise.resolve('')
    const id = session.id
    if (id === undefined) return Promise.resolve('')
    // One fetch per session at a time; a concurrent call joins the in-flight one.
    const pending = wakeInFlight.get(id)
    if (pending !== undefined) return pending
    const p = fetchWake(session)
      .then((text) => {
        wakeCache.set(id, text)
        return text
      })
      .finally(() => {
        if (wakeInFlight.get(id) === p) wakeInFlight.delete(id)
      })
    wakeInFlight.set(id, p)
    return p
  }

  if (wakeEnabled && typeof ctx.systemPrompt.context === 'function') {
    ctx.systemPrompt.context({
      name: 'knowledge:memory-wake',
      order: ctx.systemPrompt.getContextOrder('HARNESS_SOURCE') + 10,
      interpolate: false,
      text: (context) => wakeFor(context?.agent?.session),
    })
    if (typeof ctx.on === 'function') {
      // agent/created is a serial dispatch: the listener is awaited before the
      // first pre-step, so a new (or resumed) session's first prompt carries
      // the wake without a tool call. Failures still yield no wake.
      ctx.on('agent/created', async ({ agent }) => {
        const session = agent?.session
        if (session !== undefined) await refreshWake(session).catch(() => {})
      })
      ctx.on('session/event', (session, event) => {
        if (event?.type === 'turn/end' || event?.type === 'compaction/end') {
          void refreshWake(session).catch(() => {})
        }
      })
    }
  }

  // Ingestion nudge: on turn/end, ask the service to sync the project's
  // library base (the service reads the session log; this is only a nudge,
  // best effort, needs an admin token, never throws into the harness).
  async function nudgeIngest(session) {
    const token = await readToken(ctx, cfg.tokenEnv, env)
    if (token === undefined) return
    const project = resolveProject(session?.header?.cwd, env)
    if (project === undefined) return
    await request(serviceUrlFor(cfg, env), {
      method: 'POST',
      path: `/kb/v1/bases/${encodeURIComponent(project)}/sync`,
      headers: { authorization: `Bearer ${token}`, 'x-agentos-project': project },
      body: {},
      timeoutMs: Math.min(cfg.timeoutMs, 5000),
    })
  }
  // Memory sync nudge: on turn/end, ask the service to enqueue a memory sync
  // so the session just finished becomes searchable (the central sessions
  // base; the service scans every harness's logs). Best effort, needs an
  // admin token (the memory token when memory is enabled), throttled so a
  // busy session does not enqueue one job per turn.
  let lastMemorySync = 0
  async function nudgeMemorySync() {
    if (!cfg.ingest.pushMemoryOnTurnEnd) return
    if (!memoryEnabled) return
    const now = Date.now()
    if (now - lastMemorySync < cfg.ingest.memorySyncMinSeconds * 1000) return
    const token = await readToken(ctx, cfg.memory.tokenEnv, env)
    if (token === undefined) return
    lastMemorySync = now
    await request(serviceUrlFor(cfg, env), {
      method: 'POST',
      path: '/kb/v1/memory/sync',
      headers: { authorization: `Bearer ${token}` },
      body: {},
      timeoutMs: Math.min(cfg.timeoutMs, 5000),
    })
  }
  if ((cfg.ingest.pushOnTurnEnd || cfg.ingest.pushMemoryOnTurnEnd) && typeof ctx.on === 'function') {
    ctx.on('session/event', (session, event) => {
      if (event?.type !== 'turn/end') return
      void nudgeIngest(session).catch(() => {})
      void nudgeMemorySync().catch(() => {})
    })
  }
}
