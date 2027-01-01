import React, { useMemo, useState } from 'react'
import type { BacklinkItem, DocValue, NormalizedLink, TFunc } from './types'
import { Badge, EmptyState, IconButton } from './components'
// @ts-ignore -- plain ESM JS module
import { filterLinksByKind, getOutboundLinks, safeHttpUrl } from './format.js'

type InspectorTab = 'outline' | 'links' | 'backlinks'
type LinkFilter = 'all' | 'internal' | 'external' | 'unresolved'

export interface OutlineHeading {
  level: number
  text: string
  anchor: string
}

export interface InspectorProps {
  t: TFunc
  doc: DocValue
  headings: OutlineHeading[]
  onScrollToAnchor: (anchor: string) => void
  onNavigateLink: (link: NormalizedLink) => void
  onOpenAgentPage: (kbName: string, path: string, anchor?: string | null) => void
  onOpenAgentRef: (ref: string) => void
  onOpenKbDoc: (id: string, anchor?: string) => void
  onSearchQuery: (q: string) => void
  onClose: () => void
}

export function Inspector(props: InspectorProps) {
  const { t, doc, headings } = props
  const [tab, setTab] = useState<InspectorTab>('outline')
  const [linkFilter, setLinkFilter] = useState<LinkFilter>('all')

  const outbound = useMemo(() => getOutboundLinks(doc) as NormalizedLink[], [doc])
  const backlinksList = doc && 'backlinks' in doc && Array.isArray(doc.backlinks) ? doc.backlinks : []
  const backlinksCount = backlinksList.length

  const filteredLinks = useMemo(() => filterLinksByKind(outbound, linkFilter) as NormalizedLink[], [outbound, linkFilter])

  const minLevel = useMemo(() => (headings.length ? Math.min(...headings.map((h) => h.level)) : 1), [headings])

  const renderLinkRow = (link: NormalizedLink) => {
    const missing = !link.isExternal && link.exists === false
    const wikiMissing = link.isWiki && !link.kbId

    let main: React.ReactNode
    if (link.isExternal) {
      const safe = safeHttpUrl(link.target)
      main = safe ? (
        <a href={safe} target="_blank" rel="noopener noreferrer" className="kbx-external-a" onClick={(e) => e.stopPropagation()}>
          {link.label || safe} <span className="kbx-ext-icon" aria-hidden="true">↗</span>
        </a>
      ) : (
        <span className="kbx-small">{link.label || link.target}</span>
      )
    } else if (wikiMissing) {
      main = <span className="kbx-small" style={{ color: 'var(--dsw-alias-label-secondary)' }}>{link.label}</span>
    } else {
      main = (
        <button type="button" className="kbx-link-row" onClick={() => props.onNavigateLink(link)} title={`${t('openPageAction')} — ${link.target}`}>
          <span style={{ flex: 1, minWidth: 0 }}>{link.label || link.target}</span>
        </button>
      )
    }

    return (
      <div key={link.key} className="kbx-link-card">
        <div className="kbx-row" style={{ alignItems: 'flex-start', justifyContent: 'space-between' }}>
          <div style={{ flex: 1, minWidth: 0 }}>{main}</div>
          <div className="kbx-row" style={{ flexShrink: 0 }}>
            {missing ? <Badge variant="warn">{t('missingBadge')}</Badge> : null}
            {link.isExternal ? <Badge variant="neutral">{t('externalBadge')}</Badge> : null}
          </div>
        </div>
        {link.target && link.target !== link.label && !link.isWiki ? (
          <div className="kbx-mono kbx-muted kbx-ellipsis" style={{ fontSize: 11 }} title={link.target}>{link.target}</div>
        ) : null}
        <div className="kbx-row kbx-wrap">
          {link.line != null ? <Badge variant="neutral">{t('lineLabel', { line: link.line })}</Badge> : null}
          {link.kind && link.kind !== 'link' && link.kind !== 'markdown' ? (
            <span className="kbx-tiny kbx-muted">{link.kind}</span>
          ) : null}
        </div>
        {link.context ? (
          <div className="kbx-small kbx-muted kbx-clamp-2" title={link.context}>{link.context}</div>
        ) : null}
      </div>
    )
  }

  const renderBacklink = (bm: BacklinkItem | { src: string; title: string; kind: string | null }, i: number) => {
    const isKb = doc.kind === 'kb'
    if (isKb) {
      const item = bm as { src: string; title: string; kind: string | null }
      return (
        <button
          type="button"
          key={`${item.src}-${i}`}
          className="kbx-link-card"
          style={{ width: '100%', textAlign: 'left', cursor: 'pointer', font: 'inherit', color: 'inherit' }}
          onClick={() => props.onOpenKbDoc(item.src)}
        >
          <div style={{ fontSize: 12, fontWeight: 500, color: 'var(--dsw-alias-label-primary)' }}>{item.title || item.src}</div>
          <div className="kbx-mono kbx-muted kbx-ellipsis" style={{ fontSize: 11 }}>{item.src}</div>
          {item.kind ? <div className="kbx-tiny kbx-muted">{item.kind}</div> : null}
        </button>
      )
    }
    const item = bm as BacklinkItem
    return (
      <button
        type="button"
        key={`${item.source}-${i}`}
        className="kbx-link-card"
        style={{ width: '100%', textAlign: 'left', cursor: 'pointer', font: 'inherit', color: 'inherit' }}
        onClick={() => {
          const base = 'base' in doc && doc.base ? doc.base : ''
          if (item.targetRef && item.source === '') {
            props.onOpenAgentRef(item.targetRef)
          } else if (base && item.source) {
            // item.anchor belongs to THIS (target) page; open the source page itself.
            props.onOpenAgentPage(base, item.source)
          } else if (item.targetRef) {
            props.onOpenAgentRef(item.targetRef)
          }
        }}
        title={item.source}
      >
        <div style={{ fontSize: 12, fontWeight: 500, color: 'var(--dsw-alias-label-primary)' }}>{item.sourceTitle || item.label || item.source}</div>
        <div className="kbx-mono kbx-muted kbx-ellipsis" style={{ fontSize: 11 }}>{item.source}</div>
        {item.line != null ? <Badge variant="neutral">{t('lineLabel', { line: item.line })}</Badge> : null}
        {item.context ? <div className="kbx-small kbx-muted kbx-clamp-2" title={item.context}>{item.context}</div> : null}
      </button>
    )
  }

  const wikiLinks = filteredLinks.filter((l) => l.section === 'wiki')
  const mdLinks = filteredLinks.filter((l) => l.section === 'links')
  const isKb = doc.kind === 'kb'
  const memoryBacklinks: BacklinkItem[] = 'memoryBacklinks' in doc && Array.isArray((doc as { memoryBacklinks?: BacklinkItem[] }).memoryBacklinks)
    ? ((doc as { memoryBacklinks?: BacklinkItem[] }).memoryBacklinks || [])
    : []

  return (
    <aside className="kbx-inspector" data-testid="kbx-inspector" aria-label={t('inspectorTitle')}>
      <div className="kbx-inspector-head">
        <div className="kbx-inspector-tabs" role="tablist" aria-label={t('inspectorTitle')}>
          <button
            type="button"
            role="tab"
            id="kbx-insp-tab-outline"
            aria-controls="kbx-insp-panel"
            className="kbx-tab"
            aria-selected={tab === 'outline'}
            onClick={() => setTab('outline')}
          >
            {t('outline')}
          </button>
          <button
            type="button"
            role="tab"
            id="kbx-insp-tab-links"
            aria-controls="kbx-insp-panel"
            className="kbx-tab"
            aria-selected={tab === 'links'}
            onClick={() => setTab('links')}
          >
            {t('linksTab', { count: outbound.length })}
          </button>
          <button
            type="button"
            role="tab"
            id="kbx-insp-tab-backlinks"
            aria-controls="kbx-insp-panel"
            className="kbx-tab"
            aria-selected={tab === 'backlinks'}
            onClick={() => setTab('backlinks')}
          >
            {t('backlinksTab', { count: backlinksCount + memoryBacklinks.length })}
          </button>
        </div>
        <IconButton icon="close" label={t('close')} size={13} onClick={props.onClose} />
      </div>

      {tab === 'outline' ? (
        <div className="kbx-inspector-scroll" role="tabpanel" id="kbx-insp-panel" aria-labelledby={`kbx-insp-tab-${tab}`}>
          {headings.length === 0 ? (
            <EmptyState title={t('emptyOutline')} icon="list" />
          ) : (
            headings.map((h, i) => {
              const indent = Math.min(5, Math.max(0, h.level - minLevel))
              return (
                <button
                  type="button"
                  key={`${h.anchor}-${i}`}
                  className="kbx-outline-item"
                  style={{ paddingLeft: 6 + indent * 13 }}
                  title={h.text}
                  onClick={() => props.onScrollToAnchor(h.anchor)}
                >
                  <span className="kbx-tiny kbx-muted kbx-mono" style={{ flexShrink: 0, marginTop: 1 }}>H{h.level}</span>
                  <span style={{ flex: 1, minWidth: 0, overflowWrap: 'anywhere' }}>{h.text}</span>
                </button>
              )
            })
          )}
        </div>
      ) : null}

      {tab === 'links' ? (
        <>
          <div className="kbx-inspector-filters" role="group" aria-label={t('linksTab', { count: outbound.length })}>
            {(['all', 'internal', 'external', 'unresolved'] as LinkFilter[]).map((f) => (
              <button
                type="button"
                key={f}
                className="kbx-chip"
                style={{ minHeight: 24, fontSize: 11, padding: '1px 8px' }}
                aria-pressed={linkFilter === f}
                onClick={() => setLinkFilter(f)}
              >
                {f === 'all' ? t('filterAll') : f === 'internal' ? t('filterInternal') : f === 'external' ? t('filterExternal') : t('filterUnresolved')}
              </button>
            ))}
          </div>
          <div className="kbx-inspector-scroll" role="tabpanel" id="kbx-insp-panel" aria-labelledby={`kbx-insp-tab-${tab}`}>
            {(linkFilter === 'all' || linkFilter === 'external') && outbound.some((l) => l.isExternal) ? (
              <div className="kbx-tiny kbx-muted" style={{ padding: '0 2px 8px' }}>{t('externalUncheckedNote')}</div>
            ) : null}

            {filteredLinks.length === 0 ? (
              <EmptyState title={t('emptyLinks')} icon="link" />
            ) : isKb && linkFilter === 'all' ? (
              <>
                {wikiLinks.length > 0 ? (
                  <>
                    <div className="kbx-subheading">{t('wikiLinksSection')} ({wikiLinks.length})</div>
                    {wikiLinks.map(renderLinkRow)}
                  </>
                ) : null}
                {mdLinks.length > 0 ? (
                  <>
                    <div className="kbx-subheading">{t('dbLinksSection')} ({mdLinks.length})</div>
                    {mdLinks.map(renderLinkRow)}
                  </>
                ) : null}
              </>
            ) : (
              filteredLinks.map(renderLinkRow)
            )}
          </div>
        </>
      ) : null}

      {tab === 'backlinks' ? (
        <div className="kbx-inspector-scroll" role="tabpanel" id="kbx-insp-panel" aria-labelledby={`kbx-insp-tab-${tab}`}>
          {backlinksCount === 0 && memoryBacklinks.length === 0 ? (
            <EmptyState title={t('emptyBacklinks')} icon="link" />
          ) : (
            (backlinksList as Array<BacklinkItem | { src: string; title: string; kind: string | null }>).map(renderBacklink)
          )}
          {memoryBacklinks.length > 0 ? (
            <>
              <div className="kbx-subheading">{t('memoryMentions')} ({memoryBacklinks.length})</div>
              <div className="kbx-tiny kbx-muted" style={{ padding: '0 2px 6px' }}>{t('memoryMentionHint')}</div>
              {memoryBacklinks.map((bm, i) => (
                <button
                  type="button"
                  key={`mm-${i}`}
                  className="kbx-link-card"
                  style={{ width: '100%', textAlign: 'left', cursor: 'pointer', font: 'inherit', color: 'inherit' }}
                  onClick={() => {
                    if (bm.targetRef) props.onOpenAgentRef(bm.targetRef)
                    else if (bm.source) props.onSearchQuery(bm.sourceTitle || bm.source)
                    else props.onSearchQuery(bm.label)
                  }}
                >
                  <div style={{ fontSize: 12, fontWeight: 500, color: 'var(--dsw-alias-label-primary)' }}>{bm.sourceTitle || bm.label}</div>
                  {bm.context ? <div className="kbx-small kbx-muted kbx-clamp-2">{bm.context}</div> : null}
                </button>
              ))}
            </>
          ) : null}
        </div>
      ) : null}
    </aside>
  )
}
