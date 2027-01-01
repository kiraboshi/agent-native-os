/**
 * Pure, dependency-free formatting, highlighting, URL-safety, link-normalization
 * and tree-filter helpers. Plain ESM JavaScript so `node --test` can import this
 * file directly without TypeScript transpilation.
 */

/** Split a kb snippet on \u0001 / \u0002 markers, toggling mark on odd segments. */
export function parseMarkedSnippet(snippet) {
  const parts = String(snippet ?? '').split(/[\u0001\u0002]/)
  const out = []
  for (let i = 0; i < parts.length; i++) {
    const text = parts[i]
    if (!text) continue
    out.push({ text, mark: i % 2 === 1 })
  }
  if (out.length === 0) return []
  return out
}

/** Escape a literal string for safe inclusion inside a RegExp pattern. */
export function escapeRegExp(text) {
  return String(text ?? '').replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
}

/**
 * Split plain text into { text, mark } segments highlighting any of `terms`
 * case-insensitively. Terms are regex-escaped and longest-first so multi-word
 * identifiers win over their substrings. Never throws on special characters.
 */
export function highlightSegments(text, terms) {
  const str = String(text ?? '')
  if (!str) return []
  const cleaned = []
  const seen = new Set()
  for (const raw of Array.isArray(terms) ? terms : []) {
    const term = String(raw ?? '').trim()
    if (!term) continue
    const lower = term.toLowerCase()
    if (seen.has(lower)) continue
    seen.add(lower)
    cleaned.push(term)
  }
  if (cleaned.length === 0) return [{ text: str, mark: false }]
  cleaned.sort((a, b) => b.length - a.length)
  const pattern = cleaned.map(escapeRegExp).join('|')
  let re
  try {
    re = new RegExp('(' + pattern + ')', 'gi')
  } catch {
    return [{ text: str, mark: false }]
  }
  const parts = str.split(re)
  const out = []
  for (let i = 0; i < parts.length; i++) {
    const part = parts[i]
    if (!part) continue
    const mark = i % 2 === 1
    const last = out[out.length - 1]
    if (last && last.mark === mark) last.text += part
    else out.push({ text: part, mark })
  }
  return out
}

/**
 * Validate an external href. Only http: and https: pass; javascript:, data:,
 * vbscript:, file:, relative URLs and malformed strings return null.
 */
export function safeHttpUrl(url) {
  try {
    const u = new URL(String(url ?? '').trim())
    if (u.protocol === 'http:' || u.protocol === 'https:') return u.href
    return null
  } catch {
    return null
  }
}

/** Human-readable byte count (B / KB / MB). Empty string for unknown. */
export function formatBytes(bytes) {
  if (bytes === null || bytes === undefined || bytes === '') return ''
  const n = Number(bytes)
  if (!Number.isFinite(n) || n < 0) return ''
  if (n < 1024) return `${Math.round(n)} B`
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1).replace(/\.0$/, '')} KB`
  return `${(n / (1024 * 1024)).toFixed(1).replace(/\.0$/, '')} MB`
}

/** Thousands-separated integer formatting with deterministic grouping. */
export function formatNumber(n) {
  const num = Number(n)
  if (!Number.isFinite(num)) return '0'
  return Math.round(num).toLocaleString('en-US')
}

/**
 * Format an ISO-ish timestamp or epoch milliseconds as `YYYY-MM-DD HH:mm`
 * (local timezone). Handles `+1100` offsets without colon. Falls back to
 * a clean string slice for non-ISO date strings.
 */
export function formatDateTime(value) {
  if (value === null || value === undefined || value === '') return ''
  let input = value
  if (typeof input === 'string') {
    const s = input.trim()
    if (!s) return ''
    const normalized = s.replace(/([+-]\d{2})(\d{2})$/, '$1:$2')
    const ms = Date.parse(normalized)
    if (!Number.isNaN(ms)) {
      input = ms
    } else {
      return s.slice(0, 16).replace('T', ' ')
    }
  }
  if (typeof input === 'number') {
    if (!Number.isFinite(input)) return ''
    const ms = Math.abs(input) < 1e11 ? input * 1000 : input
    const d = new Date(ms)
    if (Number.isNaN(d.getTime())) return ''
    const pad = (x) => String(x).padStart(2, '0')
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`
  }
  return String(value).slice(0, 16)
}

