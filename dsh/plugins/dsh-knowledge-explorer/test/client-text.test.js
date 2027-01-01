import test from 'node:test'
import assert from 'node:assert/strict'
import {
  parseMarkedSnippet,
  highlightSegments,
  escapeRegExp,
  safeHttpUrl,
  formatBytes,
  formatNumber,
  formatDateTime,
  stripMdExt,
  shortHash,
  anchorFromUri,
  turnNumberFromPath,
  sortThreadTurns,
  looksLikeKindHandle,
  filterFlatFiles,
  getOutboundLinks,
  filterLinksByKind,
  buildPageLinkGraph,
  buildConceptMapGraph,
  computeForceLayout,
} from '../src/client/format.js'

const START = String.fromCharCode(1)
const END = String.fromCharCode(2)

test('parseMarkedSnippet splits \\u0001 / \\u0002 markers into toggled mark segments', () => {
  assert.deepEqual(parseMarkedSnippet('plain text'), [{ text: 'plain text', mark: false }])
  assert.deepEqual(
    parseMarkedSnippet(`alpha ${START}beta${END} gamma`),
    [
      { text: 'alpha ', mark: false },
      { text: 'beta', mark: true },
      { text: ' gamma', mark: false },
    ],
  )
  assert.deepEqual(
    parseMarkedSnippet(`${START}one${END}${START}two${END}`),
    [
      { text: 'one', mark: true },
      { text: 'two', mark: true },
    ],
  )
  assert.deepEqual(parseMarkedSnippet(''), [])
  assert.deepEqual(parseMarkedSnippet(null), [])
  assert.deepEqual(parseMarkedSnippet(undefined), [])
})

test('highlightSegments escapes regex specials and prefers longest term', () => {
  const a = highlightSegments('PG_TextSearch is fast', ['pg_textsearch', 'pg'])
  assert.deepEqual(a, [{ text: 'PG_TextSearch', mark: true }, { text: ' is fast', mark: false }])

  const b = highlightSegments('foo.*bar vs fooxbar and a+b(c)', ['foo.*bar', 'a+b(c)'])
  const marked = b.filter((s) => s.mark).map((s) => s.text)
  assert.deepEqual(marked, ['foo.*bar', 'a+b(c)'])
  assert.ok(b.some((s) => !s.mark && s.text.includes('fooxbar')))

  assert.deepEqual(highlightSegments('abc', []), [{ text: 'abc', mark: false }])
  assert.deepEqual(highlightSegments('', ['x']), [])
  assert.equal(escapeRegExp('a.b*c?(d)[e]'), 'a\\.b\\*c\\?\\(d\\)\\[e\\]')
})

test('safeHttpUrl allows only http: and https:', () => {
  assert.equal(safeHttpUrl('https://example.com/a?b=1'), 'https://example.com/a?b=1')
  assert.equal(safeHttpUrl('http://127.0.0.1:3080/'), 'http://127.0.0.1:3080/')
  assert.equal(safeHttpUrl('HTTPS://Example.com'), 'https://example.com/')
  assert.equal(safeHttpUrl('javascript:alert(1)'), null)
  assert.equal(safeHttpUrl('  javascript:alert(1)'), null)
  assert.equal(safeHttpUrl('data:text/html;base64,PHNjcmlwdD4='), null)
  assert.equal(safeHttpUrl('vbscript:msgbox(1)'), null)
  assert.equal(safeHttpUrl('file:///etc/passwd'), null)
  assert.equal(safeHttpUrl('./relative.md'), null)
  assert.equal(safeHttpUrl(''), null)
  assert.equal(safeHttpUrl(null), null)
})

test('formatBytes, formatNumber, stripMdExt, shortHash, anchorFromUri', () => {
  assert.equal(formatBytes(0), '0 B')
  assert.equal(formatBytes(512), '512 B')
  assert.equal(formatBytes(1024), '1 KB')
  assert.equal(formatBytes(1536), '1.5 KB')
  assert.equal(formatBytes(1048576), '1 MB')
  assert.equal(formatBytes(null), '')
  assert.equal(formatBytes(-5), '')

  assert.equal(formatNumber(1234567), '1,234,567')
  assert.equal(stripMdExt('README.md'), 'README')
  assert.equal(stripMdExt('note.MD'), 'note')
  assert.equal(stripMdExt('dir.name/file'), 'dir.name/file')
  assert.equal(shortHash('sha256:0123456789abcdef'), '0123456789')
  assert.equal(anchorFromUri('agentos://knowledge/kb/pages/a.md#hello%20world'), 'hello world')
  assert.equal(anchorFromUri('agentos://knowledge/kb/pages/a.md'), null)
})

