/**
 * Type contracts for the Knowledge Explorer browser half.
 * Mirrors the Host `/api/knowledge-explorer/<op>` value payloads.
 */

export type TFunc = (key: string, params?: Record<string, string | number>) => string

export type SourceTab = 'libraries' | 'memory' | 'kb'
export type LibSubView = 'files' | 'start' | 'links'
export type CenterView = 'home' | 'reader' | 'search' | 'graph'
export type ScopeOption =
  | 'current-base'
  | 'libraries'
  | 'libraries+memory'
  | 'memory'
  | 'kb'
  | 'all-sources'
  | 'memory-base'

export interface ServiceInfo {
  reachable: boolean
  serviceUrl: string
  error?: string
  databaseState?: string | null
}

export interface BaseInfo {
  name: string
  cls: string
  boundaryType: string
  sourceMode: string
  sourceStatus: string | null
  pageCount: number
  wordCount: number
  project: string | null
  projectId: string | null
  repoRoot: string | null
  ref: string | null
  description: string | null
  lastRevision: string | null
}

export interface ProjectInfo {
  slug: string
  name: string
  root: string
  ref: string | null
  path: string | null
  libraryBase: string | null
  memoryBase: string | null
  status: string | null
}

export interface SharedKbSummary {
  available: boolean
  dir: string
  docCount: number
  noteCount: number
  tagCount: number
  clusterCount: number
  indexedAt: string | null
  error?: string
}

export interface OverviewValue {
  service: ServiceInfo
  bases: BaseInfo[]
  tokens: { library: boolean; memory: boolean }
  projects: ProjectInfo[]
  sharedKb: SharedKbSummary
}

export interface SearchRequest {
  source?: 'agentkb' | 'kb' | 'all'
  query: string
  mode?: 'bm25' | 'keyword'
  scope?: 'all' | 'base' | 'memory'
  kbName?: string
  includeMemory?: boolean
  limit?: number
  perKbLimit?: number
  project?: string
  engine?: string
  origin?: string
  tag?: string
  kind?: 'note' | 'source'
}

export interface SearchItemMetadata {
  engine?: string
  origin?: string
  project?: string | null
  model?: string
  startedAt?: string
  cwd?: string
  headerTitle?: string
}

export interface SearchItem {
  source: 'agentkb' | 'kb'
  kind: 'page' | 'memory' | 'kb'
  ref: string
  contentRef?: string | null
  handle?: string | null
  base?: string
  kbId?: string
  path?: string
  title: string
  score?: number
  matches?: string[]
  snippet?: string
  tags?: string[]
  metadata?: SearchItemMetadata
}

export interface SearchGroup {
  key: string
  label: string
  kind: 'library' | 'memory' | 'kb'
  base?: string
  total?: number
  items: SearchItem[]
  error?: { code?: string; message: string }
}

export interface SearchValue {
  groups: SearchGroup[]
  partialFailures?: unknown[]
}

export interface PageEntry {
  name: string
  type: string
  path: string
}

export interface PagesDirValue {
  path: string
  total: number
  entries: PageEntry[]
}

export interface PagesFlatValue {
  path: string
  total: number
  files: Array<{ path: string; name: string }>
  truncated: boolean
}

export interface HeadingItem {
  level: number
  text: string
  anchor: string
  line?: number
}

export interface LinkItem {
  kind: string
  label: string
  target: string
  targetRef: string | null
  targetPath: string | null
  targetKnowledgeBase: string | null
  anchor: string | null
  line: number | null
  context: string
  exists: boolean | null
  anchorExists: boolean | null
  isExternal: boolean
}

export interface BacklinkItem {
  source: string
  sourceTitle: string
  label: string
  line: number | null
  context: string
  targetRef: string | null
  targetPath: string | null
  anchor: string | null
}

interface DocBase {
  title: string
  content: string
  fullContent: string
  sectionContent: string | null
  anchor: string | null
  requestedAnchor: string | null
  headings: HeadingItem[]
  truncated: boolean
  byteLength: number | null
}

export interface AgentKbPageDoc extends DocBase {
  kind: 'page'
  source: 'agentkb'
  base: string
  path: string
  cls: string
  ref: string
  contentRef: string
  contentAddress: string
  repoRoot: string | null
  links: LinkItem[]
  backlinks: BacklinkItem[]
  memoryBacklinks?: BacklinkItem[]
}

export interface MemoryDoc extends DocBase {
  kind: 'memory'
  source: 'agentkb'
  base: string
  path: string
  cls: 'memory'
  ref: string
  contentRef: string
  contentAddress: string
  handle: string | null
  metadata: Record<string, string | number | boolean | null>
  previous: { ref: string; title: string } | null
  next: { ref: string; title: string } | null
  threadRef: string | null
  threadUri: string | null
  links?: LinkItem[]
  backlinks?: BacklinkItem[]
}