/** Strip a trailing `.md` (case-insensitive) for clean tree labels. */
export function stripMdExt(name) {
  return String(name ?? '').replace(/\.md$/i, '')
}

/** Short 10-char hex display for `sha256:...` content addresses. */
export function shortHash(address) {
  return String(address ?? '').replace(/^sha256:/i, '').slice(0, 10)
}

/** Extract a decoded `#anchor` fragment from a URI or ref (or null). */
export function anchorFromUri(uri) {
  const s = String(uri ?? '')
  const idx = s.indexOf('#')
  if (idx < 0 || idx === s.length - 1) return null
  const raw = s.slice(idx + 1)
  try {
    return decodeURIComponent(raw)
  } catch {
    return raw
  }
}

/** Numeric turn index parsed from `.../turn-12` or `turn-12`, else fallback. */
export function turnNumberFromPath(path, fallback = 0) {
  const m = String(path ?? '').match(/turn-(\d+)(?:\D*$)/i)
  if (m) return Number(m[1])
  const trailing = String(path ?? '').match(/(\d+)(?!.*\d)/)
  return trailing ? Number(trailing[1]) : fallback
}

/** Sort thread turns ascending by numeric turn number (stable). */
export function sortThreadTurns(turns) {
  return (Array.isArray(turns) ? turns : [])
    .map((turn, index) => ({ turn, index, order: turnNumberFromPath(turn?.path, index) }))
    .sort((a, b) => (a.order - b.order) || (a.index - b.index))
    .map((entry) => entry.turn)
}

const KIND_HANDLE_PREFIXES = ['plan:', 'decision:', 'task:', 'spec:', 'issue:', 'proposal:']

/**
 * True for agent-tool kind handles like `plan:my-plan` that the read API
 * cannot dereference directly. Page handles (`kb:docs/a.md`), `thread:`,
 * `agentos://`, `decodex://` and `kb://` are NOT kind handles.
 */
export function looksLikeKindHandle(input) {
  const s = String(input ?? '').trim().toLowerCase()
  return KIND_HANDLE_PREFIXES.some((prefix) => s.startsWith(prefix))
}

/**
 * Filter flat files by all space-separated query tokens (case-insensitive).
 * Returns up to `maxResults` items plus the full match count.
 */
export function filterFlatFiles(files, query, maxResults = 200) {
  const tokens = String(query ?? '').toLowerCase().split(/\s+/).filter(Boolean)
  const list = Array.isArray(files) ? files : []
  if (tokens.length === 0) {
    return { items: [], totalMatches: 0, limitReached: false }
  }
  const matched = []
  for (const file of list) {
    const hay = `${String(file?.path ?? '')}\n${String(file?.name ?? '')}`.toLowerCase()
    if (tokens.every((t) => hay.includes(t))) matched.push(file)
  }
  const limit = Number.isFinite(maxResults) && maxResults > 0 ? maxResults : 200
  return {
    items: matched.slice(0, limit),
    totalMatches: matched.length,
    limitReached: matched.length > limit,
  }
}

/**
 * Normalize outbound links for Inspector display across page, memory and kb docs.
 * For kb docs, wikilinks carry `section: 'wiki'` and DB links `section: 'links'`.
 */