test('formatDateTime handles non-colon timezone offsets and fallbacks', () => {
  const out = formatDateTime('2027-01-01T15:18:35+1100')
  assert.match(out, /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$/)
  assert.equal(formatDateTime('plain-strings-without-date-parse'), 'plain-strings-wi')
  assert.match(formatDateTime(1767225600000), /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$/)
  assert.equal(formatDateTime(null), '')
})

test('sortThreadTurns sorts numerically by turn number', () => {
  const turns = [
    { path: 'threads/x/turn-10', ref: 'r10' },
    { path: 'threads/x/turn-2', ref: 'r2' },
    { path: 'threads/x/turn-1', ref: 'r1' },
  ]
  assert.deepEqual(sortThreadTurns(turns).map((t) => t.ref), ['r1', 'r2', 'r10'])
  assert.equal(turnNumberFromPath('threads/x/turn-42', 0), 42)
  assert.equal(turnNumberFromPath('unknown', 7), 7)
})

test('looksLikeKindHandle distinguishes kind handles from page/thread refs', () => {
  assert.equal(looksLikeKindHandle('plan:my-feature'), true)
  assert.equal(looksLikeKindHandle('Decision:abc'), true)
  assert.equal(looksLikeKindHandle('kb:docs/a.md'), false)
  assert.equal(looksLikeKindHandle('thread:abc#turn-2'), false)
  assert.equal(looksLikeKindHandle('agentos://knowledge/kb/pages/a.md'), false)
  assert.equal(looksLikeKindHandle('kb://some-id'), false)
  assert.equal(looksLikeKindHandle(''), false)
})

test('filterFlatFiles matches all space-separated tokens case-insensitively and caps results', () => {
  const files = [
    { path: 'docs/Plans/Spec.md', name: 'Spec.md' },
    { path: 'docs/plans/eval.md', name: 'eval.md' },
    { path: 'src/plans/code.ts', name: 'code.ts' },
  ]
  const r1 = filterFlatFiles(files, 'DOCS spec')
  assert.equal(r1.totalMatches, 1)
  assert.equal(r1.items[0].path, 'docs/Plans/Spec.md')
  assert.equal(r1.limitReached, false)

  const many = Array.from({ length: 5 }, (_, i) => ({ path: `dir/doc-${i}.md`, name: `doc-${i}.md` }))
  const r2 = filterFlatFiles(many, 'doc', 2)
  assert.equal(r2.items.length, 2)
  assert.equal(r2.totalMatches, 5)
  assert.equal(r2.limitReached, true)

  assert.deepEqual(filterFlatFiles(files, '   '), { items: [], totalMatches: 0, limitReached: false })
})

test('getOutboundLinks and filterLinksByKind normalize agentkb and kb links', () => {
  const pageLinks = getOutboundLinks({
    kind: 'page',
    links: [
      { kind: 'page', label: 'A', target: './a.md', targetRef: 'agentos://k/a', targetPath: 'a.md', targetKnowledgeBase: 'kb1', anchor: null, line: 3, context: 'ctx', exists: true, isExternal: false },
      { kind: 'link', label: 'Ext', target: 'https://example.com', targetRef: null, targetPath: null, targetKnowledgeBase: null, anchor: null, line: 4, context: '', exists: false, isExternal: true },
      { kind: 'page', label: 'Missing', target: './gone.md', targetRef: null, targetPath: 'gone.md', targetKnowledgeBase: 'kb1', anchor: null, line: 5, context: '', exists: false, isExternal: false },
    ],
  })
  assert.equal(pageLinks.length, 3)
  assert.equal(filterLinksByKind(pageLinks, 'internal').length, 2)
  assert.equal(filterLinksByKind(pageLinks, 'external').length, 1)
  const unresolved = filterLinksByKind(pageLinks, 'unresolved')
  assert.equal(unresolved.length, 1)
  assert.equal(unresolved[0].label, 'Missing')
  assert.equal(unresolved[0].targetPath, 'gone.md')

  const kbLinks = getOutboundLinks({
    kind: 'kb',
    wikilinks: [
      { raw: '[[Note A]]', target: 'Note A', label: 'Note A', resolvedId: 'id-a', exists: true },
      { raw: '[[Gone]]', target: 'Gone', label: 'Gone', resolvedId: null, exists: false },
    ],
    links: [{ dst: 'https://example.com', label: 'Ext', kind: 'link', resolvedId: null, title: null, exists: true }],
  })
  assert.equal(kbLinks.length, 3)
  assert.equal(kbLinks[0].section, 'wiki')
  assert.equal(kbLinks[0].kbId, 'id-a')
  assert.equal(kbLinks[1].exists, false)
  assert.equal(kbLinks[1].kbId, null)
  assert.equal(kbLinks[2].isExternal, true)
})

