import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import type {
  CenterView,
  DocValue,
  HistoryEntry,
  KbCatalogValue,
  KbWikilink,
  LibSubView,
  LinkItem,
  NormalizedLink,
  OpenArgs,
  OrientValue,
  OverviewValue,
  ScopeOption,
  SearchItem,
  SearchRequest,
  SearchValue,
  SourceTab,
  StatusValue,
  TFunc,
  WakeValue,
} from './types'
import { api, isAbortError } from './api'
import { CSS_TEXT } from './styles'
import { createFallbackT } from './locales'
import { Button, ErrorBanner, Icon, IconButton, copyTextToClipboard } from './components'
import { LeftNav, type OrientCacheEntry } from './LeftNav'
import { HomeView } from './HomeView'
import { SearchView } from './SearchView'
import { ReaderView, getDisplayMarkdown } from './ReaderView'
import { Inspector } from './Inspector'
import { GraphView } from './GraphView'
import { AskModal, JumpModal, StatusModal, SyncResultModal, type AskContext } from './modals'
import { extractHeadings, classifyHref } from './text-utils'
// @ts-ignore -- plain ESM JS module shared with tests
import { anchorFromUri } from './format.js'

const STORAGE_KEY = 'dsh.knowledge-explorer.ui.v1'

interface SavedUiState {
  sourceTab?: SourceTab
  selectedBase?: string | null
  lastOpen?: { openArgs: OpenArgs; label?: string } | null
  showInspector?: boolean
}

function readSavedUi(): SavedUiState | null {
  try {
    if (typeof localStorage === 'undefined') return null
    const raw = localStorage.getItem(STORAGE_KEY)
    if (!raw) return null
    const parsed = JSON.parse(raw)
    return parsed && typeof parsed === 'object' ? (parsed as SavedUiState) : null
  } catch {
    return null
  }
}

export interface KnowledgePanelProps {
  t?: TFunc
  /** Selects a main panel via ctx.layout.selectPanel (null -> chat). */
  onSelectPanel?: (panelId: string | null) => void
  /** Starts a new session draft with prompt via ctx.uiWorkspace; returns true on success. */
  startSessionDraft?: (prompt: string) => boolean
}

interface ToastItem {
  id: number
  text: string
}

function isDirPageEntry(e: { type: string }): boolean {
  const t = String(e.type || '').toLowerCase()
  return t === 'dir' || t === 'directory' || t === 'folder'
}

function labelFromArgs(args: OpenArgs): string {
  if (args.ref) return String(args.ref)
  if (args.path) return String(args.path)
  if (args.id) return String(args.id)
  return ''
}

function refKeyFromArgs(args: OpenArgs): string {
  if (args.ref) return `ref:${String(args.ref)}`
  if (args.kbName && args.path) return `page:${String(args.kbName)}:${String(args.path)}${args.anchor ? '#' + String(args.anchor) : ''}`
  if (args.id) return `kb:${String(args.id)}`
  return JSON.stringify(args)
}

function isEditableElement(el: EventTarget | null): boolean {
  if (!el || !(el instanceof HTMLElement)) return false
  const tag = el.tagName
  if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return true
  return Boolean(el.isContentEditable)
}

interface SessionCache {
  hist?: { items: HistoryEntry[]; index: number }
  searchResults?: SearchValue | null
  submittedQuery?: string
  submittedScopeLabel?: string
  searchInput?: string
  scopeOption?: ScopeOption
}
let sessionCache: SessionCache = {}