export function getOutboundLinks(doc) {
  if (!doc || typeof doc !== 'object') return []
  const out = []
  if (doc.kind === 'kb') {
    const wikis = Array.isArray(doc.wikilinks) ? doc.wikilinks : []
    for (let i = 0; i < wikis.length; i++) {
      const w = wikis[i] || {}
      out.push({
        key: `wiki-${i}`,
        section: 'wiki',
        kind: 'wikilink',
        label: String(w.label || w.target || w.raw || ''),
        target: String(w.target || ''),
        targetRef: null,
        kbId: w.exists && w.resolvedId ? String(w.resolvedId) : null,
        targetPath: null,
        targetKnowledgeBase: null,
        anchor: w.anchor ? String(w.anchor) : null,
        line: null,
        context: String(w.raw || ''),
        exists: typeof w.exists === 'boolean' ? w.exists : null,
        isExternal: false,
        isWiki: true,
      })
    }
    const links = Array.isArray(doc.links) ? doc.links : []
    for (let i = 0; i < links.length; i++) {
      const l = links[i] || {}
      const target = String(l.dst || '')
      const isExternal = /^https?:\/\//i.test(target)
      const resolved = l.exists && l.resolvedId ? String(l.resolvedId) : null
      out.push({
        key: `link-${i}`,
        section: 'links',
        kind: String(l.kind || 'link'),
        label: String(l.label || l.title || target),
        target,
        targetRef: !isExternal ? resolved : null,
        kbId: !isExternal ? resolved : null,
        targetPath: null,
        targetKnowledgeBase: null,
        anchor: null,
        line: null,
        context: String(l.title || ''),
        exists: isExternal ? null : (typeof l.exists === 'boolean' ? l.exists : null),
        isExternal,
        isWiki: false,
      })
    }
    return out
  }

  const links = Array.isArray(doc.links) ? doc.links : []
  for (let i = 0; i < links.length; i++) {
    const l = links[i] || {}
    const target = String(l.target || '')
    const isExternal = Boolean(l.isExternal) || /^https?:\/\//i.test(target)
    out.push({
      key: `link-${i}`,
      section: 'links',
      kind: String(l.kind || 'link'),
      label: String(l.label || target),
      target,
      targetRef: l.targetRef ? String(l.targetRef) : null,
      kbId: null,
      targetPath: l.targetPath ? String(l.targetPath) : null,
      targetKnowledgeBase: l.targetKnowledgeBase ? String(l.targetKnowledgeBase) : null,
      anchor: l.anchor ? String(l.anchor) : null,
      line: l.line != null ? Number(l.line) : null,
      context: String(l.context || ''),
      exists: typeof l.exists === 'boolean' ? l.exists : null,
      isExternal,
      isWiki: false,
    })
  }
  return out
}

/**
 * Filter normalized outbound links by chip filter:
 * `all` | `internal` | `external` | `unresolved`.
 */
export function filterLinksByKind(links, filter) {
  const list = Array.isArray(links) ? links : []
  switch (filter) {
    case 'internal':
      return list.filter((l) => !l.isExternal)
    case 'external':
      return list.filter((l) => l.isExternal)
    case 'unresolved':
      return list.filter((l) => !l.isExternal && l.exists === false)
    default:
      return list
  }
}

/** Build a Graph node lookup from agentkb concept records. */
function stripMd(p) {
  return String(p || '').replace(/\.md$/i, '')
}

/**
 * Build deterministic Page links graph model from `orient.graph`.
 * Matches edge endpoints to concepts across conceptId, path, and extensionless
 * aliases (lead's probe: conceptId `docs/llmproxy` while targetConceptId
 * `llmproxy-dsh-setup` and targetPath `llmproxy-dsh-setup.md`).
 */
