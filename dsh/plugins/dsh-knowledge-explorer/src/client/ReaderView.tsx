import React, { useEffect, useMemo, useRef } from 'react'
import type { DocValue, KbWikilink, LinkItem, TFunc } from './types'
import { Badge, Button, CopyButton, EmptyState, ErrorBanner, IconButton } from './components'
import { MarkdownView } from './markdown'
// @ts-ignore -- plain ESM JS module
import { formatBytes, shortHash, sortThreadTurns, turnNumberFromPath } from './format.js'
import type { OutlineHeading } from './Inspector'

export function getDisplayMarkdown(doc: DocValue | null, showFullPage: boolean): string {
  if (!doc) return ''
  if (doc.kind === 'page' || doc.kind === 'memory') {
    if (!showFullPage && (doc.sectionContent || doc.anchor)) {
      return doc.sectionContent || doc.content || doc.fullContent || ''
    }
    return doc.fullContent || doc.content || ''
  }
  if (doc.kind === 'kb') {
    return doc.fullContent || doc.content || ''
  }
  return ''
}

function truncateMiddle(s: string, max = 62): string {
  if (s.length <= max) return s
  const head = Math.floor(max * 0.38)
  const tail = max - head - 2
  return `${s.slice(0, head)} … ${s.slice(s.length - tail)}`
}

export interface ReaderViewProps {
  t: TFunc
  doc: DocValue | null
  loading: boolean
  error: string | null
  onRetry: () => void
  onDismissError: () => void
  canBack: boolean
  canForward: boolean
  onBack: () => void
  onForward: () => void
  onHome: () => void
  showRaw: boolean
  onShowRawChange: (v: boolean) => void
  showInspector: boolean
  onToggleInspector: () => void
  showFullPage: boolean
  onShowFullPageChange: (v: boolean) => void
  displayMarkdown: string
  headings: OutlineHeading[]
  onOpenAsk: (mode: 'ask' | 'edit' | 'selection') => void
  onOpenAgentRef: (ref: string) => void
  onTagClick: (tag: string) => void
  onClusterClick: (cluster: { method: string; clusterId: string; label?: string | null }) => void
  highlightQuery: string
  onClearHighlight: () => void
  onOpenHref: (href: string, matchedLink?: LinkItem) => void
  onOpenWikilink: (w: KbWikilink) => void
  onOpenKbDoc: (idOrRef: string, anchor?: string, fromId?: string) => void
  onScrollToAnchor: (anchor: string) => void
  readerScrollRef: React.RefObject<HTMLDivElement | null>
  markdownContainerRef: React.RefObject<HTMLDivElement | null>
  onCheckSelection: () => void
  onErrorSearchInstead: (query: string) => void
  lastOpenTargetLabel?: string
  returnView?: 'search' | 'graph' | null
  onBackToReturnView?: () => void
  errorStaleHint?: string | null
}

