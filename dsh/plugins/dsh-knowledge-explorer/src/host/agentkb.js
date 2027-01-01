/**
 * Domain operations against the agentkb HTTP service (`/kb/v1/...`).
 */
import {
  buildPageUri,
  isMemoryBaseName,
  isMemoryRef,
  parseThreadHandle,
} from '../shared/text.js'
import {
  callService,
  domainError,
  resolveServiceUrl,
  toErrorInfo,
} from './service.js'
import { clampInt } from './sharedkb.js'

const enc = encodeURIComponent
const RESOLVE_MAX_BYTES = 524288

// Small best-effort cache of bases metadata for `repoRoot` lookup on reads.
let basesCache = { at: 0, list: [] }

function nonEmptyStr(v) {
  return typeof v === 'string' && v.trim() !== ''
}

function qs(params) {
  const sp = new URLSearchParams()
  for (const [k, v] of Object.entries(params)) {
    if (v !== undefined && v !== null && v !== '') sp.set(k, String(v))
  }
  return sp.toString()
}

function groupError(err) {
  const info = toErrorInfo(err)
  return { code: info.code, message: info.message }
}

function kbNameOf(kb) {
  return typeof kb === 'string' ? kb : (kb?.name || kb?.base || 'unknown')
}

export function pickMeta(m) {
  const out = {}
  if (!m || typeof m !== 'object') return out
  for (const k of ['engine', 'origin', 'project', 'model', 'startedAt', 'cwd', 'headerTitle']) {
    if (typeof m[k] === 'string' || m[k] === null) out[k] = m[k]
  }
  return out
}

function sanitizeMetadata(meta) {
  if (!meta || typeof meta !== 'object') return {}
  const out = {}
  for (const k of [
    'engine', 'origin', 'project', 'model', 'provider',
    'startedAt', 'completedAt', 'cwd', 'headerTitle', 'threadId', 'parentThreadId',
  ]) {
    const v = meta[k]
    if (typeof v === 'string' || typeof v === 'number' || typeof v === 'boolean' || v === null) out[k] = v
  }
  if (typeof meta.index === 'number' || typeof meta.index === 'string') out.index = meta.index
  return out
}

export function mapAgentkbHit(r, defaultBase, forceKind) {
  const hit = r && typeof r === 'object' ? r : {}
  const base = typeof hit.base === 'string' ? hit.base : (defaultBase || undefined)
  const isMem = forceKind === 'memory'
    || (forceKind !== 'library' && (hit.class === 'memory' || (base && isMemoryBaseName(base) && typeof hit.handle === 'string')))
  const item = {
    source: 'agentkb',
    kind: isMem ? 'memory' : 'page',
    ref: hit.ref || '',
    contentRef: hit.contentRef ?? null,
    handle: hit.handle ?? null,
    ...(base !== undefined ? { base } : {}),
    path: hit.path ?? undefined,
    title: hit.title || hit.handle || hit.path || hit.ref || '',
    ...(typeof hit.score === 'number' ? { score: hit.score } : {}),
    matches: Array.isArray(hit.matches) ? hit.matches.filter(m => typeof m === 'string') : [],
  }
  if (hit.metadata && typeof hit.metadata === 'object') item.metadata = pickMeta(hit.metadata)
  return item
}

/** Fetch and cache base manifests best-effort (used by overview and repoRoot lookup). */
export async function listBases(ctx, cfg, signal) {
  const body = await callService(ctx, cfg, { method: 'GET', path: '/kb/v1/bases', signal })
  const bases = Array.isArray(body?.bases) ? body.bases : []
  basesCache = { at: Date.now(), list: bases }
  return bases
}

export function overviewBasesMap(bases) {
  return bases.map(b => ({
    name: String(b?.name ?? ''),
    cls: b?.class || 'knowledge',
    boundaryType: b?.boundaryType ?? (b?.class === 'memory' ? 'personal' : 'shared'),
    sourceMode: b?.sourceMode ?? null,
    sourceStatus: b?.sourceStatus ?? null,
    pageCount: b?.stats?.pageCount ?? 0,
    wordCount: b?.stats?.wordCount ?? 0,
    project: b?.project || b?.sourceConfig?.projectSlug || null,
    projectId: b?.projectId ?? b?.sourceConfig?.projectId ?? null,
    repoRoot: b?.sourceConfig?.repoRoot || null,
    ref: b?.sourceConfig?.ref || b?.ref || null,
    description: b?.sourceConfig?.description || null,
    lastRevision: b?.sourceLastRevision ?? b?.lastRevision ?? null,
  }))
}