export function buildPageLinkGraph(graph, options = {}) {
  const concepts = Array.isArray(graph?.concepts) ? graph.concepts : []
  const rawEdges = Array.isArray(graph?.edges) ? graph.edges : []
  const typeFilter = options.typeFilter || 'all'
  const enabledEdgeTypes = options.enabledEdgeTypes
    ? new Set(options.enabledEdgeTypes)
    : null
  const showOutOfScope = Boolean(options.showOutOfScope)

  const byId = new Map()
  const byAlias = new Map()
  for (const c of concepts) {
    const id = String(c?.conceptId || c?.path || c?.ref || '')
    if (!id) continue
    if (!byId.has(id)) byId.set(id, c)
    if (c?.path && !byId.has(c.path)) byId.set(c.path, c)
    const aliases = [
      c?.conceptId,
      c?.path,
      stripMd(c?.conceptId || ''),
      stripMd(c?.path || ''),
    ]
    for (const a of aliases) {
      const key = String(a || '')
      if (key && !byAlias.has(key)) byAlias.set(key, c)
    }
  }
  // `/`-bounded extensionless suffix aliases (e.g. `research/foo` matching
  // `docs/research/foo`), filled below via path and conceptId suffixes.
  for (const c of concepts) {
    for (const a of [c?.conceptId, c?.path]) {
      const key = stripMd(String(a || '')).replace(/^\/+/, '')
      if (!key) continue
      const parts = key.split('/')
      for (let s = 1; s < parts.length; s++) {
        const suf = `suffix:${parts.slice(s).join('/')}`
        if (!byAlias.has(suf)) byAlias.set(suf, c)
      }
    }
  }

  const resolveKnownConcept = (id, path) => {
    const candidates = [id, stripMd(id), path, stripMd(path)]
    for (const key of candidates) {
      if (key && byId.has(key)) return byId.get(key)
    }
    for (const key of candidates) {
      if (key && byAlias.has(key)) return byAlias.get(key)
    }
    for (const r of candidates) {
      const clean = stripMd(String(r || '')).replace(/^\/+/, '')
      if (!clean) continue
      const suffixKey = `suffix:${clean}`
      if (byAlias.has(suffixKey)) return byAlias.get(suffixKey)
    }
    return null
  }

  const types = [...new Set(concepts.map((c) => String(c?.type || 'concept')).filter(Boolean))].sort()
  const isExternalTargetEdge = (e) => {
    if (e?.targetPath) return false
    const res = e?.targetResource
    if (typeof res === 'string' && res.trim() !== '' && (e?.targetConceptId == null || e?.targetConceptId === '')) return true
    return !e?.targetConceptId && e?.edgeType === 'markdown_link'
  }
  const allEdgeTypesSorted = [...new Set(rawEdges.map((e) => String(e?.edgeType || 'link')).filter(Boolean))].sort()
  const internalEdgeTypesSorted = [...new Set(rawEdges.filter((e) => !isExternalTargetEdge(e)).map((e) => String(e?.edgeType || 'link')).filter(Boolean))].sort()
  const edgeTypes = showOutOfScope ? allEdgeTypesSorted : internalEdgeTypesSorted

  const visibleConcepts = new Map()
  const visibleNodeIds = new Set()
  for (const c of concepts) {
    const type = String(c?.type || 'concept')
    if (typeFilter !== 'all' && type !== typeFilter) continue
    const id = String(c?.conceptId || c?.path || c?.ref || '')
    if (!id || visibleNodeIds.has(id)) continue
    visibleConcepts.set(id, c)
    visibleNodeIds.add(id)
  }

  const nodes = []
  const nodeIndex = new Map()
  const pushNode = (node) => {
    if (nodeIndex.has(node.id)) return nodeIndex.get(node.id)
    nodeIndex.set(node.id, node)
    nodes.push(node)
    return node
  }
  for (const [id, c] of visibleConcepts) {
    pushNode({
      id,
      label: String(c.title || c.conceptId || id),
      type: String(c.type || 'concept'),
      path: String(c.path || ''),
      ref: String(c.ref || ''),
      description: String(c.description || ''),
      ghost: false,
      targetPath: null,
      conceptKey: null,
      pageCount: undefined,
      score: undefined,
      tags: Array.isArray(c.tags) ? c.tags : [],
    })
  }

  const edges = []
  const edgeKeys = new Set()
  let hiddenOutOfScopeEdges = 0
  let hiddenExternalEdges = 0
  let selfLoopEdges = 0
  const hiddenOutOfScopeNodeIds = new Set()
  let hiddenByFilterEdges = 0

  for (let i = 0; i < rawEdges.length; i++) {
    const e = rawEdges[i] || {}
    const edgeType = String(e.edgeType || 'link')
    if (enabledEdgeTypes && !enabledEdgeTypes.has(edgeType)) {
      hiddenByFilterEdges += 1
      continue
    }

    const srcConcept = resolveKnownConcept(String(e.sourceConceptId || ''), String(e.sourcePath || ''))
    const dstConcept = resolveKnownConcept(String(e.targetConceptId || ''), String(e.targetPath || ''))

    const srcKnownId = srcConcept ? String(srcConcept.conceptId || srcConcept.path) : null
    const dstKnownId = dstConcept ? String(dstConcept.conceptId || dstConcept.path) : null

    const srcInVisible = srcKnownId !== null && visibleConcepts.has(srcKnownId)
    const dstInVisible = dstKnownId !== null && visibleConcepts.has(dstKnownId)

    // Endpoints that ARE known concepts but filtered out by type filter stay hidden (not ghosts).
    const srcExcludedByType = srcConcept !== null && !srcInVisible
    const dstExcludedByType = dstConcept !== null && !dstInVisible
    if (srcExcludedByType || dstExcludedByType) {
      hiddenByFilterEdges += 1
      continue
    }

    const externalTarget = !dstInVisible && isExternalTargetEdge(e)
    const tentativeSrcId = srcInVisible
      ? srcKnownId
      : `ghost:${String(e.sourcePath || e.sourceConceptId || 'source')}`
    const tentativeDstId = dstInVisible
      ? dstKnownId
      : (externalTarget
          ? `ext:${String(e.targetResource)}`
          : `ghost:${String(e.targetPath || e.targetConceptId || 'target')}`)

    if (tentativeSrcId === tentativeDstId) {
      selfLoopEdges += 1
      continue
    }

    if (externalTarget && !showOutOfScope) {
      hiddenExternalEdges += 1
      continue
    }

    const unresolvedIds = []
    if (!srcInVisible) unresolvedIds.push(String(e.sourcePath || e.sourceConceptId || ''))
    if (!dstInVisible && !externalTarget) unresolvedIds.push(String(e.targetPath || e.targetConceptId || ''))
    const cleanUnresolved = unresolvedIds.filter(Boolean)

    if (!showOutOfScope && cleanUnresolved.length > 0) {
      cleanUnresolved.forEach((u) => { hiddenOutOfScopeNodeIds.add(u) })
      hiddenOutOfScopeEdges += 1
      continue
    }

    const srcId = srcInVisible
      ? srcKnownId
      : `ghost:${String(e.sourcePath || e.sourceConceptId || 'source')}`
    const dstId = dstInVisible
      ? dstKnownId
      : `ghost:${String(e.targetPath || e.targetConceptId || 'target')}`

    if (!srcInVisible) {
      pushNode({
        id: srcId,
        label: String(e.sourcePath || e.sourceConceptId || 'source'),
        type: 'external',
        path: '',
        ref: '',
        description: '',
        ghost: true,
        targetPath: e.sourcePath ? String(e.sourcePath) : null,
        conceptKey: null,
      })
    }
    if (!dstInVisible) {
      pushNode({
        id: dstId,
        label: externalTarget
          ? String(e.label || e.targetResource || 'external')
          : String(e.targetPath || e.targetConceptId || 'target'),
        type: 'external',
        path: '',
        ref: '',
        description: externalTarget ? String(e.targetResource || '') : '',
        ghost: true,
        targetPath: e.targetPath ? String(e.targetPath) : null,
        externalUrl: externalTarget ? String(e.targetResource) : null,
        conceptKey: null,
      })
    }

    const dedupeKey = srcId + '::' + dstId + '::' + edgeType
    if (edgeKeys.has(dedupeKey)) continue
    edgeKeys.add(dedupeKey)
    edges.push({
      id: `e-${edges.length}`,
      source: srcId,
      target: dstId,
      edgeType,
      label: e.label ? String(e.label) : edgeType,
      weight: 1,
    })
  }

  return {
    mode: 'links',
    nodes,
    edges,
    types,
    edgeTypes,
    stats: {
      totalLinks: rawEdges.length,
      shownLinks: edges.length,
      hiddenLinks: rawEdges.length - edges.length,
      hiddenOutOfScopeLinks: hiddenOutOfScopeEdges,
      hiddenExternalLinks: hiddenExternalEdges,
      selfLoopLinks: selfLoopEdges,
      hiddenFilterLinks: hiddenByFilterEdges,
      outOfScopeTargetsHidden: showOutOfScope ? 0 : hiddenOutOfScopeNodeIds.size,
      ghostNodeCount: nodes.filter((n) => n.ghost).length,
    },
  }
}