export function ReaderView(props: ReaderViewProps) {
  const {
    t,
    doc,
    loading,
    error,
    displayMarkdown,
    headings,
    showFullPage,
    showRaw,
    readerScrollRef,
    markdownContainerRef,
  } = props

  const prevDocKeyRef = useRef<string | null>(null)

  useEffect(() => {
    const key = doc ? (('contentRef' in doc && doc.contentRef) || ('ref' in doc && doc.ref) || '') + ':' + doc.kind : null
    const changed = prevDocKeyRef.current !== key
    prevDocKeyRef.current = key
    if (!doc) return
    const container = readerScrollRef.current
    const anchor = ('anchor' in doc && doc.anchor ? doc.anchor : null) || ('requestedAnchor' in doc && doc.requestedAnchor ? doc.requestedAnchor : null)
    const hasSec = 'sectionContent' in doc && Boolean(doc.sectionContent)
    const raf = requestAnimationFrame(() => {
      if (anchor && (showFullPage || !hasSec)) {
        props.onScrollToAnchor(anchor)
      } else if (changed && container) {
        container.scrollTo({ top: 0 })
      }
    })
    return () => cancelAnimationFrame(raf)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [doc?.ref, (doc as { contentRef?: string } | null)?.contentRef, showFullPage, doc?.kind])

  const breadcrumb = useMemo(() => {
    if (!doc) return ''
    if (doc.kind === 'page') return `${doc.base} / ${doc.path}`
    if (doc.kind === 'kb') return `${t('groupKb')} / ${doc.id}`
    if (doc.kind === 'thread') return `${t('memoryCardTitle')} / ${doc.threadId}`
    if (doc.kind === 'candidates') return `${t('search')} / ${doc.query}`
    if (doc.kind === 'memory') {
      const raw = `${doc.handle || ''} ${doc.threadRef || ''}`
      const m = raw.match(/thread:([^\s#:]+)/)
      const tid = m ? (m[1].length > 14 ? m[1].slice(0, 14) + '…' : m[1]) : doc.base
      const turnSeg = doc.path.split('/').filter(Boolean).pop() || ''
      return `${t('memoryCardTitle')} / ${tid}${turnSeg ? ' / ' + turnSeg : ''}`
    }
    return ''
  }, [doc, t])

  const navRef = doc && 'ref' in doc && doc.ref ? doc.ref : ''
  const citeRef = doc ? (('contentRef' in doc && doc.contentRef) ? doc.contentRef : navRef) : ''

  return (
    <div className="kbx-reader" data-testid="kbx-reader">
      <div className="kbx-reader-toolbar">
        <div className="kbx-row" style={{ minWidth: 0, flexWrap: 'nowrap', flex: '0 1 auto' }}>
          <IconButton icon="arrow-left" label={t('back')} disabled={!props.canBack} onClick={props.onBack} />
          <IconButton icon="arrow-right" label={t('forward')} disabled={!props.canForward} onClick={props.onForward} />
          <IconButton icon="home" label={t('home')} onClick={props.onHome} />
          {breadcrumb ? <span className="kbx-breadcrumb" title={breadcrumb}>{truncateMiddle(breadcrumb)}</span> : null}
          {props.returnView && props.onBackToReturnView ? (
            <Button size="sm" variant="ghost" onClick={props.onBackToReturnView}>
              {props.returnView === 'search' ? t('backToResults') : t('backToGraph')}
            </Button>
          ) : null}
        </div>
        <div className="kbx-row" style={{ marginLeft: 'auto', flexWrap: 'wrap' }}>
          <div className="kbx-seg" role="group" aria-label={t('viewModeLabel')}>
            <button type="button" className="kbx-seg-btn" aria-pressed={!showRaw} onClick={() => props.onShowRawChange(false)}>{t('rendered')}</button>
            <button type="button" className="kbx-seg-btn" aria-pressed={showRaw} onClick={() => props.onShowRawChange(true)}>{t('raw')}</button>
          </div>
          <IconButton
            icon="list"
            label={t('linksAndOutline')}
            aria-pressed={props.showInspector}
            onClick={props.onToggleInspector}
          />
          {doc && doc.kind !== 'kb' && citeRef ? <CopyButton text={citeRef} label={t('copyCite')} copiedLabel={t('copied')} title={t('citeTooltip')} size="sm" variant="ghost" /> : null}
          {doc && navRef ? <CopyButton text={navRef} label={t('copyRef')} copiedLabel={t('refCopied')} title={t('refTooltip')} size="sm" variant="ghost" /> : null}
          {doc?.kind === 'page' ? (
            <Button size="sm" onClick={() => props.onOpenAsk('edit')} title={t('proposeEditTooltip')}>{t('proposeEdit')}</Button>
          ) : null}
          {doc && doc.kind !== 'candidates' ? (
            <Button size="sm" variant="primary" data-testid="kbx-ask-agent" onClick={() => props.onOpenAsk('ask')}>{t('askAgent')}</Button>
          ) : null}
        </div>
      </div>

      {loading ? <div className="kbx-loading-bar" role="progressbar" aria-label={t('loading')} /> : null}

      <div className="kbx-reader-scroll" ref={readerScrollRef}>
        <div className="kbx-reader-col">
          {error ? (
            <div>
              <ErrorBanner message={`${t('readerLoadError')}: ${error}`} onRetry={props.onRetry} retryLabel={t('retry')} onDismiss={props.onDismissError} dismissLabel={t('dismiss')} />
              {props.errorStaleHint ? <div className="kbx-small kbx-muted" style={{ margin: '4px 0 8px' }}>{props.errorStaleHint}</div> : null}
              <div className="kbx-row" style={{ margin: '-2px 0 10px' }}>
                <Button size="sm" variant="ghost" onClick={() => props.onErrorSearchInstead(props.lastOpenTargetLabel || '')}>
                  {t('searchInstead')}
                </Button>
              </div>
            </div>
          ) : null}

          {!doc ? (
            loading ? (
              <div className="kbx-empty">
                <EmptyState title={t('loading')} icon="book" />
              </div>
            ) : !error ? (
              <EmptyState title={t('welcomeTitle')} hint={t('selectBaseHint')} icon="book" />
            ) : null
          ) : (
            <ReaderBody {...props} doc={doc} />
          )}
        </div>
      </div>
    </div>
  )
}

function ReaderBody(props: ReaderViewProps & { doc: DocValue }) {
  const { t, doc, showFullPage, showRaw, headings, markdownContainerRef } = props

  if (doc.kind === 'thread') {
    const turns = sortThreadTurns(doc.turns) as Array<{ ref: string; path: string; title: string }>
    return (
      <div>
        <div className="kbx-doc-head">
          <h1 className="kbx-doc-title">{doc.title || doc.threadId}</h1>
          <div className="kbx-doc-chips">
            <Badge variant="memory">{t('kindMemory')}</Badge>
            <Badge variant="neutral">{doc.memoryBase}</Badge>
            <CopyButton text={doc.ref} label={t('copyRef')} copiedLabel={t('copied')} size="sm" />
          </div>
        </div>
        <div className="kbx-banner kbx-banner-warn kbx-banner-warn-left">
          <div className="kbx-banner-body">{t('provisionalMemoryBanner')}</div>
        </div>
        <div className="kbx-row" style={{ margin: '12px 0' }}>
          <Button
            size="sm"
            variant="primary"
            disabled={turns.length === 0}
            onClick={() => { if (turns[turns.length - 1]) props.onOpenAgentRef(turns[turns.length - 1].ref) }}
          >
            {t('openNewestTurn')}
          </Button>
        </div>
        <h2 className="kbx-section-label" style={{ paddingLeft: 0 }}>{t('threadTurnsTitle')} ({turns.length})</h2>
        {turns.map((turn, i) => {
          const n = turnNumberFromPath(turn.path, i + 1)
          return (
            <button
              type="button"
              key={turn.ref || `${turn.path}-${i}`}
              className="kbx-turn-row"
              onClick={() => props.onOpenAgentRef(turn.ref)}
              title={turn.ref}
            >
              <Badge variant="memory">{t('turnLabel', { n })}</Badge>
              <span style={{ flex: 1, minWidth: 0, fontWeight: 500 }}>{turn.title || turn.path}</span>
              <span className="kbx-mono kbx-muted kbx-ellipsis" style={{ fontSize: 11, maxWidth: 220 }}>{turn.path}</span>
            </button>
          )
        })}
      </div>
    )
  }

  if (doc.kind === 'candidates') {
    return (
      <div>
        <h1 className="kbx-doc-title">{t('candidatesTitle', { query: doc.query })}</h1>
        <p className="kbx-small kbx-muted">{t('candidatesHint')}</p>
        {(doc.candidates || []).map((cand) => (
          <button
            type="button"
            key={cand.id}
            className="kbx-turn-row"
            onClick={() => props.onOpenKbDoc(cand.id)}
          >
            <Badge variant="neutral">{cand.kind}</Badge>
            <span style={{ flex: 1, fontWeight: 500 }}>{cand.title || cand.id}</span>
            <span className="kbx-mono kbx-muted kbx-small">{cand.id}</span>
          </button>
        ))}
      </div>
    )
  }

  const metaEntries: string[] = []
  if (doc.kind === 'memory' && doc.metadata) {
    const md = doc.metadata
    if (md.engine) metaEntries.push(String(md.engine))
    if (md.origin) metaEntries.push(String(md.origin))
    if (md.project) metaEntries.push(String(md.project))
    if (md.model) metaEntries.push(String(md.model).split('/').pop() || String(md.model))
    if (md.startedAt) {
      const s = String(md.startedAt)
      const d = new Date(s)
      metaEntries.push(Number.isNaN(d.getTime()) ? s.slice(0, 16) : d.toLocaleString())
    }
  }

  const frontMatterEntries = doc.kind === 'kb' ? Object.entries(doc.frontmatter || {}) : []
  const bytesText = formatBytes(doc.byteLength)
  const hashValue = doc.kind === 'kb' ? doc.sha256 : doc.contentAddress

  return (
    <div>
      {doc.kind === 'memory' ? (
        <div className="kbx-banner kbx-banner-warn kbx-banner-warn-left" style={{ marginTop: 0 }}>
          <div className="kbx-banner-body">{t('provisionalMemoryBanner')}</div>
        </div>
      ) : null}

      <div className="kbx-doc-head">
        <div className="kbx-doc-title">{doc.title || (doc.kind === 'kb' ? doc.id : doc.path)}</div>
        <div className="kbx-doc-chips">
          {'base' in doc && doc.base ? <Badge variant="neutral">{doc.base}</Badge> : null}
          {doc.kind === 'page' ? <Badge variant="brand">{t('kindLibrary')}</Badge> : null}
          {doc.kind === 'memory' ? <Badge variant="memory">{t('kindMemory')}</Badge> : null}
          {doc.kind === 'kb' ? (
            <Badge variant="brand">
              {String(doc.kindLabel || '').toLowerCase().startsWith('source') ? t('sourceKind') : t('noteKind')}
            </Badge>
          ) : null}
          {hashValue ? (
            <Badge variant="neutral" className="kbx-mono" title={String(hashValue)}>sha256:{shortHash(String(hashValue))}</Badge>
          ) : null}
          {bytesText ? <Badge variant="neutral">{bytesText}</Badge> : null}
          {doc.kind === 'memory' && doc.handle ? (
            <>
              <code className="kbx-inline-code kbx-mono">{doc.handle}</code>
              <CopyButton text={doc.handle} label={t('copyRef')} copiedLabel={t('copied')} size="sm" variant="ghost" iconOnly />
            </>
          ) : null}
        </div>

        {metaEntries.length > 0 ? (
          <div className="kbx-small kbx-muted" style={{ marginTop: 7 }}>
            {metaEntries.join(' · ')}
          </div>
        ) : null}

        {doc.kind === 'memory' ? (
          <div className="kbx-row kbx-wrap" style={{ marginTop: 10 }}>
            <Button size="sm" disabled={!doc.previous} title={doc.previous ? doc.previous.title : t('noPreviousTurn')} onClick={() => { if (doc.previous) props.onOpenAgentRef(doc.previous.ref) }}>
              {t('previousTurn')}
            </Button>
            <Button
              size="sm"
              disabled={!(doc.threadUri || doc.threadRef)}
              onClick={() => { const ref = doc.threadUri || doc.threadRef; if (ref) props.onOpenAgentRef(ref) }}
            >
              {t('allTurns')}
            </Button>
            <Button size="sm" disabled={!doc.next} title={doc.next ? doc.next.title : t('noNextTurn')} onClick={() => { if (doc.next) props.onOpenAgentRef(doc.next.ref) }}>
              {t('nextTurn')}
            </Button>
          </div>
        ) : null}

        {(doc.kind === 'page' || doc.kind === 'memory') && (doc.anchor || doc.sectionContent) ? (
          <div className="kbx-section-strip">
            <span>
              <strong>{t('sectionLabel', { anchor: doc.anchor || '' })}</strong>
              {' · '}
              <span className="kbx-muted">{t('sectionPinHint')}</span>
            </span>
            <div className="kbx-row">
              <Button size="sm" variant="ghost" aria-pressed={!showFullPage} onClick={() => props.onShowFullPageChange(false)}>
                {t('viewSection')}
              </Button>
              <Button size="sm" variant="ghost" aria-pressed={showFullPage} onClick={() => props.onShowFullPageChange(true)}>
                {t('viewFullPage')}
              </Button>
            </div>
          </div>
        ) : null}

        {doc.truncated ? (
          <div className="kbx-banner kbx-banner-warn" role="status">
            <div className="kbx-banner-body">{t('truncatedBanner', { bytes: bytesText || '—' })}</div>
          </div>
        ) : null}

        {doc.kind === 'kb' ? (
          <>
            {(doc.tags || []).length > 0 ? (
              <div className="kbx-row kbx-wrap" style={{ marginTop: 8 }}>
                <span className="kbx-small kbx-muted">{t('tagsLabel')}:</span>
                {doc.tags.map((tag) => (
                  <button type="button" key={tag} className="kbx-chip" onClick={() => props.onTagClick(tag)}>
                    {tag}
                  </button>
                ))}
              </div>
            ) : null}
            {(doc.clusters || []).length > 0 ? (
              <div className="kbx-row kbx-wrap" style={{ marginTop: 8 }}>
                <span className="kbx-small kbx-muted">{t('clustersLabel')}:</span>
                {doc.clusters.map((c, i) => (
                  <button type="button" key={`${c.clusterId}-${i}`} className="kbx-chip" onClick={() => props.onClusterClick(c)}>
                    {c.label || c.clusterId}
                  </button>
                ))}
              </div>
            ) : null}
            {frontMatterEntries.length > 0 ? (
              <details className="kbx-details">
                <summary>{t('frontMatter')} ({frontMatterEntries.length})</summary>
                <table className="kbx-kv">
                  <tbody>
                    {frontMatterEntries.map(([k, v]) => (
                      <tr key={k}>
                        <td>{k}</td>
                        <td>{Array.isArray(v) ? v.join(', ') : String(v)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </details>
            ) : null}
            {doc.sourcePath ? (
              <div className="kbx-row kbx-wrap" style={{ marginTop: 8 }}>
                <span className="kbx-small kbx-muted">{t('sourcePathLabel')}:</span>
                <code className="kbx-inline-code">{doc.sourcePath}</code>
                <CopyButton text={doc.sourcePath} label={t('copyRef')} copiedLabel={t('copied')} iconOnly size="sm" />
              </div>
            ) : null}
          </>
        ) : null}
      </div>

      {props.highlightQuery ? (
        <div className="kbx-highlight-strip">
          <span>{t('highlightingTerms')}</span>
          <Button size="sm" variant="ghost" onClick={props.onClearHighlight}>{t('clearHighlight')}</Button>
        </div>
      ) : null}

      {showRaw ? (
        <pre className="kbx-raw"><code>{props.displayMarkdown}</code></pre>
      ) : (
        <div ref={markdownContainerRef} onMouseUp={props.onCheckSelection} onKeyUp={props.onCheckSelection}>
          <MarkdownView
            markdown={props.displayMarkdown}
            anchors={headings.map((h) => h.anchor)}
            links={doc.kind === 'page' || doc.kind === 'memory' ? (doc.links || []) : []}
            wikilinks={doc.kind === 'kb' ? doc.wikilinks || [] : []}
            currentPath={('path' in doc ? doc.path : '') || ''}
            currentBase={('base' in doc ? doc.base : '') || ''}
            source={doc.source}
            highlightQuery={props.highlightQuery}
            onOpenHref={props.onOpenHref}
            onOpenWikilink={props.onOpenWikilink}
            onScrollToAnchor={props.onScrollToAnchor}
            t={t}
          />
        </div>
      )}
    </div>
  )
}