test('buildPageLinkGraph matches aliases and handles out-of-scope ghosts and filters', () => {
  const graph = {
    concepts: [
      { conceptId: 'docs/llmproxy', path: 'docs/llmproxy.md', ref: 'agentos://knowledge/kb/pages/docs/llmproxy.md', type: 'module', title: 'LLM Proxy', description: '', tags: [] },
      { conceptId: 'docs/setup', path: 'docs/setup.md', ref: 'agentos://knowledge/kb/pages/docs/setup.md', type: 'guide', title: 'Setup', description: '', tags: [] },
    ],
    edges: [
      { sourceConceptId: 'docs/llmproxy', sourcePath: 'docs/llmproxy.md', targetConceptId: 'llmproxy-dsh-setup', targetPath: 'llmproxy-dsh-setup.md', edgeType: 'markdown_link' },
      { sourceConceptId: 'docs/setup.md', targetConceptId: 'docs/llmproxy', edgeType: 'cross_kb' },
      { sourceConceptId: 'docs/llmproxy', targetConceptId: 'docs/setup', edgeType: 'library_link' },
    ],
  }

  const hidden = buildPageLinkGraph(graph, { showOutOfScope: false })
  assert.equal(hidden.nodes.length, 2)
  assert.equal(hidden.edges.length, 2)
  assert.equal(hidden.stats.totalLinks, 3)
  assert.equal(hidden.stats.shownLinks, 2)
  assert.equal(hidden.stats.outOfScopeTargetsHidden, 1)
  assert.equal(hidden.stats.hiddenOutOfScopeLinks, 1)
  assert.ok(!hidden.nodes.some((n) => n.ghost))

  const shown = buildPageLinkGraph(graph, { showOutOfScope: true })
  assert.equal(shown.nodes.length, 3)
  assert.equal(shown.edges.length, 3)
  const ghost = shown.nodes.find((n) => n.ghost)
  assert.ok(ghost)
  assert.equal(ghost.targetPath, 'llmproxy-dsh-setup.md')
  assert.equal(ghost.label, 'llmproxy-dsh-setup.md')
  assert.equal(shown.stats.outOfScopeTargetsHidden, 0)

  // Type filter excludes the excluded concept's edges without converting it to ghost.
  const typed = buildPageLinkGraph(graph, { showOutOfScope: true, typeFilter: 'module' })
  assert.equal(typed.nodes.filter((n) => !n.ghost).length, 1)
  assert.ok(!typed.nodes.some((n) => n.ghost && n.targetPath === 'docs/setup.md'))
  assert.ok(!typed.edges.some((e) => e.target === 'docs/setup' || e.source === 'docs/setup'))

  const noEdgeType = buildPageLinkGraph(graph, { showOutOfScope: true, enabledEdgeTypes: [] })
  assert.equal(noEdgeType.edges.length, 0)
  assert.equal(noEdgeType.stats.hiddenFilterLinks, 3)

  const onlyCross = buildPageLinkGraph(graph, { showOutOfScope: false, enabledEdgeTypes: ['cross_kb'] })
  assert.equal(onlyCross.edges.length, 1)
  assert.equal(onlyCross.edges[0].edgeType, 'cross_kb')
})

test('buildConceptMapGraph seeds from topConcepts/catalog and wires conceptEdges', () => {
  const discovery = {
    topConcepts: [{ key: 'alpha', label: 'Alpha', score: 3, pageCount: 5, occurrences: 10, pagePaths: ['alpha.md'] }],
    catalog: [
      { key: 'alpha', label: 'Alpha', score: 3, pageCount: 5, occurrences: 10, pagePaths: ['alpha.md'] },
      { key: 'beta', label: 'Beta', score: 2, pageCount: 2, occurrences: 4, pagePaths: ['beta.md'] },
    ],
    conceptEdges: [
      { source: 'alpha', target: 'Beta', weight: 2.5, relation: 'shared_pages' },
      { source: 'alpha', target: 'alpha', weight: 1 },
    ],
  }
  const m = buildConceptMapGraph(discovery)
  assert.equal(m.nodes.length, 2)
  assert.equal(m.edges.length, 1)
  assert.equal(m.edges[0].weight, 2.5)
  assert.equal(m.nodes.find((n) => n.id === 'beta').path, 'beta.md')

  const fallback = buildConceptMapGraph({ topConcepts: [], catalog: discovery.catalog, conceptEdges: discovery.conceptEdges })
  assert.equal(fallback.nodes.length, 2)
  assert.equal(fallback.edges.length, 1)

  const capped = buildConceptMapGraph({
    topConcepts: Array.from({ length: 20 }, (_, i) => ({ key: `k${i}`, label: `K${i}`, pageCount: 1, pagePaths: [`k${i}.md`] })),
    catalog: [],
    conceptEdges: [],
  }, { maxNodes: 5 })
  assert.equal(capped.nodes.length, 5)
})

