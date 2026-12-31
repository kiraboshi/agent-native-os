/**
 * agentctl cells in DSH: a `cell` tool plus the agentctl-cell skill.
 *
 * The tool calls the controller's Python cell API directly
 * (`agentctl_cell.cell_api`) through one long-lived JSON-lines worker
 * (`src/agentctl_cell_api.py`) — no `agentctl` CLI subprocess per call.  The
 * controller state root is shared with the operator, so there is one state
 * root and one audit chain.
 *
 * Actions are a thin wrapper: list/status/show/dsh prompt/exec are the
 * everyday ones; create/destroy/start/stop are lifecycle verbs, and destroy
 * requires `confirm` equal to the cell id.
 */
import { spawn } from 'node:child_process'
import path from 'node:path'
import fs from 'node:fs'
import { fileURLToPath } from 'node:url'
// Harness packages resolve through DSH's linked-bundle peer lookup; outside
// DSH (plain `node --test`) fall back to same-shaped local stubs.
let defineTool, z
try {
  ({ defineTool } = await import('@deepseek-ai/dsh-tools'))
} catch {
  defineTool = (t) => t
}
try {
  z = (await import('@deepseek-ai/schemastery')).default
} catch {
  z = { object: (d) => ({ type: 'object', dict: d }),
        string: () => ({ type: 'string', description() { return this } }) }
}

export const name = 'tool-cell'
export const inject = ['tools']

const SKILL = `# agentctl cells

Manage isolated agent systems ("cells") through the controller API. Every
call returns JSON; read the JSON, do not parse prose.

## Everyday commands

- action "list" — the cells on this controller (id, tier, status, ports).
- action "status" with cell_id — health: prosody/msgboard/dsh probes, isolation, budget.
- action "show" with cell_id — the full cell record (spec, ports, dsh, quota, isolation).
- action "prompt" with cell_id and text — send a prompt to the cell's DSH root session
  (the acknowledged parent→cell control path; creates the session if missing).
- action "exec" with cell_id and command (argv array) — run one command inside the
  cell's isolation boundary (diagnostics; fresh netns per call).
- action "dsh_session" with cell_id — create/reuse the cell's root DSH session.

## Lifecycle (state-changing)

- action "create" — allocate a cell (optional spec path).
- action "start" / "stop" with cell_id — comms + quota proxy + DSH up/down.
- action "destroy" with cell_id and confirm=cell_id — remove a cell.
- action "provision" with cell_id (provision_action check|apply|uninstall).
- action "bootstrap" with cell_id — comms → dsh → seed → fleet.

## Tiers

- **tier-1 (same-uid)** — no root needed; loopback-only network, no egress.
- **tier-2 (service-account)** — dedicated UID/account; needs root provisioning
  (netns, bridge, optional egress allowlist). A non-root controller drives the
  sandbox via a per-cell \`sudo -n nsenter\` rule installed by provisioning.

## Before start on a tier-2 cell

1. \`provision\` with provision_action "check". If it reports \`NEEDS_ROOT\`, ask
   the operator to run (never run sudo yourself):
   \`sudo <checkout>/scripts/provision-cell.sh --apply --cell <id>\`
2. If the shared llmproxy gateway must bind the bridge address
   (10.200.0.1), the operator restarts it: \`systemctl --user restart llmproxy.service\`.
3. \`start\` with cell_id.
4. \`dsh init\` (\`agentctl cell dsh init <id>\`) — re-applies the quota rewrite
   after any profile render. Then \`dsh start\` (\`agentctl cell dsh start <id>\`).

## Shared llmproxy gateway

- Controller config \`~/.config/agent-native-os/llmproxy-gateway.json\`:
  \`{"url": "http://10.200.0.1:18080", "state": "<gateway state dir>"}\`.
  Env \`AGENTCTL_LLMPROXY_URL\` / \`AGENTCTL_LLMPROXY_STATE\` win over the file.
- The gateway runs with \`--host 127.0.0.1,10.200.0.1\` (loopback for host DSH,
  bridge for cells).
- A cell whose egress allowlist includes \`"10.200.0.1 tcp 18080"\` uses it:
  its DSH profile baseURL is \`<gateway>/p/<provider>\` with apiKeyEnv
  \`CELL_QUOTA_KEY\`. LLM calls are ledgered under principal \`cell-<id>\`.
- Runbook: \`docs/notes/cells-llmproxy-runbook.md\`.

## Teardown

- \`destroy\` with cell_id and confirm=cell_id, then the operator runs
  \`sudo scripts/provision-cell.sh --uninstall --cell <id>\` (removes the
  sudoers rule, nft table, veth/netns, cgroup, and the cell account). Leftover
  processes in the cell's netns/cgroup or a busy account can make removal
  partial — stop the cell first and re-check.

## Rules

- A cell is a security boundary: never widen isolation to get work done; ask the operator.
- \`destroy\` is destructive: pass \`confirm\` equal to the cell id.
- Do not treat \`ok: false\` as success; the error code says what to fix.
`

