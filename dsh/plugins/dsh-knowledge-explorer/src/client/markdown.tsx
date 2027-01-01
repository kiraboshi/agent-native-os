import React, { useMemo } from 'react'
import { fromMarkdown } from 'mdast-util-from-markdown'
import { gfmFromMarkdown } from 'mdast-util-gfm'
import { gfm } from 'micromark-extension-gfm'
import { toString as mdastToString } from 'mdast-util-to-string'
import type { KbWikilink, LinkItem, TFunc } from './types'
import { CopyButton } from './components'
import { anchorOfText, classifyHref, extractHeadings, extractQueryTerms } from './text-utils'
// @ts-ignore -- plain ESM JS module shared with tests
import { highlightSegments, safeHttpUrl } from './format.js'

export interface MarkdownViewProps {
  markdown: string
  anchors?: string[]
  links?: LinkItem[]
  wikilinks?: KbWikilink[]
  currentPath?: string
  currentBase?: string
  source?: 'agentkb' | 'kb'
  highlightQuery?: string
  onOpenHref: (href: string, matchedLink?: LinkItem) => void
  onOpenWikilink: (w: KbWikilink) => void
  onScrollToAnchor: (anchor: string) => void
  t: TFunc
}

interface MdNode {
  type: string
  value?: string
  depth?: number
  url?: string
  alt?: string | null
  lang?: string | null
  ordered?: boolean | null
  start?: number | null
  spread?: boolean
  checked?: boolean | null
  align?: Array<'left' | 'right' | 'center' | null>
  children?: MdNode[]
  position?: { start?: { line?: number } }
}

function collectHeadings(node: MdNode, out: MdNode[] = []): MdNode[] {
  if (node.type === 'heading') out.push(node)
  if (Array.isArray(node.children)) {
    for (const c of node.children) collectHeadings(c, out)
  }
  return out
}

function decodeFragment(raw: string): string {
  try {
    return decodeURIComponent(raw)
  } catch {
    return raw
  }
}

function isUnsafeHref(url: string): boolean {
  const s = String(url || '').trim().toLowerCase()
  return /^(javascript|data|vbscript|file):/.test(s)
}

