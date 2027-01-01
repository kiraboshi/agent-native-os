/**
 * Pure text, reference, and heading-anchor helpers shared by the Host half and
 * the browser bundle. No Node or browser globals are required.
 */

/** Exact JS port of agentkb's Markdown.anchor_of_text (ocaml/agentkb/lib/markdown.ml). */
export function anchorOfText(text) {
  let s = ''
  for (const ch of String(text ?? '')) {
    const code = ch.codePointAt(0)
    if (ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch >= '0' && ch <= '9' || ch === '_') {
      s += ch.toLowerCase()
    } else if (ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r') {
      s += ' '
    } else if (ch === '-' || ch === '-') {
      s += '-'
    }
    void code
  }
  let out = ''
  let prevDash = true
  for (const ch of s) {
    if (ch === ' ' || ch === '-') {
      if (!prevDash) {
        out += '-'
        prevDash = true
      }
    } else {
      out += ch
      prevDash = false
    }
  }
  while (out.endsWith('-')) out = out.slice(0, -1)
  return out
}

/** Strip inline markdown markup to approximate cmarkit inline_text for heading text. */
export function plainInlineText(md) {
  let s = String(md ?? '')
  // Images ![alt](url) -> alt, links [label](url) -> label, reference links [label][id] -> label
  s = s.replace(/!\[([^\]]*)\]\([^)]*\)/g, '$1')
  s = s.replace(/\[([^\]]+)\]\([^)]*\)/g, '$1')
  s = s.replace(/\[([^\]]+)\]\[[^\]]*\]/g, '$1')
  // Inline code `code`
  s = s.replace(/`+([^`]+)`+/g, '$1')
  // HTML tags removed
  s = s.replace(/<[^>\n]+>/g, '')
  // Emphasis / strikethrough markers (preserve intra-word underscores like pg_textsearch)
  s = s.replace(/\*\*|\*|~~/g, '').replace(/(?<![\p{L}\p{N}])__|__(?![\p{L}\p{N}])|(?<![\p{L}\p{N}])_|_(?![\p{L}\p{N}])/gu, '')
  return s.trim()
}

/**
 * Extract Markdown headings (ATX and setext, skipping fenced code blocks) with
 * agentkb-compatible duplicate-suffixed anchors. `line` is 1-based.
 */
export function extractHeadings(markdown) {
  const lines = String(markdown ?? '').split(/\r?\n/)
  const result = []
  const seen = new Map()
  let fence = null // { marker, len }
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i]
    const fenceMatch = line.match(/^ {0,3}(`{3,}|~{3,})(.*)$/)
    if (fenceMatch) {
      const markerChar = fenceMatch[1][0]
      const len = fenceMatch[1].length
      if (!fence) {
        fence = { marker: markerChar, len }
        continue
      }
      if (fence.marker === markerChar && len >= fence.len && fenceMatch[2].trim() === '') {
        fence = null
      }
      continue
    }
    if (fence) continue

    let level = 0
    let text = ''
    const atx = line.match(/^ {0,3}(#{1,6})(?:[ \t]+(.*)|$)/)
    if (atx) {
      level = atx[1].length
      text = (atx[2] ?? '').replace(/[ \t]+#+[ \t]*$/, '').trim()
    } else if (i + 1 < lines.length && line.trim() !== '' && /^ {0,3}(=+|-+)[ \t]*$/.test(lines[i + 1])) {
      level = lines[i + 1].trim()[0] === '=' ? 1 : 2
      text = line.trim()
      i++
    } else {
      continue
    }
    const plain = plainInlineText(text)
    const baseRaw = anchorOfText(plain)
    const base = baseRaw === '' ? 'section' : baseRaw
    const count = seen.get(base) ?? 0
    seen.set(base, count + 1)
    const anchor = count === 0 ? base : `${base}-${count}`
    result.push({ level, text: plain, anchor, line: i + 1 })
  }
  return result
}

/** Minimal safe YAML front-matter reader for display (string and string[] values only). */
export function splitFrontMatter(markdown) {
  const src = String(markdown ?? '')
  const empty = { frontmatter: {}, body: src, hasFrontmatter: false }
  if (!src.startsWith('---')) return empty
  const lines = src.split(/\r?\n/)
  if (lines[0].trim() !== '---') return empty
  let end = -1
  for (let i = 1; i < lines.length; i++) {
    if (lines[i].trim() === '---' || lines[i].trim() === '...') { end = i; break }
  }
  if (end < 0) return empty
  const data = {}
  let currentKey = null
  for (const raw of lines.slice(1, end)) {
    if (!raw.trim() || raw.trim().startsWith('#')) continue
    const listItem = raw.match(/^\s+-\s+(.*)$/)
    if (listItem && currentKey) {
      if (!Array.isArray(data[currentKey])) data[currentKey] = data[currentKey] ? [String(data[currentKey])] : []
      data[currentKey].push(unquoteScalar(listItem[1].trim()))
      continue
    }
    const kv = raw.match(/^([A-Za-z0-9_.-]+)\s*:\s*(.*)$/)
    if (!kv) continue
    currentKey = kv[1]
    const val = kv[2].trim()
    if (val === '') {
      data[currentKey] = ''
    } else if (val.startsWith('[') && val.endsWith(']')) {
      const inner = val.slice(1, -1).trim()
      data[currentKey] = inner === '' ? [] : inner.split(',').map(part => unquoteScalar(part.trim())).filter(Boolean)
    } else {
      data[currentKey] = unquoteScalar(val)
    }
  }
  return { frontmatter: data, body: lines.slice(end + 1).join('\n').replace(/^\r?\n/, ''), hasFrontmatter: true }
}

function unquoteScalar(s) {
  const t = String(s).trim()
  if (t.length >= 2 && ((t[0] === '"' && t.endsWith('"')) || (t[0] === "'" && t.endsWith("'")))) {
    return t.slice(1, -1)
  }
  return t
}

/** Extract [[wikilinks]] outside fenced and inline code. */
export function extractWikiLinks(markdown) {
  const src = String(markdown ?? '')
  const withoutFences = src.replace(/^ {0,3}(`{3,}|~{3,})[\s\S]*?^ {0,3}\1[ \t]*$/gm, m => m.replace(/[^\n]/g, ' '))
  const out = []
  const re = /(^|[^!])\[([^\[\]|]+)(?:\|([^\[\]]*))?\]\]/g
  // Match [[...]] directly, ignoring inline code spans by checking backtick parity on the line
  const wikilinkRe = /\[\[([^\[\]|]+)(?:\|([^\[\]]*))?\]\]/g
  let m
  while ((m = wikilinkRe.exec(withoutFences)) !== null) {
    const lineStart = withoutFences.lastIndexOf('\n', m.index) + 1
    const before = withoutFences.slice(lineStart, m.index)
    const backticks = (before.match(/`/g) || []).length
    if (backticks % 2 === 1) continue
    const target = m[1].trim()
    if (!target) continue
    const label = (m[2] ?? '').trim() || target
    out.push({ raw: m[0], target, label })
  }
  void re
  return out
}

