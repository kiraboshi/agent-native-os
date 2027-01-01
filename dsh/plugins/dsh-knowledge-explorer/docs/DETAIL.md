# Knowledge workbench

Adds a **Knowledge** entry (book icon) to the DSH Web sidebar and a `/kb` command
that opens the same page from any session. It is a human-facing workbench for
browsing knowledge directly, complementing `@local/dsh-knowledge` (which exposes
`knowledge_*` tools to the model). The two plugins do not replace or configure
each other and can run side by side.

## Sources

- **Libraries (agentkb)**: project knowledge bases from the agentos knowledge
  service (`agentkb`), such as `agent-native-os`. Browse directory trees, filter
  files by path, ranked entry points, concept catalog and topic clusters, and
  unresolved-link reports.
- **Session memory (agentkb)**: personal session turns in the central `sessions`
  base and `<project>-sessions` bases. Includes a preview of the session-start
  memory wake, filters by project and harness engine, previous/next turn
  navigation and whole-thread reading. Memory is always labelled provisional
  history, never authority.
- **Host notes (`~/.agents/knowledge`)**: the host-local shared `kb` library
  (`kb://<id>`), read directly from its derived `index.sqlite` in read-only mode.
  Includes BM25 and exact keyword search, tag and cluster filters, `[[wikilink]]`
  navigation, backlinks and front-matter display.

## What you can do

- **Search** one base, all libraries, libraries plus session memory, host notes,
  or every source at once. Results show matching lines/snippets, scores and
  memory provenance badges, and can open a page or start an agent question
  directly.
- **Read** Markdown rendered natively (GFM tables, lists, task lists, code blocks
  with copy buttons, blockquotes), with a raw Markdown view, heading outline,
  pinned section view (`#anchor` refs show `sectionContent` and pin `contentRef`),
  and in-page link navigation resolved by the service's hypertext map.
- **Follow structure**: clickable resolved outbound links, backlinks, separate
  memory mention labels, back/forward browser history inside the panel, and a
  jump box for `agentos://…`, `<kb>:path`, `thread:…` and `kb://…` references.
- **Explore graphs**: interactive SVG concept graphs (pan, zoom, drag nodes,
  click to open pages, filter by concept and edge type, optional out-of-scope
  targets) and weighted concept co-occurrence maps.
- **Ask agent**: from any agentkb page, memory turn or selected text passage, open a
  draft prompt citing the pinned `contentRef` (or a proposed-edit template that
  instructs a Git branch + PR workflow) and place it into a new session draft via
  **Draft in new session** — never auto-sent and never overwriting an existing
  draft (`whenDraftExists: 'append'`). The question field is optional; leaving it
  blank summarizes key points.
  **Host `kb` notes** do not have agentkb `contentRef`s, so Ask on a `kb` note cites
  its `kb://<id>` address, `sha256` and file path and explicitly instructs the
  agent to read it with the `kb` CLI (or file path) rather than
  `knowledge_read_ref`.

## Tokens and security

- Browser requests go to exact `/api/knowledge-explorer/*` POST routes on DSH's
  `connection.fetch` bridge: same-origin cookies, DSH origin/trust checks and
  owner-only enforcement apply. Tokens never reach the browser.
- Service tokens are resolved at call time via `ctx.credentials` and then
  `process.env` (`DSH_KNOWLEDGE_TOKEN`, `DSH_KNOWLEDGE_MEMORY_TOKEN`), matching
  `@local/dsh-knowledge`. If a call is refused with 401/403, the plugin retries
  once with the other token and otherwise surfaces the service's error message.
- `~/.agents/knowledge` is opened read-only (`DatabaseSync(..., { readOnly:
  true })`), closed after each query, and Markdown bodies are read only from file
  paths recorded in its `docs` table — never from client-supplied file paths.
  Markdown is rendered to React elements without `dangerouslySetInnerHTML`.

## Limits

- **No direct library writing**: agentkb Git libraries report
  `hostedContent.write: false` and the service refuses `write-page` with
  `read_only`. Library edits go through Git (`docs/` change + PR); use **Propose
  edit** to hand that task to an agent with the pinned citation.
- **External links**: links marked `external` show as *external (unchecked)*, not
  broken — the service does not fetch external URLs to verify them.
- **Discovery snapshots** are read-only here (no `refresh`/`reindex` admin
  writes). A base with a tiny corpus or pending sync may have an empty discovery
  snapshot; use Files, Search or Entry points instead.
- **Admin sync** calls `/kb/v1/bases/{kb}/sync` only when you click Sync; the
  service enforces the token's capability and any refusal is shown inline.
- Sidebar/main panel registration is standard DSH `sidebar.panellist` + `main`
  (`key: 'knowledge-explorer'`). Click the Knowledge row in the sidebar or type
  `/kb` to open it; closing returns to your current Conversation unchanged.