export function KnowledgePanel(props: KnowledgePanelProps) {
  const fallbackT = useMemo(() => createFallbackT(), [])
  const t: TFunc = props.t || fallbackT

  const savedRef = useRef<SavedUiState | null | undefined>(undefined)
  if (savedRef.current === undefined) savedRef.current = readSavedUi()
  const saved = savedRef.current

  const rootRef = useRef<HTMLDivElement | null>(null)
  const searchInputRef = useRef<HTMLInputElement | null>(null)
  const readerScrollRef = useRef<HTMLDivElement | null>(null)
  const markdownContainerRef = useRef<HTMLDivElement | null>(null)

  // Core data
  const [overview, setOverview] = useState<OverviewValue | null>(null)
  const [overviewLoading, setOverviewLoading] = useState(false)
  const [overviewError, setOverviewError] = useState<string | null>(null)

  const [kbCatalog, setKbCatalog] = useState<KbCatalogValue | null>(null)
  const [kbCatalogLoading, setKbCatalogLoading] = useState(false)
  const [kbCatalogError, setKbCatalogError] = useState<string | null>(null)

  // Left navigation state
  const [sourceTab, setSourceTab] = useState<SourceTab>(
    saved?.sourceTab && (saved.sourceTab === 'libraries' || saved.sourceTab === 'memory' || saved.sourceTab === 'kb') ? saved.sourceTab : 'libraries',
  )
  const [selectedBase, setSelectedBase] = useState<string | null>(saved?.selectedBase || null)
  const [libSubView, setLibSubView] = useState<LibSubView>('files')
  const [leftCollapsed, setLeftCollapsed] = useState(false)
  const [treeRefreshToken, setTreeRefreshToken] = useState(0)

  // Center view + reader + history
  const [view, setView] = useState<CenterView>('home')
  const [doc, setDoc] = useState<DocValue | null>(null)
  const [readerLoading, setReaderLoading] = useState(false)
  const [readerError, setReaderError] = useState<string | null>(null)
  const [lastOpenTargetLabel, setLastOpenTargetLabel] = useState('')
  const [showRaw, setShowRaw] = useState(false)
  const [showFullPage, setShowFullPage] = useState(true)
  const [highlightQuery, setHighlightQuery] = useState('')
  const [showInspector, setShowInspector] = useState<boolean>(() => {
    if (typeof saved?.showInspector === 'boolean') return saved.showInspector
    return typeof window !== 'undefined' ? window.innerWidth >= 1100 : true
  })
  const [hist, setHist] = useState<{ items: HistoryEntry[]; index: number }>(() => sessionCache.hist || { items: [], index: -1 })
  const [returnView, setReturnView] = useState<'search' | 'graph' | null>(null)
  const failedOpenRef = useRef<{ openArgs: OpenArgs; label: string } | null>(null)
  const pendingReturnViewRef = useRef<'search' | 'graph' | null>(null)
  const initialCachedHistCountRef = useRef(sessionCache.hist?.items.length || 0)
  const [savedLastOpen, setSavedLastOpen] = useState<SavedUiState['lastOpen']>(saved?.lastOpen || null)
  const [restoreWarning, setRestoreWarning] = useState(false)
  const [selectionBar, setSelectionBar] = useState<string | null>(null)

  const readAbortRef = useRef<AbortController | null>(null)
  const lastOpenArgsRef = useRef<OpenArgs | null>(saved?.lastOpen?.openArgs || null)

  // Search state
  const [searchInput, setSearchInput] = useState(() => sessionCache.searchInput || '')
  const [scopeOption, setScopeOption] = useState<ScopeOption>(() => sessionCache.scopeOption || 'all-sources')
  const scopeTouchedRef = useRef(false)
  const [kbSearchMode, setKbSearchMode] = useState<'bm25' | 'keyword'>('bm25')
  const [memoryBaseName, setMemoryBaseName] = useState<string | null>(null)
  const [submittedQuery, setSubmittedQuery] = useState(() => sessionCache.submittedQuery || '')
  const [submittedScopeLabel, setSubmittedScopeLabel] = useState(() => sessionCache.submittedScopeLabel || '')
  const [searchResults, setSearchResults] = useState<SearchValue | null>(() => sessionCache.searchResults || null)
  const [searchLoading, setSearchLoading] = useState(false)
  const [searchError, setSearchError] = useState<string | null>(null)
  const [lastSearchReq, setLastSearchReq] = useState<{ body: SearchRequest; label: string; query: string } | null>(null)
  const searchAbortRef = useRef<AbortController | null>(null)

  // Memory wake & filters
  const [memProject, setMemProject] = useState('')
  const [memEngine, setMemEngine] = useState('')
  const [wakeData, setWakeData] = useState<WakeValue | null>(null)
  const [wakeLoading, setWakeLoading] = useState(false)
  const [wakeError, setWakeError] = useState<string | null>(null)
  const wakeAbortRef = useRef<AbortController | null>(null)

  // Orient cache
  const [orientCache, setOrientCache] = useState<Record<string, OrientCacheEntry>>({})
  const orientCacheRef = useRef(orientCache)
  orientCacheRef.current = orientCache
  const orientInflightRef = useRef<Record<string, Promise<OrientValue | null> | undefined>>({})
  const [graphBase, setGraphBase] = useState<string | null>(saved?.selectedBase || null)
  const [graphVisited, setGraphVisited] = useState(view === 'graph')

  // Host kb filters shared with reader chips
  const [kbTagFilter, setKbTagFilter] = useState<string | null>(null)
  const [kbClusterFilter, setKbClusterFilter] = useState<string | null>(null)

  // Modals & toasts
  const [jumpOpen, setJumpOpen] = useState(false)
  const [statusState, setStatusState] = useState<{ open: boolean; data: StatusValue | null; loading: boolean; error: string | null }>({
    open: false, data: null, loading: false, error: null,
  })
  const [askState, setAskState] = useState<{ open: boolean; mode: 'ask' | 'edit' | 'selection' | 'item'; context: AskContext | null }>({
    open: false, mode: 'ask', context: null,
  })
  const [syncModal, setSyncModal] = useState<{ open: boolean; baseName: string; result: Record<string, unknown> | null }>({
    open: false, baseName: '', result: null,
  })
  const [syncError, setSyncError] = useState<{ message: string; baseName: string } | null>(null)
  const [toasts, setToasts] = useState<ToastItem[]>([])
  const toastSeqRef = useRef(0)
  const toastTimersRef = useRef<Set<ReturnType<typeof setTimeout>>>(new Set())
  const flashTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  const pushToast = useCallback((text: string) => {
    const id = ++toastSeqRef.current
    setToasts((prev) => [...prev.slice(-3), { id, text }])
    const timer = setTimeout(() => {
      setToasts((prev) => prev.filter((x) => x.id !== id))
      toastTimersRef.current.delete(timer)
    }, 4200)
    toastTimersRef.current.add(timer)
  }, [])

  const dismissToast = useCallback((id: number) => {
    setToasts((prev) => prev.filter((x) => x.id !== id))
  }, [])

  useEffect(() => {
    return () => {
      readAbortRef.current?.abort()
      searchAbortRef.current?.abort()
      wakeAbortRef.current?.abort()
      for (const timer of toastTimersRef.current) clearTimeout(timer)
      toastTimersRef.current.clear()
      if (flashTimerRef.current) clearTimeout(flashTimerRef.current)
    }
  }, [])

  // Persist UI state debounced
  useEffect(() => {
    const timer = setTimeout(() => {
      try {
        if (typeof localStorage === 'undefined') return
        const payload: SavedUiState = {
          sourceTab,
          selectedBase,
          lastOpen: savedLastOpen,
          showInspector,
        }
        localStorage.setItem(STORAGE_KEY, JSON.stringify(payload))
      } catch {
        // ignore storage quota / disabled errors
      }
    }, 300)
    return () => clearTimeout(timer)
  }, [sourceTab, selectedBase, savedLastOpen, showInspector])

  // Keep session-level state across DSH main-panel unmount/remount (e.g. Ask-agent handoff).
  useEffect(() => {
    sessionCache = { hist, searchResults, submittedQuery, submittedScopeLabel, searchInput, scopeOption }
  }, [hist, searchResults, submittedQuery, submittedScopeLabel, searchInput, scopeOption])

  // Data loaders
  const loadOverview = useCallback(async (signal?: AbortSignal) => {
    setOverviewLoading(true)
    setOverviewError(null)
    try {
      const value = await api.overview(signal)
      if (signal?.aborted) return null
      setOverview(value)
      setOverviewLoading(false)
      return value
    } catch (err) {
      if (isAbortError(err) || signal?.aborted) return null
      setOverviewError(err instanceof Error ? err.message : String(err))
      setOverviewLoading(false)
      return null
    }
  }, [])

  const loadKbCatalog = useCallback(async (signal?: AbortSignal) => {
    setKbCatalogLoading(true)
    setKbCatalogError(null)
    try {
      const value = await api.kbCatalog(signal)
      if (signal?.aborted) return
      setKbCatalog(value)
      setKbCatalogLoading(false)
    } catch (err) {
      if (isAbortError(err) || signal?.aborted) return
      setKbCatalogError(err instanceof Error ? err.message : String(err))
      setKbCatalogLoading(false)
    }
  }, [])

  const loadWake = useCallback(async (project: string) => {
    wakeAbortRef.current?.abort()
    const ctrl = new AbortController()
    wakeAbortRef.current = ctrl
    setWakeLoading(true)
    setWakeError(null)
    try {
      const value = await api.wake({
        ...(project ? { project } : {}),
        maxLines: 24,
        maxBytes: 12000,
        verbatimLines: 6,
      }, ctrl.signal)
      if (ctrl.signal.aborted) return
      setWakeData(value)
      setWakeLoading(false)
    } catch (err) {
      if (isAbortError(err) || ctrl.signal.aborted) return
      setWakeError(err instanceof Error ? err.message : String(err))
      setWakeLoading(false)
    }
  }, [])

  const ensureOrient = useCallback((kbName: string, force = false): Promise<OrientValue | null> => {
    if (!kbName) return Promise.resolve(null)
    if (!force && orientInflightRef.current[kbName]) return orientInflightRef.current[kbName]
    if (!force && orientCacheRef.current[kbName]?.data) return Promise.resolve(orientCacheRef.current[kbName]!.data!)

    setOrientCache((prev) => ({
      ...prev,
      [kbName]: { data: prev[kbName]?.data, loading: true, error: undefined },
    }))
    const p = api.orient(kbName)
      .then((data) => {
        setOrientCache((prev) => ({ ...prev, [kbName]: { data, loading: false } }))
        return data
      })
      .catch((err) => {
        if (!isAbortError(err)) {
          setOrientCache((prev) => ({
            ...prev,
            [kbName]: { data: prev[kbName]?.data, loading: false, error: err instanceof Error ? err.message : String(err) },
          }))
        }
        return null
      })
      .finally(() => {
        delete orientInflightRef.current[kbName]
      })
    orientInflightRef.current[kbName] = p
    return p
  }, [])

  // Initial load on mount
  const didMountRef = useRef(false)
  useEffect(() => {
    if (didMountRef.current) return
    didMountRef.current = true
    const ctrl = new AbortController()

    const initialLoad = async () => {
      const ov = await loadOverview(ctrl.signal)
      if (ctrl.signal.aborted) return
      if (ov) {
        const libs = ov.bases.filter((b) => b.cls !== 'memory')
        setSelectedBase((prev) => {
          if (prev && libs.some((b) => b.name === prev)) return prev
          return libs[0]?.name || null
        })
        setGraphBase((prev) => prev || libs[0]?.name || null)
      }

      const savedOpen = savedRef.current?.lastOpen?.openArgs
      if (savedOpen && typeof savedOpen === 'object') {
        const hadCachedHist = initialCachedHistCountRef.current > 0
        const res = await openDocRef.current?.(savedOpen, { pushHistory: !hadCachedHist, label: savedRef.current?.lastOpen?.label })
        if (res && !res.ok && !res.aborted) {
          setRestoreWarning(true)
          setView('home')
        }
      }
    }
    void initialLoad()
    void loadKbCatalog(ctrl.signal)
    void loadWake('')

    return () => {
      ctrl.abort()
      didMountRef.current = false
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  // Wake refresh when project filter changes
  const firstProjectEffectRef = useRef(true)
  useEffect(() => {
    if (firstProjectEffectRef.current) {
      firstProjectEffectRef.current = false
      return
    }
    void loadWake(memProject)
  }, [memProject, loadWake])

  // Search scope changes ONLY via explicit user selection or Home/Search actions, never left-tab clicks.
  useEffect(() => {
    if (view === 'graph') setGraphVisited(true)
  }, [view])

  useEffect(() => {
    if (selectedBase) setGraphBase(selectedBase)
  }, [selectedBase])

  // Ensure orient loaded when Graph view shown
  useEffect(() => {
    if (view === 'graph') {
      const kb = graphBase || selectedBase
      if (kb) void ensureOrient(kb)
    }
  }, [view, graphBase, selectedBase, ensureOrient])

  // Scroll to anchor helper (container-scoped, escaped-free, flash highlight, retry once)
  const scrollToAnchor = useCallback((anchor: string) => {
    const targetAnchor = String(anchor || '').replace(/^#/, '')
    const container = readerScrollRef.current
    if (!targetAnchor || !container) return

    const attempt = (retryLeft: number) => {
      const nodes = Array.from(container.querySelectorAll<HTMLElement>('[data-anchor]'))
      const el = nodes.find((n) => n.getAttribute('data-anchor') === targetAnchor)
      if (el) {
        const top = el.getBoundingClientRect().top - container.getBoundingClientRect().top + container.scrollTop - 12
        const reduceMotion = typeof window !== 'undefined' && typeof window.matchMedia === 'function' && window.matchMedia('(prefers-reduced-motion: reduce)').matches
        container.scrollTo({ top: Math.max(0, top), behavior: reduceMotion ? 'auto' : 'smooth' })
        el.classList.remove('kbx-flash-anchor')
        void el.offsetWidth
        el.classList.add('kbx-flash-anchor')
        if (flashTimerRef.current) clearTimeout(flashTimerRef.current)
        flashTimerRef.current = setTimeout(() => { el.classList.remove('kbx-flash-anchor') }, 1700)
      } else if (retryLeft > 0) {
        setTimeout(() => attempt(retryLeft - 1), 55)
      }
    }
    attempt(2)
  }, [])

  // openDoc core (returns result object instead of throwing so modals can show inline errors)
  const openDoc = useCallback(async (openArgs: OpenArgs, opts?: {
    pushHistory?: boolean
    label?: string
    highlightQuery?: string
    fromRestore?: boolean
    commitOnSuccess?: boolean
    returnView?: 'search' | 'graph' | null
  }): Promise<{ ok: boolean; error?: string; aborted?: boolean }> => {
    readAbortRef.current?.abort()
    const ctrl = new AbortController()
    readAbortRef.current = ctrl

    const commitNow = !opts?.commitOnSuccess
    const fallbackLabel = opts?.label || labelFromArgs(openArgs)
    const rv = opts?.returnView !== undefined ? opts.returnView : pendingReturnViewRef.current
    pendingReturnViewRef.current = null

    if (commitNow) {
      setView('reader')
      setReaderLoading(true)
      setReaderError(null)
      setSelectionBar(null)
      setReturnView(rv || null)
    }

    try {
      const value = await api.read(openArgs, ctrl.signal)
      if (ctrl.signal.aborted) return { ok: false, aborted: true }

      setDoc(value)
      setView('reader')
      const hasSection = 'sectionContent' in value && Boolean(value.sectionContent)
      setShowFullPage(!hasSection)
      setHighlightQuery(opts?.highlightQuery || '')
      const label = opts?.label || ('title' in value ? value.title || '' : '') || fallbackLabel
      setLastOpenTargetLabel(label)
      lastOpenArgsRef.current = openArgs
      failedOpenRef.current = null
      setReaderError(null)
      setReturnView(rv || null)
      setSelectionBar(null)
      setSavedLastOpen({ openArgs: { ...openArgs }, label })

      // Keep left source tab and base aligned with the opened document's source.
      if (value.kind === 'kb') {
        setSourceTab('kb')
      } else if (value.kind === 'memory' || value.kind === 'thread') {
        setSourceTab('memory')
      } else if (value.kind === 'page' && value.cls !== 'memory') {
        setSourceTab('libraries')
        if (value.base) setSelectedBase(value.base)
      }

      if (opts?.pushHistory !== false) {
        const entry: HistoryEntry = {
          refKey: refKeyFromArgs(openArgs),
          openArgs: { ...openArgs },
          label: label || ('title' in value ? value.title || '' : ''),
          highlightQuery: opts?.highlightQuery || undefined,
        }
        setHist((prev) => {
          const items = prev.items.slice(0, prev.index + 1)
          if (items.length > 0 && items[items.length - 1].refKey === entry.refKey) {
            items[items.length - 1] = entry
          } else {
            items.push(entry)
            if (items.length > 200) items.shift()
          }
          return { items, index: items.length - 1 }
        })
      }

      setReaderLoading(false)
      return { ok: true }
    } catch (err) {
      if (isAbortError(err) || ctrl.signal.aborted) return { ok: false, aborted: true }
      const msg = err instanceof Error ? err.message : String(err)
      failedOpenRef.current = { openArgs: { ...openArgs }, label: fallbackLabel }
      if (commitNow) {
        // Keep previous doc visible (if any) and record failed args so Retry re-opens the failed target.
        setReaderError(msg)
        setLastOpenTargetLabel((prev) => prev || fallbackLabel)
        setReaderLoading(false)
        setView('reader')
      }
      return { ok: false, error: msg }
    }
  }, [])

  const openDocRef = useRef(openDoc)
  openDocRef.current = openDoc

  const openAgentKbRef = useCallback((ref: string, opts?: { highlightQuery?: string }) => {
    const r = String(ref || '').trim()
    if (!r) return
    if (r.startsWith('kb://')) {
      void openDoc({ source: 'kb', ref: r }, { label: r.slice(5), highlightQuery: opts?.highlightQuery })
      return
    }
    void openDoc({ source: 'agentkb', ref: r }, { label: r, highlightQuery: opts?.highlightQuery })
  }, [openDoc])

  const openAgentPage = useCallback((kbName: string, path: string, anchor?: string | null) => {
    const cleanPath = String(path || '').replace(/\/+$/, '') || String(path || '')
    if (!cleanPath || !kbName) return
    void openDoc({
      source: 'agentkb',
      kbName,
      path: cleanPath,
      ...(anchor ? { anchor } : {}),
    }, { label: cleanPath })
  }, [openDoc])

  const openKbDoc = useCallback((idOrRef: string, anchor?: string, fromId?: string) => {
    const raw = String(idOrRef || '').trim()
    if (!raw) return
    const cleanRef = raw.startsWith('kb://') ? raw.split('#')[0] : raw
    if (cleanRef.startsWith('kb://')) {
      void openDoc({
        source: 'kb',
        ref: cleanRef,
        ...(anchor ? { anchor } : {}),
      }, { label: cleanRef.slice(5) })
      return
    }
    void openDoc({
      source: 'kb',
      id: raw,
      ...(anchor ? { anchor } : {}),
      ...(fromId ? { fromId } : {}),
    }, { label: raw })
  }, [openDoc])

  const canBack = hist.index > 0
  const canForward = hist.index >= 0 && hist.index < hist.items.length - 1

  const goBack = useCallback(() => {
    if (hist.index <= 0) return
    const nextIndex = hist.index - 1
    const entry = hist.items[nextIndex]
    if (!entry) return
    setHist((prev) => ({ ...prev, index: nextIndex }))
    void openDoc(entry.openArgs, { pushHistory: false, label: entry.label, highlightQuery: entry.highlightQuery })
  }, [hist, openDoc])

  const goForward = useCallback(() => {
    if (hist.index < 0 || hist.index >= hist.items.length - 1) return
    const nextIndex = hist.index + 1
    const entry = hist.items[nextIndex]
    if (!entry) return
    setHist((prev) => ({ ...prev, index: nextIndex }))
    void openDoc(entry.openArgs, { pushHistory: false, label: entry.label, highlightQuery: entry.highlightQuery })
  }, [hist, openDoc])

  const goHome = useCallback(() => {
    setView('home')
    setSelectionBar(null)
  }, [])

  const selectPanelSafe = useCallback((panelId: string | null) => {
    if (props.onSelectPanel) {
      try { props.onSelectPanel(panelId) } catch { /* ignore */ }
    }
  }, [props.onSelectPanel])

  // Search execution
  const executeSearchBody = useCallback(async (body: SearchRequest, label: string, queryText: string) => {
    const q = queryText.trim()
    if (!q) return
    searchAbortRef.current?.abort()
    const ctrl = new AbortController()
    searchAbortRef.current = ctrl

    setSearchInput(queryText)
    setSubmittedQuery(q)
    setSubmittedScopeLabel(label)
    setLastSearchReq({ body, label, query: q })
    setSearchError(null)
    setSearchLoading(true)
    setView('search')
    setSelectionBar(null)

    try {
      const value = await api.search(body, ctrl.signal)
      if (ctrl.signal.aborted) return
      setSearchResults(value)
      setSearchLoading(false)
    } catch (err) {
      if (isAbortError(err) || ctrl.signal.aborted) return
      setSearchError(err instanceof Error ? err.message : String(err))
      setSearchLoading(false)
    }
  }, [])

  const effectiveScope: ScopeOption = scopeOption === 'current-base' && !selectedBase ? 'libraries' : scopeOption

  const scopeLabelFor = useCallback((sc: ScopeOption): string => {
    switch (sc) {
      case 'current-base': return t('scopeCurrentBase', { name: selectedBase || '' })
      case 'memory-base': return t('scopeCurrentBase', { name: memoryBaseName || '' })
      case 'libraries+memory': return t('scopeLibrariesMemory')
      case 'memory': return t('scopeMemory')
      case 'kb': return t('scopeKb')
      case 'all-sources': return t('scopeAllSources')
      default: return t('scopeLibraries')
    }
  }, [t, selectedBase, memoryBaseName])

  const executeSearch = useCallback(() => {
    const q = searchInput.trim()
    if (!q) {
      searchInputRef.current?.focus()
      return
    }
    const sc = effectiveScope
    let body: SearchRequest
    switch (sc) {
      case 'current-base':
        body = { source: 'agentkb', query: q, scope: 'base', kbName: selectedBase || undefined, limit: 20, perKbLimit: 8 }
        break
      case 'memory-base':
        body = { source: 'agentkb', query: q, scope: 'base', kbName: memoryBaseName || undefined, includeMemory: true, limit: 20, perKbLimit: 8 }
        break
      case 'libraries+memory':
        body = { source: 'agentkb', query: q, scope: 'all', includeMemory: true, limit: 20, perKbLimit: 8 }
        break
      case 'memory':
        body = {
          source: 'agentkb',
          query: q,
          scope: 'memory',
          includeMemory: true,
          limit: 20,
          perKbLimit: 8,
          ...(memProject ? { project: memProject } : {}),
          ...(memEngine ? { engine: memEngine } : {}),
        }
        break
      case 'kb':
        body = { source: 'kb', query: q, mode: kbSearchMode, limit: 20 }
        break
      case 'all-sources':
        body = { source: 'all', query: q, scope: 'all', includeMemory: true, limit: 20, perKbLimit: 8 }
        break
      default:
        body = { source: 'agentkb', query: q, scope: 'all', includeMemory: false, limit: 20, perKbLimit: 8 }
        break
    }
    void executeSearchBody(body, scopeLabelFor(sc), q)
  }, [searchInput, effectiveScope, selectedBase, memoryBaseName, memProject, memEngine, kbSearchMode, executeSearchBody, scopeLabelFor])

  const focusSearchWithScope = useCallback((sc: ScopeOption, opts?: { memBase?: string }) => {
    scopeTouchedRef.current = true
    setScopeOption(sc)
    if (opts?.memBase !== undefined) setMemoryBaseName(opts.memBase)
    else if (sc !== 'memory-base') setMemoryBaseName(null)
        setTimeout(() => {
      searchInputRef.current?.focus()
    }, 30)
  }, [])

  // Markdown & inspector link routing
  const displayMarkdown = useMemo(() => getDisplayMarkdown(doc, showFullPage), [doc, showFullPage])
  const outlineHeadings = useMemo(() => extractHeadings(displayMarkdown), [displayMarkdown])

  const handleOpenHref = useCallback((href: string, matchedLink?: LinkItem) => {
    const currentBase = doc && 'base' in doc ? doc.base : ''
    const currentPath = doc && 'path' in doc ? doc.path : ''
    const currentKbId = doc && doc.kind === 'kb' ? doc.id : ''

    if (matchedLink && !matchedLink.isExternal) {
      const m = matchedLink
      const mAnchor = m.anchor || anchorFromUri(m.targetRef || '') || null
      const samePage = m.kind === 'same_page_anchor'
        || (mAnchor && m.targetPath && m.targetPath === currentPath && (!m.targetKnowledgeBase || m.targetKnowledgeBase === currentBase))
        || (m.kind === 'same_page_anchor')
      if (samePage) {
        scrollToAnchor(mAnchor || href.replace(/^#/, ''))
        return
      }
      if (m.targetRef && m.targetRef.startsWith('kb://')) {
        openKbDoc(m.targetRef, m.anchor || undefined)
        return
      }
      if (m.targetPath && currentKbId === '') {
        openAgentPage(m.targetKnowledgeBase || currentBase, m.targetPath, m.anchor || undefined)
        return
      }
      if (m.targetRef) {
        openAgentKbRef(m.targetRef)
        return
      }
    }

    if (href.startsWith('#')) {
      scrollToAnchor(href.slice(1))
      return
    }
    if (href.startsWith('kb://')) {
      openKbDoc(href)
      return
    }

    const classified = classifyHref(currentPath, href)
    if (classified.kind === 'anchor') {
      scrollToAnchor(classified.anchor || '')
      return
    }
    if (classified.kind === 'ref' && classified.ref) {
      if (classified.ref.startsWith('kb://')) openKbDoc(classified.ref)
      else openAgentKbRef(classified.ref)
      return
    }
    if (classified.kind === 'page') {
      if (doc?.kind === 'kb') {
        openKbDoc(href, classified.anchor, doc.id)
        return
      }
      if (currentBase) {
        openAgentPage(currentBase, classified.path || href, classified.anchor)
        return
      }
    }
    // Last resort: try ref open so Host error/candidates surface in reader with Search instead.
    openAgentKbRef(href)
  }, [doc, scrollToAnchor, openKbDoc, openAgentPage, openAgentKbRef])

  const handleOpenWikilink = useCallback((w: KbWikilink) => {
    if (w.exists && w.resolvedId) {
      openKbDoc(w.resolvedId, w.anchor || undefined)
    } else {
      openKbDoc(w.target)
    }
  }, [openKbDoc])

  const handleNavigateInspectorLink = useCallback((link: NormalizedLink) => {
    if (link.isExternal) return
    if (doc?.kind === 'kb') {
      if (link.kbId) openKbDoc(link.kbId, link.anchor || undefined)
      else if (link.targetRef && link.targetRef.startsWith('kb://')) openKbDoc(link.targetRef, link.anchor || undefined)
      else openKbDoc(link.target)
      return
    }
    const base = doc && 'base' in doc ? doc.base : ''
    const curPath = doc && 'path' in doc ? doc.path : ''
    if (link.kind === 'same_page_anchor') {
      scrollToAnchor(link.anchor || anchorFromUri(link.targetRef || '') || link.target.replace(/^#/, ''))
      return
    }
    if (link.anchor && link.targetPath && link.targetPath === curPath && (!link.targetKnowledgeBase || link.targetKnowledgeBase === base)) {
      scrollToAnchor(link.anchor)
      return
    }
    if (link.targetPath && base) {
      openAgentPage(link.targetKnowledgeBase || base, link.targetPath, link.anchor || undefined)
      return
    }
    if (link.targetRef) {
      openAgentKbRef(link.targetRef)
      return
    }
    handleOpenHref(link.target)
  }, [doc, openKbDoc, openAgentPage, openAgentKbRef, handleOpenHref, scrollToAnchor])

  // Search actions for items & concepts
  const handleOpenSearchItem = useCallback((item: SearchItem) => {
    pendingReturnViewRef.current = 'search'
    if (item.source === 'kb' || item.kind === 'kb') {
      const idOrRef = item.kbId || item.ref
      openKbDoc(idOrRef)
      return
    }
    openAgentKbRef(item.ref, { highlightQuery: submittedQuery })
  }, [openKbDoc, openAgentKbRef, submittedQuery])

  const handleSearchInstead = useCallback((query: string) => {
    const q = query.trim()
    if (!q) {
      setView('search')
      focusSearchWithScope(effectiveScope)
      return
    }
    setSearchInput(q)
    void executeSearchBody(
      { source: 'all', query: q, scope: 'all', includeMemory: true, limit: 20, perKbLimit: 8 },
      t('scopeAllSources'),
      q,
    )
  }, [effectiveScope, executeSearchBody, focusSearchWithScope, t])

  const handleErrorSearchInstead = useCallback((text: string) => {
    const q = (text || '').trim() || searchInput.trim() || lastOpenTargetLabel
    if (q) handleSearchInstead(q)
    else focusSearchWithScope(effectiveScope)
  }, [handleSearchInstead, searchInput, lastOpenTargetLabel, effectiveScope, focusSearchWithScope])

  // Selection floating bar
  const checkSelection = useCallback(() => {
    try {
      const sel = window.getSelection()
      const container = markdownContainerRef.current
      if (!sel || sel.isCollapsed || !container) {
        setSelectionBar(null)
        return
      }
      if (!sel.anchorNode || !container.contains(sel.anchorNode)) {
        setSelectionBar(null)
        return
      }
      const text = sel.toString().trim()
      if (text.length >= 2) setSelectionBar(text)
      else setSelectionBar(null)
    } catch {
      setSelectionBar(null)
    }
  }, [])

  // Global keyboard shortcuts while panel mounted
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const modalOpen = jumpOpen || statusState.open || askState.open || syncModal.open
      if (e.key === '/' && !e.ctrlKey && !e.metaKey && !e.altKey) {
        if (modalOpen || isEditableElement(e.target)) return
        e.preventDefault()
        searchInputRef.current?.focus()
        searchInputRef.current?.select()
        return
      }
      if (e.altKey && !e.ctrlKey && !e.metaKey && e.key === 'ArrowLeft') {
        if (modalOpen || !canBack) return
        e.preventDefault()
        goBack()
        return
      }
      if (e.altKey && !e.ctrlKey && !e.metaKey && e.key === 'ArrowRight') {
        if (modalOpen || !canForward) return
        e.preventDefault()
        goForward()
        return
      }
      if (e.key === 'Escape' && !modalOpen) {
        setSelectionBar(null)
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [jumpOpen, statusState.open, askState.open, syncModal.open, canBack, canForward, goBack, goForward])

  // Ask modal & agent handoff
  const openAskForDoc = useCallback((mode: 'ask' | 'edit' | 'selection') => {
    if (!doc || doc.kind === 'candidates') return
    const isHostKb = doc.kind === 'kb'
    const citeRef = isHostKb ? doc.ref : ('contentRef' in doc ? (doc.contentRef || doc.ref) : doc.ref)
    const base = 'base' in doc ? doc.base : undefined
    const path = 'path' in doc ? doc.path : undefined
    setAskState({
      open: true,
      mode,
      context: {
        title: doc.title || (isHostKb ? doc.id : ''),
        citeRef,
        navRef: isHostKb ? undefined : doc.ref,
        base,
        path,
        isHostKb,
        sha256: isHostKb ? doc.sha256 : undefined,
        sourcePath: isHostKb ? doc.sourcePath : undefined,
        isMemory: doc.kind === 'memory' || doc.kind === 'thread',
        selectionText: mode === 'selection' ? (selectionBar || '') : undefined,
      },
    })
    setSelectionBar(null)
  }, [doc, selectionBar])

  const openAskForItem = useCallback((item: SearchItem) => {
    const isHostKb = item.kind === 'kb' || item.source === 'kb'
    setAskState({
      open: true,
      mode: 'item',
      context: {
        title: item.title,
        citeRef: isHostKb ? item.ref : (item.contentRef || item.ref),
        navRef: isHostKb ? undefined : item.ref,
        base: item.base,
        path: item.path,
        isHostKb,
        isMemory: item.kind === 'memory',
      },
    })
  }, [])

  const handleSubmitPrompt = useCallback(async (prompt: string): Promise<boolean> => {
    if (props.startSessionDraft) {
      try {
        const ok = props.startSessionDraft(prompt)
        if (ok) {
          pushToast(t('draftOpenedToast'))
          return true
        }
      } catch {
        // fall back to clipboard copy
      }
    }
    const copied = await copyTextToClipboard(prompt, rootRef.current)
    if (copied) {
      pushToast(t('draftFallbackToast'))
      return true
    }
    pushToast(t('actionUnavailable'))
    return false
  }, [props.startSessionDraft, pushToast, t])

  const handleCopySelectionQuote = async () => {
    if (!selectionBar || !doc || doc.kind === 'candidates') return
    const raw = selectionBar.length > 1500 ? selectionBar.slice(0, 1500) + '…' : selectionBar
    const quoted = raw.split('\n').map((l) => `> ${l}`).join('\n')
    const cite = 'contentRef' in doc ? (doc.contentRef || doc.ref) : doc.ref
    const ok = await copyTextToClipboard(`${quoted}\n\n— ${cite}`, rootRef.current)
    pushToast(ok ? t('copied') : t('actionUnavailable'))
  }

  // Sync, Status, Home cards, KB tag/cluster jumps
  const handleSyncBase = useCallback(async (kbName: string) => {
    setSyncError(null)
    try {
      const result = await api.sync(kbName)
      pushToast(t('syncDone', { base: kbName }))
      setSyncModal({ open: true, baseName: kbName, result })
      setTreeRefreshToken((n) => n + 1)
      void ensureOrient(kbName, true)
      void loadOverview()
      if (doc && doc.kind === 'page' && doc.base === kbName) {
        void openDoc({ source: 'agentkb', kbName, path: doc.path }, { pushHistory: false, label: lastOpenTargetLabel })
      }
    } catch (err) {
      if (isAbortError(err)) return
      setSyncError({ message: err instanceof Error ? err.message : String(err), baseName: kbName })
    }
  }, [ensureOrient, loadOverview, pushToast, t, doc, openDoc, lastOpenTargetLabel])

  const openStatusModal = useCallback(() => {
    setStatusState((prev) => ({ ...prev, open: true, loading: true, error: null }))
    api.status()
      .then((data) => setStatusState((prev) => ({ ...prev, data, loading: false })))
      .catch((err) => setStatusState((prev) => ({ ...prev, loading: false, error: err instanceof Error ? err.message : String(err) })))
  }, [])

  const handleBrowseBase = useCallback(async (kbName: string) => {
    setSourceTab('libraries')
    setLibSubView('files')
    setSelectedBase(kbName)
    pushToast(t('openingBase', { base: kbName }))
    try {
      const res = await api.pagesDir(kbName, '', 0, 300)
      const entries = res.entries || []
      const readme = entries.find((e) => !isDirPageEntry(e) && e.name.toLowerCase() === 'readme.md')
      const firstFile = entries.find((e) => !isDirPageEntry(e))
      const chosen = readme || firstFile
      if (chosen) {
        openAgentPage(kbName, chosen.path)
      } else {
        pushToast(t('baseEmptyToast'))
      }
    } catch (err) {
      if (isAbortError(err)) return
      pushToast(err instanceof Error ? err.message : String(err))
    }
  }, [openAgentPage, pushToast, t])

  const handleOpenBaseStart = useCallback(async (kbName: string) => {
    setSourceTab('libraries')
    setLibSubView('start')
    setSelectedBase(kbName)
    const data = await ensureOrient(kbName)
    if (data && data.entrypoints && data.entrypoints[0]) {
      openAgentKbRef(data.entrypoints[0].ref)
    }
  }, [ensureOrient, openAgentKbRef])

  const handleSearchConceptInBase = useCallback((kbName: string, concept: string) => {
    void executeSearchBody(
      { source: 'agentkb', query: concept, scope: 'base', kbName, limit: 20, perKbLimit: 8 },
      t('scopeCurrentBase', { name: kbName }),
      concept,
    )
  }, [executeSearchBody, t])

  const handleKbTagClick = useCallback((tag: string) => {
    setSourceTab('kb')
    setKbTagFilter(tag)
    setKbClusterFilter(null)
    if (!kbCatalog && !kbCatalogLoading) void loadKbCatalog()
  }, [kbCatalog, kbCatalogLoading, loadKbCatalog])

  const handleKbClusterClick = useCallback((cluster: { method: string; clusterId: string }) => {
    setSourceTab('kb')
    setKbTagFilter(null)
    const matched = kbCatalog?.clusters.find((c) => c.clusterId === cluster.clusterId && (!cluster.method || c.method === cluster.method))
      || kbCatalog?.clusters.find((c) => c.clusterId === cluster.clusterId)
    setKbClusterFilter(matched ? matched.key : cluster.clusterId)
    if (!kbCatalog && !kbCatalogLoading) void loadKbCatalog()
  }, [kbCatalog, kbCatalogLoading, loadKbCatalog])

  // Display markdown for Inspector headings also used in reader — computed above.
  const openReaderIfDoc = useCallback(() => {
    if (doc) setView('reader')
  }, [doc])

  const breadcrumbOrPlaceholder = searchInput === '' && effectiveScope === 'memory-base' && memoryBaseName
    ? t('typeQueryForBase', { base: memoryBaseName })
    : t('searchPlaceholder')

  const statusDotClass = overview
    ? (overview.service.reachable ? 'kbx-dot-success' : 'kbx-dot-error')
    : (overviewError ? 'kbx-dot-error' : 'kbx-dot-idle')
  const statusText = overview
    ? (overview.service.reachable ? t('connected') : t('offline'))
    : (overviewLoading ? t('connecting') : (overviewError ? t('offline') : t('connecting')))

  const effectiveGraphBase = graphBase || selectedBase || ''
  const graphOrientEntry = effectiveGraphBase ? orientCache[effectiveGraphBase] : undefined

  return (
    <div className="kbx-root" data-testid="kbx-panel" ref={rootRef}>
      <style>{CSS_TEXT}</style>

      <header className="kbx-header">
        <IconButton
          icon="panel-left"
          label={leftCollapsed ? t('expandNav') : t('collapseNav')}
          aria-pressed={!leftCollapsed}
          onClick={() => setLeftCollapsed((v) => !v)}
        />
        <button type="button" className="kbx-brand" onClick={goHome} title={t('home')}>
          <span className="kbx-brand-icon"><Icon name="book" size={20} /></span>
          <span>{t('title')}</span>
        </button>
        <button
          type="button"
          className="kbx-status-pill"
          onClick={openStatusModal}
          title={overview?.service?.serviceUrl || t('serviceStatusTitle')}
          data-testid="kbx-service-status"
        >
          <span className={`kbx-dot ${statusDotClass}`} />
          <span>{statusText}</span>
        </button>

        <form
          className="kbx-search-form"
          role="search"
          onSubmit={(e) => { e.preventDefault(); executeSearch() }}
        >
          <select
            className="kbx-select"
            value={effectiveScope}
            onChange={(e) => {
              scopeTouchedRef.current = true
              setScopeOption(e.target.value as ScopeOption)
              if (e.target.value !== 'memory-base') setMemoryBaseName(null)
            }}
            aria-label={t('searchScopeLabel')}
          >
            {selectedBase ? <option value="current-base">{t('scopeCurrentBase', { name: selectedBase })}</option> : null}
            {memoryBaseName && effectiveScope === 'memory-base' ? (
              <option value="memory-base">{t('scopeCurrentBase', { name: memoryBaseName })}</option>
            ) : null}
            <option value="libraries">{t('scopeLibraries')}</option>
            <option value="libraries+memory">{t('scopeLibrariesMemory')}</option>
            <option value="memory">{t('scopeMemory')}</option>
            <option value="kb">{t('scopeKb')}</option>
            <option value="all-sources">{t('scopeAllSources')}</option>
          </select>
          {effectiveScope === 'kb' ? (
            <select
              className="kbx-select"
              value={kbSearchMode}
              onChange={(e) => setKbSearchMode(e.target.value === 'keyword' ? 'keyword' : 'bm25')}
              aria-label={t('kbSearchModeLabel')}
              title={t('kbSearchModeLabel')}
            >
              <option value="bm25">{t('kbModeBm25')}</option>
              <option value="keyword">{t('kbModeExact')}</option>
            </select>
          ) : null}
          <div className="kbx-search-input-wrap">
            <Icon name="search" size={14} />
            <input
              ref={searchInputRef}
              type="search"
              className="kbx-search-input"
              data-testid="kbx-search-input"
              value={searchInput}
              onChange={(e) => setSearchInput(e.target.value)}
              placeholder={breadcrumbOrPlaceholder}
              aria-label={t('searchPlaceholder')}
            />
            {searchInput ? (
              <button
                type="button"
                className="kbx-icon-btn"
                style={{ width: 22, minWidth: 22, height: 22 }}
                aria-label={t('clearSearch')}
                title={t('clearSearch')}
                onClick={() => { setSearchInput(''); searchInputRef.current?.focus() }}
              >
                <Icon name="close" size={12} />
              </button>
            ) : null}
          </div>
          <Button type="submit" size="sm" loadingLabel={t('loading')}>{t('search')}</Button>
        </form>

        <div className="kbx-header-actions">
          <Button size="sm" variant="ghost" leftIcon="link" data-testid="kbx-jump-open" onClick={() => setJumpOpen(true)} title={t('jumpToRef')} aria-label={t('jumpToRef')}>
            <span className="kbx-header-btn-text">{t('jumpToRef')}</span>
          </Button>
          <Button size="sm" variant="ghost" leftIcon="info" onClick={openStatusModal} title={t('statusModalTitle')} aria-label={t('status')}>
            <span className="kbx-header-btn-text">{t('status')}</span>
          </Button>
          <Button size="sm" variant="ghost" leftIcon="arrow-left" onClick={() => selectPanelSafe(null)} title={t('backToChat')} aria-label={t('backToChat')}>
            <span className="kbx-header-btn-text">{t('backToChat')}</span>
          </Button>
        </div>
      </header>

      {restoreWarning || syncError || overviewError ? (
        <div style={{ padding: '0 12px', flexShrink: 0 }}>
          {overviewError ? (
            <ErrorBanner message={overviewError} onRetry={() => void loadOverview()} retryLabel={t('retry')} />
          ) : null}
          {syncError ? (
            <ErrorBanner
              message={syncError.message}
              onRetry={() => void handleSyncBase(syncError.baseName)}
              retryLabel={t('retry')}
              onDismiss={() => setSyncError(null)}
              dismissLabel={t('dismiss')}
            />
          ) : null}
          {restoreWarning ? (
            <ErrorBanner tone="warn" message={t('restoreFailedWarning')} onDismiss={() => setRestoreWarning(false)} dismissLabel={t('dismiss')} />
          ) : null}
        </div>
      ) : null}

      <div className="kbx-body">
        {leftCollapsed ? (
          <div className="kbx-left-rail">
            <IconButton icon="panel-left" label={t('expandNav')} onClick={() => setLeftCollapsed(false)} />
          </div>
        ) : (
          <LeftNav
            t={t}
            overviewBases={overview?.bases || []}
            projects={overview?.projects || []}
            sourceTab={sourceTab}
            onSourceTabChange={setSourceTab}
            selectedBase={selectedBase}
            onSelectBase={(base) => { setSelectedBase(base); setGraphBase(base) }}
            libSubView={libSubView}
            onLibSubViewChange={setLibSubView}
            activePagePath={doc && (doc.kind === 'page' || doc.kind === 'memory') ? doc.path : null}
            activeBase={doc && 'base' in doc ? doc.base : null}
            activeKbId={doc?.kind === 'kb' ? doc.id : null}
            orientCache={orientCache}
            onEnsureOrient={(kb, force) => { void ensureOrient(kb, force) }}
            onOpenGraph={(kb) => { setSelectedBase(kb); setGraphBase(kb); void ensureOrient(kb); setView('graph') }}
            onOpenPage={(kb, path) => openAgentPage(kb, path)}
            onOpenRef={(ref) => openAgentKbRef(ref)}
            onOpenKbDoc={(id) => openKbDoc(id)}
            onSyncBase={handleSyncBase}
            onSearchConceptInBase={handleSearchConceptInBase}
            onScopeSearchMemory={() => {
              focusSearchWithScope('memory')
            }}
            onScopeSearchInMemoryBase={(baseName) => {
              focusSearchWithScope('memory-base', { memBase: baseName })
            }}
            memProject={memProject}
            onMemProjectChange={setMemProject}
            memEngine={memEngine}
            onMemEngineChange={setMemEngine}
            wakeData={wakeData}
            wakeLoading={wakeLoading}
            wakeError={wakeError}
            onRefreshWake={() => void loadWake(memProject)}
            kbCatalog={kbCatalog}
            kbCatalogLoading={kbCatalogLoading}
            kbCatalogError={kbCatalogError}
            onRetryKbCatalog={() => void loadKbCatalog()}
            kbTagFilter={kbTagFilter}
            onKbTagFilterChange={setKbTagFilter}
            kbClusterFilter={kbClusterFilter}
            onKbClusterFilterChange={setKbClusterFilter}
            sharedKbDocCount={overview?.sharedKb?.docCount}
            sharedKbIndexedAt={overview?.sharedKb?.indexedAt}
            onCollapse={() => setLeftCollapsed(true)}
            treeRefreshToken={treeRefreshToken}
          />
        )}

        <main className="kbx-center">
          {view === 'home' ? (
            <HomeView
              t={t}
              overview={overview}
              overviewLoading={overviewLoading}
              overviewError={overviewError}
              onRetryOverview={() => void loadOverview()}
              onBrowseBase={(kb) => void handleBrowseBase(kb)}
              onOpenBaseStart={(kb) => void handleOpenBaseStart(kb)}
              onOpenMemoryTab={() => { setSourceTab('memory'); void loadWake(memProject) }}
              onSearchMemory={() => { setSourceTab('memory'); focusSearchWithScope('memory') }}
              onBrowseKb={() => { setSourceTab('kb'); if (!kbCatalog && !kbCatalogLoading) void loadKbCatalog() }}
              onSearchKb={() => { setSourceTab('kb'); focusSearchWithScope('kb') }}
            />
          ) : null}

          <div style={{ display: view === 'search' ? 'flex' : 'none', flex: 1, minHeight: 0, flexDirection: 'column', overflow: 'hidden' }}>
            <SearchView
              t={t}
              query={submittedQuery}
              scopeLabel={submittedScopeLabel}
              results={searchResults}
              loading={searchLoading}
              error={searchError}
              hasOpenDoc={Boolean(doc)}
              onBackToReader={openReaderIfDoc}
              onClose={() => setView(doc ? 'reader' : 'home')}
              onRetry={() => { if (lastSearchReq) void executeSearchBody(lastSearchReq.body, lastSearchReq.label, lastSearchReq.query) }}
              onOpenItem={handleOpenSearchItem}
              onAskItem={openAskForItem}
            />
          </div>

          {(graphVisited || view === 'graph') && effectiveGraphBase ? (
            <div style={{ display: view === 'graph' ? 'flex' : 'none', flex: 1, minHeight: 0, flexDirection: 'column', overflow: 'hidden' }}>
            <GraphView
              kbName={effectiveGraphBase}
              orient={graphOrientEntry?.data || null}
              loading={Boolean(graphOrientEntry?.loading)}
              error={graphOrientEntry?.error || null}
              onRetry={() => void ensureOrient(effectiveGraphBase, true)}
              t={t}
              onOpenRef={(ref) => { pendingReturnViewRef.current = 'graph'; openAgentKbRef(ref) }}
              onOpenPath={(path) => { pendingReturnViewRef.current = 'graph'; openAgentPage(effectiveGraphBase, path) }}
              onSearchConcept={(q) => handleSearchConceptInBase(effectiveGraphBase, q)}
              onBrowseFiles={() => { setSourceTab('libraries'); setLibSubView('files'); setSelectedBase(effectiveGraphBase) }}
              onEntryPoints={() => { setSourceTab('libraries'); setLibSubView('start'); setSelectedBase(effectiveGraphBase) }}
              onBack={() => setView(doc ? 'reader' : 'home')}
            />
            </div>
          ) : null}

          <div style={{ display: view === 'reader' ? 'flex' : 'none', flex: 1, minHeight: 0, overflow: 'hidden' }}>
            <ReaderView
              t={t}
              doc={doc}
              loading={readerLoading}
              error={readerError}
              onRetry={() => {
                const failed = failedOpenRef.current
                if (failed) void openDoc(failed.openArgs, { label: failed.label })
                else if (lastOpenArgsRef.current) void openDoc(lastOpenArgsRef.current, { label: lastOpenTargetLabel })
              }}
              onDismissError={() => { setReaderError(null); failedOpenRef.current = null }}
              errorStaleHint={readerError && failedOpenRef.current ? t('staleDocUnderError') : null}
              returnView={returnView === 'search' || returnView === 'graph' ? returnView : null}
              onBackToReturnView={() => { if (returnView === 'search' || returnView === 'graph') setView(returnView) }}
              canBack={canBack}
              canForward={canForward}
              onBack={goBack}
              onForward={goForward}
              onHome={goHome}
              showRaw={showRaw}
              onShowRawChange={setShowRaw}
              showInspector={showInspector}
              onToggleInspector={() => setShowInspector((v) => !v)}
              showFullPage={showFullPage}
              onShowFullPageChange={setShowFullPage}
              displayMarkdown={displayMarkdown}
              headings={outlineHeadings}
              onOpenAsk={openAskForDoc}
              onOpenAgentRef={(ref) => openAgentKbRef(ref)}
              onTagClick={handleKbTagClick}
              onClusterClick={handleKbClusterClick}
              highlightQuery={highlightQuery}
              onClearHighlight={() => setHighlightQuery('')}
              onOpenHref={handleOpenHref}
              onOpenWikilink={handleOpenWikilink}
              onOpenKbDoc={openKbDoc}
              onScrollToAnchor={scrollToAnchor}
              readerScrollRef={readerScrollRef}
              markdownContainerRef={markdownContainerRef}
              onCheckSelection={checkSelection}
              onErrorSearchInstead={handleErrorSearchInstead}
              lastOpenTargetLabel={lastOpenTargetLabel}
            />
          </div>

          {view === 'reader' && selectionBar && doc ? (
            <div className="kbx-selection-bar" role="toolbar" aria-label={t('askAboutSelection')}>
              <Button size="sm" variant="primary" onClick={() => openAskForDoc('selection')}>{t('askAboutSelection')}</Button>
              <Button size="sm" onClick={() => void handleCopySelectionQuote()}>{t('copyQuote')}</Button>
            </div>
          ) : null}
        </main>

        {view === 'reader' && showInspector && doc && (doc.kind === 'page' || doc.kind === 'memory' || doc.kind === 'kb') ? (
          <Inspector
            t={t}
            doc={doc}
            headings={outlineHeadings}
            onScrollToAnchor={scrollToAnchor}
            onNavigateLink={handleNavigateInspectorLink}
            onOpenAgentPage={openAgentPage}
            onOpenAgentRef={(ref) => openAgentKbRef(ref)}
            onOpenKbDoc={(id, anchor) => openKbDoc(id, anchor)}
            onSearchQuery={(q) => handleSearchInstead(q)}
            onClose={() => setShowInspector(false)}
          />
        ) : null}
      </div>

      <JumpModal
        open={jumpOpen}
        onClose={() => setJumpOpen(false)}
        t={t}
        onJump={async (body) => {
          const res = await openDoc(body, { label: labelFromArgs(body), commitOnSuccess: true })
          return { ok: res.ok, error: res.error }
        }}
        onSearchInstead={(q) => { setJumpOpen(false); handleSearchInstead(q) }}
      />

      <StatusModal
        open={statusState.open}
        onClose={() => setStatusState((prev) => ({ ...prev, open: false }))}
        t={t}
        overview={overview}
        statusData={statusState.data}
        loading={statusState.loading}
        error={statusState.error}
        onRefresh={openStatusModal}
      />

      <AskModal
        open={askState.open}
        onClose={() => setAskState((prev) => ({ ...prev, open: false }))}
        t={t}
        mode={askState.mode}
        context={askState.context}
        onSubmitPrompt={handleSubmitPrompt}
        onToast={pushToast}
      />

      <SyncResultModal
        open={syncModal.open}
        onClose={() => setSyncModal((prev) => ({ ...prev, open: false }))}
        t={t}
        baseName={syncModal.baseName}
        result={syncModal.result}
      />

      {toasts.length > 0 ? (
        <div className="kbx-toast-stack" aria-live="polite">
          {toasts.map((toast) => (
            <div key={toast.id} className="kbx-toast" role="status">
              <span className="kbx-toast-text">{toast.text}</span>
              <IconButton icon="close" label={t('dismiss')} size={13} onClick={() => dismissToast(toast.id)} />
            </div>
          ))}
        </div>
      ) : null}
    </div>
  )
}