/**
 * Build Concept map graph model from `orient.discovery`: topConcepts (fallback
 * catalog slice) plus concepts referenced by conceptEdges up to maxNodes, with
 * weighted co-occurrence edges.
 */
export function buildConceptMapGraph(discovery, options = {}) {
  const maxNodes = Number.isFinite(options.maxNodes) && options.maxNodes > 0 ? options.maxNodes : 80
  const d = discovery || {}
  const top = Array.isArray(d.topConcepts) ? d.topConcepts : []
  const catalog = Array.isArray(d.catalog) ? d.catalog : []
  const seeds = top.length > 0 ? top : catalog.slice(0, 12)
  const rawEdges = Array.isArray(d.conceptEdges) ? d.conceptEdges : []

  const byKey = new Map()
  for (const c of [...top, ...catalog]) {
    if (!c) continue
    const key = String(c.key || c.label || '')
    if (key && !byKey.has(key)) byKey.set(key, c)
    const label = String(c.label || '')
    if (label && !byKey.has(label)) byKey.set(label, c)
  }

  const included = new Map()
  for (const c of seeds) {
    if (included.size >= maxNodes) break
    const id = String(c.key || c.label || '')
    if (id && !included.has(id)) included.set(id, c)
  }

  // Add endpoints of conceptEdges that exist in catalog/top (or synthesize minimal entries).
  for (const e of rawEdges) {
    if (included.size >= maxNodes) break
    for (const endpoint of [e?.source, e?.target]) {
      if (included.size >= maxNodes) break
      const key = String(endpoint ?? '')
      if (!key || included.has(key)) continue
      const found = byKey.get(key)
      if (found) {
        included.set(String(found.key || found.label || key), found)
      }
    }
  }

  // Second pass: any catalog concepts that appear in edges and fit budget.
  for (const c of catalog) {
    if (included.size >= maxNodes) break
    const id = String(c?.key || c?.label || '')
    if (id && !included.has(id)) {
      const touched = rawEdges.some((e) => String(e?.source) === id || String(e?.target) === id || String(e?.source) === c.label || String(e?.target) === c.label)
      if (touched) included.set(id, c)
    }
  }

  const aliasToId = new Map()
  for (const [id, c] of included) {
    aliasToId.set(id, id)
    if (c.label && !aliasToId.has(String(c.label))) aliasToId.set(String(c.label), id)
    if (c.key && !aliasToId.has(String(c.key))) aliasToId.set(String(c.key), id)
  }

  const nodes = []
  for (const [id, c] of included) {
    nodes.push({
      id,
      label: String(c.label || c.key || id),
      type: 'concept',
      path: Array.isArray(c.pagePaths) && c.pagePaths[0] ? String(c.pagePaths[0]) : '',
      ref: '',
      description: '',
      ghost: false,
      targetPath: null,
      conceptKey: id,
      pageCount: Number(c.pageCount ?? 0),
      score: c.score != null ? Number(c.score) : undefined,
      pagePaths: Array.isArray(c.pagePaths) ? c.pagePaths.map(String) : [],
      tags: [],
    })
  }

  const edges = []
  for (let i = 0; i < rawEdges.length; i++) {
    const e = rawEdges[i] || {}
    const s = aliasToId.get(String(e.source ?? ''))
    const t = aliasToId.get(String(e.target ?? ''))
    if (!s || !t || s === t) continue
    edges.push({
      id: `ce-${i}`,
      source: s,
      target: t,
      edgeType: String(e.relation || 'cooccurs'),
      label: e.relation ? String(e.relation) : '',
      weight: Math.max(0.5, Number(e.weight) || 1),
    })
  }

  return {
    mode: 'concepts',
    nodes,
    edges,
    types: ['concept'],
    edgeTypes: [],
    stats: {
      totalLinks: rawEdges.length,
      shownLinks: edges.length,
      hiddenLinks: Math.max(0, rawEdges.length - edges.length),
      hiddenOutOfScopeLinks: 0,
      hiddenFilterLinks: 0,
      outOfScopeTargetsHidden: 0,
      ghostNodeCount: 0,
    },
  }
}