/** Query terms for client-side highlighting (unicode word-ish tokens, max 12). */
export function extractQueryTerms(query) {
  const tokens = String(query ?? '').toLowerCase().match(/[\p{L}\p{N}_][\p{L}\p{N}_-]*/gu) || []
  const out = []
  for (const t of tokens) {
    if (t.length === 0 || out.includes(t)) continue
    out.push(t)
    if (out.length >= 12) break
  }
  return out
}

/**
 * Classify an href found in a page body relative to its page path.
 * Returns { kind: 'anchor'|'external'|'ref'|'page', anchor?, url?, ref?, path?, href }.
 */
export function classifyHref(basePath, href) {
  const raw = String(href ?? '').trim()
  if (!raw) return { kind: 'external', href: raw, url: '' }
  if (raw.startsWith('#')) return { kind: 'anchor', href: raw, anchor: decodeSafe(raw.slice(1)) }
  if (/^(https?:|mailto:|tel:)/i.test(raw)) return { kind: 'external', href: raw, url: raw }
  if (/^(agentos|decodex):\/\//.test(raw) || raw.startsWith('kb://') || raw.startsWith('thread:')) {
    return { kind: 'ref', href: raw, ref: raw }
  }
  // Short handle like "<kb>:<path>" (but not Windows drive letters or URLs)
  if (/^[A-Za-z0-9][A-Za-z0-9_-]*:[^\s]+$/.test(raw) && !raw.startsWith('data:')) {
    return { kind: 'ref', href: raw, ref: raw }
  }
  const hashIdx = raw.indexOf('#')
  const beforeHash = hashIdx >= 0 ? raw.slice(0, hashIdx) : raw
  const anchor = hashIdx >= 0 ? decodeSafe(raw.slice(hashIdx + 1)) : undefined
  if (beforeHash === '') return { kind: 'anchor', href: raw, anchor: anchor || '' }
  if (beforeHash.startsWith('/')) {
    // Root-relative page path inside the base (strip leading slash)
    const p = normalizePosix(beforeHash.replace(/^\/+/, ''))
    return { kind: 'page', href: raw, path: p, anchor }
  }
  const baseDir = posixDirname(String(basePath || ''))
  const joined = posixJoin(baseDir, decodeSafe(beforeHash))
  return { kind: 'page', href: raw, path: normalizePosix(joined), anchor }
}

function decodeSafe(s) {
  try { return decodeURIComponent(s) } catch { return s }
}

export function normalizePosix(p) {
  const parts = []
  for (const seg of String(p).split('/')) {
    if (seg === '' || seg === '.') continue
    if (seg === '..') { parts.pop(); continue }
    parts.push(seg)
  }
  return parts.join('/')
}

export function posixDirname(p) {
  const i = String(p).lastIndexOf('/')
  return i < 0 ? '' : String(p).slice(0, i)
}

export function posixJoin(a, b) {
  if (!a) return b
  return `${a}/${b}`
}

export function isMemoryRef(ref) {
  const r = String(ref ?? '').trim()
  if (r.startsWith('thread:')) return true
  if (/^(agentos|decodex):\/\/memory\//.test(r)) return true
  const short = r.match(/^([A-Za-z0-9][A-Za-z0-9_-]*):/)
  if (short && (short[1] === 'sessions' || short[1].endsWith('-sessions'))) return true
  return false
}

/** Parse `thread:<id>` or `thread:<id>#turn-<n>` (n as string or null). */
export function parseThreadHandle(ref) {
  const m = String(ref ?? '').trim().match(/^thread:([^\s#]+)(?:#turn-(\d+))?$/)
  return m ? { threadId: m[1], turn: m[2] ?? null } : null
}

export function isMemoryBaseName(name) {
  const s = String(name ?? '')
  return s === 'sessions' || s.endsWith('-sessions')
}

/** Encode a knowledge base name for URL paths. */
export function encodeBase(name) {
  return encodeURIComponent(String(name))
}

/** Build agentos://knowledge/<kb>/pages/<path> URI from base + page path. */
export function buildPageUri(kbName, pagePath, anchor) {
  const segs = String(pagePath).split('/').map(encodeURIComponent).join('/')
  const base = `agentos://knowledge/${encodeURIComponent(kbName)}/pages/${segs}`
  return anchor ? `${base}#${encodeURIComponent(anchor)}` : base
}
