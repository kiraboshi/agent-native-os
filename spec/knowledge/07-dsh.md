---
type: spec
title: "07 — Deep DSH integration"
description: Design section of the knowledge system specification: 07 — Deep DSH integration.
tags: [spec, knowledge, agentkb]
status: draft
last_verified: 2026-12-30
---

# 07 — Deep DSH integration

Status: draft. Evidence is the installed DSH `@deepseek-ai/dsh@0.3.0-rc.5`
(`$DSH_INSTALL_DIR` = `~/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh`,
packages under its `node_modules/@deepseek-ai/`), its `dsh-doc` references, the
agent-native-os repo (`dsh/plugins/*`, `dsh/cell-profile`, `spec/cell.md`,
`README.md`), and Decodex's knowledge integration (`src/ux/uxMcpTools.ts`,
`src/main/knowledge/knowledgeTools.ts`, `src/renderer/knowledgeAccess.ts`,
`src/renderer/plugins/knowledgeExplorerPlugin.ts`,
`src/main/runtime/dshTranscript.ts`, `src/main/knowledge/knowledgeMemorySource.ts`).
Items marked *(inference)* are design judgements, not verified behaviour;
items marked **unverified** were not confirmed in source.

## 0. Summary of recommendations

| # | Integration | Mechanism | Phase |
|---|---|---|---|
| 1 | Tools | One host plugin bundle `@local/dsh-knowledge` that registers **native tools** via `ctx.tools.register(defineTool(...))` calling the service HTTP API; each tool gets its own `guidance` prompt section, so restricting the tool removes the text too | 1 |
| 2 | Prompt / skill | `guidance` on the tools plus `ctx.systemPrompt.section({name:'knowledge', order:<runtime>})` for the "the service exists / how to cite" paragraph; skill `knowledge-library` shipped in the bundle via `ctx.skills.register()` (runtime provider) rather than copied to `~/.dsh/skills` | 1 |
| 3 | Session ingestion | Service reads `$DSH_HOME/sessions/<cwd-slug>/<session-id>/session.v4.jsonl.zstd` directly (offline, backfill, version-gated) + a tiny plugin push on `turn/end`/`session/event` as the low-latency path; the push is a cache nudge, the file is the source of truth | 1 |
| 4 | Retrieval hooks | Later, opt-in per profile: pre-step search injection (bounded, budgeted), compaction rescue, subagent parent-context. Not phase 1 | 2 |
| 5 | UI | Not worth building now; Decodex explorer is prior art; DSH Web slots can host a panel later | 3 |
| 6 | Config / install | Bundle with `package.json` (`dsh.bundle.patch`), `cordis.patch.yml`, `locale/*.json`, `icon.svg`, `docs/DETAIL.md`; install via `plugin_manager install_bundle` (or `dsh plugin --profile <p> add <dir>`); cell profiles add it to `dsh.profile.bundles` by default, memory off | 1 |
| 7 | Token / identity | DSH session id = identity; plugin reads the per-profile/agent token from env or credential record set by the launcher/cell runtime; memory capability is a separate scoped token, off by default | 1 |

## 1. Tools

### 1.1 Option (a): configuration-only MCP bundle — `@deepseek-ai/dsh-mcp-client`

Verified from `dsh-mcp-client/README.md`:

- A config-only bundle's `cordis.patch.yml` inserts one row
  `name: '@deepseek-ai/dsh-mcp-client'` with `serverName`, `transport:
  streamable-http`, `url`, `headers` (with `!!js` for secrets), and
  `failOnStartupError: true` (template `dsh-doc/templates/mcp/`).
- Tools appear as `mcp__<serverName>__<rawName>`, stable across restarts.
- Server `instructions` (the MCP `initialize` result) join the logged system
  prompt as literal text; changed/withdrawn instructions append a notice.
- `toolLoading: on-demand` adds `mcp__<serverName>__load_tools` plus a prompt
  catalog section listing each tool's name and a 160-char summary
  (`catalogDescriptionMaxLength`); a loaded tool joins only the calling agent.
