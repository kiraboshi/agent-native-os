import React, { useCallback, useEffect, useMemo, useState } from 'react'
import type {
  BaseInfo,
  KbCatalogValue,
  LibSubView,
  OrientValue,
  PageEntry,
  SourceTab,
  TFunc,
  UnresolvedValue,
  WakeValue,
} from './types'
import { api, isAbortError } from './api'
import { Badge, Button, EmptyState, ErrorBanner, Icon, IconButton, Spinner } from './components'
// @ts-ignore -- plain ESM JS module shared with tests
import { filterFlatFiles, formatDateTime, formatNumber, stripMdExt } from './format.js'

export interface OrientCacheEntry {
  data?: OrientValue
  loading?: boolean
  error?: string
}

export interface LeftNavProps {
  t: TFunc
  overviewBases: BaseInfo[]
  projects: Array<{ slug: string; name: string }>
  sourceTab: SourceTab
  onSourceTabChange: (tab: SourceTab) => void
  selectedBase: string | null
  onSelectBase: (base: string) => void
  libSubView: LibSubView
  onLibSubViewChange: (view: LibSubView) => void
  activePagePath?: string | null
  activeBase?: string | null
  activeKbId?: string | null

  orientCache: Record<string, OrientCacheEntry>
  onEnsureOrient: (kbName: string, force?: boolean) => void
  onOpenGraph: (kbName: string) => void

  onOpenPage: (kbName: string, path: string) => void
  onOpenRef: (ref: string) => void
  onOpenKbDoc: (id: string) => void
  onSyncBase: (kbName: string) => Promise<void>

  // Search actions
  onSearchConceptInBase: (kbName: string, concept: string) => void
  onScopeSearchMemory: (opts?: { project?: string; engine?: string }) => void
  onScopeSearchInMemoryBase: (baseName: string) => void

  // Memory filters shared with search
  memProject: string
  onMemProjectChange: (v: string) => void
  memEngine: string
  onMemEngineChange: (v: string) => void
  wakeData: WakeValue | null
  wakeLoading: boolean
  wakeError: string | null
  onRefreshWake: () => void

  // Host kb
  kbCatalog: KbCatalogValue | null
  kbCatalogLoading: boolean
  kbCatalogError: string | null
  onRetryKbCatalog: () => void
  kbTagFilter: string | null
  onKbTagFilterChange: (tag: string | null) => void
  kbClusterFilter: string | null
  onKbClusterFilterChange: (key: string | null) => void
  sharedKbDocCount?: number
  sharedKbIndexedAt?: string | null

  onCollapse: () => void
  treeRefreshToken?: number
}

interface DirState {
  entries: PageEntry[]
  total: number
  loading: boolean
  loaded: boolean
  error?: string
}

interface FlatState {
  files: Array<{ path: string; name: string }>
  truncated: boolean
  loading: boolean
  loaded: boolean
  error?: string
}

function isDirEntry(e: PageEntry): boolean {
  const t = String(e.type || '').toLowerCase()
  return t === 'dir' || t === 'directory' || t === 'folder'
}

function sortEntries(entries: PageEntry[]): PageEntry[] {
  return [...entries].sort((a, b) => {
    const ad = isDirEntry(a) ? 0 : 1
    const bd = isDirEntry(b) ? 0 : 1
    if (ad !== bd) return ad - bd
    return a.name.localeCompare(b.name)
  })
}

