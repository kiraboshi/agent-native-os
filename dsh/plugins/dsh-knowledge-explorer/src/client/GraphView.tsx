import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import type { OrientValue, TFunc } from './types'
import { Badge, Button, EmptyState, ErrorBanner, IconButton, Spinner } from './components'
// @ts-ignore -- plain ESM JS module shared with tests
import { buildConceptMapGraph, buildPageLinkGraph, computeForceLayout, safeHttpUrl } from './format.js'

interface GraphNode {
  id: string
  label: string
  type: string
  path: string
  ref: string
  description: string
  ghost: boolean
  targetPath: string | null
  conceptKey: string | null
  pageCount?: number
  score?: number
  pagePaths?: string[]
  externalUrl?: string | null
}

interface GraphEdgeModel {
  id: string
  source: string
  target: string
  edgeType: string
  label: string
  weight: number
}

interface GraphModel {
  mode: 'links' | 'concepts'
  nodes: GraphNode[]
  edges: GraphEdgeModel[]
  types: string[]
  edgeTypes: string[]
  stats: {
    totalLinks: number
    shownLinks: number
    hiddenLinks: number
    hiddenOutOfScopeLinks: number
    hiddenExternalLinks?: number
    hiddenFilterLinks: number
    outOfScopeTargetsHidden: number
    ghostNodeCount: number
  }
}

const STROKE_TOKENS = [
  'var(--dsw-alias-brand-primary)',
  'var(--dsw-alias-state-success-primary)',
  'var(--dsw-alias-state-warn-primary)',
  'var(--dsw-alias-label-secondary)',
  'var(--dsw-alias-state-idle-primary)',
]

function hashString(s: string): number {
  let h = 2166136261
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i)
    h = Math.imul(h, 16777619)
  }
  return h >>> 0
}

function typeColor(type: string, allTypes?: string[]): string {
  const found = allTypes ? allTypes.indexOf(type) : -1
  const idx = found >= 0 ? found % STROKE_TOKENS.length : hashString(type || 'concept') % STROKE_TOKENS.length
  return STROKE_TOKENS[idx]
}

export interface GraphViewProps {
  kbName: string
  orient: OrientValue | null
  loading?: boolean
  error?: string | null
  onRetry?: () => void
  t: TFunc
  onOpenRef: (ref: string) => void
  onOpenPath: (path: string) => void
  onSearchConcept: (query: string) => void
  onBrowseFiles: () => void
  onEntryPoints: () => void
  onBack: () => void
}

