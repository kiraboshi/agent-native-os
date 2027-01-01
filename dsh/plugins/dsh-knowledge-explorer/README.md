# Interactive Knowledge workbench for DSH Web

`@local/dsh-knowledge-explorer` adds a **Knowledge** page to the DSH Web GUI
(sidebar icon + `/kb` command) for interacting directly with the knowledge
bases on this host instead of only through model tool calls.

It works alongside `@local/dsh-knowledge`: that bundle gives agents
`knowledge_*` tools; this bundle gives people a three-pane explorer with a Host
HTTP bridge and a React client panel.

## Surfaces

- Sidebar entry `knowledge-explorer` (`sidebar.panellist`, icon component) and
  global panel `knowledge-explorer` (`main` keyed slot, root scope), plus a
  client `/kb` slash command (`commandUi`) that selects the panel without
  writing anything to session logs.
- Host routes registered on `ctx.connection.fetch` (`POST /api/knowledge-explorer/*`,
  owner-only, cookie-auth same-origin, `cache-control: no-store`).

## Sources

1. **agentkb** — project libraries (`class: knowledge`) and session memory
   (`class: memory`: central `sessions` and `<project>-sessions`). Reached over
   HTTP on its Unix socket (or `http://` loopback URL).
2. **Shared host notes** — `~/.agents/knowledge` (`kb://` library): read-only
   SQLite FTS5 (`node:sqlite`, `readOnly: true`) + Markdown files from indexed
   `docs` rows.

## Build and test

No runtime npm dependencies: `client.js` is prebuilt and committed, and only
`require('react')` / `require('react/jsx-runtime')` at load time (baseline module
table). Markdown parsing (`mdast-util-from-markdown` + GFM) is bundled
statically into `client.js` by esbuild.

```sh
# Rebuild client.js (uses esbuild from DSH_INSTALL_DIR or the default runtime
# install, and mdast packages from local pnpm stores; override with
# KB_EXPLORER_PNPM_DIR if needed)
node scripts/build-client.mjs

# Unit + fake-server tests (no DSH needed)
node --test test/*.test.js
```

## Configuration

Optional `config` on the `knowledge-explorer` row (`cordis.patch.yml`):

| Key | Default | Meaning |
|---|---|---|
| `serviceUrl` | auto-detected | `unix:<path>` or `http://127.0.0.1:<port>`; `DSH_KNOWLEDGE_URL` env wins. Auto-detect checks `~/.local/share/agentkb/kb/run/knowledge.sock` and `/run/agent-native-os/knowledge/knowledge.sock`. |
| `tokenEnv` | `DSH_KNOWLEDGE_TOKEN` | Env var / credential name for library token, resolved via `ctx.credentials` then `process.env` at call time. |
| `memory.tokenEnv` (or `memoryTokenEnv`) | `DSH_KNOWLEDGE_MEMORY_TOKEN` | Env var / credential name for memory-capable token. |
| `projectId` | — | Optional `X-AgentOS-Project` header value sent upstream. |
| `sharedKbDir` | `~/.agents/knowledge` | Directory holding `index.sqlite` and indexed Markdown files. |
| `sharedKbEnabled` | `true` | Set `false` to hide/disable the `Host kb` source. |
| `timeoutMs` | `20000` | Upstream agentkb request timeout in ms (sync uses 60000). |

Tokens are never stored in configuration and never sent to the browser. To
change where the library lives, override `config` in your user `cordis.patch.yml`
and recompose the profile; tokens belong in the credentials store or process env.

## Install

With `plugin_manager` (or **Plugins → Add plugin** pointing at this directory):

```
plugin_manager({ action: 'install_bundle', target: '/abs/path/to/dsh-knowledge-explorer' })
```

After it applies, click **Knowledge** in the left sidebar (or type `/kb` in a
composer). Open pages are local to the browser UI and do not touch session logs
until you explicitly choose **Ask agent → Draft in new session**, which places a
prompt in a session draft for you to review and send. Agentkb pages/turns cite
their pinned `contentRef` (read with `knowledge_read_ref`); host `kb` notes cite
their `kb://` id + `sha256` and tell the agent to read with `kb show` or the file
path (since agentkb does not resolve `kb://` URIs).

## Markdown license note

Client rendering bundles `mdast-util-from-markdown`, `mdast-util-gfm`,
`micromark-extension-gfm` and `mdast-util-to-string` (all MIT licensed) from
local pnpm stores into the self-contained `client.js`.
