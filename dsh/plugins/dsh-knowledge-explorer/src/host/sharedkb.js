/**
 * Read-only access to the shared host notes library (`~/.agents/knowledge`,
 * SQLite `index.sqlite` + markdown files on disk).
 *
 * Security invariants:
 * - Database is always opened `{ readOnly: true }` and closed in `finally`.
 * - Every SQL value is bound with `?`; table/column names are fixed constants.
 * - Filesystem reads ONLY ever use `row.path` from a `docs` row in the database,
 *   never a client-supplied path.
 */
import fs from 'node:fs'
import path from 'node:path'
import {
  extractHeadings,
  extractWikiLinks,
  normalizePosix,
  posixDirname,
  posixJoin,
  splitFrontMatter,
} from '../shared/text.js'
import { defaultSharedKbDir, domainError } from './service.js'

const MAX_FILE_READ_BYTES = 2 * 1024 * 1024
const MAX_RETURN_CHARS_BYTES = 512 * 1024

export function sharedDirOf(cfg = {}) {
  return typeof cfg.sharedKbDir === 'string' && cfg.sharedKbDir.trim() !== ''
    ? cfg.sharedKbDir
    : defaultSharedKbDir()
}

/** Split comma-separated tags/aliases, tolerating `[a, b]` and quotes. */
export function splitTags(value) {
  if (value === null || value === undefined) return []
  const raw = Array.isArray(value) ? value.join(',') : String(value)
  const stripped = raw.trim().replace(/^\[/, '').replace(/\]$/, '')
  if (!stripped.trim()) return []
  const out = []
  for (const part of stripped.split(',')) {
    let t = part.trim()
    if (t.length >= 2 && ((t.startsWith('"') && t.endsWith('"')) || (t.startsWith("'") && t.endsWith("'")))) {
      t = t.slice(1, -1).trim()
    }
    if (t && !out.includes(t)) out.push(t)
  }
  return out
}

