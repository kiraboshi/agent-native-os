/**
 * Prototype DSH sandbox provider backed by the agentosd broker.
 *
 * Registers the `sandbox` service (`ctx.provide('sandbox', provider)`) so the
 * existing `dsh-bash-sandbox` / `dsh-fs-sandbox` consumers keep working: their
 * `ctx.sandbox.confine(argv, policy)` call now returns an argv that runs the
 * command inside the calling DSH session's agentos session instead of the
 * local bwrap/Landlock runner.
 *
 * The DSH session id is the broker agent id (the same mapping the
 * `dsh-agent-native-os` plugin uses).  The provider ensures that agent's
 * broker session lazily on the first confined call, then wraps argv as
 *
 *     agentos --agent-id <dsh session id> exec --session <sid> --timeout <secs> -- <argv...>
 *
 * (the id is a CLI flag because the confined executor spawns the argv with
 * its own environment snapshot).  Any broker error rejects the call: the
 * provider never falls back to running the command unconfined.
 *
 * Known prototype limits (see README):
 *  - The broker session is a desktop session with its own HOME and working
 *    directory; the DSH workspace is not mounted into it unless an fs grant is
 *    added.  `workdir` is therefore not honored inside the session.
 *  - The profile token is shared by same-UID DSH sessions (agentos README).
 *  - `fs-sandbox` mutations still happen on the host; only shell execution is
 *    routed through the broker.
 */
import { execFile } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

export const name = 'sandbox-agentos'

const DEFAULT_SOCKETS = [
  '/run/agent-native-os/broker.sock',
  path.join(os.homedir(), '.config/agent-native-os/broker.sock'),
  '/var/lib/agent-native-os/broker.sock',
]
const DEFAULT_TOKEN = path.join(os.homedir(), '.config/agent-native-os/token')

/**
 * The harness's SandboxUnavailableError, resolved through the peer dependency
 * (`@deepseek-ai/dsh-sandbox`) when this bundle runs under DSH.  Outside DSH
 * (plain `node --test`) there is no runtime resolution, so fall back to a
 * same-shaped error carrying the SANDBOX_UNAVAILABLE code the tool routes on.
 */
async function loadSandboxError() {
  try {
    const mod = await import('@deepseek-ai/dsh-sandbox')
    if (typeof mod.SandboxUnavailableError === 'function') return mod.SandboxUnavailableError
  } catch {
    // fall through to the local shape
  }
  return class SandboxUnavailableError extends Error {
    constructor(mode, detail) {
      super(`sandbox mode "${mode}" is requested but the agentos sandbox is unavailable; refusing to run the command unconfined.`
        + (detail === undefined ? '' : ` Runner failure: ${detail}`))
      this.name = 'SandboxUnavailableError'
      this.code = 'SANDBOX_UNAVAILABLE'
    }
  }
}

let SandboxUnavailableError = await loadSandboxError()

function resolveSocket(config) {
  if (config && typeof config.socket === 'string' && config.socket.trim() !== '') {
    return path.resolve(config.socket)
  }
  const env = (process.env.AGENTOS_BROKER_SOCKET ?? '').trim()
  if (env !== '') return path.resolve(env)
  for (const candidate of DEFAULT_SOCKETS) {
    if (fs.existsSync(candidate)) return candidate
  }
  return DEFAULT_SOCKETS[0]
}

function resolveTokenFile(config) {
  if (config && typeof config.tokenFile === 'string' && config.tokenFile.trim() !== '') {
    return path.resolve(config.tokenFile)
  }
  const env = (process.env.AGENTOS_TOKEN_FILE ?? '').trim()
  return env !== '' ? path.resolve(env) : DEFAULT_TOKEN
}

function runAgentos(socket, tokenFile, agentId, args, timeoutMs) {
  return new Promise((resolve, reject) => {
    const env = {
      ...process.env,
      AGENTOS_AGENT_ID: agentId,
      AGENTOS_BROKER_SOCKET: socket,
      AGENTOS_TOKEN_FILE: tokenFile,
    }
    execFile('agentos', args, { env, timeout: timeoutMs, maxBuffer: 64 * 1024 * 1024 }, (error, stdout, stderr) => {
      if (error) {
        reject(new Error(`agentos ${args[0] ?? ''} failed: ${error.message}${stderr ? `: ${stderr.trim()}` : ''}`))
        return
      }
      try {
        resolve(JSON.parse(stdout))
      } catch (parseError) {
        reject(new Error(`agentos ${args[0] ?? ''} returned invalid JSON: ${parseError.message}`))
      }
    })
  })
}

/** The agentos runner dialect: denials from the session's bwrap/UID boundary. */
const DENIAL_SIGNATURES = ['read-only file system', 'permission denied', 'operation not permitted']
const RUNNER_FAILURE_RULES = [{ fatalSignatures: ['agentos: ', 'agent-native-os:'] }]

export function apply(ctx, config = {}) {
  const socket = resolveSocket(config)
  const tokenFile = resolveTokenFile(config)
  const ensureTimeoutMs = Number.isFinite(config.ensureTimeoutMs) ? config.ensureTimeoutMs : 120_000
  const execTimeoutMs = Number.isFinite(config.execTimeoutMs) ? config.execTimeoutMs : 300_000
  /** DSH session id -> broker session id (one broker session per agent id). */
  const sessions = new Map()

  async function sessionFor(agentId) {
    const cached = sessions.get(agentId)
    if (cached) return cached
    let response
    try {
      response = await runAgentos(socket, tokenFile, agentId, ['session', 'ensure'], ensureTimeoutMs)
    } catch (error) {
      throw new SandboxUnavailableError('workspace-write', String(error.message ?? error))
    }
    const sid = response?.session?.id
    if (!response?.ok || typeof sid !== 'string' || sid === '') {
      throw new SandboxUnavailableError('workspace-write', `session ensure failed: ${response?.error ?? 'no session id'}`)
    }
    sessions.set(agentId, sid)
    return sid
  }

  const provider = {
    async confine(argv, policy, signal) {
      signal?.throwIfAborted?.()
      const agentId = policy?.sessionId
      if (typeof agentId !== 'string' || agentId === '') {
        throw new SandboxUnavailableError(policy?.mode ?? 'workspace-write', 'no DSH session id on the sandbox policy')
      }
      const sid = await sessionFor(agentId)
      signal?.throwIfAborted?.()
      const timeoutSecs = Math.max(1, Math.floor(execTimeoutMs / 1000))
      return {
        // The agent id is passed as a CLI flag, not through the environment:
        // the confined executor spawns this argv with its own env snapshot.
        argv: ['agentos', '--agent-id', agentId, 'exec', '--session', sid,
          '--timeout', String(timeoutSecs), '--', ...argv],
        enforcement: 'full',
        denialSignatures: DENIAL_SIGNATURES,
        runnerFailureRules: RUNNER_FAILURE_RULES,
      }
    },
    async describe(signal) {
      signal?.throwIfAborted?.()
      // No built-in runner identity; the agentos broker is the backend.
      return undefined
    },
  }

  ctx.provide('sandbox', provider)
  ctx.effect(() => () => {
    sessions.clear()
  }, 'sandbox-agentos.dispose')
}