- Failure semantics: initial connection failure with `failOnStartupError:
  false` still starts the harness, no tools appear, error logged. During an
  outage the last known tools stay listed and calls fail (`MCP_SERVER_UNAVAILABLE`
  / `MCP_CONNECTION_CLOSED`); reconnect doubles 500 ms→30 s, 10 attempts.
  With `failOnStartupError: true` activation is rejected (boot policy may still
  let an optional MCP entry fail without aborting — see `app-boot`).
- `expandTemplates: true` resolves `${credential:REF}` in `url`/`headers` from
  `ctx.credentials` (the local provider also reads the Host's inherited env)
  and redacts resolved values from diagnostics and failed results.
- **Known limitation**: `toolLoading: on-demand` is *outside* tool restrictions
  — loaded tools live in the calling agent's scope and `tools.restrict()` masks
  do not filter them; deny by name with `tools.guard()`. Also "any agent that
  sees the loader can load every listed tool".

Limits for knowledge specifically:

- **Token per agent is not possible with one row.** The MCP connection is one
  server per scope; `headers` are static for the process. A per-agent memory
  token cannot ride in a header. Options: one server row per capability
  (shared read server + a memory server mounted only in the agents/presets
  that may use memory, via `McpClientHost` in a plugin — `new McpClientHost(ctx)`
  mounts instances "below the managing plugin's fiber"; "Independent Agent
  scopes may reuse the same namespace because their tools and transports are
  isolated"), or use a server-side capability check keyed on a token that
  encodes the profile. The first is feasible but means a plugin anyway.
- **Guidance placement**: server instructions are the natural home for
  KNOWLEDGE_TOOL_GUIDELINES; DSH does deliver them (unlike zcode in Decodex's
  measurement, `uxMcpTools.ts`), and they are withdrawn/replaced correctly.
- **Fail-closed**: `failOnStartupError: true` makes the bundle row fail
  activation; the rest of the profile still boots. Tools do not exist; a
  turn that would have needed knowledge proceeds without it and the model
  sees no tool — not a hard error. If knowledge is mandatory for a cell,
  the plugin (option b) can refuse to activate or register a guard.
- **Tool naming**: `mcp__knowledge__search` is uglier for the model and for
  skills written against `knowledge_search`.

### 1.2 Option (b): host plugin registering native tools

Verified from `dsh-tools/README.md` and `dsh-tools/src`:

- `defineTool({ name, description, parameters, output: { schema, render },
  execute(args, exec) })`; register with `ctx.tools.register(...)` inside
  `apply`, which returns the disposer. The tool schema DSL supports `string`,
  `number`, `integer`, `boolean`, `null`, `array`, `object`, `json`, `oneOf`.
- A definition's `guidance` is a system-prompt section registered in the same
  effect and rendered **only while the viewing scope resolves the tool**;
  `tools.restrict()` removes both the schema and the guidance. Tools sharing a
  `section` name share one section listing the resolved tool names.
- Per-agent visibility: `ctx.tools.restrict(filter)` on an agent's context
  (`agent.ctx`, obtained in an `agent/created` listener) with `allow`/`deny`
  masks; `deny` accepts names nothing offers yet. A `ctx.tools.guard(guard)`
  is a synchronous monotonic deny after `tools/pre-execute` — the right place
  to deny a memory tool by name for an agent without the memory capability.
  A provider whose tool depends on agent state registers it in an
  `AgentToolRegistry` (`@deepseek-ai/dsh-tools/pipeline`) and calls
  `set(agent, names)` when the state changes (shipped Web, Plan, Office, Team
  tools do this).
- `tools/result` observes the final outcome; `tools/post-execute` can replace
  content or attach context. `exec.agent` and `exec.signal` are available in
  `execute`, so the plugin can read the **calling agent's session id** and
  per-agent state, and honour cancellation. This is the key capability the MCP
  bridge lacks: `headers` are process-wide, but a native tool can select the
  token/scope per call from `exec.agent`.
- Native root vs PTC: `ctx.tools` routes to the selected root; under a PTC
  root the model calls `run_code` and tools are bound in the program. Same
  registration API.
- Tool execution is ordinary HTTP `fetch` inside the Host process; no extra
  process. Failure is a thrown `HarnessError`-like error → model sees
  `Error: <message>`, turn continues.

Pros: per-agent capability (memory token / memory tools only for opted-in
agents), exact tool names (`knowledge_search`), session id and title in the
call for memory writes, fail-closed control, guidance lifecycle tied to the
tool, cancellation, and one place to enforce the Decodex `knowledge:read` /
`knowledge:memory` split (`src/renderer/knowledgeAccess.ts`).

Cons: the plugin is a bundle with code that must be maintained against DSH
versions (`engines.dsh: ^0.3.0-rc.5`); every schema change is a bundle
release; the HTTP contract (JSON shapes, errors) is ours to keep stable.

### 1.3 Option (c): both

Two surfaces of the same service, two auth models, two places to keep the
tool schema in sync. Only justified if the service's MCP endpoint is a public
contract for other engines (Claude Code, Codex, zcode — Decodex's MCP tools
already exist for those, `uxMcpTools.ts`). For DSH specifically, the native
plugin gives strictly more.

### 1.4 Recommendation

**Build (b) — the host plugin — as the DSH integration.** Ship the service's
MCP endpoint too (for non-DSH engines and as an escape hatch: a profile that
does not install the plugin can still connect a config-only MCP row), but do
not make DSH depend on it. Rationale: the requirements that matter for
knowledge memory — per-agent memory capability, session identity, fail-closed
behaviour, tool names matching the skill and Decodex guidelines — are only
expressible with native tools. The MCP bundle remains a five-line fallback.

*(inference)* Tool surface for the plugin, mirroring Decodex
`KNOWLEDGE_TOOLS` (names kept identical so the skill and guidelines carry
over; `knowledge_*` prefix, no `mcp__` namespace): `knowledge_search`,
`knowledge_search_all`, `knowledge_read_ref`, `knowledge_hypertext_ref`,
`knowledge_backlinks_ref`, `knowledge_links_ref`, `knowledge_list`,
`knowledge_entrypoints`, `knowledge_graph`, `knowledge_discovery` (subset
agreed with the search-API section). Memory search is a distinct tool or a
distinct argument gated by capability, as in Decodex (`boundaryType`,
`sourceMode`, `thread:` refs). Each tool's `guidance` carries one line of
`KNOWLEDGE_TOOL_GUIDELINES` rather than one tool carrying all five (DSH
discourages new tool guidance but accepts it; tool-design.md says "say each
fact once").

## 2. Prompt context and the skill

- **System prompt section**: `ctx.systemPrompt.section({ name, order, text,
  interpolate, retirement })` (`dsh-system-prompt/src/index.ts` `PromptSection`;
  `text` may be a function of `AssembleContext`). Sections are trimmed,
  sorted by `order` then name; same name nearest scope wins. Use
  `interpolate: false` for literal braces. Existing repo example:
  `dsh/plugins/dsh-sandbox-isolation-prompt/index.js` (order 700).
  The knowledge paragraph (service name, URL is an implementation detail,
  citation format, "search memory only when you need history") belongs in
  `guidance` on the search tool, not a separate always-on section, because
  DSH removes guidance with the tool (practices.md, system-prompt README).
  A small separate section is only for facts not tied to a tool: the
  service's name and the citation URI scheme.
- **Dynamic facts**: `ctx.systemPrompt.context({ name, order, text,
  required })` (`PromptContext`) materializes as a durable user-role snapshot,
  re-read before admission — good for "knowledge service reachable / index
  revision" if the agent should know whether memory is available. Empty text
  contributes nothing.
- **Server instructions via MCP**: only if option (a) is used.
- **The skill**: `knowledge-library` as a skill bundle
  `<name>/SKILL.md` with YAML frontmatter `name`, `description`,
  optional `whenToUse`, `disable-model-invocation`, `user-invocable`
  (`dsh-skill-filesystem/README.md`). Delivery options:
  1. `~/.dsh/skills` (user-dsh rank 400) — the current host setup; what the
     agent-native-os README notes as "Skills copied into `dsh-home/skills/`"
     for cells (spec/cell.md §6).
  2. **In the bundle**: `ctx.skills.register(...)` (embedded runtime skill,
     `runtime` provider, first-wins within a layer) or
     `ctx.skills.registerProvider(...)` (a provider with `list()`/`get()`).
     The skill then lives and dies with the plugin, appears in the session
     catalog with source "runtime", and is scoped to the preset layer the
     plugin is mounted in.
  3. `bundledSkillDir` at rank 600 via `dsh-skill-filesystem` config.
  Recommendation: **2** for DSH (plugin owns the skill; uninstalling the
  plugin removes the skill and tools together), while keeping the
  filesystem copy for non-DSH agents. The catalog line comes from
  `description` (capped by `dsh-tool-skill` `catalogDescriptionMaxLength`);
  the full body loads on demand via the `skill` tool. Note `dsh-tool-skill`
  has `excludedSkills` config, so a profile can hide the skill without
  removing the plugin (not recommended: skill without tools is useless).

## 3. Session ingestion

### 3.1 The DSH log (verified on this host)

`~/.dsh/sessions/<cwd-slug>/<session-id>/session.v4.jsonl.zstd`
(zstd-compressed JSONL; `session.lock` sibling). First line:

```json
{"type":"session","version":4,"id":"…","createdAt":1798502981764,
 "cwd":"<home>/…","parentSession":"session-…","isSeeded":false,
 "origin":"subagent","delegationDepth":1,"agentPreset":"ultracode"}
```

`SessionHeader` fields (`dsh-session/src/types.ts`): `version` (4 =
`SESSION_FORMAT_VERSION`), `id`, `createdAt`, `cwd?`, `parentSession?`,
`isSeeded`, `origin?: 'subagent' | 'side' | 'rewind'`, `delegationDepth?`,
`agentPreset?`. `origin` absence = ordinary session. The cwd slug directory is
not a reliable source of `cwd`; read the header.

Event lines carry `type`, `seq`, `time`, `data`. Observed in a real session:
`model/selection`, `sandbox/mode`, `approval/policy`, `permission/preset`,
`agent/inbox/spliced`, `turn/start`, `step/start`, `assistant/message`,
`step/end`, `tool/call`, `tool/result`, `turn/end`, `job/registered`,
`job/settled`, `subagent/descriptor`, `request/header`, `request/context`,
`system/message`. Known event types are listed in
`dsh-session/src/known-event-types.ts` (`turn/end`, `session/title`,
`session/title-llm-request`, …). `turn/end` data: `{ turn, reason:
TurnEndReason }`. `assistant/message` data: `{ turn, step, message: {
role: 'assistant', content: [...], source: { kind: 'model', provider,
model, replayState } } }`; content blocks include `text`, `reasoning`,
`tool-call`. `user/message` data: `{ content, source: { kind, form?, … },
role: 'user', id }` with `surfaceOp` (e.g. `append`). Compaction writes a
`user/message` replacement with `surfaceOp: { op: 'replace', startSeq, endSeq }`
and source marker `{ kind: 'compact-checkpoint' }`
(`dsh-compaction/src/checkpoint.ts`), and the shadowed events stay in the log.

`user/message` sources observed: `user` (human), `agent-message` (`form:
relay`, parent→child), `agent-instructions` (`form: instructions`),
`runtime-context` (`form: snapshot`), `skill-catalog` (`form: catalog`),
`time-context` (`form: snapshot`). `MessageSourceMap` in `dsh-llm/src/message.ts`
is merge-extensible; consumers fall through unknown kinds.

### 3.2 Adapter rules for the parser section

*(design, from the above)* — turn = `turn/start`…`turn/end` bracket, or
`user/message` (source kind `user`) … the last `assistant/message` before the
next human `user/message`. Request text = human `user/message` text blocks
only; skip `runtime-context`, `agent-instructions`, `skill-catalog`,
`time-context` reminders (they are harness boilerplate, not what was said).
Response = `assistant/message` `text` blocks; skip `reasoning` and
`tool-call` blocks and `tool/result`. Model/provider = `assistant/message`
`message.source.{provider,model}` (or the `model/selection` event when a turn
has no assistant message). `cwd` = header `cwd`. Origin: `subagent`/`side`/
`rewind` from header `origin`; interactive vs automated: header `origin`
absent is interactive; automated threads are those created by wake/cron/
subagent tools — in agent-native-os that is `dsh-xmpp-wake` (`createTask:
true`) and `spawn_configured_agent`; there is no DSH header field for "this
turn was automated", so either the plugin that creates the session records
it (see 3.3) or the service infers it from the first user message source
(`agent-message` with `form: relay` → automated/fleet; `user` → human).
Title from `session/title` (last wins; a title may be LLM-generated —
`session/title-llm-request` precedes it). Session `id` is the memory thread
id; `parentSession` links subagents to parents (memory backlinks).
Decodex's mirror already does the same reduction (`parseDshMemory`,
`knowledgeMemorySource.ts`: `meta`/`user`/`assistant`/`think`/`tool`/`title`
records, chunks of one message concatenated by id, `MEMORY_LIMITS`
request 6 KB / response 10 KB / 400 turns) and reads the **mirror**, not
DSH's zstd log (`dshTranscript.ts`: "dsh persists its sessions in an
internal format … Decodex therefore owns one append-only JSONL file per dsh
thread").

### 3.3 Push from a plugin vs read the files

**Read the files** (service-side, preferred): no plugin needed, backfill of
all history, works for sessions from any profile under a registered
`$DSH_HOME`, independent of DSH uptime. Incremental: watch `mtime`/size per
file (Decodex `knowledgeMemorySync.ts` does exactly this: parse only files
whose `(mtime, size)` changed, checkpoint after batches, resumable and
idempotent). A zstd JSONL file is append-framed, but a torn tail line must be
skipped (Decodex: "a torn tail line (crash mid-append) is skipped, not
fatal"). Format risk: v4 is internal and DSH migrates it (v0→v4 migration
packages exist, `SESSION_FORMAT_VERSION = 4`); the parser must gate on
`header.version` and log unknown types rather than fail. The service should
also accept a documented "log may be rewritten by a migration" rescan.

**Push from a plugin**: listen on `session/event` (`dsh-session/src/index.ts`:
`'session/event'(session, event)` scoped, durable event feed) or per-agent
`agent/turn-stopping` / `turn/end` events and POST the turn to the service
immediately. Pros: low latency (memory available to the very next session),
the plugin knows the origin (it created the session or sees the
`agent/inbox/spliced` source), and can attach the per-agent token so the
service can enforce "this agent writes only its own memory". Cons: misses
sessions of profiles without the plugin, duplicates the parser, a second
write path to reconcile. `practices.md`: "Do not append session events with a
new type" — the plugin does not need to write to the log; it only reads
events.

**Recommendation**: files are the source of truth and the backfill path; the
plugin (phase 1, same bundle) pushes only a *notification*: `session/event` on
`turn/end` → POST `/v1/memory/sessions/<id>/touch` (or the turn JSON) to the
service, which then reads the file. One parser, fast index, fail-open (service
down → file scan catches up). *(inference)*

## 4. Retrieval inside the harness

Mechanisms verified to exist:

- `agent/pre-step` waterfall: `(payload: { agent, messages, turn, step,
  signal, modelSelection }, next) => Promise<PreStepDecision>`; the decision
  is `{ kind: 'reject' }` or `{ kind: 'enter', messages, startsRequestSeries? }`.
  A listener that does not own the decision returns `next()`; a rewriting
  listener spreads the decision. `messages` is the claimed batch (the new
  user message, injected context, steering), not the whole history.
- `agent.inject(message: UserMessage)` queues model-facing context for the
  next pre-step without waking the driver; it is logged as
  `agent/inbox/spliced` at call time and enters the next admitted step
  (practices.md). `UserMessage` needs `id`, `content`, `source` (a merge-
  extensible `kind`; UI shows unknown kinds with the bare kind). Context forms
  include `snapshot` (sections), `notice` (one-line summary, 120 chars),
  `relay`, `recall` ("material lifted out of another session's log").
- `agent/turn-stopping` runs before an otherwise completed turn closes and
  can steer to keep it open. `tools/result` observes tool outcomes.
- `sessionProjections`: a pure synchronous `apply(state, event)` fold with
  `stateVersion`, `wire.view` for clients; read with `stateOf()`. Right place
  for per-session state (e.g. "which knowledge hits were already injected",
  "compaction count"), not for searching.
- `ctx.goals.get(agent)` returns the current goal view (objective, phase,
  rounds) — available for a goal-context injection.
- `dsh-experimental-session-search` (opt-in, off in Web/Desktop, hidden from
  default lists) registers five read-only tools `session_search`,
  `session_event_search`, `session_trace`, `session_event_trace`,
  `session_event_read`; authorization: cross-session access only when the
  target session's `cwd` **exactly** matches the caller's; the `chat` preset
  excludes these tools. This is raw-log search across same-cwd sessions, not
  knowledge.

Recommendations, with risk:

| Hook | Value | Risk | Phase |
|---|---|---|---|
| **Pre-step search injection** — in `agent/pre-step`, when the batch contains a human `user/message` (source kind `user`), search the project library (not memory) with the message text, inject top-k (k≤3, ≤~600 tokens total) as a `UserMessage` with a `snapshot`/`recall` source through `agent.inject` or by rewriting the decision's `messages` | High for "did we already decide X" | Context bloat, noise, a search per step on every message; if the search is slow it delays every step (must be bounded by `signal` + a timeout, and fail-open); a repeated query each step re-injects. Mitigations: only on human `user` messages, cache by message id, a per-turn budget, skip when the agent already called `knowledge_search` this turn (read `tool/call` from the session), project-scoped only. Decodex's runaway-search evaluation (docs/evaluations/2026-10-20-agent-runaway-searches.md) shows agents make useless broad searches when they lack a read tool; giving a good read tool is the first fix, automatic injection is a second | 2, opt-in per profile (`config.preStepSearch: { enabled: false, topK: 3, maxBytes: 2400 }`) |
| **Compaction rescue** — on `compaction/end` (session event, observed via `session/event`) or in the next `agent/pre-step` after a `user/message` with source `compact-checkpoint` / `surfaceOp.op === 'replace'`, re-inject the session's cited refs/decisions (from a projection of `knowledge_read_ref` tool results and `contentRef`s) as a small `recall` context | Preserves decisions across compaction; DSH already rebuilds the system head after compaction, so sections persist, but tool results are summarized away | Small; only re-injects what the session itself cited, so no new noise. Needs a projection keyed by the `compact-checkpoint` event | 2 |
| **Subagent parent context** — on `agent/created` for a child with `parentSession`, fetch the parent's last cited knowledge refs (or last `turn/end` decisions) and `inject()` a short `recall` context | High for fleets (lead → workers); agent-native-os cells are exactly this | Parent's context may be large; bound to refs/titles, not text. `agent/created` listeners must not await `whenIdle()` | 2 |
| **Goal context** — when `ctx.goals.get(agent)` is present and its objective differs from the injected one, inject the goal's objective + linked knowledge refs | Low; goals are already in the session | Duplicate of existing goal text; skip | 3 / drop |
| **Session search bridge** — replace/augment `session_search` with knowledge memory search | Low: two tools searching overlapping corpora confuse the model; `dsh-tool-session-query` already covers same-cwd raw history | Do not replace; let the knowledge skill tell the agent "for what was said, use knowledge memory; for raw events, `session_search`". Only if `dsh-experimental-session-search` is enabled | 3 |
| **`agent/request` listeners** | — | Deprecated (`dsh-agent/README.md`: "Do not add new listeners") | never |

Phase 1: none of the hooks. Phase 1 = tools + guidance + skill + ingestion.
Phase 2 = pre-step injection (opt-in, off by default) and compaction rescue.
Phase 3 = subagent context, session-search guidance.

## 5. UI

Decodex's explorer (`knowledgeExplorerPlugin.ts`) is the prior art: two
widgets (main `explorer`, side `compact`) sharing one model and one view set:
address bar (refs or search), scope rail (libraries / all / session memory
behind a switch), lens tabs Search/Read/Links, body, inspector with
`contentAddress`, `contentRef`, `sectionAddress`, authority, generation,
revision, modifiedAt, relations, sourcePath; an "Agent view" toggle ("As an
agent sees it: the exact tool calls and results"); read-only, memory off by
default (FR-KG7), permission-gated (`knowledge:read`, `knowledge:memory`,
`knowledgeAccess.ts`). DSH's Web client has the same shape of extension:
a Client bundle (`dsh.client` in `package.json`, `./client` export) that
registers React components into slots via `ctx.slots.inject(ownerKey, () =>
ctx.slots.register(...))`, reads session-derived values through Host
`wire.view` projections, styles with `--dsw-alias-*` tokens, locale through
`ctx.locale`, and adds Chat rows through `ctx.uiConversation.events.register()`
+ the `conversation.chat.node` slot (practices.md, ui-plugin.md). A
"Knowledge" side panel (search + read + "agent view" that replays the tool
calls/results from the session log) is feasible later; it is **not worth
building in phase 1**: the agent's tool results already render in the chat
(tool cards), and the knowledge service is a web service whose own UI can
exist outside DSH. Phase 3. Do not build an iframe; do not import Harness
Client packages.

## 6. Configuration and installation

Bundle layout (host-plugin.md + `templates/`):

```
dsh/plugins/dsh-knowledge/
  package.json        name @local/dsh-knowledge, type module, exports {".", "./locale/*.json", "./icon"},
                      files [...], engines.dsh ^0.3.0-rc.5, dsh.bundle.patch ./cordis.patch.yml,
                      optional peerDependencies on @deepseek-ai/dsh-tools / dsh-system-prompt
  cordis.patch.yml    - insert: [{ id: knowledge, name: '@local/dsh-knowledge', config: {...} }]
  index.js            export const inject = ['tools','systemPrompt'] (skills optional via ctx.inject),
                      export const Config = {...}, export function apply(ctx, config) {...}
  locale/en.json      meta.title, meta.description, meta.detail
  docs/DETAIL.md      detail page (functionality, usage, limitations), <= 1 MiB
  icon.svg            <= 256 KiB, original artwork
  skills/knowledge-library/SKILL.md   (if shipped in bundle; registered with ctx.skills.register)
  test/               node --test (as dsh-sandbox-agentos/test)
```

Patch config keys *(proposal, consistent with other agent-native-os bundles
such as `dsh-sandbox-agentos` reading env + file fallbacks)*:

```yaml
- id: knowledge
  name: '@local/dsh-knowledge'
  config:
    serviceUrl: http://127.0.0.1:<port>          # or env DSH_KNOWLEDGE_URL
    tokenEnv: DSH_KNOWLEDGE_TOKEN                 # or credential record via ctx.credentials
    projectId: <cell or repo id>                  # maps cwd -> project; default: from registration file
    projectRegistry: ~/.config/agent-native-os/knowledge-projects.json  # cwd prefix -> project id
    memory:
      enabled: false                              # profile-wide default off
      tokenEnv: DSH_KNOWLEDGE_MEMORY_TOKEN
    tools:
      include: [knowledge_search, ...]            # optional allow-list
    ingest:
      pushOnTurnEnd: true
      sessionsDir: <DSH_HOME>/sessions            # for push only; file scan lives in the service
```

`Config` is validated at activation (host-plugin.md); config edits restart
the plugin unless a field is `.volatile()`; persist secrets as
`ctx.credentials.modifyRecord()` records, not config (configuration.md).

Installation: in DSH, `plugin_manager` `action: install_bundle` with the
absolute package directory (Web **Plugins → Add plugin** without the tool);
in a cell profile, the profile `package.json` lists it in `dsh.profile.bundles`
and `dependencies` (as `dsh/cell-profile/package.json` does for
`@local/dsh-xmpp-wake` with `link:`), materialized at provision time
(spec/cell.md §6 "pnpm install at provision time never at runtime"). The CLI
form is `dsh plugin --profile <p> add <dir>`
(`$DSH_INSTALL_DIR/README.md`). Do not hand-write the profile's
`package.json`/`cordis.patch.yml` (plugin-development.md); in this repo the
cell-profile template is the exception because it is a template rendered by
`agentctl cell dsh init`. `engines.dsh` should be set from the running
version (dsh-version.md).

Ships by default: add `@local/dsh-knowledge` to the `dsh/cell-profile`
bundle list and a `knowledge` row with `memory.enabled: false`; add to
`dsh/fleet-roles/cell-lead.md` a line that the knowledge library is
available via the knowledge tools and the `knowledge-library` skill. Host
profile (`~/.dsh/profiles/web`) is a user decision, not ours.

## 7. Token and identity

- **Session identity**: the DSH session id (UUID) is the agent id in the
  broker convention (`dsh-sandbox-agentos/index.js`: "The DSH session id is
  the broker agent id"; `agentos --agent-id <dsh session id>`). The native
  tool's `exec.agent` gives the calling agent, whose session id the plugin
  sends as `X-Agent-Id`/`X-Session-Id`. The service records it as the memory
  thread id, so memory written from a DSH session is addressable by the same
  id the ingestion parser uses. Verified: `Agent.session: Session`
  (`dsh-agent/src/runtime-types.ts`), `SessionHeader.id: SessionId`
  (`dsh-session/src/types.ts`); so `exec.agent.session.id` *(the `Session`
  object's own `id` getter was not read directly — **unverified**; check
  `dsh-session/src/index.ts` before coding)*.
- **Token source**: the launcher sets it. For a cell, the controller holds
  `runtime/cells/<id>/dsh-token` (spec/cell.md §6) and the cell DSH process
  env can carry `DSH_KNOWLEDGE_TOKEN` (read-only) and, when the profile opts
  in, `DSH_KNOWLEDGE_MEMORY_TOKEN`. For the host profile, an env var in the
  DSH launch or a `ctx.credentials` record (`expandTemplates`-style
  `${credential:REF}` or `credentials.modifyRecord()`). The plugin resolves
  it at call time (config `.volatile()` + `ctx.credentials`), never writes
  it to `cordis.patch.yml`. Ambient env is scrubbed for stdio MCP children
  but the Host plugin process inherits the DSH process env.
- **Capability model**: two scopes — `knowledge:read` (library search/read)
  and `knowledge:memory` (session memory search/read/write). Default: read
  allowed for every agent in a profile that has the plugin; memory **off**
  per profile (`memory.enabled: false`), opt-in per profile in
  `cordis.patch.yml` or per cell in the cell-profile template; per agent
  gating through `ctx.tools.restrict({ deny: ['knowledge_search_memory'] })`
  on `agent.ctx` in an `agent/created` listener (or an
  `AgentToolRegistry` that offers the memory tool only when the agent's
  token has the capability). The service also enforces it server-side from
  the token scope — the plugin gate is a UX, not the security boundary.
  Decodex's gate (`knowledgeAccess.ts`: a call is a memory call when it names
  a memory base, passes a `thread:` ref, or asks `boundaryType: personal` /
  `sourceMode: session`; memory bases are named `<project>-sessions`) is the
  model to copy.
- **Identity of automated agents**: a subagent's session id differs from
  its parent; the `parentSession` header and the `agent-message` relay source
  are what the service uses to attribute memory to the fleet.

## 8. Open questions

1. Does the knowledge service want per-agent tokens (minted by the
   controller/agentctl, carried in env) or one per-profile token with the
   session id in a header? The broker's profile token is shared by same-UID
   sessions (agent-native-os README); the knowledge service's memory privacy
   may need better.
2. Should the plugin's memory tools be registered always and denied by
   `tools.guard`, or registered per agent through `AgentToolRegistry`? The
   first keeps `toolOrder`/prompt stable; the second hides the schema
   entirely for non-opted agents.
3. Is the service's MCP endpoint required at all for phase 1? (Non-DSH
   engines and other clients — Claude Code, Codex — already use Decodex's
   MCP tools; the new service's MCP surface is the search-API section's call.)
4. Session format stability: does the service accept being broken by a DSH
   v5 migration, or should the push path be authoritative when the header
   version is unknown?
5. Pre-step injection: is it acceptable for the plugin to add a `UserMessage`
   with a new `source.kind` (e.g. `knowledge-recall`)? Unknown kinds render
   with the bare kind in the UI and fall through in consumers (verified), but
   a `form: 'recall'` carries the right UI semantics for "lifted from another
   session's log" — memory is not another session's log, so a new kind or
   `notice` is the honest choice.
6. Whether `dsh/cell-profile` should ship the knowledge bundle by default in
   cells at all (spec/cell.md §6: "bundle list = plugin policy; absent plugins
   don't exist in the cell"). A cell without network to the service should
   still boot: the plugin must fail-open (tools return an error, no
   activation failure) — contrast `failOnStartupError` for MCP.
7. Compaction rescue needs the set of knowledge refs the session cited; that
   is derivable from `tool/result` events for `knowledge_read_ref` /
   `knowledge_search` (the refs are in the result text) — verify the result
   format carries `contentRef` verbatim.
8. Title: `session/title` may arrive late or be LLM-generated; memory turns
   indexed before the title should be updated or the title stored as mutable
   metadata, not part of the indexed text.
