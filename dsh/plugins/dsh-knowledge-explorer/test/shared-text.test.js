import test from 'node:test'
import assert from 'node:assert/strict'
import {
  anchorOfText,
  plainInlineText,
  extractHeadings,
  splitFrontMatter,
  extractWikiLinks,
  extractQueryTerms,
  classifyHref,
  normalizePosix,
  posixDirname,
  isMemoryRef,
  isMemoryBaseName,
  parseThreadHandle,
  buildPageUri,
} from '../src/shared/text.js'

test('anchorOfText matches agentkb anchor rules', () => {
  assert.equal(anchorOfText('References and handles'), 'references-and-handles')
  assert.equal(anchorOfText('2.0 Recommendations at a glance'), '20-recommendations-at-a-glance')
  assert.equal(anchorOfText('2.2.3 pg_textsearch and the BM25 SQL'), '223-pg_textsearch-and-the-bm25-sql')
  assert.equal(anchorOfText('  -- Spaced   out -- '), 'spaced-out')
  assert.equal(anchorOfText('Unicode — em — dash'), 'unicode-em-dash')
  assert.equal(anchorOfText('___under___'), '___under___')
  assert.equal(anchorOfText('中文标题'), '')
  assert.equal(extractHeadings('## 中文标题')[0].anchor, 'section')
  assert.equal(anchorOfText('trailing---'), 'trailing')
  assert.equal(anchorOfText('---leading'), 'leading')
})

test('extractHeadings skips fenced code, handles setext and duplicate anchors', () => {
  const md = [
    '# Title',
    '```js',
    '# not a heading',
    '```',
    '## Forms',
    '### Forms',
    '## Forms',
    'Setext One',
    '=========',
    'Setext Two',
    '---',
    '~~~',
    '## fenced tilde',
    '~~~',
    '## After fence',
    '## [Linked `code` title](https://example.com)',
  ].join('\n')
  const h = extractHeadings(md)
  assert.deepEqual(h.map(x => x.anchor), [
    'title', 'forms', 'forms-1', 'forms-2', 'setext-one', 'setext-two', 'after-fence', 'linked-code-title',
  ])
  assert.deepEqual(h.map(x => x.level), [1, 2, 3, 2, 1, 2, 2, 2])
  assert.equal(h[1].line, 5)
  assert.equal(h.at(-1).text, 'Linked code title')
})

test('plainInlineText preserves intra-word underscores', () => {
  assert.equal(plainInlineText('**pg_textsearch** and `other_name`'), 'pg_textsearch and other_name')
})

test('splitFrontMatter parses scalars, arrays and list blocks without mutating body content', () => {
  const md = '---\nid: foo\ntags: [alpha, beta]\naliases:\n  - first\n  - second\ntitle: "Quoted: title"\n---\n\n# Body\nText'
  const { frontmatter, body, hasFrontmatter } = splitFrontMatter(md)
  assert.equal(hasFrontmatter, true)
  assert.equal(frontmatter.id, 'foo')
  assert.deepEqual(frontmatter.tags, ['alpha', 'beta'])
  assert.deepEqual(frontmatter.aliases, ['first', 'second'])
  assert.equal(frontmatter.title, 'Quoted: title')
  assert.equal(body.startsWith('# Body'), true)

  const plain = splitFrontMatter('# No front matter\n---\n')
  assert.equal(plain.hasFrontmatter, false)
  assert.equal(plain.body.startsWith('# No front matter'), true)
})

test('extractWikiLinks handles aliases and ignores inline/fenced code', () => {
  const md = [
    'See [[foo/bar|Label]] and [[plain-id]].',
    '`[[inline-code]]`',
    '```',
    '[[fenced]]',
    '```',
    '[[target#some-anchor|Section link]]',
  ].join('\n')
  const w = extractWikiLinks(md)
  assert.deepEqual(w, [
    { raw: '[[foo/bar|Label]]', target: 'foo/bar', label: 'Label' },
    { raw: '[[plain-id]]', target: 'plain-id', label: 'plain-id' },
    { raw: '[[target#some-anchor|Section link]]', target: 'target#some-anchor', label: 'Section link' },
  ])
})

test('extractQueryTerms dedupes and lowercases tokens', () => {
  assert.deepEqual(extractQueryTerms('Knowledge knowledge  broker! "Unix socket"'), ['knowledge', 'broker', 'unix', 'socket'])
})

test('classifyHref resolves anchors, relative pages, short refs and external links safely', () => {
  assert.deepEqual(classifyHref('docs/guide.md', '#part-2'), { kind: 'anchor', href: '#part-2', anchor: 'part-2' })
  const ext = classifyHref('docs/guide.md', 'https://example.com/x')
  assert.equal(ext.kind, 'external')
  assert.equal(ext.url, 'https://example.com/x')
  assert.equal(classifyHref('a/b/c.md', '../spec/SPEC.md#intro').path, 'a/spec/SPEC.md')
  assert.equal(classifyHref('a/b/c.md', '../spec/SPEC.md#intro').anchor, 'intro')
  assert.equal(classifyHref('a/b/c.md', '/root/page.md').path, 'root/page.md')
  assert.equal(classifyHref('a/b.md', 'other:path/to.md').kind, 'ref')
  assert.equal(classifyHref('a/b.md', 'thread:abc#turn-2').kind, 'ref')
  assert.equal(classifyHref('a/b.md', 'kb://notes/x').kind, 'ref')
  assert.equal(classifyHref('a/b.md', 'agentos://knowledge/lib/pages/x.md').kind, 'ref')
  assert.equal(normalizePosix('a/./b/../c'), 'a/c')
  assert.equal(posixDirname('a/b/c.md'), 'a/b')
  assert.equal(posixDirname('top.md'), '')
})

test('memory ref helpers and thread handle parsing', () => {
  assert.equal(isMemoryRef('thread:abc'), true)
  assert.equal(isMemoryRef('agentos://memory/sessions/threads/x/turn-1'), true)
  assert.equal(isMemoryRef('agent-native-os-sessions:threads/x/turn-1'), true)
  assert.equal(isMemoryRef('agent-native-os:README.md'), false)
  assert.equal(isMemoryBaseName('sessions'), true)
  assert.equal(isMemoryBaseName('proj-sessions'), true)
  assert.equal(isMemoryBaseName('proj'), false)
  assert.deepEqual(parseThreadHandle('thread:abc-def#turn-12'), { threadId: 'abc-def', turn: '12' })
  assert.deepEqual(parseThreadHandle('thread:abc-def'), { threadId: 'abc-def', turn: null })
  assert.equal(parseThreadHandle('plan:abc'), null)
})

test('buildPageUri encodes segments and anchor', () => {
  assert.equal(
    buildPageUri('my lib', 'docs/a b.md', 'some anchor'),
    'agentos://knowledge/my%20lib/pages/docs/a%20b.md#some%20anchor',
  )
})
