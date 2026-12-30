/**
 * agentctl cells in DSH: a `cell` tool plus the agentctl-cell skill.
 *
 * Every action shells out to `agentctl cell ...` (the controller CLI the
 * operator uses) and returns its JSON, so DSH agents and the operator share
 * one state root and one audit chain.  The tool never invents its own store.
 *
 * Actions are a thin wrapper: list/status/show/dsh prompt/exec are the
 * everyday ones; create/destroy/start/stop are lifecycle verbs, and destroy
 * requires `confirm` equal to the cell id.
 */
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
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

const execFileP = promisify(execFile)

const SKILL = `# agentctl cells

Manage isolated agent systems ("cells") through the controller CLI. Every
command prints JSON; read the JSON, do not parse prose.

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

## Rules

- A cell is a security boundary: never widen isolation to get work done; ask the operator.
- \`destroy\` is destructive: pass \`confirm\` equal to the cell id.
- Do not treat \`ok: false\` as success; the error code says what to fix.
`

export function apply(ctx, config = {}) {
  const agentctl = config.agentctl || 'agentctl'
  const root = config.root

  const run = async (args, { timeoutMs = 120000 } = {}) => {
    const cli = root ? ['--root', root, 'cell', ...args] : ['cell', ...args]
    try {
      const { stdout } = await execFileP(agentctl, cli, {
        timeout: timeoutMs, maxBuffer: 4 * 1024 * 1024,
      })
      return stdout.trim()
    } catch (e) {
      // keep the CLI's JSON error for the model instead of throwing
      const text = (e.stdout || '').trim() || (e.stderr || '').trim()
      return text || JSON.stringify({ ok: false, error: { code: 'exec_failed', message: String(e.message || e) } })
    }
  }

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
      const needId = () => {
        if (!id) throw new Error(`cell action "${args.action}" needs cell_id`)
        return id
      }
      switch (args.action) {
        case 'list': return run(['list'])
        case 'doctor': return run(['doctor'])
        case 'status': return run(['status', needId()])
        case 'show': return run(['show', needId()])
        case 'prompt':
          if (!args.text) throw new Error('cell prompt needs text')
          return run(['dsh', 'prompt', needId(), '--text', args.text,
            ...(args.session ? ['--session', args.session] : []),
            ...(args.mode ? ['--mode', args.mode] : [])])
        case 'dsh_session': return run(['dsh', 'session', needId()])
        case 'exec': {
          if (!args.command || args.command.length === 0) throw new Error('cell exec needs command')
          return run(['exec', needId(), '--', ...args.command],
            { timeoutMs: (args.timeout || 120) * 1000 + 5000 })
        }
        case 'create': return run(args.spec ? ['create', '--spec', args.spec] : ['create'])
        case 'start': return run(['start', needId()])
        case 'stop': return run(['stop', needId()])
        case 'destroy': {
          const cid = needId()
          if (args.confirm !== cid) throw new Error(`destroy needs confirm equal to ${cid}`)
          return run(['destroy', cid, '--confirm', cid, '--force'])
        }
        case 'provision': {
          const cid = needId()
          const a = args.provision_action || 'check'
          const flag = a === 'apply' ? '--apply' : a === 'uninstall' ? '--uninstall' : '--check'
          return run(['provision', cid, flag])
        }
        case 'bootstrap': return run(['bootstrap', needId()])
        case 'quota_show': return run(['quota', 'show', needId()])
        default: throw new Error(`unknown cell action: ${args.action}`)
      }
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
  agentctl: z.string().description('agentctl executable (default: agentctl on PATH).'),
  root: z.string().description('Controller state root (--root).'),
})