function ftsTokens(query) {
  const raw = String(query ?? '').match(/[\p{L}\p{N}_-]+/gu) || []
  const out = []
  for (const t of raw) {
    if (!/[\p{L}\p{N}_]/u.test(t)) continue
    const safe = t.replace(/"/g, '""')
    if (safe !== '' && !out.includes(safe)) out.push(safe)
    if (out.length >= 24) break
  }
  return out
}

/** Build a safe FTS5 AND query (all terms quoted, max 24 tokens). */
export function toFtsQuery(query) {
  return ftsTokens(query).map(t => `"${t}"`).join(' AND ')
}

/** Build `[andQuery, orQuery]` for recall fallback. */
export function buildFtsQueries(query) {
  const toks = ftsTokens(query).map(t => `"${t}"`)
  return [toks.join(' AND '), toks.join(' OR ')]
}

let cachedSqlite = null
async function loadSqlite() {
  if (cachedSqlite) return cachedSqlite
  try {
    cachedSqlite = await import('node:sqlite')
    return cachedSqlite
  } catch (err) {
    throw domainError('kb_sqlite_unavailable', `node:sqlite is unavailable: ${err?.message || err}`)
  }
}

export async function openSharedDb(dir) {
  const { DatabaseSync } = await loadSqlite()
  const dbPath = path.join(dir, 'index.sqlite')
  if (!fs.existsSync(dbPath)) {
    throw domainError('kb_unavailable', `shared knowledge index not found at ${dbPath}`)
  }
  try {
    return new DatabaseSync(dbPath, { readOnly: true })
  } catch (err) {
    throw domainError('kb_unavailable', `cannot open shared knowledge index: ${err?.message || err}`)
  }
}

function closeQuietly(db) {
  try { db?.close() } catch { /* already closed */ }
}

function loadDocsRows(db) {
  return db.prepare('SELECT id, path, title, kind, tags, aliases, source, mtime, sha256 FROM docs').all()
    .map(r => ({
      id: String(r.id),
      path: String(r.path),
      title: typeof r.title === 'string' ? r.title : String(r.title ?? ''),
      kind: typeof r.kind === 'string' ? r.kind : 'note',
      tags: r.tags == null ? '' : String(r.tags),
      aliases: r.aliases == null ? '' : String(r.aliases),
      source: r.source == null ? null : String(r.source),
      mtime: typeof r.mtime === 'number' ? r.mtime : null,
      sha256: r.sha256 == null ? null : String(r.sha256),
    }))
}

function stripMd(s) {
  return String(s).replace(/\.md$/i, '')
}

function stripLeadingDotSlash(s) {
  let t = String(s)
  while (t.startsWith('./')) t = t.slice(2)
  return t
}

function decodeSafe(s) {
  try { return decodeURIComponent(s) } catch { return s }
}

function stripAnchor(s) {
  const str = String(s ?? '').trim().replace(/^kb:\/\//, '')
  const idx = str.indexOf('#')
  if (idx < 0) return { pagePart: str, anchor: null }
  const a = str.slice(idx + 1)
  return { pagePart: str.slice(0, idx), anchor: a ? decodeSafe(a) : null }
}

function baseNameNoExt(p) {
  const norm = String(p).replace(/\/+$/, '')
  const i = norm.lastIndexOf('/')
  return i < 0 ? norm : norm.slice(i + 1)
}

/**
 * Score and resolve a doc reference against in-memory `docs` metadata.
 * Returns `{ row }`, `{ candidates }` (tied), or `null` (no match).
 */
export function resolveDocInRows(docs, spec = {}) {
  const obj = typeof spec === 'string' ? { id: spec } : (spec || {})
  const fromId = typeof obj.fromId === 'string' && obj.fromId.trim() !== '' ? obj.fromId.trim() : null
  const rawId = [obj.id, obj.ref, obj.path].find(v => typeof v === 'string' && v.trim() !== '')
  if (!rawId) return null
  const decodedRaw = decodeSafe(String(rawId).trim().replace(/^kb:\/\//, ''))
  const { pagePart, anchor } = stripAnchor(decodedRaw)
  void anchor

  const candidates = new Set()
  const addCand = (s) => {
    const c = stripLeadingDotSlash(stripMd(String(s).trim())).replace(/^\/+/, '')
    if (c) candidates.add(c)
    const norm = normalizePosix(stripMd(String(s).trim())).replace(/^\/+/, '')
    if (norm) candidates.add(norm)
  }
  addCand(pagePart)

  const relTargets = []
  const looksRelative = pagePart.startsWith('./') || pagePart.startsWith('../')
    || (!pagePart.startsWith('/') && /\.md$/i.test(pagePart))
  if (fromId) {
    const fromClean = stripMd(String(fromId).replace(/^kb:\/\//, '').trim())
    const fromDir = posixDirname(fromClean)
    if (looksRelative || fromDir !== '') {
      const joined = normalizePosix(stripMd(posixJoin(fromDir, pagePart)))
      const joinedNoSlash = joined.replace(/^\/+/, '')
      if (joinedNoSlash) {
        candidates.add(joinedNoSlash)
        if (looksRelative) relTargets.push(joinedNoSlash)
      }
    }
  }
  if (looksRelative && !pagePart.startsWith('.')) {
    // Bare relative filename like `other.md` with no fromId also tries root-level `other`
    const bare = normalizePosix(stripMd(pagePart)).replace(/^\/+/, '')
    if (bare) candidates.add(bare)
  }

  const aliasTargets = [...candidates, stripMd(pagePart).trim(), decodedRaw.replace(/^kb:\/\//, '').trim()].filter(Boolean)
  const hasTraversal = pagePart.split('/').includes('..')
  const candArr = [...candidates]
  const lowerCandArr = candArr.map(c => c.toLowerCase())

  const scored = []
  for (const row of docs) {
    let score = 0
    let exactId = false
    const rowIdLower = row.id.toLowerCase()
    const rowPathNoExt = stripMd(row.path)
    const rowPathNoExtLower = rowPathNoExt.toLowerCase()
    const aliases = splitTags(row.aliases).map(a => a.toLowerCase())
    const baseName = baseNameNoExt(row.id)

    if (candArr.some(c => row.id === c) || row.path === pagePart) {
      score = 100
      exactId = true
    } else {
      if (rowIdLower && lowerCandArr.some(c => rowIdLower === c)) {
        score = Math.max(score, 92)
        exactId = true
      }
      // Path suffix match on resolved path-like candidates (`pathNoExt.endsWith('/' + cand)`)
      for (const c of relTargets) {
        if (rowPathNoExt.endsWith('/' + c) || rowPathNoExtLower.endsWith('/' + c.toLowerCase())) {
          score = Math.max(score, 95)
        }
      }
      // Exact alias match
      if (aliasTargets.some(a => aliases.includes(a.toLowerCase()))) {
        score = Math.max(score, 85)
      }
      // `id` suffix match
      for (const c of candArr) {
        if (c && row.id.endsWith('/' + c)) score = Math.max(score, 60)
      }
      // Basename match (skipped for `..` traversal strings)
      if (!hasTraversal) {
        for (const c of candArr) {
          if (baseNameNoExt(c) && baseName === baseNameNoExt(c)) score = Math.max(score, 40)
        }
      }
    }

    if (score > 0) scored.push({ row, score, exactId })
  }

  if (scored.length === 0) return null
  scored.sort((a, b) => (b.score - a.score) || (a.row.id < b.row.id ? -1 : a.row.id > b.row.id ? 1 : 0))
  const topScore = scored[0].score
  const top = scored.filter(x => x.score === topScore)
  const exactMatches = scored.filter(x => x.exactId)

  if (exactMatches.length === 1) return { row: exactMatches[0].row }
  if (top.length > 1) {
    return {
      candidates: top.slice(0, 10).map(x => ({ id: x.row.id, title: x.row.title, kind: x.row.kind })),
    }
  }
  return { row: top[0].row }
}

function matchHasTag(rowTags, tagFilter) {
  if (!tagFilter) return true
  const want = String(tagFilter).trim().toLowerCase()
  if (!want) return true
  return rowTags.some(t => t.toLowerCase() === want)
}

function buildKeywordSnippet(bodyText, query) {
  const text = String(bodyText ?? '')
  const q = String(query ?? '').trim()
  if (!q) return text.slice(0, 160) + (text.length > 160 ? '…' : '')
  const idx = text.toLowerCase().indexOf(q.toLowerCase())
  if (idx < 0) return text.slice(0, 160) + (text.length > 160 ? '…' : '')
  const start = Math.max(0, idx - 50)
  const end = Math.min(text.length, idx + q.length + 110)
  const prefix = start > 0 ? '…' : ''
  const suffix = end < text.length ? '…' : ''
  return `${prefix}${text.slice(start, idx)}\u0001${text.slice(idx, idx + q.length)}\u0002${text.slice(idx + q.length, end)}${suffix}`
}

function mapKbHit(row, snippet, score) {
  return {
    source: 'kb',
    kind: 'kb',
    ref: 'kb://' + row.id,
    kbId: row.id,
    title: row.title || row.id,
    ...(typeof score === 'number' ? { score } : {}),
    snippet: snippet || '',
    tags: splitTags(row.tags),
  }
}

/** Shared library search group (`kind: 'kb'`); errors surface on `group.error`. */
export async function searchKb(cfg = {}, req = {}) {
  const dir = sharedDirOf(cfg)
  const label = 'Shared host notes (kb)'
  const query = typeof req.query === 'string' ? req.query.trim() : ''
  const limit = clampInt(req.limit, 20, 1, 100)
  const mode = req.mode === 'keyword' ? 'keyword' : 'bm25'
  const kindFilter = req.kind === 'note' || req.kind === 'source' ? req.kind : null
  const tagFilter = typeof req.tag === 'string' && req.tag.trim() !== '' ? req.tag.trim() : null
  const fetchLimit = Math.min(Math.max(limit * 4, limit), 2000)

  const emptyGroup = () => ({ key: 'kb', label, kind: 'kb', total: 0, items: [] })
  if (!query) return emptyGroup()

  let db
  try {
    db = await openSharedDb(dir)
    let rows = []

    if (mode === 'keyword') {
      const kindSql = kindFilter ? ' AND d.kind = ?' : ''
      const params = kindFilter
        ? [query, query, kindFilter, fetchLimit]
        : [query, query, fetchLimit]
      const sql = `SELECT d.id, d.title, d.kind, d.tags, d.mtime, docs_fts.body AS body
        FROM docs_fts JOIN docs d ON d.id = docs_fts.id
        WHERE (instr(lower(docs_fts.body), lower(?)) > 0 OR instr(lower(d.title), lower(?)) > 0)${kindSql}
        ORDER BY d.mtime DESC LIMIT ?`
      rows = db.prepare(sql).all(...params)
        .filter(r => matchHasTag(splitTags(r.tags), tagFilter))
        .slice(0, limit)
      const items = rows.map(r => mapKbHit(r, buildKeywordSnippet(r.body, query), undefined))
      return { key: 'kb', label, kind: 'kb', total: items.length, items }
    }

    const [andQuery, orQuery] = buildFtsQueries(query)
    if (!andQuery) return emptyGroup()
    const kindSql = kindFilter ? ' AND d.kind = ?' : ''

    const runFts = (ftsQuery) => {
      const params = kindFilter ? [ftsQuery, kindFilter, fetchLimit] : [ftsQuery, fetchLimit]
      const sql = `SELECT d.id, d.title, d.kind, d.tags, d.mtime, bm25(docs_fts) AS score,
          snippet(docs_fts, 3, char(1), char(2), '…', 24) AS snippet
        FROM docs_fts JOIN docs d ON d.id = docs_fts.id
        WHERE (docs_fts MATCH ?)${kindSql}
        ORDER BY score ASC LIMIT ?`
      return db.prepare(sql).all(...params)
        .filter(r => matchHasTag(splitTags(r.tags), tagFilter))
        .slice(0, limit)
    }

    rows = runFts(andQuery)
    if (rows.length === 0 && orQuery && orQuery !== andQuery) rows = runFts(orQuery)
    const items = rows.map(r => mapKbHit(r, r.snippet || '', typeof r.score === 'number' ? r.score : undefined))
    return { key: 'kb', label, kind: 'kb', total: items.length, items }
  } catch (err) {
    return {
      ...emptyGroup(),
      error: { code: err?.code || 'kb_search_failed', message: err?.message || String(err) },
    }
  } finally {
    closeQuietly(db)
  }
}

function truncateUtf8Bytes(str, maxBytes) {
  const buf = Buffer.from(str, 'utf8')
  if (buf.length <= maxBytes) return { text: str, truncated: false, bytes: buf.length }
  // Binary search largest character boundary prefix within maxBytes
  let lo = 0
  let hi = str.length
  while (lo < hi) {
    const mid = Math.ceil((lo + hi) / 2)
    const code = str.charCodeAt(mid - 1)
    const cutEnd = code >= 0xd800 && code <= 0xdbff ? mid - 1 : mid
    if (Buffer.byteLength(str.slice(0, cutEnd), 'utf8') <= maxBytes) lo = mid
    else hi = mid - 1
  }
  let end = lo
  if (end > 0) {
    const code = str.charCodeAt(end - 1)
    if (code >= 0xd800 && code <= 0xdbff) end--
  }
  const text = str.slice(0, end).replace(/\uFFFD$/, '')
  return { text, truncated: true, bytes: Buffer.byteLength(str, 'utf8') }
}

async function readFileBounded(filePath, maxReadBytes) {
  const handle = await fs.promises.open(filePath, 'r')
  try {
    const stat = await handle.stat()
    const toRead = Math.min(stat.size, maxReadBytes)
    const buf = Buffer.alloc(Math.max(0, toRead))
    let read = 0
    while (read < toRead) {
      const { bytesRead } = await handle.read(buf, read, toRead - read, read)
      if (!bytesRead) break
      read += bytesRead
    }
    return { buffer: buf.subarray(0, read), byteLength: stat.size, readCapHit: stat.size > read }
  } finally {
    await handle.close()
  }
}

/** Read a kb note/source document by id / kb://ref / relative path + fromId. */
export async function readKb(cfg = {}, req = {}) {
  const dir = sharedDirOf(cfg)
  let db
  try {
    db = await openSharedDb(dir)
  } catch (err) {
    throw domainError(err?.code || 'kb_unavailable', err?.message || 'shared knowledge database unavailable')
  }

  try {
    const docs = loadDocsRows(db)
    const resolved = resolveDocInRows(docs, req)
    const inputLabel = String(req.id || req.ref || req.path || '')
      .replace(/[\u0000-\u001f]/g, '')
      .slice(0, 160)
    if (!resolved) {
      throw domainError('not_found', `knowledge note not found: ${inputLabel || '(empty id)'}`, 404)
    }
    if (resolved.candidates) {
      return {
        kind: 'candidates',
        source: 'kb',
        query: req.id || req.ref || req.path || '',
        candidates: resolved.candidates,
      }
    }

    const row = resolved.row
    const { buffer, byteLength, readCapHit } = await readFileBounded(row.path, MAX_FILE_READ_BYTES)
    let rawFull = buffer.toString('utf8')
    if (readCapHit && rawFull.endsWith('\uFFFD')) rawFull = rawFull.slice(0, -1)

    const fm = splitFrontMatter(rawFull)
    const frontmatter = fm.frontmatter || {}
    const rawBody = fm.body || ''

    const contentCap = truncateUtf8Bytes(rawBody, MAX_RETURN_CHARS_BYTES)
    const rawCap = truncateUtf8Bytes(rawFull, MAX_RETURN_CHARS_BYTES)
    const bodyText = contentCap.text
    const rawTextCapped = rawCap.text
    const truncated = readCapHit || contentCap.truncated || rawCap.truncated

    let tags = splitTags(row.tags)
    if (tags.length === 0) {
      if (Array.isArray(frontmatter.tags)) tags = splitTags(frontmatter.tags)
      else if (typeof frontmatter.tags === 'string') tags = splitTags(frontmatter.tags)
    }
    const aliases = splitTags(row.aliases)

    const byId = new Map(docs.map(d => [d.id, d]))
    const resolveTargetId = (targetStr) => {
      if (!targetStr) return null
      if (byId.has(targetStr)) return targetStr
      const r = resolveDocInRows(docs, { id: targetStr, fromId: row.id })
      return r && r.row ? r.row.id : null
    }

    const wikilinks = extractWikiLinks(bodyText).map(w => {
      const hashIdx = w.target.indexOf('#')
      const pagePart = hashIdx >= 0 ? w.target.slice(0, hashIdx).trim() : w.target.trim()
      const anchorRaw = hashIdx >= 0 ? w.target.slice(hashIdx + 1).trim() : ''
      const anchor = anchorRaw ? decodeSafe(anchorRaw) : null
      const resolvedId = pagePart === '' ? row.id : resolveTargetId(pagePart)
      return {
        raw: w.raw,
        target: w.target,
        label: w.label,
        resolvedId: resolvedId || null,
        exists: Boolean(resolvedId),
        anchor,
      }
    })

    const outgoingRows = db.prepare('SELECT src, dst, label, kind FROM links WHERE src = ? ORDER BY dst ASC').all(row.id)
    const incomingRows = db.prepare('SELECT src, dst, label, kind FROM links WHERE dst = ? ORDER BY src ASC').all(row.id)

    const links = outgoingRows.map(l => {
      const dst = String(l.dst)
      const targetRow = byId.get(dst) || resolveDocInRows(docs, { id: dst })?.row || null
      return {
        dst,
        label: l.label == null ? '' : String(l.label),
        kind: l.kind ? String(l.kind) : 'markdown',
        resolvedId: targetRow ? targetRow.id : null,
        title: targetRow ? (targetRow.title || targetRow.id) : (l.label ? String(l.label) : dst),
        exists: Boolean(targetRow),
      }
    })

    const backlinks = incomingRows.map(l => {
      const src = String(l.src)
      const sourceRow = byId.get(src) || null
      return {
        src,
        title: sourceRow ? (sourceRow.title || sourceRow.id) : src,
        kind: l.kind ? String(l.kind) : 'markdown',
        exists: Boolean(sourceRow),
      }
    })

    const clusterRows = db.prepare('SELECT method, cluster_id, label FROM clusters WHERE doc_id = ? ORDER BY method ASC, cluster_id ASC').all(row.id)
    const clusters = clusterRows.map(c => ({
      method: String(c.method),
      clusterId: String(c.cluster_id),
      label: c.label ? String(c.label) : String(c.cluster_id),
    }))

    const anchor = typeof req.anchor === 'string' && req.anchor.trim() !== ''
      ? req.anchor.trim()
      : stripAnchor(String(req.id || req.ref || req.path || '')).anchor

    return {
      kind: 'kb',
      source: 'kb',
      id: row.id,
      ref: 'kb://' + row.id,
      title: row.title || frontmatter.title || row.id,
      kindLabel: row.kind,
      tags,
      aliases,
      mtime: row.mtime,
      sha256: row.sha256,
      sourcePath: row.source || row.path,
      frontmatter,
      content: bodyText,
      fullContent: bodyText,
      sectionContent: null,
      rawContent: rawTextCapped,
      truncated,
      byteLength: byteLength ?? Buffer.byteLength(rawFull, 'utf8'),
      headings: extractHeadings(bodyText),
      wikilinks,
      links,
      backlinks,
      clusters,
      anchor: anchor || null,
      requestedAnchor: anchor || null,
    }
  } finally {
    closeQuietly(db)
  }
}

/** Summary block used in `overview.sharedKb` (never throws). */
export async function sharedKbSummary(cfg = {}) {
  const dir = sharedDirOf(cfg)
  const base = {
    available: false,
    dir,
    docCount: 0,
    noteCount: 0,
    tagCount: 0,
    clusterCount: 0,
    indexedAt: null,
  }
  let db
  try {
    db = await openSharedDb(dir)
    const docCount = Number(db.prepare('SELECT COUNT(*) AS n FROM docs').get()?.n ?? 0)
    const noteCount = Number(db.prepare("SELECT COUNT(*) AS n FROM docs WHERE kind = 'note'").get()?.n ?? 0)
    const tagSet = new Set()
    for (const r of db.prepare('SELECT tags FROM docs').all()) {
      for (const t of splitTags(r.tags)) tagSet.add(t)
    }
    const clusterSet = new Set()
    for (const r of db.prepare('SELECT method, cluster_id FROM clusters').all()) {
      clusterSet.add(`${r.method}\u0000${r.cluster_id}`)
    }
    const indexedAt = db.prepare("SELECT value FROM meta WHERE key = 'indexed_at'").get()?.value ?? null
    return {
      available: true,
      dir,
      docCount,
      noteCount,
      tagCount: tagSet.size,
      clusterCount: clusterSet.size,
      indexedAt: indexedAt == null ? null : String(indexedAt),
    }
  } catch (err) {
    return { ...base, error: err?.message || String(err) }
  } finally {
    closeQuietly(db)
  }
}

/** Catalog for the kb browser tab (`kbCatalog` op). Never throws. */
export async function kbCatalog(cfg = {}) {
  const dir = sharedDirOf(cfg)
  const fallback = { available: false, dir, indexedAt: null, tags: [], clusters: [], docs: [] }
  let db
  try {
    db = await openSharedDb(dir)
    const rawDocs = db.prepare('SELECT id, title, kind, tags, aliases, mtime FROM docs LIMIT 2000').all()
    const clusterRows = db.prepare('SELECT method, cluster_id, label, doc_id FROM clusters').all()

    const docClusters = new Map()
    for (const cr of clusterRows) {
      const docId = String(cr.doc_id)
      if (!docClusters.has(docId)) docClusters.set(docId, [])
      docClusters.get(docId).push(`${cr.method}:${cr.cluster_id}`)
    }

    const docs = rawDocs.map(r => ({
      id: String(r.id),
      title: r.title ? String(r.title) : String(r.id),
      kind: r.kind ? String(r.kind) : 'note',
      tags: splitTags(r.tags),
      aliases: splitTags(r.aliases),
      mtime: typeof r.mtime === 'number' ? r.mtime : null,
      clusterIds: docClusters.get(String(r.id)) || [],
    }))
    docs.sort((a, b) => {
      const ka = a.kind === 'note' ? 0 : 1
      const kb = b.kind === 'note' ? 0 : 1
      if (ka !== kb) return ka - kb
      const ta = a.title.toLowerCase()
      const tb = b.title.toLowerCase()
      return ta < tb ? -1 : ta > tb ? 1 : 0
    })

    // Compute tag counts across ALL docs (not just the 2000-doc display cap)
    const tagCounts = new Map()
    for (const r of db.prepare('SELECT tags FROM docs').all()) {
      for (const t of splitTags(r.tags)) tagCounts.set(t, (tagCounts.get(t) || 0) + 1)
    }
    const tags = [...tagCounts.entries()]
      .map(([tag, count]) => ({ tag, count }))
      .sort((a, b) => (b.count - a.count) || (a.tag < b.tag ? -1 : a.tag > b.tag ? 1 : 0))
      .slice(0, 150)

    const clusters = db.prepare(`SELECT method, cluster_id, label, COUNT(DISTINCT doc_id) AS count
      FROM clusters GROUP BY method, cluster_id ORDER BY count DESC, cluster_id ASC`).all()
      .map(c => ({
        key: `${c.method}:${c.cluster_id}`,
        method: String(c.method),
        clusterId: String(c.cluster_id),
        label: c.label ? String(c.label) : String(c.cluster_id),
        count: Number(c.count ?? 0),
      }))

    const indexedAt = db.prepare("SELECT value FROM meta WHERE key = 'indexed_at'").get()?.value ?? null
    return {
      available: true,
      dir,
      indexedAt: indexedAt == null ? null : String(indexedAt),
      tags,
      clusters,
      docs,
    }
  } catch (err) {
    return { ...fallback, error: err?.message || String(err) }
  } finally {
    closeQuietly(db)
  }
}

export function clampInt(value, fallback, min, max) {
  const n = typeof value === 'number' && Number.isFinite(value) ? Math.trunc(value) : fallback
  return Math.min(max, Math.max(min, n))
}