export function LeftNav(props: LeftNavProps) {
  const { t } = props
  const libraryBases = useMemo(() => props.overviewBases.filter((b) => b.cls !== 'memory'), [props.overviewBases])
  const memoryBases = useMemo(() => props.overviewBases.filter((b) => b.cls === 'memory'), [props.overviewBases])
  // Tree & flat caches keyed by `${kbName}\n${path}`
  const [dirs, setDirs] = useState<Record<string, DirState>>({})
  const [expandedDirs, setExpandedDirs] = useState<Record<string, boolean>>({})
  const [fileFilter, setFileFilter] = useState('')
  const [debouncedFilter, setDebouncedFilter] = useState('')
  const [flat, setFlat] = useState<Record<string, FlatState>>({})
  const [unresolvedMap, setUnresolvedMap] = useState<Record<string, { data?: UnresolvedValue; loading?: boolean; error?: string }>>({})
  const [showAllUnresolved, setShowAllUnresolved] = useState(false)
  const [expandedConcept, setExpandedConcept] = useState<string | null>(null)
  const [syncing, setSyncing] = useState(false)

  useEffect(() => {
    if (!props.treeRefreshToken || !props.selectedBase) return
    void loadDir(props.selectedBase, '', 0, false)
    setFlat((prev) => {
      const next = { ...prev }
      delete next[props.selectedBase!]
      return next
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [props.treeRefreshToken])

  // Host kb local state
  const [kbFilter, setKbFilter] = useState('')
  const [kbSort, setKbSort] = useState<'title' | 'recent'>('title')
  const [clustersOpen, setClustersOpen] = useState(true)

  const dirKey = (kb: string, path: string) => `${kb}\n${path}`

  const loadDir = useCallback(async (kbName: string, path: string, offset = 0, append = false) => {
    const key = dirKey(kbName, path)
    setDirs((prev) => ({
      ...prev,
      [key]: {
        entries: append && prev[key] ? prev[key].entries : (prev[key]?.entries || []),
        total: prev[key]?.total ?? 0,
        loading: true,
        loaded: prev[key]?.loaded ?? false,
        error: undefined,
      },
    }))
    try {
      const res = await api.pagesDir(kbName, path, offset, 300)
      setDirs((prev) => {
        const old = append ? prev[key]?.entries || [] : []
        const seen = new Set(old.map((e) => e.path))
        const merged = [...old, ...res.entries.filter((e) => !seen.has(e.path))]
        return {
          ...prev,
          [key]: {
            entries: merged,
            total: typeof res.total === 'number' ? res.total : merged.length,
            loading: false,
            loaded: true,
          },
        }
      })
    } catch (err) {
      if (isAbortError(err)) return
      const msg = err instanceof Error ? err.message : String(err)
      setDirs((prev) => ({
        ...prev,
        [key]: {
          entries: prev[key]?.entries || [],
          total: prev[key]?.total || 0,
          loading: false,
          loaded: prev[key]?.loaded || false,
          error: msg,
        },
      }))
    }
  }, [])

  // Load root dir when base selected / files view active
  useEffect(() => {
    if (!props.selectedBase || props.sourceTab !== 'libraries' || props.libSubView !== 'files') return
    const key = dirKey(props.selectedBase, '')
    setDirs((prev) => {
      if (prev[key]?.loaded || prev[key]?.loading) return prev
      return prev
    })
    if (!dirs[key]?.loaded && !dirs[key]?.loading) {
      void loadDir(props.selectedBase, '', 0, false)
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [props.selectedBase, props.sourceTab, props.libSubView, loadDir])

  useEffect(() => {
    const timer = setTimeout(() => setDebouncedFilter(fileFilter), 250)
    return () => clearTimeout(timer)
  }, [fileFilter])

  // Load flat index when filter text non-empty
  useEffect(() => {
    const q = debouncedFilter.trim()
    const kb = props.selectedBase
    if (!q || !kb) return
    setFlat((prev) => {
      if (prev[kb]?.loaded || prev[kb]?.loading) return prev
      return prev
    })
    if (!flat[kb]?.loaded && !flat[kb]?.loading) {
      setFlat((prev) => ({
        ...prev,
        [kb]: { files: prev[kb]?.files || [], truncated: prev[kb]?.truncated || false, loading: true, loaded: false },
      }))
      api.pagesFlat(kb, 2000)
        .then((res) => {
          setFlat((prev) => ({
            ...prev,
            [kb]: { files: res.files || [], truncated: Boolean(res.truncated), loading: false, loaded: true },
          }))
        })
        .catch((err) => {
          setFlat((prev) => ({
            ...prev,
            [kb]: { files: prev[kb]?.files || [], truncated: false, loading: false, loaded: false, error: err instanceof Error ? err.message : String(err) },
          }))
        })
    }
  }, [debouncedFilter, props.selectedBase, flat])

  // Load unresolved when Links subview active
  useEffect(() => {
    const kb = props.selectedBase
    if (!kb || props.sourceTab !== 'libraries' || props.libSubView !== 'links') return
    const entry = unresolvedMap[kb]
    if (entry?.data || entry?.loading) return
    setUnresolvedMap((prev) => ({ ...prev, [kb]: { ...prev[kb], loading: true, error: undefined } }))
    api.unresolved(kb, 300)
      .then((res) => setUnresolvedMap((prev) => ({ ...prev, [kb]: { data: res, loading: false } })))
      .catch((err) => setUnresolvedMap((prev) => ({ ...prev, [kb]: { loading: false, error: err instanceof Error ? err.message : String(err) } })))
  }, [props.selectedBase, props.sourceTab, props.libSubView, unresolvedMap])

  // Ensure orient on Start view
  useEffect(() => {
    const kb = props.selectedBase
    if (!kb || props.sourceTab !== 'libraries' || props.libSubView !== 'start') return
    const cached = props.orientCache[kb]
    if (!cached?.data && !cached?.loading && !cached?.error) props.onEnsureOrient(kb)
  }, [props.selectedBase, props.sourceTab, props.libSubView, props.orientCache, props.onEnsureOrient])

  useEffect(() => {
    setExpandedConcept(null)
  }, [props.selectedBase])

  const toggleDir = (path: string) => {
    const kb = props.selectedBase
    if (!kb) return
    const key = `${kb}::${path}`
    const next = !expandedDirs[key]
    setExpandedDirs((prev) => ({ ...prev, [key]: next }))
    if (next) {
      const st = dirs[dirKey(kb, path)]
      if (!st?.loaded && !st?.loading) void loadDir(kb, path, 0, false)
    }
  }

  const handleSyncClick = async () => {
    if (!props.selectedBase || syncing) return
    setSyncing(true)
    try {
      await props.onSyncBase(props.selectedBase)
    } finally {
      setSyncing(false)
    }
  }

  const renderTreeLevel = (kbName: string, path: string, depth: number): React.ReactNode => {
    const st = dirs[dirKey(kbName, path)]
    if (!st && path !== '') return null
    const entries = sortEntries(st?.entries || [])
    return (
      <div role={path === '' ? undefined : 'group'}>
        {entries.map((entry) => {
          if (isDirEntry(entry)) {
            const expKey = `${kbName}::${entry.path}`
            const expanded = Boolean(expandedDirs[expKey])
            const childKey = dirKey(kbName, entry.path)
            const childState = dirs[childKey]
            return (
              <div key={entry.path}>
                <button
                  type="button"
                  className="kbx-tree-row"
                  aria-expanded={expanded}
                  aria-label={expanded ? t('collapseDir', { name: entry.name }) : t('expandDir', { name: entry.name })}
                  title={entry.path}
                  style={{ paddingLeft: 6 + depth * 14 }}
                  onClick={() => toggleDir(entry.path)}
                >
                  <span className="kbx-chevron">
                    <Icon name={expanded ? 'chevron-down' : 'chevron-right'} size={13} />
                  </span>
                  <span className="kbx-row-icon"><Icon name={expanded ? 'folder-open' : 'folder'} size={14} /></span>
                  <span className="kbx-dir-label">{entry.name}</span>
                  {childState?.loading ? <Spinner label={t('loading')} size={11} /> : null}
                </button>
                {expanded ? (
                  <div>
                    {childState?.error ? (
                      <div style={{ paddingLeft: 18 + depth * 14, paddingRight: 8 }}>
                        <ErrorBanner
                          message={childState.error}
                          tone="warn"
                          onRetry={() => void loadDir(kbName, entry.path, 0, false)}
                          retryLabel={t('retry')}
                        />
                      </div>
                    ) : null}
                    {childState?.loaded && childState.entries.length === 0 && !childState.loading ? (
                      <div className="kbx-small kbx-muted" style={{ padding: '3px 8px 3px', marginLeft: 18 + depth * 14 }}>{t('emptyDirectory')}</div>
                    ) : null}
                    {renderTreeLevel(kbName, entry.path, depth + 1)}
                    {childState && childState.entries.length < childState.total ? (
                      <div style={{ marginLeft: 22 + depth * 14, padding: '2px 0 4px' }}>
                        <Button
                          size="sm"
                          variant="ghost"
                          loading={childState.loading}
                          loadingLabel={t('loading')}
                          onClick={() => void loadDir(kbName, entry.path, childState.entries.length, true)}
                        >
                          {t('loadMore')}
                        </Button>
                      </div>
                    ) : null}
                  </div>
                ) : null}
              </div>
            )
          }
          const isActive = props.activePagePath === entry.path && props.activeBase === kbName
          return (
            <button
              type="button"
              key={entry.path}
              className={`kbx-tree-row${isActive ? ' kbx-tree-row-active' : ''}`}
              aria-current={isActive ? 'page' : undefined}
              aria-label={t('openPageLabel', { name: entry.name })}
              title={entry.path}
              style={{ paddingLeft: 24 + depth * 14 }}
              onClick={() => props.onOpenPage(kbName, entry.path)}
            >
              <span className="kbx-row-icon"><Icon name="file" size={13} /></span>
              <span className="kbx-file-label">{stripMdExt(entry.name)}</span>
            </button>
          )
        })}
      </div>
    )
  }

  const renderFilesView = () => {
    const kb = props.selectedBase
    if (!kb) {
      return <EmptyState title={t('selectBaseHint')} icon="folder" />
    }
    const rootState = dirs[dirKey(kb, '')]
    const flatState = flat[kb]
    const hasFilter = debouncedFilter.trim().length > 0

    if (hasFilter) {
      if (flatState?.loading && !flatState?.loaded) {
        return (
          <div className="kbx-empty">
            <Spinner label={t('loading')} size={18} />
          </div>
        )
      }
      if (flatState?.error) {
        return (
          <div style={{ padding: 8 }}>
            <ErrorBanner message={flatState.error} retryLabel={t('retry')} onRetry={() => {
              setFlat((prev) => {
                const next = { ...prev }
                delete next[kb]
                return next
              })
            }} />
          </div>
        )
      }
      const res = filterFlatFiles(flatState?.files || [], debouncedFilter, 200)
      return (
        <div>
          <div className="kbx-small kbx-muted" style={{ padding: '6px 8px' }}>
            {res.limitReached
              ? t('matchingFilesTruncated', { shown: res.items.length, count: res.totalMatches })
              : t('matchingFiles', { count: res.totalMatches })}
            {flatState?.truncated ? <div>{t('flatIndexTruncated')}</div> : null}
          </div>
          {res.items.length === 0 ? (
            <EmptyState title={t('noMatchingFiles')} icon="search" />
          ) : (
            res.items.map((file: { path: string; name: string }) => {
              const isActive = props.activePagePath === file.path && props.activeBase === kb
              return (
                <button
                  type="button"
                  key={file.path}
                  className={`kbx-tree-row${isActive ? ' kbx-tree-row-active' : ''}`}
                  aria-current={isActive ? 'page' : undefined}
                  title={file.path}
                  onClick={() => props.onOpenPage(kb, file.path)}
                >
                  <span className="kbx-row-icon"><Icon name="file" size={13} /></span>
                  <span className="kbx-file-label">{stripMdExt(file.path)}</span>
                </button>
              )
            })
          )}
        </div>
      )
    }

    return (
      <div>
        {rootState?.error ? (
          <div style={{ padding: '4px 6px' }}>
            <ErrorBanner
              message={rootState.error}
              onRetry={() => void loadDir(kb, '', 0, false)}
              retryLabel={t('retry')}
            />
          </div>
        ) : null}
        {rootState?.loading && !rootState.loaded ? (
          <div className="kbx-row" style={{ padding: 10, gap: 8 }}>
            <Spinner label={t('loading')} size={14} />
            <span className="kbx-small kbx-muted">{t('loading')}</span>
          </div>
        ) : null}
        {rootState?.loaded && rootState.entries.length === 0 ? (
          <EmptyState title={t('emptyDirectory')} icon="folder" />
        ) : null}
        {renderTreeLevel(kb, '', 0)}
        {rootState && rootState.entries.length < rootState.total ? (
          <div style={{ padding: '4px 10px' }}>
            <Button
              size="sm"
              variant="ghost"
              loading={rootState.loading}
              loadingLabel={t('loading')}
              onClick={() => void loadDir(kb, '', rootState.entries.length, true)}
            >
              {t('loadMore')}
            </Button>
          </div>
        ) : null}
      </div>
    )
  }

  const renderStartView = () => {
    const kb = props.selectedBase
    if (!kb) return <EmptyState title={t('selectBaseHint')} icon="folder" />
    const oc = props.orientCache[kb]
    if (oc?.loading && !oc.data) {
      return (
        <div className="kbx-empty">
          <Spinner label={t('loading')} size={20} />
        </div>
      )
    }
    if (oc?.error && !oc.data) {
      return (
        <div style={{ padding: 8 }}>
          <ErrorBanner message={oc.error} retryLabel={t('retry')} onRetry={() => props.onEnsureOrient(kb, true)} />
        </div>
      )
    }
    const data = oc?.data
    if (!data) return <EmptyState title={t('selectBaseHint')} icon="folder" />

    const concepts = data.discovery.topConcepts?.length
      ? data.discovery.topConcepts.slice(0, 16)
      : (data.discovery.catalog || []).slice(0, 12)
    const status = data.discovery.status || '—'
    const showDiscoveryHint = data.discovery.status !== 'ready' || (concepts.length === 0 && data.entrypoints.length === 0)
    const expandedConceptObj = concepts.find((c) => c.key === expandedConcept) || null

    return (
      <div style={{ paddingBottom: 12 }}>
        {showDiscoveryHint ? (
          <div className="kbx-banner kbx-banner-info" style={{ margin: '6px 8px' }}>
            <div className="kbx-banner-body">{t('discoveryUnavailable', { status })}</div>
          </div>
        ) : null}

        <div className="kbx-section-label">{t('entryPoints')}</div>
        <div className="kbx-small kbx-muted" style={{ padding: '0 8px 4px', fontSize: 11 }}>{t('startEntryPointHint')}</div>
        {data.entrypoints.length === 0 ? (
          <EmptyState title={t('startEmpty')} icon="file" />
        ) : (
          data.entrypoints.map((ep) => (
            <button
              type="button"
              key={ep.ref || ep.path}
              className="kbx-ep-row"
              onClick={() => props.onOpenRef(ep.ref)}
              title={ep.path}
            >
              <span style={{ fontWeight: 500, fontSize: 13 }}>{ep.title || ep.path}</span>
              <span className="kbx-mono kbx-muted kbx-ellipsis" style={{ fontSize: 11 }}>{ep.path}</span>
              <span className="kbx-small kbx-muted" style={{ fontSize: 11 }}>
                {t('metricsInOut', { inbound: ep.inboundLinks, outbound: ep.outboundLinks })} · {t('scoreLabel', { score: Number(ep.score || 0).toFixed(1) })}
              </span>
            </button>
          ))
        )}

        {concepts.length > 0 ? (
          <>
            <div className="kbx-row" style={{ justifyContent: 'space-between', padding: '10px 8px 4px' }}>
              <div className="kbx-section-label" style={{ padding: 0 }}>{t('topConcepts')}</div>
              <Button size="sm" variant="ghost" onClick={() => props.onOpenGraph(kb)}>{t('openFullGraph')}</Button>
            </div>
            <div className="kbx-row kbx-wrap" style={{ padding: '4px 8px', alignItems: 'flex-start' }}>
              {concepts.map((c) => (
                <button
                  type="button"
                  key={c.key}
                  className="kbx-chip"
                  aria-pressed={expandedConcept === c.key}
                  onClick={() => setExpandedConcept((prev) => (prev === c.key ? null : c.key))}
                  title={`${c.label} (${t('pagesShort', { count: c.pageCount })})`}
                >
                  <span>{c.label}</span>
                  <span className="kbx-muted kbx-tiny">{c.pageCount}</span>
                </button>
              ))}
            </div>
            {expandedConceptObj ? (
              <div className="kbx-concept-card">
                <div style={{ fontWeight: 600, fontSize: 13 }}>{expandedConceptObj.label}</div>
                <div className="kbx-small kbx-muted">
                  {t('pagesShort', { count: expandedConceptObj.pageCount })}
                  {expandedConceptObj.score !== undefined ? ` · ${t('scoreLabel', { score: Number(expandedConceptObj.score).toFixed(2) })}` : ''}
                </div>
                <div style={{ display: 'flex', flexDirection: 'column', gap: 2 }}>
                  {(expandedConceptObj.pagePaths || []).slice(0, 10).map((pp) => (
                    <button
                      type="button"
                      key={pp}
                      className="kbx-path-chip"
                      onClick={() => props.onOpenPage(kb, pp)}
                      title={t('openPageFromConcept', { path: pp })}
                    >
                      <Icon name="file" size={12} />
                      <span className="kbx-ellipsis">{stripMdExt(pp)}</span>
                    </button>
                  ))}
                </div>
                <div>
                  <Button size="sm" variant="default" onClick={() => props.onSearchConceptInBase(kb, expandedConceptObj.key)}>
                    {t('searchThisConcept')}
                  </Button>
                </div>
              </div>
            ) : null}
          </>
        ) : null}
      </div>
    )
  }

  const renderLinksView = () => {
    const kb = props.selectedBase
    if (!kb) return <EmptyState title={t('selectBaseHint')} icon="folder" />
    const entry = unresolvedMap[kb]
    if (entry?.loading && !entry.data) {
      return <div className="kbx-empty"><Spinner label={t('loading')} size={20} /></div>
    }
    if (entry?.error && !entry.data) {
      return (
        <div style={{ padding: 8 }}>
          <ErrorBanner message={entry.error} retryLabel={t('retry')} onRetry={() => {
            setUnresolvedMap((prev) => {
              const next = { ...prev }
              delete next[kb]
              return next
            })
          }} />
        </div>
      )
    }
    const items = entry?.data?.items || []
    const internalItems = items.filter((it) => !it.isExternal)
    const shown = showAllUnresolved ? items : internalItems
    const refreshUnresolved = () => {
      setUnresolvedMap((prev) => {
        const next = { ...prev }
        delete next[kb]
        return next
      })
    }

    return (
      <div style={{ padding: 8 }}>
        <div className="kbx-small kbx-muted" style={{ padding: '2px 2px 6px' }}>{t('unresolvedTitle')}</div>
        <div className="kbx-row" style={{ flexWrap: 'wrap', marginBottom: 6, justifyContent: 'space-between' }}>
          <div className="kbx-row">
            <Button size="sm" aria-pressed={!showAllUnresolved} onClick={() => setShowAllUnresolved(false)}>
              {t('internalBroken', { count: internalItems.length })}
            </Button>
            <Button size="sm" aria-pressed={showAllUnresolved} onClick={() => setShowAllUnresolved(true)}>
              {t('allLinksCount', { count: items.length })}
            </Button>
          </div>
          <IconButton icon="refresh" label={t('refresh')} size={14} onClick={refreshUnresolved} />
        </div>
        {shown.length === 0 ? (
          !showAllUnresolved ? (
            <EmptyState title={t('noUnresolvedInternal')} hint={t('noUnresolvedInternalHint')} icon="check" />
          ) : (
            <EmptyState title={t('noUnresolvedAll')} hint={t('unresolvedEmptyHint')} icon="search" />
          )
        ) : (
          shown.map((item, i) => (
            <div key={`${item.sourcePath}:${item.target}:${item.line ?? i}`} className="kbx-unres-card">
              <div className="kbx-row" style={{ justifyContent: 'space-between', alignItems: 'flex-start' }}>
                <button
                  type="button"
                  className="kbx-link-btn kbx-mono"
                  style={{ fontSize: 12, fontWeight: 500, flex: 1, minWidth: 0, wordBreak: 'break-all' }}
                  title={t('openSourcePage', { path: item.sourcePath })}
                  onClick={() => props.onOpenPage(kb, item.sourcePath)}
                >
                  {item.sourcePath}
                </button>
                {item.isExternal ? <Badge variant="neutral">{t('externalUncheckedBadge')}</Badge> : null}
              </div>
              <div className="kbx-mono kbx-muted kbx-ellipsis" title={item.target} style={{ fontSize: 11 }}>{item.target}</div>
              <div className="kbx-row kbx-small kbx-muted kbx-wrap">
                {item.label ? <span>{item.label}</span> : null}
                {item.line != null ? <Badge variant="neutral">{t('lineLabel', { line: item.line })}</Badge> : null}
              </div>
              {item.context ? <div className="kbx-small kbx-muted kbx-clamp-2" title={item.context}>{item.context}</div> : null}
            </div>
          ))
        )}
      </div>
    )
  }

  const renderLibraries = () => (
    <div className="kbx-scroll" style={{ flex: 1, display: 'flex', flexDirection: 'column', minHeight: 0 }}>
      <div className="kbx-nav-list" style={{ flex: props.selectedBase ? '0 0 auto' : 1, maxHeight: props.selectedBase ? 230 : undefined, overflowY: 'auto' }}>
        {libraryBases.length === 0 ? (
          <div className="kbx-small kbx-muted" style={{ padding: 10 }}>{t('noLibraryBases')}</div>
        ) : (
          libraryBases.map((base) => {
            const active = props.selectedBase === base.name
            const synced = base.sourceStatus === 'synced'
            return (
              <button
                type="button"
                key={base.name}
                className={`kbx-tree-row${active ? ' kbx-tree-row-active' : ''}`}
                aria-pressed={active}
                onClick={() => props.onSelectBase(base.name)}
                title={base.lastRevision ? `${base.sourceStatus || ''} · ${base.lastRevision}` : (base.sourceStatus || base.name)}
              >
                <span className={`kbx-dot ${synced ? 'kbx-dot-success' : 'kbx-dot-warn'}`} />
                <span className="kbx-row-icon"><Icon name="book" size={14} /></span>
                <span className="kbx-base-row-title">{base.name}</span>
                <Badge variant="neutral">{formatNumber(base.pageCount)}</Badge>
              </button>
            )
          })
        )}
      </div>

      {props.selectedBase ? (
        <>
          <div className="kbx-subnav" style={{ justifyContent: 'space-between' }}>
            <div className="kbx-row" style={{ gap: 3 }}>
              {(['files', 'start', 'links'] as LibSubView[]).map((v) => (
                <Button
                  key={v}
                  size="sm"
                  variant="ghost"
                  aria-pressed={props.libSubView === v}
                  onClick={() => props.onLibSubViewChange(v)}
                >
                  {v === 'files' ? t('libViewFiles') : v === 'start' ? t('libViewStart') : t('libViewLinks')}
                </Button>
              ))}
              <Button size="sm" variant="ghost" onClick={() => props.onOpenGraph(props.selectedBase!)}>
                {t('openGraph')}
              </Button>
            </div>
            <Button
              size="sm"
              variant="ghost"
              loading={syncing}
              loadingLabel={t('syncing')}
              leftIcon="refresh"
              title={t('syncBase')}
              onClick={() => void handleSyncClick()}
            >
              {t('syncShort')}
            </Button>
          </div>

          {props.libSubView === 'files' ? (
            <>
              <div className="kbx-nav-filter-row">
                <input
                  type="search"
                  className="kbx-input"
                  value={fileFilter}
                  onChange={(e) => setFileFilter(e.target.value)}
                  placeholder={t('filterFilesPlaceholder')}
                  aria-label={t('filterFilesPlaceholder')}
                />
              </div>
              <div className="kbx-scroll" style={{ flex: 1 }}>
                {renderFilesView()}
              </div>
            </>
          ) : (
            <div className="kbx-scroll" style={{ flex: 1 }}>
              {props.libSubView === 'start' ? renderStartView() : renderLinksView()}
            </div>
          )}
        </>
      ) : (
        <EmptyState title={t('selectBaseHint')} icon="book" />
      )}
    </div>
  )

  const renderMemory = () => (
    <div className="kbx-scroll" style={{ flex: 1 }}>
      <div style={{ padding: 8 }}>
        <div className="kbx-small kbx-muted" style={{ margin: '2px 2px 10px' }}>{t('memoryBanner')}</div>

        <div style={{ display: 'flex', flexDirection: 'column', gap: 6, marginBottom: 10 }}>
          <label className="kbx-small kbx-muted" style={{ display: 'flex', flexDirection: 'column', gap: 3 }}>
            <span>{t('projectLabel')}</span>
            <select className="kbx-select" style={{ maxWidth: '100%', width: '100%' }} value={props.memProject} onChange={(e) => props.onMemProjectChange(e.target.value)}>
              <option value="">{t('allProjects')}</option>
              {props.projects.map((p) => <option key={p.slug} value={p.slug}>{p.name || p.slug}</option>)}
            </select>
          </label>
          <label className="kbx-small kbx-muted" style={{ display: 'flex', flexDirection: 'column', gap: 3 }}>
            <span>{t('engineLabel')}</span>
            <select className="kbx-select" style={{ maxWidth: '100%', width: '100%' }} value={props.memEngine} onChange={(e) => props.onMemEngineChange(e.target.value)}>
              <option value="">{t('allEngines')}</option>
              <option value="dsh">dsh</option>
              <option value="codex">codex</option>
              <option value="pi">pi</option>
              <option value="omp">omp</option>
            </select>
          </label>
        </div>

        <div className="kbx-row" style={{ justifyContent: 'space-between', padding: '0 2px 4px' }}>
          <strong style={{ fontSize: 13 }}>{t('sessionWake')}</strong>
          <Button size="sm" variant="ghost" loading={props.wakeLoading} loadingLabel={t('loading')} onClick={props.onRefreshWake} leftIcon="refresh">
            {t('refresh')}
          </Button>
        </div>

        {props.wakeError ? (
          <div>
            <ErrorBanner message={props.wakeError} onRetry={props.onRefreshWake} retryLabel={t('retry')} />
            <div className="kbx-small kbx-muted" style={{ padding: '0 4px 8px' }}>{t('memoryTokenNote')}</div>
          </div>
        ) : props.wakeLoading && !props.wakeData ? (
          <div className="kbx-empty"><Spinner label={t('loading')} size={18} /></div>
        ) : props.wakeData ? (
          <div className="kbx-wake-card" style={{ padding: 2 }}>
            <div className="kbx-small kbx-muted" style={{ marginBottom: 8 }}>
              {t('wakeSummary', { returned: props.wakeData.returned, total: props.wakeData.totalTurns, base: props.wakeData.base })}
            </div>
            {props.wakeData.entries.length === 0 ? (
              <EmptyState
                title={t('wakeEmpty')}
                hint={t('wakeEmptyHint')}
                actionLabel={t('searchMemory')}
                onAction={() => props.onScopeSearchMemory({ project: props.memProject || undefined, engine: props.memEngine || undefined })}
              />
            ) : (
              props.wakeData.entries.map((entry, i) => {
                const isSummary = entry.tier === 'summary'
                const titleText = (entry.title || entry.ref).trim()
                const rawExcerpt = !isSummary && entry.excerpt ? entry.excerpt.trim() : ''
                const cleanExcerpt = rawExcerpt && rawExcerpt !== titleText && !rawExcerpt.startsWith(titleText.slice(0, 60))
                  ? rawExcerpt
                  : (!isSummary && entry.summary && entry.summary.trim() !== titleText ? entry.summary.trim() : '')
                const shortExcerpt = cleanExcerpt.length > 150 ? cleanExcerpt.slice(0, 150) + '…' : cleanExcerpt
                return (
                  <button
                    type="button"
                    key={entry.ref || `${entry.handle || 'turn'}-${i}`}
                    className="kbx-wake-row"
                    onClick={() => props.onOpenRef(entry.ref)}
                    title={entry.handle || entry.ref}
                  >
                    <div className="kbx-row" style={{ alignItems: 'flex-start' }}>
                      <Badge variant={isSummary ? 'neutral' : 'memory'}>{isSummary ? t('tierSummary') : t('tierTurn')}</Badge>
                      <span style={{ fontSize: 12, fontWeight: 500, lineHeight: 1.4, flex: 1 }}>{titleText}</span>
                    </div>
                    {shortExcerpt ? <div className="kbx-small kbx-muted">{shortExcerpt}</div> : null}
                  </button>
                )
              })
            )}
          </div>
        ) : null}

        <div style={{ marginTop: 12 }}>
          <div className="kbx-section-label" style={{ paddingLeft: 2 }}>{t('memoryBases')}</div>
          {memoryBases.length === 0 ? (
            <div className="kbx-small kbx-muted" style={{ padding: 6 }}>{t('noResults')}</div>
          ) : (
            memoryBases.map((base) => (
              <div key={base.name} style={{ marginBottom: 6 }}>
                <button
                  type="button"
                  className="kbx-tree-row"
                  onClick={() => props.onScopeSearchInMemoryBase(base.name)}
                  title={t('typeQueryForBase', { base: base.name })}
                >
                  <span className="kbx-row-icon"><Icon name="search" size={13} /></span>
                  <span className="kbx-base-row-title">{base.name}</span>
                  <Badge variant="memory">{base.boundaryType || 'memory'}</Badge>
                </button>
                <div className="kbx-small kbx-muted" style={{ padding: '0 8px 2px', display: 'flex', justifyContent: 'flex-end' }}>
                  <Button size="sm" variant="ghost" onClick={() => props.onScopeSearchInMemoryBase(base.name)}>
                    {t('searchInBase', { name: base.name })}
                  </Button>
                </div>
              </div>
            ))
          )}
        </div>
      </div>
    </div>
  )

  const renderHostKb = () => {
    if (props.kbCatalogLoading && !props.kbCatalog) {
      return <div className="kbx-empty" style={{ flex: 1 }}><Spinner label={t('loading')} size={22} /></div>
    }
    if (props.kbCatalogError || (props.kbCatalog && props.kbCatalog.available === false)) {
      const msg = props.kbCatalogError || props.kbCatalog?.error || t('kbUnavailable')
      return (
        <div className="kbx-scroll" style={{ flex: 1, padding: 10 }}>
          <ErrorBanner message={msg} onRetry={props.onRetryKbCatalog} retryLabel={t('retry')} />
          <EmptyState title={t('kbUnavailable')} actionLabel={t('retry')} onAction={props.onRetryKbCatalog} icon="alert" />
        </div>
      )
    }
    const cat = props.kbCatalog
    if (!cat) {
      return <div className="kbx-empty" style={{ flex: 1 }}><Button size="sm" onClick={props.onRetryKbCatalog}>{t('retry')}</Button></div>
    }

    const tokens = kbFilter.toLowerCase().split(/\s+/).filter(Boolean)
    const filtered = cat.docs.filter((d) => {
      if (props.kbTagFilter && !(d.tags || []).includes(props.kbTagFilter)) return false
      if (props.kbClusterFilter) {
        const cluster = cat.clusters.find((c) => c.key === props.kbClusterFilter)
        const ids = cluster ? [props.kbClusterFilter, cluster.clusterId] : [props.kbClusterFilter]
        if (!ids.some((id) => (d.clusterIds || []).includes(id))) return false
      }
      if (tokens.length === 0) return true
      const hay = [d.title, d.id, ...(d.tags || []), ...(d.aliases || [])].join('\n').toLowerCase()
      return tokens.every((tok) => hay.includes(tok))
    })
    const sorted = [...filtered].sort((a, b) => {
      if (kbSort === 'recent') return (b.mtime || 0) - (a.mtime || 0)
      return String(a.title || a.id).localeCompare(String(b.title || b.id))
    })
    const shownDocs = sorted.slice(0, 300)
    const topTags = cat.tags.slice(0, 30)
    const docCount = props.sharedKbDocCount ?? cat.docs.length

    return (
      <div className="kbx-scroll" style={{ flex: 1 }}>
        <div style={{ padding: '8px 10px 4px', display: 'flex', flexDirection: 'column', gap: 6 }}>
          <div className="kbx-row" style={{ justifyContent: 'space-between' }}>
            <strong style={{ fontSize: 13 }}>{t('kbDocsCount', { count: formatNumber(docCount) })}</strong>
            <IconButton icon="refresh" label={t('refresh')} size={13} onClick={props.onRetryKbCatalog} />
          </div>
          {cat.indexedAt ? (
            <div className="kbx-small kbx-muted">{t('kbIndexedAt', { time: formatDateTime(cat.indexedAt) })}</div>
          ) : null}
          <input
            type="search"
            className="kbx-input"
            value={kbFilter}
            onChange={(e) => setKbFilter(e.target.value)}
            placeholder={t('kbFilterPlaceholder')}
            aria-label={t('kbFilterPlaceholder')}
          />
          <div className="kbx-row">
            <Button size="sm" variant="ghost" aria-pressed={kbSort === 'title'} onClick={() => setKbSort('title')}>{t('sortTitle')}</Button>
            <Button size="sm" variant="ghost" aria-pressed={kbSort === 'recent'} onClick={() => setKbSort('recent')}>{t('sortRecent')}</Button>
          </div>
        </div>

        {topTags.length > 0 ? (
          <div style={{ padding: '4px 10px' }}>
            <div className="kbx-row" style={{ justifyContent: 'space-between' }}>
              <div className="kbx-section-label" style={{ paddingLeft: 0 }}>{t('tagsLabel')}</div>
              {props.kbTagFilter ? (
                <Button size="sm" variant="ghost" onClick={() => props.onKbTagFilterChange(null)}>{t('clearTagFilter')}</Button>
              ) : null}
            </div>
            <div className="kbx-row kbx-wrap" style={{ alignItems: 'flex-start', gap: 4 }}>
              {topTags.map((tg) => (
                <button
                  type="button"
                  key={tg.tag}
                  className="kbx-chip"
                  style={{ fontSize: 11, minHeight: 23, padding: '1px 8px' }}
                  aria-pressed={props.kbTagFilter === tg.tag}
                  onClick={() => props.onKbTagFilterChange(props.kbTagFilter === tg.tag ? null : tg.tag)}
                >
                  <span>{tg.tag}</span>
                  <span className="kbx-muted">{tg.count}</span>
                </button>
              ))}
            </div>
          </div>
        ) : null}

        {cat.clusters.length > 0 ? (
          <div style={{ padding: '4px 10px' }}>
            <button
              type="button"
              className="kbx-row"
              aria-expanded={clustersOpen}
              onClick={() => setClustersOpen((v) => !v)}
              style={{ background: 'transparent', border: 0, padding: '4px 0', cursor: 'pointer', width: '100%', justifyContent: 'space-between' }}
            >
              <span className="kbx-section-label" style={{ padding: 0 }}>{t('clustersLabel')} ({cat.clusters.length})</span>
              <Icon name={clustersOpen ? 'chevron-down' : 'chevron-right'} size={12} />
            </button>
            {clustersOpen ? (
              <div>
                {cat.clusters.map((cl) => (
                  <button
                    type="button"
                    key={cl.key}
                    className="kbx-cluster-row"
                    aria-pressed={props.kbClusterFilter === cl.key}
                    onClick={() => props.onKbClusterFilterChange(props.kbClusterFilter === cl.key ? null : cl.key)}
                    title={cl.label}
                  >
                    <span className="kbx-ellipsis">{cl.label || cl.key}</span>
                    <Badge variant="neutral">{cl.count}</Badge>
                  </button>
                ))}
              </div>
            ) : null}
          </div>
        ) : null}

        <div style={{ padding: '6px 10px 4px', display: 'flex', flexDirection: 'column', gap: 4 }}>
          <div className="kbx-small kbx-muted">{t('showingXofY', { shown: shownDocs.length, total: filtered.length })}</div>
          {shownDocs.length === 0 ? (
            <EmptyState title={t('noKbDocs')} icon="search" />
          ) : (
            shownDocs.map((d) => {
              const active = props.activeKbId === d.id
              return (
                <button
                  type="button"
                  key={d.id}
                  data-testid="kbx-kb-doc"
                  className={`kbx-tree-row${active ? ' kbx-tree-row-active' : ''}`}
                  style={{ height: 'auto', minHeight: 32, alignItems: 'flex-start', flexDirection: 'column', gap: 3, padding: '5px 8px' }}
                  aria-current={active ? 'page' : undefined}
                  onClick={() => props.onOpenKbDoc(d.id)}
                  title={d.title}
                >
                  <div className="kbx-row" style={{ width: '100%' }}>
                    <Badge variant={d.kind === 'note' ? 'brand' : 'neutral'}>{d.kind === 'note' ? t('noteKind') : t('sourceKind')}</Badge>
                    <span className="kbx-ellipsis" style={{ flex: 1, fontWeight: 500, fontSize: 12 }}>{d.title || d.id}</span>
                  </div>
                  {(d.tags || []).length > 0 ? (
                    <div className="kbx-small kbx-muted kbx-ellipsis" style={{ width: '100%', fontSize: 11 }}>
                      {(d.tags || []).slice(0, 4).join(' · ')}
                    </div>
                  ) : null}
                </button>
              )
            })
          )}
        </div>
      </div>
    )
  }

  return (
    <aside className="kbx-left" data-testid="kbx-left-nav" aria-label={t('title')}>
      <div className="kbx-left-top">
        <div className="kbx-row" style={{ justifyContent: 'space-between', marginBottom: 2 }}>
          <div className="kbx-seg" role="group" aria-label={t('title')} style={{ flex: 1 }}>
            <button
              type="button"
              className="kbx-seg-btn"
              data-testid="kbx-source-libraries"
              aria-pressed={props.sourceTab === 'libraries'}
              onClick={() => props.onSourceTabChange('libraries')}
            >
              {t('sourceLibraries')}
            </button>
            <button
              type="button"
              className="kbx-seg-btn"
              data-testid="kbx-source-memory"
              aria-pressed={props.sourceTab === 'memory'}
              onClick={() => props.onSourceTabChange('memory')}
            >
              {t('sourceMemory')}
            </button>
            <button
              type="button"
              className="kbx-seg-btn"
              data-testid="kbx-source-kb"
              aria-pressed={props.sourceTab === 'kb'}
              onClick={() => props.onSourceTabChange('kb')}
            >
              {t('sourceKb')}
            </button>
          </div>
          <IconButton icon="panel-left-close" label={t('collapseNav')} size={14} onClick={props.onCollapse} />
        </div>
      </div>

      {props.sourceTab === 'libraries' ? renderLibraries() : props.sourceTab === 'memory' ? renderMemory() : renderHostKb()}
    </aside>
  )
}