export function overviewProjectsMap(body) {
  const list = Array.isArray(body?.projects) ? body.projects : []
  return list.map(p => ({
    slug: String(p?.slug ?? ''),
    name: String(p?.name ?? p?.slug ?? ''),
    root: String(p?.root ?? ''),
    ref: p?.ref ?? null,
    path: p?.path ?? null,
    libraryBase: p?.libraryBase ?? null,
    memoryBase: p?.memoryBase ?? null,
    status: p?.status ?? null,
  }))
}

export function statusProjectsMap(body) {
  const list = Array.isArray(body?.projects) ? body.projects : []
  return list.map(p => ({
    id: p?.id ?? null,
    slug: String(p?.slug ?? ''),
    name: String(p?.name ?? p?.slug ?? ''),
    root: String(p?.root ?? ''),
    ref: p?.ref ?? null,
    path: p?.path ?? null,
    libraryBase: p?.libraryBase ?? null,
    memoryBase: p?.memoryBase ?? null,
    revision: p?.revision ?? null,
    status: p?.status ?? null,
  }))
}

// ---------------------------------------------------------------------------
// Search

async function searchBaseScope(ctx, cfg, req, opts) {
  const { query, limit, project, engine, origin, signal } = opts
  const kbName = typeof req.kbName === 'string' ? req.kbName.trim() : ''
  if (!kbName) {
    return {
      groups: [{
        key: 'base',
        label: 'Library',
        kind: 'library',
        items: [],
        error: { code: 'bad_request', message: 'kbName is required for scope "base"' },
      }],
      partialFailures: [],
    }
  }
  const kind = isMemoryBaseName(kbName) ? 'memory' : 'library'
  const baseGroup = (extra) => ({ key: kbName, label: kbName, kind, base: kbName, ...extra })
  try {
    const path = `/kb/v1/bases/${enc(kbName)}/search?` + qs({ q: query, limit, project, engine, origin })
    const body = await callService(ctx, cfg, { method: 'GET', path, signal, memory: kind === 'memory' })
    const items = (Array.isArray(body?.results) ? body.results : []).map(r => mapAgentkbHit(r, kbName, kind === 'memory' ? 'memory' : undefined))
    return {
      groups: [baseGroup({ total: body?.total ?? items.length, items })],
      partialFailures: Array.isArray(body?.partialFailures) ? body.partialFailures : [],
    }
  } catch (err) {
    return { groups: [baseGroup({ total: 0, items: [], error: groupError(err) })], partialFailures: [] }
  }
}

async function searchCrossBase(ctx, cfg, { boundaryType, memoryFlag, query, limit, perKbLimit, project, engine, origin, signal }) {
  const isMem = memoryFlag === true
  try {
    const path = '/kb/v1/search?' + qs({
      q: query,
      limit,
      perKbLimit,
      boundaryType,
      ...(project ? { project } : {}),
      ...(engine ? { engine } : {}),
      ...(origin ? { origin } : {}),
    })
    const body = await callService(ctx, cfg, { method: 'GET', path, signal, memory: isMem })
    const rawGroups = Array.isArray(body?.groups) ? body.groups : []
    const groups = rawGroups.map(g => {
      const name = kbNameOf(g?.knowledgeBase)
      const results = Array.isArray(g?.results) ? g.results : []
      const items = results.map(r => mapAgentkbHit(r, name, isMem ? 'memory' : undefined))
      return {
        key: name,
        label: name,
        kind: isMem ? 'memory' : (isMemoryBaseName(name) ? 'memory' : 'library'),
        base: name,
        total: typeof g?.total === 'number' ? g.total : items.length,
        items,
      }
    })
    return { groups, partialFailures: Array.isArray(body?.partialFailures) ? body.partialFailures : [] }
  } catch (err) {
    return {
      groups: [{
        key: isMem ? 'memory' : 'library',
        label: isMem ? 'Session memory' : 'Project libraries',
        kind: isMem ? 'memory' : 'library',
        items: [],
        error: groupError(err),
      }],
      partialFailures: [],
    }
  }
}