export function GraphView(props: GraphViewProps) {
  const { kbName, orient, loading = false, error, onRetry, t } = props

  const defaultMode: 'links' | 'concepts' = orient && orient.graph.concepts.length === 0 && (orient.discovery.topConcepts.length > 0 || orient.discovery.catalog.length > 0)
    ? 'concepts'
    : 'links'

  const [mode, setMode] = useState<'links' | 'concepts'>(defaultMode)
  const [typeFilter, setTypeFilter] = useState<string>('all')
  const [showOutOfScope, setShowOutOfScope] = useState(false)
  const [enabledEdgeTypes, setEnabledEdgeTypes] = useState<string[] | null>(null)
  const [seed, setSeed] = useState(0)
  const [hoveredId, setHoveredId] = useState<string | null>(null)
  const [selectedId, setSelectedId] = useState<string | null>(null)
  const [showNodeList, setShowNodeList] = useState(false)
  const [view, setView] = useState({ x: 0, y: 0, k: 1 })
  const [panning, setPanning] = useState(false)
  const panMovedRef = useRef(false)
  const [posOverride, setPosOverride] = useState<Record<string, { x: number; y: number }>>({})

  const svgRef = useRef<SVGSVGElement | null>(null)
  const panRef = useRef<{ pointerId: number; startX: number; startY: number; origX: number; origY: number } | null>(null)
  const nodeDragRef = useRef<{
    pointerId: number
    nodeId: string
    startX: number
    startY: number
    origX: number
    origY: number
    moved: boolean
    node: GraphNode
  } | null>(null)
  const viewRef = useRef(view)
  viewRef.current = view
  const modelRef = useRef<GraphModel | null>(null)
  const handleNodeActivateRef = useRef<(node: GraphNode) => void>(() => {})

  // Reset per-base/mode state on base change.
  useEffect(() => {
    setMode(defaultMode)
    setTypeFilter('all')
    setEnabledEdgeTypes(null)
    setShowOutOfScope(false)
    setSelectedId(null)
    setHoveredId(null)
    setSeed(0)
    setPosOverride({})
    setView({ x: 0, y: 0, k: 1 })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [kbName])

  const allEdgeTypes = useMemo(() => {
    const raw = orient?.graph?.edges || []
    return [...new Set(raw.map((e) => String(e.edgeType || 'link')))].sort()
  }, [orient])

  useEffect(() => {
    setEnabledEdgeTypes(null)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [allEdgeTypes.join('|'), kbName])

  const model: GraphModel = useMemo(() => {
    if (mode === 'links') {
      return buildPageLinkGraph(orient?.graph || { concepts: [], edges: [] }, {
        typeFilter,
        enabledEdgeTypes,
        showOutOfScope,
      }) as GraphModel
    }
    return buildConceptMapGraph(orient?.discovery || {}, { maxNodes: 80 }) as GraphModel
  }, [mode, orient, typeFilter, enabledEdgeTypes, showOutOfScope, allEdgeTypes])

  modelRef.current = model

  const nodeKey = useMemo(() => model.nodes.map((n) => n.id).sort().join('|'), [model.nodes])
  const edgeKey = useMemo(() => model.edges.map((e) => `${e.source}>${e.target}:${e.edgeType}`).sort().join('|'), [model.edges])

  const layoutPos = useMemo(
    () => computeForceLayout(model.nodes, model.edges, seed),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [nodeKey, edgeKey, seed],
  )

  useEffect(() => {
    setPosOverride({})
  }, [layoutPos])

  const positions = useMemo(() => {
    const merged: Record<string, { x: number; y: number }> = { ...layoutPos }
    for (const [k, v] of Object.entries(posOverride)) merged[k] = v
    return merged
  }, [layoutPos, posOverride])

  const degrees = useMemo(() => {
    const m = new Map<string, number>()
    for (const e of model.edges) {
      m.set(e.source, (m.get(e.source) || 0) + 1)
      m.set(e.target, (m.get(e.target) || 0) + 1)
    }
    return m
  }, [model.edges])

  const adjacency = useMemo(() => {
    const m = new Map<string, Set<string>>()
    for (const e of model.edges) {
      if (!m.has(e.source)) m.set(e.source, new Set())
      if (!m.has(e.target)) m.set(e.target, new Set())
      m.get(e.source)!.add(e.target)
      m.get(e.target)!.add(e.source)
    }
    return m
  }, [model.edges])

  const fitToView = useCallback(() => {
    const svg = svgRef.current
    const w = svg?.clientWidth || 800
    const h = svg?.clientHeight || 480
    const pts = model.nodes.map((n) => positions[n.id]).filter(Boolean)
    if (pts.length === 0) {
      setView({ x: 0, y: 0, k: 1 })
      return
    }
    let minX = Infinity
    let maxX = -Infinity
    let minY = Infinity
    let maxY = -Infinity
    for (const p of pts) {
      if (p.x < minX) minX = p.x
      if (p.x > maxX) maxX = p.x
      if (p.y < minY) minY = p.y
      if (p.y > maxY) maxY = p.y
    }
    const bw = Math.max(280, maxX - minX + 240)
    const bh = Math.max(240, maxY - minY + 220)
    const k = Math.max(0.35, Math.min(1.35, Math.min(w / bw, h / bh)))
    const cx = (minX + maxX) / 2
    const cy = (minY + maxY) / 2
    setView({ x: w / 2 - cx * k, y: h / 2 - cy * k, k })
  }, [model.nodes, positions])

  // Fit once when layout for current base/mode/seed is produced.
  const fittedKeyRef = useRef('')
  useEffect(() => {
    const key = `${kbName}:${mode}:${nodeKey}:${edgeKey}:${seed}`
    if (fittedKeyRef.current === key) return
    fittedKeyRef.current = key
    let cancelled = false
    const run = () => { if (!cancelled) fitToView() }
    const raf = requestAnimationFrame(run)
    const timer = setTimeout(run, 90)
    return () => { cancelled = true; cancelAnimationFrame(raf); clearTimeout(timer) }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [layoutPos, kbName, mode, seed])

  const zoomBy = useCallback((factor: number, sx?: number, sy?: number) => {
    setView((prev) => {
      const svg = svgRef.current
      const cx = sx !== undefined ? sx : (svg?.clientWidth || 800) / 2
      const cy = sy !== undefined ? sy : (svg?.clientHeight || 480) / 2
      const k2 = Math.max(0.2, Math.min(5, prev.k * factor))
      const lx = (cx - prev.x) / prev.k
      const ly = (cy - prev.y) / prev.k
      return { x: cx - lx * k2, y: cy - ly * k2, k: k2 }
    })
  }, [])

  // Non-passive wheel listener so zoom never scrolls the page behind the graph.
  useEffect(() => {
    const svg = svgRef.current
    if (!svg) return
    const onWheel = (e: WheelEvent) => {
      e.preventDefault()
      const rect = svg.getBoundingClientRect()
      const sx = e.clientX - rect.left
      const sy = e.clientY - rect.top
      const factor = Math.exp(-Math.max(-120, Math.min(120, e.deltaY)) * 0.0018)
      zoomBy(factor, sx, sy)
    }
    svg.addEventListener('wheel', onWheel, { passive: false })
    return () => svg.removeEventListener('wheel', onWheel)
  }, [zoomBy, model.nodes.length])

  // Window-level pointer tracking for pan & node drag.
  useEffect(() => {
    const onMove = (e: PointerEvent) => {
      const drag = nodeDragRef.current
      if (drag && e.pointerId === drag.pointerId) {
        const sdx = e.clientX - drag.startX
        const sdy = e.clientY - drag.startY
        if (!drag.moved && Math.hypot(sdx, sdy) > 4) drag.moved = true
        if (drag.moved) {
          const k = viewRef.current.k || 1
          setPosOverride((prev) => ({
            ...prev,
            [drag.nodeId]: { x: drag.origX + sdx / k, y: drag.origY + sdy / k },
          }))
        }
        return
      }
      const pan = panRef.current
      if (pan && e.pointerId === pan.pointerId) {
        if (Math.hypot(e.clientX - pan.startX, e.clientY - pan.startY) > 4) panMovedRef.current = true
        setView((prev) => ({
          ...prev,
          x: pan.origX + (e.clientX - pan.startX),
          y: pan.origY + (e.clientY - pan.startY),
        }))
      }
    }
    const onUp = (e: PointerEvent) => {
      const drag = nodeDragRef.current
      if (drag && e.pointerId === drag.pointerId) {
        nodeDragRef.current = null
        if (!drag.moved) handleNodeActivateRef.current(drag.node)
      }
      const pan = panRef.current
      if (pan && e.pointerId === pan.pointerId) {
        panRef.current = null
        setPanning(false)
      }
    }
    window.addEventListener('pointermove', onMove)
    window.addEventListener('pointerup', onUp)
    window.addEventListener('pointercancel', onUp)
    return () => {
      window.removeEventListener('pointermove', onMove)
      window.removeEventListener('pointerup', onUp)
      window.removeEventListener('pointercancel', onUp)
    }
  }, [])

  const handleNodeActivate = (node: GraphNode) => {
    if (node.ghost) {
      setSelectedId(node.id)
      return
    }
    if (node.conceptKey) {
      setSelectedId(node.id)
      return
    }
    if (node.ref) {
      props.onOpenRef(node.ref)
    } else if (node.path) {
      props.onOpenPath(node.path)
    }
  }
  handleNodeActivateRef.current = handleNodeActivate

  const toggleEdgeType = (et: string) => {
    setEnabledEdgeTypes((prev) => {
      const set = new Set(prev === null ? allEdgeTypes : prev)
      if (set.has(et)) set.delete(et)
      else set.add(et)
      return Array.from(set)
    })
  }

  const selectedNode = selectedId ? model.nodes.find((n) => n.id === selectedId) || null : null
  const labelScale = Math.min(2.2, Math.max(1, 0.92 / Math.max(0.15, view.k)))
  const footerHint = mode === 'links' ? t('graphHintLinks') : t('graphHintConcepts')

  return (
    <div className="kbx-graph-wrap" data-testid="kbx-graph">
      <div className="kbx-graph-toolbar">
        <IconButton icon="arrow-left" label={t('back')} onClick={props.onBack} />
        <span className="kbx-ellipsis" style={{ fontWeight: 600, maxWidth: 180 }} title={kbName}>{kbName}</span>
        <Button size="sm" aria-pressed={mode === 'links'} onClick={() => { setMode('links'); setSelectedId(null) }}>
          {t('graphPageLinks')}
        </Button>
        <Button size="sm" aria-pressed={mode === 'concepts'} onClick={() => { setMode('concepts'); setSelectedId(null) }}>
          {t('graphConceptMap')}
        </Button>

        {mode === 'links' && model.types.length > 0 ? (
          <select
            className="kbx-select"
            value={typeFilter}
            onChange={(e) => setTypeFilter(e.target.value)}
            aria-label={t('allTypes')}
            title={t('allTypes')}
          >
            <option value="all">{t('allTypes')}</option>
            {model.types.map((tp) => <option key={tp} value={tp}>{tp}</option>)}
          </select>
        ) : null}

        {mode === 'links' ? (
          <label className="kbx-row kbx-small" style={{ cursor: 'pointer', minHeight: 26 }}>
            <input
              type="checkbox"
              checked={showOutOfScope}
              onChange={(e) => setShowOutOfScope(e.target.checked)}
              style={{ accentColor: 'var(--dsw-alias-brand-primary)', margin: 0 }}
            />
            <span>{t('showOutOfScope')}</span>
          </label>
        ) : null}

        <div className="kbx-row" style={{ marginLeft: 'auto', flexWrap: 'nowrap' }}>
          <button type="button" className="kbx-icon-btn" onClick={() => zoomBy(1.25)} aria-label={t('zoomIn')} title={t('zoomIn')} style={{ fontWeight: 600 }}>+</button>
          <button type="button" className="kbx-icon-btn" onClick={() => zoomBy(0.8)} aria-label={t('zoomOut')} title={t('zoomOut')} style={{ fontWeight: 600 }}>−</button>
          <Button size="sm" onClick={fitToView}>{t('zoomReset')}</Button>
          <Button size="sm" onClick={() => setSeed((s) => s + 1)}>{t('rerunLayout')}</Button>
        </div>
      </div>

      <div className="kbx-graph-chips">
        <span className="kbx-small kbx-muted">
          {mode === 'links'
            ? [
                t('graphInternalStats', { shown: model.stats.shownLinks, nodes: model.nodes.length }),
                ...((model.stats.hiddenExternalLinks || 0) > 0 ? [t('graphExternalHidden', { count: model.stats.hiddenExternalLinks || 0 })] : []),
                ...(model.stats.outOfScopeTargetsHidden > 0 ? [t('graphOutOfScopeHidden', { count: model.stats.outOfScopeTargetsHidden })] : []),
              ].join(' · ')
            : t('graphConceptStats', { nodes: model.nodes.length, edges: model.edges.length })}
        </span>
        {mode === 'links' && model.edgeTypes.length > 1 ? (
          <>
            <span className="kbx-small kbx-muted" style={{ margin: '0 2px' }}>·</span>
            <span className="kbx-small kbx-muted">{t('edgeTypesLabel')}:</span>
            {(model.edgeTypes || []).map((et) => (
              <button
                type="button"
                key={et}
                className="kbx-chip"
                style={{ minHeight: 22, padding: '0 8px', fontSize: 11 }}
                aria-pressed={enabledEdgeTypes === null || enabledEdgeTypes.includes(et)}
                onClick={() => toggleEdgeType(et)}
              >
                {et}
              </button>
            ))}
          </>
        ) : null}
      </div>

      {mode === 'concepts' && orient?.discovery?.error ? (
        <div style={{ padding: '0 12px' }}>
          <div className="kbx-banner kbx-banner-warn" style={{ margin: '8px 0 0' }}>
            <div className="kbx-banner-body">{orient.discovery.error}</div>
          </div>
        </div>
      ) : null}

      <div className="kbx-graph-canvas-wrap">
        {loading && !orient ? (
          <div className="kbx-empty" style={{ height: '100%' }}>
            <Spinner label={t('loading')} size={24} />
            <div className="kbx-small kbx-muted">{t('loading')}</div>
          </div>
        ) : error ? (
          <div className="kbx-page-pad">
            <ErrorBanner message={error} onRetry={onRetry} retryLabel={t('retry')} />
          </div>
        ) : model.nodes.length === 0 ? (
          <EmptyState
            title={t('graphEmptyTitle')}
            hint={t('graphEmptyHint')}
            icon="graph"
            actions={(
              <>
                <Button size="sm" onClick={props.onBrowseFiles}>{t('browseFiles')}</Button>
                <Button size="sm" onClick={props.onEntryPoints}>{t('startEntryPointsAction')}</Button>
                {mode === 'links' && (orient?.discovery?.topConcepts?.length || orient?.discovery?.catalog?.length) ? (
                  <Button size="sm" variant="primary" onClick={() => setMode('concepts')}>{t('graphConceptMap')}</Button>
                ) : null}
              </>
            )}
          />
        ) : (
          <>
            {mode === 'links' && model.types.length > 0 ? (
              <div className="kbx-graph-legend">
                {model.types.slice(0, 8).map((tp) => (
                  <span key={tp} className="kbx-legend-item">
                    <span className="kbx-legend-swatch" style={{ background: typeColor(tp, model.types) }} />
                    <span>{tp}</span>
                  </span>
                ))}
                {model.stats.ghostNodeCount > 0 ? (
                  <span className="kbx-legend-item">
                    <span className="kbx-legend-swatch" style={{ border: '1px dashed var(--dsw-alias-label-secondary)', background: 'transparent' }} />
                    <span>{t('graphLegendExternal')}</span>
                  </span>
                ) : null}
              </div>
            ) : null}

            <svg
              ref={svgRef}
              className={`kbx-graph-svg${panning ? ' kbx-graph-panning' : ''}`}
              onPointerDown={(e) => {
                if (e.button !== 0) return
                panMovedRef.current = false
                panRef.current = {
                  pointerId: e.pointerId,
                  startX: e.clientX,
                  startY: e.clientY,
                  origX: view.x,
                  origY: view.y,
                }
                setPanning(true)
              }}
              onClick={(e) => {
                if (e.target === e.currentTarget) setSelectedId(null)
              }}
              role="region"
              aria-label={t('graphTitle')}
            >
              <rect x={0} y={0} width="100%" height="100%" fill="transparent" onClick={() => { if (!panMovedRef.current) setSelectedId(null) }} />
              <g transform={`translate(${view.x} ${view.y}) scale(${view.k})`}>
                {model.edges.map((edge) => {
                  const s = positions[edge.source]
                  const tt = positions[edge.target]
                  if (!s || !tt) return null
                  const isHover = hoveredId !== null && (edge.source === hoveredId || edge.target === hoveredId)
                  const opacity = hoveredId !== null ? (isHover ? 1 : 0.2) : (mode === 'concepts' ? 0.42 : 0.42)
                  const strokeWidth = mode === 'concepts'
                    ? Math.min(4.5, 1.2 + edge.weight * 0.45) * (isHover ? 1.3 : 1)
                    : (isHover ? 2.4 : 1.4)
                  const stroke = isHover ? 'var(--dsw-alias-brand-primary)' : 'var(--dsw-alias-label-primary)'
                  if (edge.source === edge.target) return null
                  return (
                    <line
                      key={edge.id}
                      x1={s.x}
                      y1={s.y}
                      x2={tt.x}
                      y2={tt.y}
                      stroke={stroke}
                      strokeWidth={strokeWidth}
                      strokeOpacity={opacity}
                    >
                      <title>{edge.label ? `${edge.edgeType} · ${edge.label}` : edge.edgeType}</title>
                    </line>
                  )
                })}

                {model.nodes.map((node) => {
                  const p = positions[node.id]
                  if (!p) return null
                  const isHovered = hoveredId === node.id
                  const isSelected = selectedId === node.id
                  const connectedToHover = hoveredId !== null && (adjacency.get(hoveredId)?.has(node.id) || false)
                  const dimmed = hoveredId !== null && !isHovered && !connectedToHover
                  const r = mode === 'concepts'
                    ? 11 + Math.min(8, Math.sqrt(Math.max(1, node.pageCount || 1)) * 1.3)
                    : 11 + Math.min(7, (degrees.get(node.id) || 0) * 0.5)
                  const stroke = node.ghost ? 'var(--dsw-alias-border-l2)' : typeColor(node.type, model.types)
                  const label = node.label.length > 22 ? node.label.slice(0, 21) + '…' : node.label
                  const tip = [
                    node.label,
                    node.type,
                    node.description,
                    node.path || node.targetPath || node.conceptKey || '',
                  ].filter(Boolean).join('\n')
                  return (
                    <g
                      key={node.id}
                      className="kbx-graph-node"
                      transform={`translate(${p.x} ${p.y})`}
                      opacity={dimmed ? 0.25 : (node.ghost ? 0.78 : 1)}
                      onPointerEnter={() => setHoveredId(node.id)}
                      onPointerLeave={() => setHoveredId((prev) => (prev === node.id ? null : prev))}
                      onPointerDown={(e) => {
                        if (e.button !== 0) return
                        e.stopPropagation()
                        nodeDragRef.current = {
                          pointerId: e.pointerId,
                          nodeId: node.id,
                          startX: e.clientX,
                          startY: e.clientY,
                          origX: p.x,
                          origY: p.y,
                          moved: false,
                          node,
                        }
                      }}
                      onClick={(e) => e.stopPropagation()}
                      onKeyDown={(e) => {
                        if (e.key === 'Enter' || e.key === ' ') {
                          e.preventDefault()
                          e.stopPropagation()
                          handleNodeActivate(node)
                        }
                      }}
                      tabIndex={0}
                      role="button"
                      aria-label={node.label}
                    >
                      <title>{tip}</title>
                      <circle
                        r={r}
                        fill={node.ghost ? 'var(--dsw-alias-bg-layer-1)' : 'var(--dsw-alias-bg-layer-2)'}
                        stroke={isHovered || isSelected ? 'var(--dsw-alias-brand-primary)' : stroke}
                        strokeWidth={isHovered || isSelected ? 3.4 : 2.5}
                        strokeDasharray={node.ghost ? '4 3' : undefined}
                      />
                      {isSelected ? (
                        <circle r={r + 4} fill="none" stroke="var(--dsw-alias-brand-primary)" strokeWidth={1.2} strokeOpacity={0.5} />
                      ) : null}
                      <g transform={`translate(0 ${r + 2}) scale(${labelScale})`}>
                        <text
                          y={11}
                          textAnchor="middle"
                          fill="var(--dsw-alias-label-primary)"
                          stroke="var(--dsw-alias-bg-base)"
                          strokeWidth={3}
                          strokeLinejoin="round"
                          style={{ paintOrder: 'stroke' }}
                          fontSize={12}
                          fontWeight={isHovered || isSelected ? 600 : 400}
                        >
                          {label}
                        </text>
                        {mode === 'links' && model.types.length > 1 && !node.ghost ? (
                          <text
                            y={23}
                            textAnchor="middle"
                            fill="var(--dsw-alias-label-secondary)"
                            stroke="var(--dsw-alias-bg-base)"
                            strokeWidth={3}
                            strokeLinejoin="round"
                            style={{ paintOrder: 'stroke' }}
                            fontSize={10}
                          >
                            {node.type}
                          </text>
                        ) : null}
                      </g>
                    </g>
                  )
                })}
              </g>
            </svg>

            {selectedNode && mode === 'concepts' ? (
              <div className="kbx-graph-detail" role="region" aria-label={selectedNode.label}>
                <div className="kbx-row" style={{ justifyContent: 'space-between' }}>
                  <strong style={{ fontSize: 13 }}>{selectedNode.label}</strong>
                  <IconButton icon="close" label={t('close')} size={13} onClick={() => setSelectedId(null)} />
                </div>
                <div className="kbx-row kbx-small kbx-muted" style={{ flexWrap: 'wrap' }}>
                  {selectedNode.score !== undefined ? <span>{t('scoreLabel', { score: selectedNode.score.toFixed(2) })}</span> : null}
                  {selectedNode.pageCount !== undefined ? <span>· {t('pagesShort', { count: selectedNode.pageCount })}</span> : null}
                </div>
                <div style={{ display: 'flex', flexDirection: 'column', gap: 2, maxHeight: 120, overflow: 'auto' }}>
                  {(selectedNode.pagePaths || []).slice(0, 8).map((pp) => (
                    <button
                      type="button"
                      key={pp}
                      className="kbx-path-chip kbx-mono"
                      title={t('openPageFromConcept', { path: pp })}
                      onClick={() => props.onOpenPath(pp)}
                    >
                      <span className="kbx-ellipsis">{pp}</span>
                    </button>
                  ))}
                </div>
                <div className="kbx-row kbx-wrap">
                  <Button size="sm" aria-label={t('searchConcept')} onClick={() => props.onSearchConcept(selectedNode.conceptKey || selectedNode.label)}>{t('searchThisConcept')}</Button>
                  {selectedNode.pagePaths && selectedNode.pagePaths[0] ? (
                    <Button size="sm" variant="primary" onClick={() => props.onOpenPath(selectedNode.pagePaths![0])}>{t('openFirstPage')}</Button>
                  ) : null}
                </div>
              </div>
            ) : null}
            {selectedNode && selectedNode.ghost && mode !== 'concepts' ? (
              <div className="kbx-graph-detail" role="region" aria-label={selectedNode.label}>
                <div className="kbx-row" style={{ justifyContent: 'space-between' }}>
                  <strong style={{ fontSize: 13 }} className="kbx-ellipsis">{selectedNode.label}</strong>
                  <IconButton icon="close" label={t('close')} size={13} onClick={() => setSelectedId(null)} />
                </div>
                <div className="kbx-row kbx-small kbx-muted">
                  <Badge variant="neutral">{t('graphLegendExternal')}</Badge>
                </div>
                {selectedNode.description || selectedNode.targetPath ? (
                  <div className="kbx-small kbx-mono" style={{ wordBreak: 'break-all' }}>{selectedNode.description || selectedNode.targetPath}</div>
                ) : null}
                <div className="kbx-row kbx-wrap">
                  {safeHttpUrl(selectedNode.externalUrl) ? (
                    <a
                      className="kbx-btn kbx-btn-sm"
                      style={{ textDecoration: 'none' }}
                      href={safeHttpUrl(selectedNode.externalUrl) || undefined}
                      target="_blank"
                      rel="noopener noreferrer"
                    >
                      {t('openExternalLink')}
                    </a>
                  ) : null}
                  {selectedNode.targetPath ? (
                    <Button size="sm" variant="primary" onClick={() => props.onOpenPath(selectedNode.targetPath!)}>{t('openPageAction')}</Button>
                  ) : null}
                </div>
              </div>
            ) : null}
          </>
        )}
      </div>

      <div className="kbx-nodes-drawer">
        <div className="kbx-row" style={{ padding: '4px 10px', justifyContent: 'space-between' }}>
          <button
            type="button"
            className="kbx-row"
            aria-expanded={showNodeList}
            onClick={() => setShowNodeList((v) => !v)}
            style={{ background: 'transparent', border: 0, color: 'var(--dsw-alias-label-primary)', fontSize: 12, fontWeight: 600, cursor: 'pointer', minHeight: 26, padding: 0 }}
          >
            <span style={{ display: 'inline-flex', transform: showNodeList ? 'rotate(90deg)' : undefined, transition: 'transform 120ms' }}>
              <IconChevron />
            </span>
            <span>{t('nodesList', { count: model.nodes.length })}</span>
          </button>
          <span className="kbx-small kbx-muted kbx-ellipsis" style={{ maxWidth: '65%' }} title={footerHint}>{footerHint}</span>
        </div>
        {showNodeList ? (
          <div className="kbx-nodes-list">
            {model.nodes.map((node) => (
              <button
                type="button"
                key={node.id}
                className="kbx-node-list-row"
                onClick={() => handleNodeActivate(node)}
                title={node.path || node.targetPath || node.label}
              >
                <span className="kbx-legend-swatch" style={{ background: node.ghost ? 'var(--dsw-alias-border-l2)' : typeColor(node.type, model.types) }} />
                <span className="kbx-ellipsis" style={{ flex: 1 }}>{node.label}</span>
                <Badge variant={node.ghost ? 'neutral' : 'brand'}>{node.ghost ? t('graphLegendExternal') : node.type}</Badge>
              </button>
            ))}
          </div>
        ) : null}
      </div>
    </div>
  )
}

function IconChevron() {
  return (
    <svg width={12} height={12} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={2} strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
      <path d="m9 6 6 6-6 6" />
    </svg>
  )
}
