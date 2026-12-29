import assert from 'node:assert/strict'
import { test } from 'node:test'
import { apply } from '../index.js'

const AGENT_ID = 'session-test-0001'

function mount(config = {}) {
  const provided = {}
  const effects = []
  const ctx = {
    provide(name, value) { provided[name] = value },
    effect(fn) { effects.push(fn) },
  }
  apply(ctx, config)
  return { provider: provided.sandbox, provided, effects }
}

function fakeConfineArgv(sessionId, extra = {}) {
  return {
    argv: ['agentos', '--agent-id', sessionId, 'exec', '--session', 'session-9', '--timeout', '300', '--', 'bash', '-c', 'true'],
    enforcement: 'full',
    denialSignatures: ['read-only file system', 'permission denied', 'operation not permitted'],
    runnerFailureRules: [{ fatalSignatures: ['agentos: ', 'agent-native-os:'] }],
    ...extra,
  }
}

test('registers a sandbox provider with confine and describe', () => {
  const { provider, provided } = mount()
  assert.equal(typeof provider.confine, 'function')
  assert.equal(typeof provider.describe, 'function')
  assert.equal(provided.sandbox, provider)
})

test('rejects when the policy has no session id (fail closed)', async () => {
  const { provider } = mount({ socket: '/nonexistent/broker.sock' })
  await assert.rejects(
    provider.confine(['bash', '-c', 'true'], { mode: 'workspace-write', workspaceRoot: '/tmp' }),
    (error) => error.code === 'SANDBOX_UNAVAILABLE',
  )
})

test('rejects when the broker is unreachable (fail closed)', async () => {
  const { provider } = mount({ socket: '/nonexistent/broker.sock' })
  await assert.rejects(
    provider.confine(['bash', '-c', 'true'], { mode: 'workspace-write', workspaceRoot: '/tmp', sessionId: AGENT_ID }),
    (error) => error.code === 'SANDBOX_UNAVAILABLE' && /broker socket not found/.test(error.message),
  )
})

test('rejects an aborted signal before calling the broker', async () => {
  const { provider } = mount({ socket: '/nonexistent/broker.sock' })
  const controller = new AbortController()
  controller.abort()
  await assert.rejects(
    provider.confine(['bash', '-c', 'true'], { mode: 'workspace-write', workspaceRoot: '/tmp', sessionId: AGENT_ID }, controller.signal),
    (error) => error.name === 'AbortError' || error.code === 'ABORT_ERR',
  )
})

test('describe reports no built-in runner', async () => {
  const { provider } = mount()
  assert.equal(await provider.describe(), undefined)
})

test('dispose clears cached sessions', () => {
  const { effects } = mount()
  assert.equal(effects.length, 1)
  const disposer = effects[0]()
  assert.equal(typeof disposer, 'function')
  disposer()
})

// The shape assertions below document the contract the DSH sandbox consumers
// rely on. They do not call the broker.
test('confine result shape matches the sandbox seam contract', () => {
  const result = fakeConfineArgv(AGENT_ID)
  assert.equal(result.argv[0], 'agentos')
  assert.equal(result.argv[1], '--agent-id')
  assert.equal(result.argv[2], AGENT_ID)
  assert.equal(result.argv[3], 'exec')
  assert.ok(result.argv.includes('--session'))
  assert.equal(result.enforcement, 'full')
  assert.ok(Array.isArray(result.denialSignatures))
  assert.ok(Array.isArray(result.runnerFailureRules))
})

// Under DSH the provider imports SandboxUnavailableError from
// @deepseek-ai/dsh-sandbox via the peer dependency; the same-shape fallback
// carries the code the tool routes on. This asserts the fallback code.
test('error code is SANDBOX_UNAVAILABLE in a plain Node context', async () => {
  const { provider } = mount({ socket: '/nonexistent/broker.sock' })
  await assert.rejects(
    provider.confine(['bash', '-c', 'true'], { mode: 'workspace-write', workspaceRoot: '/tmp', sessionId: AGENT_ID }),
    (error) => error.code === 'SANDBOX_UNAVAILABLE',
  )
})