export async function searchAgentkb(ctx, cfg, req, { signal } = {}) {
  const query = String(req.query).trim()
  const limit = clampInt(req.limit, 20, 1, 100)
  const perKbLimit = clampInt(req.perKbLimit, 6, 1, 50)
  const scope = req.scope === 'base' || req.scope === 'memory' ? req.scope : 'all'
  const includeMemory = req.includeMemory === true
  const project = nonEmptyStr(req.project) ? req.project.trim() : undefined
  const engine = nonEmptyStr(req.engine) ? req.engine.trim() : undefined
  const origin = nonEmptyStr(req.origin) ? req.origin.trim() : undefined
  const common = { query, limit, perKbLimit, project, engine, origin, signal }

  if (scope === 'base') return searchBaseScope(ctx, cfg, req, common)
  if (scope === 'memory') return searchCrossBase(ctx, cfg, { ...common, boundaryType: 'personal', memoryFlag: true })

  if (includeMemory) {
    const [libRes, memRes] = await Promise.all([
      searchCrossBase(ctx, cfg, { ...common, boundaryType: 'shared', memoryFlag: false }),
      searchCrossBase(ctx, cfg, { ...common, boundaryType: 'personal', memoryFlag: true }),
    ])
    const partialFailures = [...(libRes.partialFailures || []), ...(memRes.partialFailures || [])]
    return {
      groups: [...libRes.groups, ...memRes.groups],
      partialFailures,
    }
  }

  return searchCrossBase(ctx, cfg, { ...common, boundaryType: 'shared', memoryFlag: false })
}

// ---------------------------------------------------------------------------
// Pages listing

function listPagesRequest(ctx, cfg, kbName, dirPath, limit, offset, signal) {
  const queryStr = qs({
    ...(dirPath ? { path: dirPath } : {}),
    limit,
    offset,
  })
  return callService(ctx, cfg, {
    method: 'GET',
    path: `/kb/v1/bases/${enc(kbName)}/pages?${queryStr}`,
    signal,
    memory: isMemoryBaseName(kbName),
  })
}

export async function pagesAgentkb(ctx, cfg, req, { signal } = {}) {
  const kbName = nonEmptyStr(req.kbName) ? req.kbName.trim() : ''
  if (!kbName) throw domainError('bad_request', 'kbName is required')
  const pathArg = typeof req.path === 'string' ? req.path.replace(/^\/+|\/+$/g, '') : ''
  const limit = clampInt(req.limit, 300, 1, 300)
  const offset = clampInt(req.offset, 0, 0, 1_000_000_000)

  if (req.mode === 'flat') {
    const maxFiles = 2000
    const maxDirs = 1000
    const files = []
    let truncated = false
    const visited = new Set([pathArg])
    const queue = [pathArg]

    while (queue.length > 0) {
      if (files.length >= maxFiles || visited.size > maxDirs) { truncated = true; break }
      const dir = queue.shift()
      let off = 0
      for (;;) {
        const body = await listPagesRequest(ctx, cfg, kbName, dir, 300, off, signal)
        const batch = Array.isArray(body?.pages) ? body.pages : []
        const total = typeof body?.total === 'number' ? body.total : off + batch.length
        for (const e of batch) {
          if (!e || typeof e.path !== 'string') continue
          if (e.type === 'directory') {
            if (!visited.has(e.path)) {
              if (visited.size >= maxDirs) { truncated = true; continue }
              visited.add(e.path)
              queue.push(e.path)
            }
          } else {
            if (files.length < maxFiles) files.push({ path: e.path, name: String(e.name ?? e.path.split('/').pop()) })
            else truncated = true
          }
          if (files.length >= maxFiles) { truncated = true; break }
        }
        off += batch.length
        if (batch.length === 0 || off >= total || files.length >= maxFiles) break
      }
    }
    if (queue.length > 0) truncated = true
    return { path: pathArg, total: files.length, files, truncated }
  }

  const body = await listPagesRequest(ctx, cfg, kbName, pathArg, limit, offset, signal)
  const rawPages = Array.isArray(body?.pages) ? body.pages : []
  const entries = rawPages.map(p => ({
    name: String(p?.name ?? ''),
    type: p?.type === 'directory' ? 'directory' : (p?.type || 'file'),
    path: String(p?.path ?? ''),
  }))
  entries.sort((a, b) => {
    if (a.type === 'directory' && b.type !== 'directory') return -1
    if (a.type !== 'directory' && b.type === 'directory') return 1
    return a.name < b.name ? -1 : a.name > b.name ? 1 : 0
  })
  return { path: pathArg, total: body?.total ?? entries.length, entries }
}

// ---------------------------------------------------------------------------
// Read (pages, memory turns, threads, hypertext)

function decodeSafe(s) {
  try { return decodeURIComponent(s) } catch { return s }
}