/**
 * Deterministic synchronous force layout. Repulsion pushes nodes APART
 * (`dx = xs[i] - xs[j]` points from j to i, so `i` gains `+ux*push`), springs
 * pull connected nodes toward target length, and pairwise collision keeps
 * label footprints from stacking.
 */
export function computeForceLayout(nodes, edges, seed = 0) {
  const n = Array.isArray(nodes) ? nodes.length : 0
  const result = {}
  if (n === 0) return result

  const xs = new Float64Array(n)
  const ys = new Float64Array(n)
  const dxs = new Float64Array(n)
  const dys = new Float64Array(n)
  const goldenAngle = Math.PI * (3 - Math.sqrt(5))

  const hash = (str) => {
    let h = 2166136261
    const s = String(str)
    for (let i = 0; i < s.length; i++) {
      h ^= s.charCodeAt(i)
      h = Math.imul(h, 16777619)
    }
    return h >>> 0
  }

  for (let i = 0; i < n; i++) {
    const jitter = ((hash(nodes[i]?.id) % 1000) / 1000 - 0.5) * 0.5
    const angle = i * goldenAngle + seed * 0.9 + jitter
    const radius = 95 + 42 * Math.sqrt(i)
    xs[i] = Math.cos(angle) * radius
    ys[i] = Math.sin(angle) * radius
  }

  const idxById = new Map()
  nodes.forEach((node, i) => idxById.set(node.id, i))
  const links = []
  for (const e of (Array.isArray(edges) ? edges : [])) {
    const s = idxById.get(e.source)
    const t = idxById.get(e.target)
    if (s === undefined || t === undefined || s === t) continue
    links.push([s, t, Math.max(0.4, Math.min(4, e.weight || 1))])
  }

  const K = 175
  const iterations = n <= 90 ? 280 : n <= 180 ? 190 : n <= 320 ? 120 : 80
  const collisionMin = 96

  for (let iter = 0; iter < iterations; iter++) {
    const alpha = 1 - iter / iterations
    dxs.fill(0)
    dys.fill(0)

    for (let i = 0; i < n; i++) {
      for (let j = i + 1; j < n; j++) {
        let dx = xs[i] - xs[j]
        let dy = ys[i] - ys[j]
        let d2 = dx * dx + dy * dy
        if (d2 < 0.01) {
          dx = (i % 2 === 0 ? 1 : -1) * (0.5 + i * 0.1)
          dy = (j % 2 === 0 ? 1 : -1) * (0.5 + j * 0.1)
          d2 = dx * dx + dy * dy
        }
        const d = Math.sqrt(d2)
        if (d > 1800) continue
        // Coulomb-like repulsion (outward from each other) + close-range spacing.
        let push = ((K * K) / Math.max(d, 24)) * 0.06 * alpha
        if (d < collisionMin) push += (collisionMin - d) * 0.45 * alpha
        push = Math.min(push, 28)
        const ux = dx / d
        const uy = dy / d
        dxs[i] += ux * push
        dys[i] += uy * push
        dxs[j] -= ux * push
        dys[j] -= uy * push
      }
    }

    for (const [s, t, weight] of links) {
      const dx = xs[t] - xs[s]
      const dy = ys[t] - ys[s]
      const d = Math.sqrt(dx * dx + dy * dy) || 0.01
      const targetLen = K * (weight > 1 ? Math.max(0.8, 1.2 - weight * 0.08) : 1)
      const pull = Math.max(-22, Math.min(22, (d - targetLen) * 0.08 * Math.sqrt(weight) * alpha))
      const ux = dx / d
      const uy = dy / d
      dxs[s] += ux * pull
      dys[s] += uy * pull
      dxs[t] -= ux * pull
      dys[t] -= uy * pull
    }

    const maxStep = Math.max(2, 22 * alpha)
    for (let i = 0; i < n; i++) {
      dxs[i] -= xs[i] * 0.025 * alpha
      dys[i] -= ys[i] * 0.025 * alpha
      const mag = Math.sqrt(dxs[i] * dxs[i] + dys[i] * dys[i]) || 1
      const scale = mag > maxStep ? maxStep / mag : 1
      xs[i] += dxs[i] * scale
      ys[i] += dys[i] * scale
    }
  }

  for (let i = 0; i < n; i++) {
    result[nodes[i].id] = { x: Math.round(xs[i] * 10) / 10, y: Math.round(ys[i] * 10) / 10 }
  }
  return result
}