export function MarkdownView(props: MarkdownViewProps) {
  const {
    markdown,
    anchors,
    links,
    wikilinks,
    currentPath = '',
    onOpenHref,
    onOpenWikilink,
    onScrollToAnchor,
    t,
  } = props

  const tree = useMemo<MdNode | null>(() => {
    try {
      return fromMarkdown(markdown || '', {
        extensions: [gfm()],
        mdastExtensions: [gfmFromMarkdown()],
      }) as unknown as MdNode
    } catch {
      return null
    }
  }, [markdown])

  const terms = useMemo(() => extractQueryTerms(props.highlightQuery || ''), [props.highlightQuery])

  const headingAnchorMap = useMemo(() => {
    const map = new Map<MdNode, string>()
    if (!tree) return map
    const nodes = collectHeadings(tree)
    const extracted = extractHeadings(markdown || '')
    nodes.forEach((node, i) => {
      const fromProps = anchors?.[i]
      const fromExtract = extracted[i]?.anchor
      const fallback = anchorOfText(mdastToString(node as never)) || 'section'
      map.set(node, fromProps || fromExtract || fallback)
    })
    return map
  }, [tree, anchors, markdown])

  const wikiMap = useMemo(() => {
    const map = new Map<string, KbWikilink>()
    for (const w of wikilinks || []) {
      if (w.raw && !map.has(w.raw)) map.set(w.raw, w)
      const fallbackRaw = `[[${w.target}|${w.label}]]`
      if (!map.has(fallbackRaw)) map.set(fallbackRaw, w)
      const simpleRaw = `[[${w.target}]]`
      if (!map.has(simpleRaw)) map.set(simpleRaw, w)
    }
    return map
  }, [wikilinks])

  if (!tree) {
    return (
      <pre className="kbx-raw"><code>{markdown}</code></pre>
    )
  }

  const renderHighlighted = (text: string, keyBase: string): React.ReactNode => {
    const segs = highlightSegments(text, terms) as Array<{ text: string; mark: boolean }>
    return segs.map((seg, i) =>
      seg.mark
        ? <mark key={`${keyBase}-m-${i}`}>{seg.text}</mark>
        : <React.Fragment key={`${keyBase}-t-${i}`}>{seg.text}</React.Fragment>)
  }

  const renderTextValue = (value: string, keyBase: string): React.ReactNode => {
    if (wikiMap.size === 0 || !value.includes('[[')) {
      return renderHighlighted(value, keyBase)
    }
    const re = /(\[\[[^\[\]|]+\|?[^\[\]]*\]\])/g
    const parts = value.split(re)
    return parts.map((part, i) => {
      if (i % 2 === 1) {
        const w = wikiMap.get(part)
        if (w) {
          return (
            <button
              type="button"
              key={`${keyBase}-w-${i}`}
              className="kbx-wikilink"
              data-exists={w.exists ? 'true' : 'false'}
              title={w.target}
              onClick={(e) => {
                e.preventDefault()
                e.stopPropagation()
                onOpenWikilink(w)
              }}
            >
              {renderHighlighted(w.label || w.target, `${keyBase}-wl-${i}`)}
            </button>
          )
        }
      }
      return <React.Fragment key={`${keyBase}-p-${i}`}>{renderHighlighted(part, `${keyBase}-ph-${i}`)}</React.Fragment>
    })
  }

  const renderInlineList = (children: MdNode[] | undefined, keyPrefix: string): React.ReactNode => {
    if (!Array.isArray(children)) return null
    return children.map((child, i) => renderNode(child, `${keyPrefix}-${i}`))
  }

  const findHypertextMatch = (href: string): LinkItem | undefined => {
    if (!links || links.length === 0) return undefined
    let decoded = href
    try { decoded = decodeURIComponent(href) } catch { /* keep raw */ }
    return links.find((l) => !l.isExternal && (l.target === href || l.target === decoded))
  }

  const handleInternalClick = (e: React.MouseEvent, href: string) => {
    e.preventDefault()
    e.stopPropagation()
    const matched = findHypertextMatch(href)
    onOpenHref(href, matched)
  }

  const renderLink = (node: MdNode, key: string): React.ReactNode => {
    const url = String(node.url || '')
    const children = renderInlineList(node.children, `${key}-c`)
    const trimmed = url.trim()
    const lower = trimmed.toLowerCase()

    if (isUnsafeHref(url) || /^(mailto|tel):/.test(lower)) {
      return <span key={key} className="kbx-link-plain">{children}</span>
    }
    if (trimmed.startsWith('#')) {
      const anchor = decodeFragment(trimmed.slice(1))
      return (
        <a
          key={key}
          href={url}
          className="kbx-md-link"
          onClick={(e) => {
            e.preventDefault()
            e.stopPropagation()
            onScrollToAnchor(anchor)
          }}
        >
          {children}
        </a>
      )
    }
    const httpUrl = lower.startsWith('//') ? safeHttpUrl('https:' + trimmed) : safeHttpUrl(trimmed)
    if (httpUrl && /^https?:/i.test(trimmed)) {
      return (
        <a key={key} href={httpUrl} target="_blank" rel="noopener noreferrer" className="kbx-md-link">
          {children}
          <span className="kbx-ext-icon" aria-hidden="true">↗</span>
        </a>
      )
    }
    if (lower.startsWith('//')) {
      return <span key={key} className="kbx-link-plain">{children}</span>
    }
    // Validate through classifyHref so unusual bare tokens degrade safely.
    const classified = classifyHref(currentPath, url)
    if (classified.kind === 'external') {
      return <span key={key} className="kbx-link-plain">{children}</span>
    }
    return (
      <a key={key} href={url} className="kbx-md-link" onClick={(e) => handleInternalClick(e, url)}>
        {children}
      </a>
    )
  }

  const renderTable = (node: MdNode, key: string): React.ReactNode => {
    const rows = Array.isArray(node.children) ? node.children : []
    const align = node.align || []
    const first = rows[0]
    const rest = rows.slice(1)
    const renderRow = (row: MdNode, rIdx: number, isHeader: boolean) => {
      const cells = Array.isArray(row.children) ? row.children : []
      return (
        <tr key={`${key}-r-${rIdx}`}>
          {cells.map((cell, cIdx) => {
            const a = align[cIdx]
            const style: React.CSSProperties | undefined = a ? { textAlign: a } : undefined
            const Tag = isHeader ? 'th' : 'td'
            return (
              <Tag key={`${key}-r-${rIdx}-c-${cIdx}`} style={style}>
                {renderInlineList(cell.children, `${key}-r-${rIdx}-c-${cIdx}`)}
              </Tag>
            )
          })}
        </tr>
      )
    }
    return (
      <div key={key} className="kbx-table-wrap">
        <table className="kbx-table">
          {first ? <thead>{renderRow(first, 0, true)}</thead> : null}
          {rest.length > 0 ? (
            <tbody>{rest.map((row, i) => renderRow(row, i + 1, false))}</tbody>
          ) : null}
        </table>
      </div>
    )
  }

  const renderListItem = (node: MdNode, key: string): React.ReactNode => {
    const kids = Array.isArray(node.children) ? node.children : []
    if (typeof node.checked === 'boolean') {
      return (
        <li key={key} className="kbx-li kbx-task-li">
          <input
            type="checkbox"
            className="kbx-task-cb"
            checked={node.checked}
            disabled
            readOnly
            aria-label={t('taskItemLabel')}
          />
          {kids.map((c, i) =>
            i === 0 && c.type === 'paragraph'
              ? <React.Fragment key={`${key}-p0`}>{renderInlineList(c.children, `${key}-p0`)}</React.Fragment>
              : renderNode(c, `${key}-c-${i}`))}
        </li>
      )
    }
    return <li key={key} className="kbx-li">{renderInlineList(kids, `${key}-li`)}</li>
  }

  function renderNode(node: MdNode, key: string): React.ReactNode {
    switch (node.type) {
      case 'root':
        return <React.Fragment key={key}>{renderInlineList(node.children, `${key}-root`)}</React.Fragment>
      case 'paragraph':
        return <p key={key}>{renderInlineList(node.children, `${key}-p`)}</p>
      case 'text':
        return <React.Fragment key={key}>{renderTextValue(node.value || '', key)}</React.Fragment>
      case 'strong':
        return <strong key={key}>{renderInlineList(node.children, `${key}-s`)}</strong>
      case 'emphasis':
        return <em key={key}>{renderInlineList(node.children, `${key}-em`)}</em>
      case 'delete':
        return <del key={key}>{renderInlineList(node.children, `${key}-del`)}</del>
      case 'inlineCode':
        return <code key={key} className="kbx-inline-code">{node.value || ''}</code>
      case 'break':
        return <br key={key} />
      case 'link':
        return renderLink(node, key)
      case 'linkReference':
        return <span key={key} className="kbx-link-plain">{renderInlineList(node.children, `${key}-lr`)}</span>
      case 'heading': {
        const level = Math.min(6, Math.max(1, Number(node.depth || 2)))
        const anchor = headingAnchorMap.get(node) || ''
        return React.createElement(
          `h${level}`,
          { key, 'data-anchor': anchor, id: anchor },
          <span className="kbx-heading-text" key={`${key}-ht`}>{renderInlineList(node.children, `${key}-hc`)}</span>,
          anchor ? (
            <button
              key={`${key}-ha`}
              type="button"
              className="kbx-heading-anchor"
              title={t('jumpToSection')}
              aria-label={t('jumpToSection')}
              onClick={(e) => {
                e.preventDefault()
                e.stopPropagation()
                onScrollToAnchor(anchor)
              }}
            >
              #
            </button>
          ) : null,
        )
      }
      case 'blockquote':
        return <blockquote key={key} className="kbx-bq">{renderInlineList(node.children, `${key}-bq`)}</blockquote>
      case 'code': {
        const value = node.value || ''
        return (
          <div key={key} className="kbx-codeblock">
            <div className="kbx-codehead">
              <span className="kbx-mono">{node.lang || t('plainText')}</span>
              <CopyButton text={value} label={t('copyCode')} copiedLabel={t('copied')} size="sm" variant="ghost" />
            </div>
            <pre><code>{value}</code></pre>
          </div>
        )
      }
      case 'table':
        return renderTable(node, key)
      case 'list': {
        const ordered = Boolean(node.ordered)
        const start = typeof node.start === 'number' ? node.start : undefined
        const items = (node.children || []).map((c, i) => renderNode(c, `${key}-item-${i}`))
        return ordered
          ? <ol key={key} start={start}>{items}</ol>
          : <ul key={key}>{items}</ul>
      }
      case 'listItem':
        return renderListItem(node, key)
      case 'thematicBreak':
        return <hr key={key} className="kbx-hr" />
      case 'html':
      case 'definition':
        return null
      case 'image': {
        const url = String(node.url || '')
        const safe = safeHttpUrl(url)
        if (safe) {
          return (
            <span key={key} className="kbx-img-figure">
              <img src={safe} alt={node.alt || ''} loading="lazy" className="kbx-img" />
            </span>
          )
        }
        return (
          <span key={key} className="kbx-img-placeholder">
            {t('imageLabel')}: {node.alt || url}
          </span>
        )
      }
      default:
        if (Array.isArray(node.children) && node.children.length > 0) {
          return <React.Fragment key={key}>{renderInlineList(node.children, `${key}-unk`)}</React.Fragment>
        }
        return null
    }
  }

  return (
    <div className="kbx-md" data-testid="kbx-markdown">
      {renderInlineList(tree.children, 'root')}
    </div>
  )
}