function normalizeHyperLinks(rawLinks) {
  return rawLinks.map(item => {
    const l = item && typeof item === 'object' ? item : {}
    const target = l.target ?? l.targetRef ?? ''
    const isExternal = l.kind === 'external' || /^https?:/i.test(target || '')
    return {
      kind: l.kind || 'unknown',
      raw: typeof l.raw === 'string' ? l.raw : '',
      label: l.label || target || l.raw || '',
      target: target || '',
      targetKnowledgeBase: l.targetKnowledgeBase ?? null,
      targetPath: l.targetPath ?? null,
      targetRef: l.targetRef ?? null,
      anchor: l.anchor ?? null,
      line: l.line ?? null,
      context: typeof l.context === 'string' ? l.context.slice(0, 300) : '',
      exists: l.resolvedTarget?.exists === true,
      anchorExists: l.resolvedTarget && typeof l.resolvedTarget.anchorExists === 'boolean' ? l.resolvedTarget.anchorExists : null,
      isExternal,
    }
  })
}

function normalizeHyperBacklinks(rawBacklinks) {
  return rawBacklinks.map(item => {
    const b = item && typeof item === 'object' ? item : {}
    const src = b.source || b.sourcePath || ''
    const target = b.target ?? b.targetRef ?? ''
    return {
      sourcePath: src,
      source: src,
      sourceTitle: b.sourceTitle || src,
      kind: b.kind || 'unknown',
      raw: typeof b.raw === 'string' ? b.raw : '',
      label: b.label || target || '',
      target: target || '',
      targetPath: b.targetPath ?? null,
      targetRef: b.targetRef ?? null,
      anchor: b.anchor ?? null,
      line: b.line ?? null,
      context: typeof b.context === 'string' ? b.context.slice(0, 300) : '',
      isExternal: b.kind === 'external' || /^https?:/i.test(target || ''),
    }
  })
}

function normalizeMemoryBacklinks(raw) {
  return raw.map(item => {
    const m = item && typeof item === 'object' ? item : {}
    const ref = m.ref || ''
    const title = m.title || m.handle || m.path || ref || ''
    const mention = typeof m.mention === 'string' ? m.mention : ''
    return {
      ref,
      handle: m.handle ?? null,
      path: m.path ?? null,
      title,
      mention,
      memoryBase: m.memoryBase || m.base || null,
      // BacklinkItem-compatible fields used by the Inspector UI:
      targetRef: ref || null,
      source: m.handle || m.path || ref || '',
      sourceTitle: title,
      label: title,
      context: mention,
      targetPath: m.path ?? null,
      anchor: null,
      line: null,
      isExternal: false,
    }
  })
}

function threadValue(body, fallbackThreadId) {
  const threadId = body.threadId || fallbackThreadId || ''
  return {
    kind: 'thread',
    source: 'agentkb',
    memoryBase: body.memoryBase || 'sessions',
    threadId,
    ref: 'thread:' + threadId,
    title: threadId,
    turns: (Array.isArray(body.turns) ? body.turns : []).map(t => ({
      ref: t.ref,
      path: t.path,
      title: t.title || t.path || t.ref,
    })),
  }
}

