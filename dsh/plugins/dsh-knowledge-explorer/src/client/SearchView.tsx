import React, { useRef } from 'react'
import type { SearchItem, SearchValue, TFunc } from './types'
import { Badge, Button, CopyButton, EmptyState, ErrorBanner, HighlightedText, IconButton, Spinner } from './components'
// @ts-ignore -- plain ESM JS module
import { formatDateTime, highlightSegments, parseMarkedSnippet } from './format.js'
import { extractQueryTerms } from './text-utils'

function SnippetText({ snippet, terms }: { snippet: string; terms: string[] }) {
  const segs = parseMarkedSnippet(snippet) as Array<{ text: string; mark: boolean }>
  return (
    <>
      {segs.map((seg, i) => {
        if (seg.mark) return <mark key={i}>{seg.text}</mark>
        const sub = highlightSegments(seg.text, terms) as Array<{ text: string; mark: boolean }>
        return (
          <React.Fragment key={i}>
            {sub.map((s, j) => (s.mark ? <mark key={j}>{s.text}</mark> : <React.Fragment key={j}>{s.text}</React.Fragment>))}
          </React.Fragment>
        )
      })}
    </>
  )
}

export interface SearchViewProps {
  t: TFunc
  query: string
  scopeLabel: string
  results: SearchValue | null
  loading: boolean
  error: string | null
  hasOpenDoc: boolean
  onBackToReader: () => void
  onClose: () => void
  onRetry: () => void
  onOpenItem: (item: SearchItem) => void
  onAskItem: (item: SearchItem) => void
}