test('computeForceLayout repels nodes apart instead of collapsing them to one point', () => {
  const nodes = Array.from({ length: 10 }, (_, i) => ({ id: `n${i}` }))
  const edges = Array.from({ length: 9 }, (_, i) => ({ source: 'n0', target: `n${i + 1}`, weight: 1 }))
  const pos = computeForceLayout(nodes, edges, 0)
  assert.equal(Object.keys(pos).length, 10)
  const xs = Object.values(pos).map(p => p.x)
  const spanX = Math.max(...xs) - Math.min(...xs)
  assert.ok(spanX > 200, `expected spread-out layout, got spanX=${spanX}`)
  for (let i = 0; i < nodes.length; i++) {
    for (let j = i + 1; j < nodes.length; j++) {
      const a = pos[nodes[i].id]
      const b = pos[nodes[j].id]
      const d = Math.hypot(a.x - b.x, a.y - b.y)
      assert.ok(d > 45, `nodes ${nodes[i].id} and ${nodes[j].id} too close: ${d}`)
    }
  }
  // Deterministic for same seed and input order
  const pos2 = computeForceLayout(nodes, edges, 0)
  assert.deepEqual(pos, pos2)
})

test('buildPageLinkGraph handles real agentkb shape: relative OKF ids, external targetResource links, self loops', () => {
  const graph = {
    concepts: [
      { conceptId: 'docs/llmproxy', path: 'docs/llmproxy.md', ref: 'agentos://knowledge/kb/pages/docs/llmproxy.md', type: 'doc', title: 'LLM proxy', description: '', tags: [] },
      { conceptId: 'docs/llmproxy-dsh-setup', path: 'docs/llmproxy-dsh-setup.md', ref: 'agentos://knowledge/kb/pages/docs/llmproxy-dsh-setup.md', type: 'guide', title: 'Setup', description: '', tags: [] },
      { conceptId: 'docs/research/nix', path: 'docs/research/nix.md', ref: 'agentos://knowledge/kb/pages/docs/research/nix.md', type: 'research', title: 'Nix', description: '', tags: [] },
    ],
    edges: [
      { sourceConceptId: 'docs/llmproxy', sourcePath: 'docs/llmproxy.md', targetConceptId: 'llmproxy-dsh-setup', targetPath: 'llmproxy-dsh-setup.md', edgeType: 'library_link', label: 'doc:setup' },
      { sourceConceptId: 'docs/llmproxy-dsh-setup', sourcePath: 'docs/llmproxy-dsh-setup.md', targetConceptId: 'llmproxy', targetPath: 'llmproxy.md', edgeType: 'depends_on' },
      { sourceConceptId: 'docs/llmproxy', sourcePath: 'docs/llmproxy.md', targetConceptId: 'research/nix', targetPath: 'research/nix.md', edgeType: 'library_link' },
      { sourceConceptId: 'docs/llmproxy', sourcePath: 'docs/llmproxy.md', targetConceptId: 'llmproxy', targetPath: 'llmproxy.md', edgeType: 'library_link' },
      { sourceConceptId: 'docs/llmproxy', sourcePath: 'docs/llmproxy.md', targetConceptId: null, targetPath: null, targetResource: 'https://example.com/a', edgeType: 'markdown_link', label: 'Ext A' },
      { sourceConceptId: 'docs/llmproxy', sourcePath: 'docs/llmproxy.md', targetConceptId: null, targetPath: null, targetResource: 'https://example.com/a', edgeType: 'markdown_link', label: 'Ext A dup' },
    ],
  }
  const m = buildPageLinkGraph(graph, { showOutOfScope: false })
  assert.equal(m.nodes.length, 3)
  assert.equal(m.edges.length, 3) // self-loop excluded, external hidden, deduped internal kept
  assert.equal(m.stats.hiddenExternalLinks, 2)
  assert.equal(m.stats.selfLoopLinks, 1)
  assert.equal(m.stats.outOfScopeTargetsHidden, 0)
  assert.deepEqual(m.edgeTypes, ['depends_on', 'library_link']) // markdown_link external hidden from default chips

  const all = buildPageLinkGraph(graph, { showOutOfScope: true })
  const extGhosts = all.nodes.filter(n => n.ghost)
  assert.equal(extGhosts.length, 1) // duplicate URL target dedupes to one ghost node
  assert.equal(extGhosts[0].externalUrl, 'https://example.com/a')
  assert.ok(all.edges.some(e => e.edgeType === 'markdown_link'))
  assert.deepEqual(all.edgeTypes, ['depends_on', 'library_link', 'markdown_link'])
})