export async function readAgentkb(ctx, cfg, req, { signal } = {}) {
  const bodyOpts = (ref, extra = {}) => ({
    method: 'POST',
    path: '/kb/v1/refs/resolve',
    body: { ref, maxBytes: RESOLVE_MAX_BYTES, ...extra },
    signal,
  })

  let resolvedBody = null
  let refToResolve = ''

  if (nonEmptyStr(req.ref)) {
    const r = req.ref.trim()
    const parsed = parseThreadHandle(r)
    if (parsed && parsed.turn !== null) {
      let listBody = null
      try {
        listBody = await callService(ctx, cfg, {
          ...bodyOpts('thread:' + parsed.threadId),
          memory: true,
        })
      } catch {
        listBody = null
      }
      const turnNum = Number(parsed.turn)
      const turns = Array.isArray(listBody?.turns) ? listBody.turns : []
      const found = turns.find(t => {
        if (!t || typeof t !== 'object') return false
        if (typeof t.path === 'string' && (t.path.endsWith('/turn-' + turnNum) || t.path.endsWith('/turn-' + parsed.turn))) return true
        if (typeof t.handle === 'string' && t.handle.endsWith('#turn-' + turnNum)) return true
        return false
      })
      const memoryBase = listBody?.memoryBase || 'sessions'
      refToResolve = (found && typeof found.ref === 'string' && found.ref !== '')
        ? found.ref
        : `agentos://memory/${memoryBase}/threads/${parsed.threadId}/turn-${turnNum}`
    } else if (parsed && parsed.turn === null) {
      const direct = await callService(ctx, cfg, { ...bodyOpts(r), memory: true })
      if (direct && Array.isArray(direct.turns) && !direct.content) {
        return threadValue(direct, parsed.threadId)
      }
      resolvedBody = direct
      refToResolve = r
    } else {
      refToResolve = r
      if (nonEmptyStr(req.anchor) && !refToResolve.includes('#')) {
        refToResolve += '#' + req.anchor.trim()
      }
    }
  } else {
    const kbName = nonEmptyStr(req.kbName) ? req.kbName.trim() : ''
    const pagePath = typeof req.path === 'string' ? req.path.trim() : ''
    if (!kbName || !pagePath) {
      throw domainError('bad_request', 'ref or (kbName and path) is required for agentkb read')
    }
    refToResolve = `${kbName}:${pagePath}` + (nonEmptyStr(req.anchor) ? `#${req.anchor.trim()}` : '')
  }

  if (!resolvedBody) {
    try {
      resolvedBody = await callService(ctx, cfg, {
        ...bodyOpts(refToResolve),
        memory: isMemoryRef(refToResolve),
      })
    } catch (err) {
      // Fallback for kb:path short-ref forms to canonical agentos:// page URI
      if (req.kbName && req.path && !nonEmptyStr(req.ref) && !refToResolve.startsWith('agentos://')) {
        const uri = buildPageUri(req.kbName.trim(), req.path.trim(), req.anchor || undefined)
        resolvedBody = await callService(ctx, cfg, { ...bodyOpts(uri), memory: false })
        refToResolve = uri
      } else {
        throw err
      }
    }
  }

  if (!resolvedBody || typeof resolvedBody !== 'object') {
    throw domainError('bad_response', 'knowledge service returned an empty resolve response')
  }
  if (Array.isArray(resolvedBody.turns) && !resolvedBody.content) {
    return threadValue(resolvedBody, parseThreadHandle(refToResolve)?.threadId || null)
  }

  const body = resolvedBody
  const isMem = body.class === 'memory'
    || typeof body.handle === 'string'
    || String(body.path || '').startsWith('threads/')
  const contentToShow = typeof body.sectionContent === 'string' && body.sectionContent.length > 0
    ? body.sectionContent
    : String(body.content || '')

  const tid = (typeof body.metadata?.threadId === 'string' && body.metadata.threadId !== '')
    ? body.metadata.threadId
    : (String(body.path || '').match(/threads\/([^/]+)\//)?.[1] || parseThreadHandle(body.handle || '')?.threadId || null)

  if (isMem) {
    const baseName = typeof body.base === 'string' ? body.base : (body.memoryBase || 'sessions')
    return {
      kind: 'memory',
      source: 'agentkb',
      base: baseName,
      path: body.path,
      cls: 'memory',
      ref: body.ref,
      contentRef: body.contentRef ?? null,
      contentAddress: body.contentAddress ?? null,
      handle: body.handle || null,
      title: body.title || body.handle || body.path,
      content: contentToShow,
      fullContent: String(body.content || ''),
      sectionContent: body.sectionContent || null,
      anchor: body.anchor || null,
      headings: Array.isArray(body.headings) ? body.headings : [],
      truncated: body.truncated === true,
      byteLength: body.byteLength ?? null,
      metadata: sanitizeMetadata(body.metadata),
      previous: body.previous && typeof body.previous === 'object'
        ? { ref: body.previous.ref, title: body.previous.title || body.previous.path || body.previous.ref }
        : null,
      next: body.next && typeof body.next === 'object'
        ? { ref: body.next.ref, title: body.next.title || body.next.path || body.next.ref }
        : null,
      threadRef: tid ? 'thread:' + tid : null,
      threadUri: tid ? 'agentos://memory/' + enc(baseName) + '/threads/' + enc(tid) : null,
    }
  }

  const [htRes, blRes] = await Promise.all([
    callService(ctx, cfg, {
      method: 'POST',
      path: '/kb/v1/refs/hypertext',
      body: { ref: body.ref },
      signal,
      memory: false,
    }).catch(() => ({ links: [], backlinks: [] })),
    callService(ctx, cfg, {
      method: 'POST',
      path: '/kb/v1/refs/backlinks',
      body: { ref: body.ref, limit: 100 },
      signal,
      memory: false,
    }).catch(() => null),
  ])

  const rawLinks = Array.isArray(htRes?.links) ? htRes.links : []
  const rawBacklinks = Array.isArray(htRes?.backlinks)
    ? htRes.backlinks
    : (Array.isArray(blRes?.backlinks) ? blRes.backlinks : [])
  const rawMemBacklinks = Array.isArray(htRes?.memoryBacklinks)
    ? htRes.memoryBacklinks
    : (Array.isArray(blRes?.memoryBacklinks) ? blRes.memoryBacklinks : [])

  const hashIdx = refToResolve.indexOf('#')
  const anchorFromRef = hashIdx >= 0 ? decodeSafe(refToResolve.slice(hashIdx + 1)) : null
  const baseName = typeof body.base === 'string' ? body.base : (body.base?.name || null)
  const cachedBase = basesCache.list.find(b => b?.name === baseName)

  return {
    kind: 'page',
    source: 'agentkb',
    base: baseName,
    path: body.path,
    cls: body.class || 'knowledge',
    ref: body.ref,
    contentRef: body.contentRef ?? null,
    contentAddress: body.contentAddress ?? null,
    title: body.title || body.path,
    content: contentToShow,
    fullContent: String(body.content || ''),
    sectionContent: body.sectionContent || null,
    anchor: body.anchor || null,
    headings: Array.isArray(body.headings) ? body.headings : [],
    truncated: body.truncated === true,
    byteLength: body.byteLength ?? null,
    requestedAnchor: body.anchor || anchorFromRef || (nonEmptyStr(req.anchor) ? req.anchor.trim() : null),
    repoRoot: cachedBase?.sourceConfig?.repoRoot || null,
    links: normalizeHyperLinks(rawLinks).slice(0, 500),
    // A page linking to its own anchor is not a backlink from another page.
    backlinks: normalizeHyperBacklinks(rawBacklinks.filter(bm => {
      if (!bm || typeof bm !== 'object') return false
      if (bm.kind === 'same_page_anchor') return false
      const src = typeof bm.source === 'string' ? bm.source : (typeof bm.sourcePath === 'string' ? bm.sourcePath : '')
      return !(body.path && src === body.path)
    })).slice(0, 200),
    memoryBacklinks: normalizeMemoryBacklinks(rawMemBacklinks).slice(0, 200),
  }
}

// ---------------------------------------------------------------------------
// Orient (entrypoints + graph + discovery summary)

function normConcept(c) {
  const o = c && typeof c === 'object' ? c : {}
  return {
    key: String(o.key ?? o.label ?? ''),
    label: String(o.label || o.key || ''),
    score: typeof o.score === 'number' ? o.score : 0,
    pageCount: o.pageCount ?? 0,
    occurrences: o.occurrences ?? 0,
    pagePaths: Array.isArray(o.pagePaths) ? o.pagePaths.filter(p => typeof p === 'string').slice(0, 30) : [],
  }
}

export async function orientAgentkb(ctx, cfg, req, { signal } = {}) {
  const kbName = nonEmptyStr(req.kbName) ? req.kbName.trim() : ''
  if (!kbName) throw domainError('bad_request', 'kbName is required')
  const typeParam = nonEmptyStr(req.type) ? `?type=${enc(req.type.trim())}` : ''

  const [epRes, graphRes, discRes] = await Promise.all([
    callService(ctx, cfg, {
      method: 'GET',
      path: `/kb/v1/bases/${enc(kbName)}/entrypoints?limit=30`,
      signal,
    }).then(
      body => ({ ok: true, body }),
      err => ({ ok: false, err }),
    ),
    callService(ctx, cfg, {
      method: 'GET',
      path: `/kb/v1/bases/${enc(kbName)}/graph${typeParam}`,
      signal,
    }).then(
      body => ({ ok: true, body }),
      err => ({ ok: false, err }),
    ),
    callService(ctx, cfg, {
      method: 'GET',
      path: `/kb/v1/bases/${enc(kbName)}/discovery`,
      signal,
    }).then(
      body => ({ ok: true, body }),
      err => ({ ok: false, err }),
    ),
  ])

  const epBody = epRes.ok ? epRes.body : {}
  const entrypoints = (Array.isArray(epBody?.entrypoints) ? epBody.entrypoints : []).slice(0, 30).map(e => ({
    path: e?.path ?? '',
    title: e?.title || e?.path || '',
    ref: e?.ref ?? '',
    score: typeof e?.score === 'number' ? e.score : 0,
    inboundLinks: e?.inboundLinks ?? 0,
    outboundLinks: e?.outboundLinks ?? 0,
    headingCount: e?.headingCount ?? 0,
    unresolvedOutboundLinks: e?.unresolvedOutboundLinks ?? 0,
  }))

  const g = graphRes.ok ? (graphRes.body || {}) : {}
  const graph = {
    concepts: (Array.isArray(g.concepts) ? g.concepts : []).slice(0, 1000).map(c => ({
      conceptId: c?.conceptId ?? '',
      path: c?.path ?? null,
      ref: c?.ref ?? null,
      type: c?.type ?? null,
      title: c?.title || c?.path || c?.conceptId || '',
      description: typeof c?.description === 'string' ? c.description.slice(0, 500) : '',
      tags: Array.isArray(c?.tags) ? c.tags.filter(t => typeof t === 'string').slice(0, 30) : [],
    })),
    edges: (Array.isArray(g.edges) ? g.edges : []).slice(0, 3000).map(e => ({
      sourceConceptId: e?.sourceConceptId ?? null,
      sourcePath: e?.sourcePath ?? null,
      edgeType: e?.edgeType ?? null,
      targetConceptId: e?.targetConceptId ?? null,
      targetPath: e?.targetPath ?? null,
      targetResource: e?.targetResource ?? null,
      label: e?.label ?? null,
    })),
    truncated: g.truncated === true,
  }

  let discovery
  if (discRes.ok) {
    const d = discRes.body || {}
    const inner = d.discovery && typeof d.discovery === 'object' ? d.discovery : {}
    const topConcepts = Array.isArray(inner.topConcepts) ? inner.topConcepts : []
    const catalog = Array.isArray(inner.catalog) ? inner.catalog : []
    const clusters = Array.isArray(inner.clusters) ? inner.clusters : []
    const edges = Array.isArray(inner.conceptMap?.edges) ? inner.conceptMap.edges : []
    discovery = {
      status: d.status || 'unknown',
      topConcepts: topConcepts.map(normConcept).slice(0, 20),
      catalog: catalog.map(normConcept).slice(0, 120),
      clusters: clusters.slice(0, 30).map(cl => ({
        key: String(cl?.key ?? ''),
        label: cl?.label || cl?.key || '',
        score: typeof cl?.score === 'number' ? cl.score : 0,
        pages: (Array.isArray(cl?.pages) ? cl.pages : [])
          .map(p => typeof p === 'string' ? p : p?.path)
          .filter(p => typeof p === 'string' && p !== '')
          .slice(0, 30),
        conceptKeys: (Array.isArray(cl?.concepts) ? cl.concepts : [])
          .map(cn => typeof cn === 'string' ? cn : (cn?.key || cn?.label))
          .filter(k => typeof k === 'string' && k !== '')
          .slice(0, 20),
      })),
      conceptEdges: edges.slice(0, 600).map(e => ({
        source: String(e?.sourceKey ?? ''),
        target: String(e?.targetKey ?? ''),
        weight: typeof e?.weight === 'number' ? e.weight : 0,
        relation: e?.relation ?? null,
        sharedPageCount: e?.sharedPageCount ?? 0,
      })),
    }
  } else {
    discovery = {
      status: 'unknown',
      error: discRes.err?.message || String(discRes.err),
      topConcepts: [],
      catalog: [],
      clusters: [],
      conceptEdges: [],
    }
  }

  return {
    baseName: kbName,
    entrypoints,
    graph,
    discovery,
    ...(epRes.ok ? {} : { entrypointsError: epRes.err?.message || String(epRes.err) }),
    ...(graphRes.ok ? {} : { graphError: graphRes.err?.message || String(graphRes.err) }),
  }
}

// ---------------------------------------------------------------------------
// Unresolved links, status, sync, wake

export async function unresolvedAgentkb(ctx, cfg, req, { signal } = {}) {
  const kbName = nonEmptyStr(req.kbName) ? req.kbName.trim() : ''
  if (!kbName) throw domainError('bad_request', 'kbName is required')
  const limit = clampInt(req.limit, 200, 1, 500)
  const body = await callService(ctx, cfg, {
    method: 'GET',
    path: `/kb/v1/bases/${enc(kbName)}/unresolved?limit=${limit}`,
    signal,
    memory: isMemoryBaseName(kbName),
  })
  const links = Array.isArray(body?.links) ? body.links : []
  const items = links.map(entry => {
    const link = entry?.link && typeof entry.link === 'object' ? entry.link : (entry || {})
    const sourcePath = entry?.source ?? entry?.sourcePath ?? link?.source ?? ''
    const target = link.target ?? ''
    return {
      sourcePath: String(sourcePath || ''),
      target: target || '',
      targetRef: link.targetRef ?? null,
      targetPath: link.targetPath ?? null,
      label: link.label || link.target || link.raw || '',
      kind: link.kind || 'unknown',
      line: link.line ?? null,
      context: typeof link.context === 'string' ? link.context.slice(0, 200) : '',
      isExternal: link.kind === 'external' || /^https?:/i.test(target || ''),
    }
  })
  return { baseName: kbName, total: items.length, items }
}

function compactJsonSummary(value, maxLen) {
  if (value === undefined || value === null) return null
  let s
  try {
    s = typeof value === 'string' ? value : JSON.stringify(value)
  } catch {
    s = String(value)
  }
  if (typeof s !== 'string') return null
  return s.slice(0, maxLen)
}

export async function statusAgentkb(ctx, cfg, _req, { signal } = {}) {
  const [stRes, projRes, jobsRes] = await Promise.all([
    callService(ctx, cfg, { method: 'GET', path: '/kb/v1/status', signal }).then(
      body => ({ ok: true, body }),
      err => ({ ok: false, err }),
    ),
    callService(ctx, cfg, { method: 'GET', path: '/kb/v1/projects', signal }).then(
      body => ({ ok: true, body }),
      err => ({ ok: false, err }),
    ),
    callService(ctx, cfg, { method: 'GET', path: '/kb/v1/jobs?limit=30', signal }).then(
      body => ({ ok: true, body }),
      err => ({ ok: false, err }),
    ),
  ])

  const statusBody = stRes.ok ? (stRes.body ?? null) : null
  const statusError = stRes.ok ? null : groupError(stRes.err)
  const projects = projRes.ok ? statusProjectsMap(projRes.body) : []
  const jobsBody = jobsRes.ok && jobsRes.body && typeof jobsRes.body === 'object' ? jobsRes.body : {}
  const rawJobs = Array.isArray(jobsBody.jobs) ? jobsBody.jobs : []
  const items = rawJobs.map(job => ({
    id: job?.id ?? null,
    kind: job?.kind ?? '',
    status: job?.status ?? '',
    baseId: job?.baseId ?? null,
    attempts: job?.attempts ?? 0,
    maxAttempts: job?.maxAttempts ?? null,
    createdAt: job?.createdAt ?? null,
    availableAt: job?.availableAt ?? null,
    progress: job?.progress ?? null,
    resultSummary: compactJsonSummary(job?.result, 240),
    errorSummary: (job?.lastError ?? job?.error ?? job?.last_error_message) != null
      ? compactJsonSummary(job?.lastError ?? job?.error ?? job?.last_error_message, 200)
      : null,
  }))

  return {
    status: statusBody,
    ...(statusError ? { error: statusError } : {}),
    projects,
    jobs: {
      counts: jobsBody.counts && typeof jobsBody.counts === 'object' ? jobsBody.counts : {},
      items,
    },
    serviceUrl: resolveServiceUrl(cfg),
  }
}

export async function syncAgentkb(ctx, cfg, req, { signal } = {}) {
  const kbName = nonEmptyStr(req.kbName) ? req.kbName.trim() : ''
  if (!kbName) throw domainError('bad_request', 'kbName is required')
  const body = await callService(ctx, cfg, {
    method: 'POST',
    path: `/kb/v1/bases/${enc(kbName)}/sync`,
    body: { force: Boolean(req.force) },
    timeoutMs: 60000,
    signal,
  })
  return body ?? {}
}

export async function wakeAgentkb(ctx, cfg, req, { signal } = {}) {
  const maxLines = clampInt(req.maxLines, 20, 1, 200)
  const maxBytes = clampInt(req.maxBytes, 12000, 512, 65536)
  const verbatimLines = clampInt(req.verbatimLines, 6, 0, 200)
  const project = nonEmptyStr(req.project) ? req.project.trim() : undefined
  const cwd = nonEmptyStr(req.cwd) ? req.cwd.trim() : undefined
  const queryStr = qs({
    ...(project ? { project } : {}),
    ...(cwd ? { cwd } : {}),
    maxLines,
    maxBytes,
    verbatimLines,
  })
  const body = await callService(ctx, cfg, {
    method: 'GET',
    path: `/kb/v1/memory/wake?${queryStr}`,
    memory: true,
    signal,
  })
  const entries = Array.isArray(body?.entries) ? body.entries : []
  return {
    base: body?.base || 'sessions',
    project: body?.project?.slug || (typeof body?.project === 'string' ? body.project : null) || project || null,
    totalTurns: body?.totalTurns ?? 0,
    returned: body?.returned ?? entries.length,
    note: typeof body?.note === 'string' ? body.note : '',
    entries: entries.map(e => ({
      ref: e?.ref || '',
      handle: e?.handle || null,
      title: e?.title
        || (typeof e?.excerpt === 'string' && e.excerpt ? e.excerpt.slice(0, 120) : '')
        || (typeof e?.summary === 'string' ? e.summary.slice(0, 120) : ''),
      summary: typeof e?.summary === 'string' ? e.summary : '',
      excerpt: typeof e?.excerpt === 'string' ? e.excerpt : '',
      tier: typeof e?.tier === 'string' && e.tier ? e.tier : 'verbatim',
    })),
  }
}