export function SearchView(props: SearchViewProps) {
  const { t, results } = props
  const terms = extractQueryTerms(props.query)
  const groups = results?.groups || []
  const allEmpty = groups.length === 0 || groups.every((g) => g.items.length === 0 && !g.error)
  const visibleGroups = groups.filter((g) => g.error || g.items.length > 0)
  const groupRefs = useRef<Record<string, HTMLElement | null>>({})
  const groupKeyAt = (key: string, idx: number) => `${key}-${idx}`

  return (
    <div style={{ flex: 1, minHeight: 0, display: 'flex', flexDirection: 'column', overflow: 'hidden' }} data-testid="kbx-search-results">
      <div className="kbx-search-topbar">
        <IconButton icon="arrow-left" label={t('backToReader')} disabled={!props.hasOpenDoc} onClick={props.onBackToReader} />
        <h2 className="kbx-search-heading" title={props.query}>{t('resultsFor', { query: props.query })}</h2>
        <Badge variant="brand">{props.scopeLabel}</Badge>
        {props.loading ? <Spinner label={t('loading')} size={14} /> : null}
        <div className="kbx-spacer" />
        <IconButton icon="close" label={t('closeResults')} onClick={props.onClose} />
      </div>

      <div className="kbx-results-scroll">
        <div className="kbx-results-inner">
          {props.error ? (
            <ErrorBanner message={props.error} onRetry={props.onRetry} retryLabel={t('retry')} />
          ) : null}

          {props.loading && !results ? (
            <div className="kbx-empty">
              <Spinner label={t('loading')} size={24} />
              <div className="kbx-small kbx-muted">{t('loading')}</div>
            </div>
          ) : null}

          {!props.loading && !props.error && allEmpty ? (
            <EmptyState title={t('searchEmptyTitle')} hint={t('searchEmptyHint')} icon="search" />
          ) : null}

          {visibleGroups.length > 1 ? (
            <div className="kbx-row kbx-wrap" style={{ marginBottom: 8, gap: 4 }} role="group" aria-label={t('resultsFor', { query: props.query })}>
              {visibleGroups.map((g, gi) => (
                <button
                  key={`jump-${groupKeyAt(g.key, gi)}`}
                  type="button"
                  className="kbx-chip"
                  style={{ minHeight: 22, padding: '1px 8px', fontSize: 11 }}
                  onClick={() => {
                    const el = groupRefs.current[groupKeyAt(g.key, gi)]
                    if (el) el.scrollIntoView({ block: 'start' })
                  }}
                >
                  {g.label} ({g.items.length})
                </button>
              ))}
            </div>
          ) : null}

          <div aria-busy={props.loading} style={{ opacity: props.loading && results ? 0.55 : 1, pointerEvents: props.loading && results ? 'none' : undefined }}>
          {visibleGroups.map((group, gi) => (
            <section
              key={groupKeyAt(group.key, gi)}
              ref={(el) => { groupRefs.current[groupKeyAt(group.key, gi)] = el }}
              className="kbx-group"
              aria-label={group.label}
            >
              <div className="kbx-group-head">
                <span className="kbx-group-title">{group.label}</span>
                {group.kind === 'memory' ? (
                  <Badge variant="memory">{t('groupMemory')}</Badge>
                ) : group.kind === 'kb' ? (
                  <Badge variant="brand">{t('groupKb')}</Badge>
                ) : (
                  <Badge variant="brand">{t('groupLibrary')}</Badge>
                )}
                {typeof group.total === 'number' && group.total > group.items.length ? (
                  <Badge variant="neutral">{t('hitsShownOfTotal', { shown: group.items.length, total: group.total })}</Badge>
                ) : (
                  <Badge variant="neutral">{t('hitsCount', { count: group.items.length })}</Badge>
                )}
              </div>

              {group.error ? (
                <ErrorBanner tone="warn" message={group.error.message} onRetry={props.onRetry} retryLabel={t('retry')} />
              ) : null}

              {group.items.map((item, i) => {
                const cite = item.contentRef || item.ref
                const subPath = item.path || item.handle || item.ref
                return (
                  <div key={`${item.ref || item.kbId || item.title}-${i}`} className="kbx-hit" data-testid="kbx-hit">
                    <div className="kbx-hit-top">
                      <div className="kbx-hit-title-wrap">
                        <button type="button" className="kbx-link-btn" onClick={() => props.onOpenItem(item)} title={item.ref}>
                          <HighlightedText text={item.title || item.ref} terms={terms} />
                        </button>
                        {item.kind === 'memory' ? <Badge variant="memory">{t('memoryBadge')}</Badge> : null}
                        {item.base ? <Badge variant="neutral" className="kbx-mono">{item.base}</Badge> : null}
                        {(item.tags || []).slice(0, 3).map((tg) => <Badge key={tg} variant="neutral">{tg}</Badge>)}
                      </div>
                    </div>

                    {item.metadata ? (
                      <div className="kbx-small kbx-muted kbx-row kbx-wrap" style={{ fontSize: 11, gap: 5 }}>
                        {item.metadata.engine ? <span>{item.metadata.engine}</span> : null}
                        {item.metadata.origin ? <><span>·</span><span>{item.metadata.origin}</span></> : null}
                        {item.metadata.project ? <><span>·</span><span>{item.metadata.project}</span></> : null}
                        {item.metadata.model ? <><span>·</span><span>{item.metadata.model.split('/').pop()}</span></> : null}
                        {item.metadata.startedAt ? <><span>·</span><span>{formatDateTime(item.metadata.startedAt)}</span></> : null}
                      </div>
                    ) : null}

                    {item.snippet ? (
                      <div className="kbx-match-line" style={{ color: 'var(--dsw-alias-label-primary)' }}>
                        <SnippetText snippet={item.snippet} terms={terms} />
                      </div>
                    ) : null}

                    {(item.matches || []).length > 0 ? (
                      <div role="group" aria-label={t('matchingLines')}>
                        {(item.matches || []).slice(0, 5).map((line, idx) => (
                          <div key={idx} className="kbx-match-line">
                            <HighlightedText text={line} terms={terms} />
                          </div>
                        ))}
                      </div>
                    ) : null}

                    <div className="kbx-hit-foot">
                      <div className="kbx-row" style={{ flex: 1, minWidth: 120, overflow: 'hidden' }}>
                        <span className="kbx-mono kbx-muted kbx-ellipsis" style={{ fontSize: 11 }} title={subPath}>{subPath}</span>
                        {typeof item.score === 'number' ? (
                          <span className="kbx-small kbx-muted" style={{ fontSize: 11 }}>{item.score.toFixed(2)}</span>
                        ) : null}
                      </div>
                      <div className="kbx-row">
                        <CopyButton text={cite} label={t('copyCitation')} copiedLabel={t('copied')} size="sm" variant="ghost" />
                        <Button size="sm" variant="ghost" onClick={() => props.onAskItem(item)}>{t('askAgent')}</Button>
                      </div>
                    </div>
                  </div>
                )
              })}
            </section>
          ))}
          </div>

          {results?.partialFailures && results.partialFailures.length > 0 ? (
            <div className="kbx-small kbx-muted" style={{ padding: '4px 2px 12px' }}>
              {t('partialFailuresNote', { count: results.partialFailures.length })}
            </div>
          ) : null}
        </div>
      </div>
    </div>
  )
}