/** One JSON-lines worker process for the cell API. */
class ApiWorker {
  constructor({ python, script, binary, root }) {
    this.python = python || 'python3'
    this.script = script
    this.binary = binary
    this.root = root
    this.proc = null
    this.seq = 0
    this.pending = new Map()
    this.buf = ''
  }

  ensure() {
    if (this.proc) return this.proc
    const p = this.binary
      ? spawn(this.binary, ['api-worker', '--root', this.root || ''], { stdio: ['pipe', 'pipe', 'pipe'] })
      : spawn(this.python, [this.script], { stdio: ['pipe', 'pipe', 'pipe'] })
    p.stdout.setEncoding('utf8')
    p.stdout.on('data', (chunk) => {
      this.buf += chunk
      let idx
      while ((idx = this.buf.indexOf('\n')) >= 0) {
        const line = this.buf.slice(0, idx); this.buf = this.buf.slice(idx + 1)
        if (!line.trim()) continue
        let msg
        try { msg = JSON.parse(line) } catch { continue }
        const waiter = this.pending.get(msg.id)
        if (waiter) { this.pending.delete(msg.id); waiter.resolve(msg.out) }
      }
    })
    p.on('exit', () => {
      this.proc = null
      for (const [, w] of this.pending) w.resolve({ ok: false, error: { code: 'api_worker_exit', message: 'cell API worker exited' } })
      this.pending.clear()
    })
    p.on('error', (e) => {
      this.proc = null
      for (const [, w] of this.pending) w.resolve({ ok: false, error: { code: 'api_worker_error', message: String(e.message || e) } })
      this.pending.clear()
    })
    this.proc = p
    return p
  }

  dispose() {
    if (this.proc) { try { this.proc.kill() } catch {} this.proc = null }
  }

  call(action, params, timeoutMs = 120000) {
    return new Promise((resolve) => {
      const p = this.ensure()
      const id = ++this.seq
      const timer = setTimeout(() => {
        this.pending.delete(id)
        resolve({ ok: false, error: { code: 'api_timeout', message: `cell action ${action} timed out` } })
      }, timeoutMs)
      this.pending.set(id, { resolve: (out) => { clearTimeout(timer); resolve(out) } })
      p.stdin.write(JSON.stringify({ id, action, params, root: this.root }) + '\n')
    })
  }
}