/**
 * Build the Ask agent prompt text for both agentkb documents (pinned contentRef
 * readable via knowledge_read_ref) and host kb library notes (`kb://` + sha256
 * read via the `kb` CLI / file path — never claim agentkb resolves kb://).
 */
export function buildAskPrompt(t, mode, context, question) {
  if (!context) return ''
  const q = String(question || '').trim()
  const lines = []
  if (context.isHostKb || String(context.citeRef || '').startsWith('kb://')) {
    const kbRef = context.navRef && String(context.navRef).startsWith('kb://') ? context.navRef : String(context.citeRef || '')
    lines.push(t('promptKbIntro'))
    lines.push('')
    lines.push(`${t('promptKbRefLabel')} ${kbRef}`)
    if (context.sha256) lines.push(`${t('promptKbShaLabel')} ${context.sha256}`)
    const filePath = context.sourcePath || context.path
    if (filePath) lines.push(`${t('promptKbFileLabel')} ${filePath}`)
    if (context.title) lines.push(`${t('promptSourceLabel')} ${context.title}${context.base ? ` (${context.base})` : ''}`)
    if (mode === 'selection' && context.selectionText) {
      const clipped = context.selectionText.length > 1500 ? context.selectionText.slice(0, 1500) + '…' : context.selectionText
      lines.push('')
      lines.push(`${t('promptSelectionLead')}`)
      lines.push(`> ${clipped.split('\n').join('\n> ')}`)
    }
    lines.push('')
    lines.push(`${t('promptQuestionLead')}`)
    lines.push(q || t('promptDefaultAskKb'))
    return lines.join('\n')
  }

  if (mode === 'edit') lines.push(t('promptEditIntro'))
  else lines.push(t('promptRoleLine'))
  lines.push('')
  lines.push(`${t('promptCitationLabel')} ${context.citeRef}`)
  if (context.navRef && context.navRef !== context.citeRef) lines.push(`${t('promptNavRefLabel')} ${context.navRef}`)
  if (context.title) lines.push(`${t('promptSourceLabel')} ${context.title}${context.base ? ` (${context.base})` : ''}`)
  if (context.isMemory) lines.push(t('promptProvisionalNote'))

  if (mode === 'selection' && context.selectionText) {
    const clipped = context.selectionText.length > 1500 ? context.selectionText.slice(0, 1500) + '…' : context.selectionText
    lines.push('')
    lines.push(`${t('promptSelectionLead')}`)
    lines.push(`> ${clipped.split('\n').join('\n> ')}`)
  }

  lines.push('')
  if (mode === 'edit') {
    lines.push(`${t('promptEditLead')}`)
    lines.push(q || t('promptDefaultEdit'))
  } else {
    lines.push(`${t('promptQuestionLead')}`)
    lines.push(q || t('promptDefaultAsk'))
  }
  return lines.join('\n')
}