export interface ThreadDoc {
  kind: 'thread'
  source: 'agentkb'
  memoryBase: string
  threadId: string
  ref: string
  sectionContent?: string | null
  title: string
  turns: Array<{ ref: string; path: string; title: string }>
}

export interface KbWikilink {
  raw: string
  target: string
  label: string
  resolvedId: string | null
  exists: boolean
  anchor?: string | null
}

export interface KbOutboundLink {
  dst: string
  label: string | null
  kind: string | null
  resolvedId: string | null
  title: string | null
  exists: boolean
}

export interface KbDoc extends DocBase {
  kind: 'kb'
  source: 'kb'
  id: string
  ref: string
  kindLabel: string
  tags: string[]
  aliases: string[]
  mtime: number | null
  sha256: string | null
  sourcePath: string | null
  frontmatter: Record<string, string | string[]>
  rawContent: string
  byteLength: number
  headings: Array<{ level: number; text: string; anchor: string; line: number }>
  wikilinks: KbWikilink[]
  links: KbOutboundLink[]
  backlinks: Array<{ src: string; title: string; kind: string | null; exists?: boolean }>
  clusters: Array<{ method: string; clusterId: string; label: string | null }>
  sectionContent: null
}

export interface CandidatesDoc {
  kind: 'candidates'
  source: 'kb'
  query: string
  candidates: Array<{ id: string; title: string; kind: string }>
  title?: string
  content?: string
  ref?: string
  contentRef?: string
  sectionContent?: string | null
  anchor?: string | null
  requestedAnchor?: string | null
}

export type DocValue = AgentKbPageDoc | MemoryDoc | ThreadDoc | KbDoc | CandidatesDoc

export interface EntrypointItem {
  path: string
  title: string
  ref: string
  score: number
  inboundLinks: number
  outboundLinks: number
  headingCount: number
  unresolvedOutboundLinks: number
}

export interface GraphConcept {
  conceptId: string
  path: string
  ref: string
  type: string
  title: string
  description: string
  tags: string[]
}

export interface GraphEdge {
  sourceConceptId: string
  sourcePath?: string
  edgeType: string
  targetConceptId: string
  targetPath?: string
  targetResource?: string | null
  label?: string
}

export interface ConceptSummary {
  key: string
  label: string
  score?: number
  pageCount: number
  occurrences: number
  pagePaths: string[]
}

export interface ConceptEdge {
  source: string
  target: string
  weight: number
  relation?: string
  sharedPageCount?: number
}

export interface OrientValue {
  baseName: string
  entrypoints: EntrypointItem[]
  graph: {
    concepts: GraphConcept[]
    edges: GraphEdge[]
    truncated: boolean
  }
  discovery: {
    status: string
    error?: string
    topConcepts: ConceptSummary[]
    catalog: ConceptSummary[]
    clusters: Array<{ key: string; label: string; score?: number; pages: string[]; conceptKeys: string[] }>
    conceptEdges: ConceptEdge[]
  }
}

export interface UnresolvedItem {
  sourcePath: string
  target: string
  targetRef: string | null
  targetPath: string | null
  label: string
  kind: string
  line: number | null
  context: string
  isExternal: boolean
}

export interface UnresolvedValue {
  baseName: string
  total: number
  items: UnresolvedItem[]
}

export interface StatusJobItem {
  id: number
  kind: string
  status: string
  baseId: string
  attempts: number
  maxAttempts: number
  createdAt?: number
  availableAt?: number
  progress?: unknown
  resultSummary?: string | null
  errorSummary?: string | null
}

export interface StatusValue {
  status: any
  error?: { code?: string; message: string }
  projects: any[]
  jobs: {
    counts: Record<string, number>
    items: StatusJobItem[]
  }
}

export interface WakeEntry {
  ref: string
  handle: string | null
  title: string
  summary: string
  excerpt: string
  tier: string
}

export interface WakeValue {
  base: string
  project: string | null
  totalTurns: number
  returned: number
  note: string
  entries: WakeEntry[]
}

export interface KbCatalogValue {
  available: boolean
  dir: string
  indexedAt: string | null
  tags: Array<{ tag: string; count: number }>
  clusters: Array<{ key: string; method: string; clusterId: string; label: string; count: number }>
  docs: Array<{
    id: string
    title: string
    kind: string
    tags: string[]
    aliases: string[]
    mtime: number | null
    clusterIds: string[]
  }>
  error?: string
}

export type OpenArgs = Record<string, unknown>

export interface HistoryEntry {
  refKey: string
  openArgs: OpenArgs
  label: string
  highlightQuery?: string
  viaLinkAnchor?: string
}

export interface NormalizedLink {
  key: string
  section: 'wiki' | 'links'
  kind: string
  label: string
  target: string
  targetRef: string | null
  kbId: string | null
  targetPath: string | null
  targetKnowledgeBase: string | null
  anchor: string | null
  line: number | null
  context: string
  exists: boolean | null
  isExternal: boolean
  isWiki: boolean
}