export function apply(ctx, config = {}) {
  const root = config.root
  const here = path.dirname(fileURLToPath(import.meta.url))
  // Default: the API worker shipped with this repo checkout (../../src/...).
  const script = config.apiScript
    || (process.env.AGENTCTL_REPO
        ? path.resolve(process.env.AGENTCTL_REPO, 'src/agentctl_cell_api.py')
        : path.resolve(here, '../../../src/agentctl_cell_api.py'))
  const repo = process.env.AGENTCTL_REPO || path.resolve(here, '../../..')
  const explicitWorker = Boolean(config.binary || config.apiScript || config.python)
  const binary = config.binary
    || (process.env.AGENTCTL_BIN
        ? path.resolve(process.env.AGENTCTL_BIN)
        : (!explicitWorker
            ? [path.resolve(repo, 'result-agentctl/bin/agentctl'),
               path.resolve(repo, 'ocaml/agentctl/_build/default/bin/main.exe')]
                .find((p) => { try { fs.accessSync(p, fs.constants.X_OK); return true } catch { return false } })
            : undefined))
  const worker = new ApiWorker({ python: config.python, script, binary, root })
  if (ctx && typeof ctx.effect === 'function') {
    ctx.effect(() => () => worker.dispose(), 'cell-api-worker')
  }
  const run = async (action, params, { timeoutMs = 120000 } = {}) =>
    worker.call(action, params, timeoutMs)

  ctx.tools.register(defineTool({
    name: 'cell',
    description: 'Work with agentctl cells: list/status/show, send a prompt to a cell\'s DSH root session, run a one-shot command in a cell, and lifecycle verbs (create/start/stop/destroy/provision/bootstrap). Returns the controller JSON.',
    parameters: {
      action: {
        type: 'string', required: true,
        description: 'What to do: list, status, show, prompt, dsh_session, exec, create, start, stop, destroy, provision, bootstrap, quota_show, doctor.',
      },
      cell_id: { type: 'string', description: 'Cell id, e.g. c-1a2b3c4d.' },
      text: { type: 'string', description: 'prompt: the prompt text to send.' },
      session: { type: 'string', description: 'prompt: a DSH session id (default: the cell root session).' },
      mode: { type: 'string', enum: ['queue', 'steer'], description: 'prompt: queue or steer.' },
      command: { type: 'array', items: { type: 'string' }, description: 'exec: argv to run inside the cell.' },
      confirm: { type: 'string', description: 'destroy: echo the cell id to confirm.' },
      spec: { type: 'string', description: 'create: path to a cell.toml spec.' },
      provision_action: { type: 'string', enum: ['check', 'apply', 'uninstall'], description: 'provision: default check.' },
      timeout: { type: 'number', description: 'exec: seconds (default 120).' },
    },
    output: {
      schema: { type: 'string' },
      render: (_args, value) => [{ type: 'text', text: value }],
    },
    async execute(args) {
      const id = args.cell_id
      const params = {
        cell_id: id, text: args.text, session: args.session, mode: args.mode,
        command: args.command, confirm: args.confirm, spec: args.spec,
      }
      const action = args.action
      const needId = () => {
        if (!id) throw new Error(`cell action "${action}" needs cell_id`)
        return id
      }
      if (action === 'provision') {
        const a = args.provision_action || 'check'
        params.apply = a === 'apply'
        params.check = a === 'check'
        params.uninstall = a === 'uninstall'
      }
      if (action === 'prompt' && !args.text) throw new Error('cell prompt needs text')
      if (action === 'exec' && (!args.command || args.command.length === 0)) throw new Error('cell exec needs command')
      if (action === 'destroy') {
        const cid = needId()
        if (args.confirm !== cid) throw new Error(`destroy needs confirm equal to ${cid}`)
        params.confirm = cid
      }
      if (['status', 'show', 'start', 'stop', 'destroy', 'provision',
           'bootstrap', 'quota_show', 'dsh_session', 'prompt', 'exec'].includes(action)) needId()
      const timeoutMs = action === 'exec'
        ? (args.timeout || 120) * 1000 + 5000 : 120000
      const out = await run(action, params, { timeoutMs })
      return JSON.stringify(out)
    },
  }))

  ctx.inject(['skills'], (sctx) => {
    sctx.skills.register({
      name: 'agentctl-cell',
      description: 'Work with agentctl cells from DSH: list/status/show, prompt a cell\'s DSH root session, one-shot exec, and lifecycle verbs.',
      source: 'runtime',
      provider: 'dsh-cell-agentctl',
      content: SKILL,
    })
  })
}

export const Config = z.object({
  python: z.string().description('Python interpreter for the cell API worker (default: python3).'),
  apiScript: z.string().description('Path to agentctl_cell_api.py (default: this repo checkout).'),
  binary: z.string().description('Path to the OCaml agentctl binary (api-worker; preferred when set).'),
  root: z.string().description('Controller state root.'),
})
