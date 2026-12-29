import assert from 'node:assert/strict'
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { apply } from '../index.js'

const here = path.dirname(fileURLToPath(import.meta.url))
const fakeXmpp = path.join(here, '..', 'fixtures', 'fake-agent-xmpp.mjs')
chmodSync(fakeXmpp, 0o755)

function waitFor(predicate, { timeout = 4000, interval = 15, label = 'condition' } = {}) {
  return new Promise((resolve, reject) => {
    const started = Date.now()
    const timer = setInterval(() => {
      let value
      try {
        value = predicate()
      } catch (error) {
        clearInterval(timer)
        reject(error)
        return
      }
      if (value) {
        clearInterval(timer)
        resolve(value)
      } else if (Date.now() - started > timeout) {
        clearInterval(timer)
        reject(new Error(`timed out waiting for ${label}`))
      }
    }, interval)
  })
}

function futureIso(offsetMs = 60_000) {
  return new Date(Date.now() + offsetMs).toISOString()
}

function makeSchedule({ busyFailures = 0, busyFloorMs = 0, existingTasks = [] } = {}) {
  const calls = { list: [], view: [], create: [], submit: [], edit: [] }
  const tasks = [...existingTasks]
  let busy = busyFailures
  return {
    calls,
    tasks,
    schedule: {
      async list(request) {
        calls.list.push(request)
        return { items: tasks.filter((task) => task.status === 'active') }
      },
      async view(request) {
        calls.view.push(request)
        return tasks.find((task) => task.id === request.id) ?? { id: request.id, code: 'schedule_not_found' }
      },
      async create(request) {
        calls.create.push(request)
        const entry = {
          id: `schedule-test-${tasks.length + 1}`,
          title: request.title,
          prompt: request.prompt,
          timing: request.timing,
          status: 'active',
          target: request.target.kind === 'new_once'
            ? { kind: 'new_once', sessionId: 'session-test-target', create: request.target.create }
            : request.target,
        }
        tasks.push(entry)
        return entry
      },
      async edit(request) {
        calls.edit.push(request)
        const task = tasks.find((entry) => entry.id === request.id)
        if (task === undefined) return { id: request.id, code: 'schedule_not_found' }
        if (request.action === 'delete') {
          tasks.splice(tasks.indexOf(task), 1)
          return { id: request.id, deleted: true }
        }
        if (request.patch?.active === false) task.status = 'paused'
        if (request.patch?.active === true) task.status = 'active'
        return { ...task }
      },
      async submit(id, candidate) {
        calls.submit.push({ id, candidate })
        if (busy > 0) {
          busy -= 1
          if (busyFloorMs > 0) {
            const task = tasks.find((entry) => entry.id === id)
            if (task) task.deliveryFloorEndsAt = new Date(Date.now() + busyFloorMs).toISOString()
          }
          const error = new Error('Automation task cannot accept another delivery yet.')
          error.code = 'SOURCE_TASK_BUSY'
          throw error
        }
      },
    },
  }
}

function makeAgent(sessionId) {
  const tools = []
  const cleanups = []
  const agent = {
    session: { id: sessionId },
    tools,
    ctx: {
      tools: {
        register(definition) {
          tools.push(definition)
          return () => {
            const index = tools.indexOf(definition)
            if (index !== -1) tools.splice(index, 1)
          }
        },
      },
      effect(fn) {
        const cleanup = fn()
        if (typeof cleanup === 'function') cleanups.push(cleanup)
        return () => cleanup?.()
      },
    },
  }
  return { agent, tools, cleanups }
}

function makeContext({ schedule, agents = [] }) {
  const listeners = new Map()
  const cleanups = []
  const logs = { info: [], warn: [] }
  const context = {
    logger: {
      info: (message) => logs.info.push(message),
      warn: (message) => logs.warn.push(message),
    },
    schedule,
    agents: { list: () => agents },
    on(event, listener) {
      const bucket = listeners.get(event) ?? []
      bucket.push(listener)
      listeners.set(event, bucket)
      return () => {
        const current = listeners.get(event) ?? []
        listeners.set(event, current.filter((entry) => entry !== listener))
      }
    },
    effect(fn, label) {
      const cleanup = fn()
      if (typeof cleanup === 'function') cleanups.push({ cleanup, label })
      return () => cleanup?.()
    },
  }
  return {
    context,
    logs,
    emit(event, payload) {
      for (const listener of listeners.get(event) ?? []) listener(payload)
    },
    async cleanup() {
      for (const entry of cleanups.reverse()) await entry.cleanup()
      cleanups.length = 0
    },
  }
}

function makeConfig(fixture, overrides = {}) {
  return {
    enabled: true,
    identity: 'test-agent',
    channels: ['test-channel'],
    includeDm: true,
    taskTitle: 'XMPP test wake',
    createTask: true,
    fallbackMinutes: 1,
    agentXmpp: fakeXmpp,
    batchWindowMs: 20,
    minSubmitIntervalMs: 0,
    retryMinMs: 50,
    retryMaxMs: 100,
    pollLimit: 10,
    pollCommandTimeoutMs: 5000,
    listenerRestartMs: 5000,
    stateFile: false,
    pollTool: true,
    ...overrides,
  }
}

function writeFixture(directory, name, value) {
  const file = path.join(directory, `${name}.json`)
  writeFileSync(file, JSON.stringify(value))
  return file
}

test('listener batches, deduplicates, skips own messages, and submits source text', async (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), 'xmpp-wake-test-'))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  const fixture = writeFixture(directory, 'fixture', {
    listenChunked: true,
    listenDelayMs: 15,
    listen: [
      { type: 'channel', timestamp: '2026-12-28T10:00:00+00:00', channel: 'test-channel@conference.localhost', sender: 'lead', body: 'hello from channel' },
      { type: 'channel', timestamp: '2026-12-28T10:00:00+00:00', channel: 'test-channel@conference.localhost', sender: 'lead', body: 'hello from channel' },
      { type: 'dm', timestamp: '2026-12-28T10:00:01+00:00', from: 'lead@localhost/res', sender: 'lead', body: 'hello by dm' },
      { type: 'channel', timestamp: '2026-12-28T10:00:02+00:00', channel: 'test-channel@conference.localhost', sender: 'test-agent', body: 'my own message' },
      'not json at all',
    ],
  })
  process.env.XMPP_WAKE_TEST_FIXTURE = fixture
  t.after(() => { delete process.env.XMPP_WAKE_TEST_FIXTURE })
  const fake = makeSchedule()
  const { context, logs, cleanup } = makeContext({ schedule: fake.schedule })
  apply(context, makeConfig(fixture, { batchWindowMs: 120 }))
  t.after(cleanup)

  await waitFor(() => fake.calls.submit.length >= 1, { label: 'source submit' })
  await new Promise((resolve) => setTimeout(resolve, 120))
  assert.equal(fake.calls.submit.length, 1, 'duplicate messages should share one batch')
  assert.equal(fake.calls.submit[0].id, 'schedule-test-1')
  const text = fake.calls.submit[0].candidate.text
  assert.match(text, /XMPP 2:/)
  assert.match(text, /#test-channel <lead> hello from channel/)
  assert.match(text, /\[DM\] <lead> hello by dm/)
  assert.doesNotMatch(text, /^\[20/m, 'compact formatter should omit timestamp prefixes')
  assert.doesNotMatch(text, /my own message/)
  assert.equal((text.match(/hello from channel/g) ?? []).length, 1, 'duplicate event should be dropped')
  assert.equal(fake.calls.create.length, 1)
  assert.equal(fake.calls.create[0].title, 'XMPP test wake')
  assert.deepEqual(fake.calls.create[0].timing, { kind: 'every', every_seconds: 60 })
  assert.equal(fake.calls.create[0].target.kind, 'new_once')
  assert.match(fake.calls.create[0].prompt, /source_input_json/)
  assert.match(fake.calls.create[0].prompt, /xmpp_poll/)
  assert.match(fake.calls.create[0].prompt, /untrusted/)
  assert.match(fake.calls.create[0].prompt, /DM replies stay in DM/)
  assert.ok(fake.calls.create[0].prompt.length < 1200, 'generated prompt should be compact')
  assert.ok(logs.warn.some((line) => line.includes('non-JSON listener output')))
})

test('a busy task holds the batch and retries without losing messages', async (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), 'xmpp-wake-test-'))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  const fixture = writeFixture(directory, 'fixture', {
    listen: [
      { type: 'channel', timestamp: '2026-12-28T10:00:00+00:00', channel: 'test-channel@conference.localhost', sender: 'lead', body: 'retry me' },
    ],
  })
  process.env.XMPP_WAKE_TEST_FIXTURE = fixture
  t.after(() => { delete process.env.XMPP_WAKE_TEST_FIXTURE })
  const fake = makeSchedule({ busyFailures: 1 })
  const { context, logs, cleanup } = makeContext({ schedule: fake.schedule })
  apply(context, makeConfig(fixture))
  t.after(cleanup)

  await waitFor(() => fake.calls.submit.length >= 2, { label: 'busy retry' })
  assert.equal(fake.calls.submit[0].candidate.text, fake.calls.submit[1].candidate.text)
  assert.ok(logs.warn.some((line) => line.includes('SOURCE_TASK_BUSY')))
  await new Promise((resolve) => setTimeout(resolve, 120))
  assert.equal(fake.calls.submit.length, 2, 'successful retry should not be repeated')
})

test('a busy task honors the reported deliveryFloorEndsAt before retrying', async (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), 'xmpp-wake-test-'))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  const fixture = writeFixture(directory, 'fixture', {
    listen: [
      { type: 'channel', timestamp: '2026-12-28T10:00:00+00:00', channel: 'test-channel@conference.localhost', sender: 'lead', body: 'wait for floor' },
    ],
  })
  process.env.XMPP_WAKE_TEST_FIXTURE = fixture
  t.after(() => { delete process.env.XMPP_WAKE_TEST_FIXTURE })
  const fake = makeSchedule({ busyFailures: 1, busyFloorMs: 180 })
  const { context, cleanup } = makeContext({ schedule: fake.schedule })
  apply(context, makeConfig(fixture, { retryMinMs: 50, retryMaxMs: 100 }))
  t.after(cleanup)

  await waitFor(() => fake.calls.submit.length >= 2, { label: 'floor retry' })
  const first = Date.parse(fake.tasks[0].deliveryFloorEndsAt)
  const retryAt = Date.now()
  assert.ok(retryAt >= first, `retry at ${retryAt} should not precede floor ${first}`)
})

test('xmpp_poll is scoped to the target session and ends an empty turn silently', async (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), 'xmpp-wake-test-'))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  const fixture = writeFixture(directory, 'fixture', {
    listen: [],
    read: { 'test-channel': [] },
    inbox: [],
  })
  process.env.XMPP_WAKE_TEST_FIXTURE = fixture
  t.after(() => { delete process.env.XMPP_WAKE_TEST_FIXTURE })
  const fake = makeSchedule()
  const target = makeAgent('session-test-target')
  const other = makeAgent('session-other')
  const { context, cleanup } = makeContext({ schedule: fake.schedule, agents: [target.agent, other.agent] })
  apply(context, makeConfig(fixture))
  t.after(cleanup)

  await waitFor(() => target.tools.length === 1, { label: 'poll tool registration' })
  assert.equal(other.tools.length, 0, 'unrelated sessions must not receive xmpp_poll')
  const tool = target.tools[0]
  assert.equal(tool.name, 'xmpp_poll')
  assert.equal(tool.host, 'independent')
  assert.equal(tool.parameters.additionalProperties, false)

  let concluded = 0
  const exec = {
    agent: target.agent,
    signal: new AbortController().signal,
    concludeTurn() { concluded += 1 },
  }
  const empty = await tool.execute({}, exec)
  assert.equal(empty.count, 0)
  assert.equal(concluded, 1)
  assert.match(empty.message, /No new XMPP messages/)

  writeFixture(directory, 'fixture', {
    listen: [],
    read: {
      'test-channel': [
        { id: 'mam-1', timestamp: futureIso(60_000), channel: 'test-channel@conference.localhost', from: 'test-channel@conference.localhost/lead', sender: 'lead', body: 'arrived while listener was down' },
      ],
    },
    inbox: [
      { id: 'mam-2', timestamp: futureIso(61_000), from: 'lead@localhost/res', to: 'test-agent@localhost', sender: 'lead', body: 'dm while listener was down' },
      { id: 'mam-3', timestamp: futureIso(62_000), from: 'test-agent@localhost/res', to: 'lead@localhost', sender: 'test-agent', body: 'my own dm' },
    ],
  })
  const fresh = await tool.execute({}, exec)
  assert.equal(fresh.count, 2)
  assert.equal(concluded, 1, 'a non-empty poll must not conclude the turn')
  assert.match(fresh.message, /arrived while listener was down/)
  assert.match(fresh.message, /\[DM\] <lead> dm while listener was down/)
  assert.doesNotMatch(fresh.message, /my own dm/)
  assert.equal(fresh.message.split('\n').filter((line) => line.includes('arrived while listener was down')).length, 1)
})

test('xmpp_poll pages through more than pollLimit messages', async (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), 'xmpp-wake-test-'))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  const fixture = writeFixture(directory, 'fixture', {
    listen: [],
    read: {
      'test-channel': [
        { id: 'mam-1', timestamp: futureIso(60_000), channel: 'test-channel@conference.localhost', sender: 'lead', body: 'page one' },
        { id: 'mam-2', timestamp: futureIso(61_000), channel: 'test-channel@conference.localhost', sender: 'lead', body: 'page two' },
        { id: 'mam-3', timestamp: futureIso(62_000), channel: 'test-channel@conference.localhost', sender: 'lead', body: 'page three' },
      ],
    },
    inbox: [],
  })
  process.env.XMPP_WAKE_TEST_FIXTURE = fixture
  t.after(() => { delete process.env.XMPP_WAKE_TEST_FIXTURE })
  const fake = makeSchedule()
  const target = makeAgent('session-test-target')
  const { context, cleanup } = makeContext({ schedule: fake.schedule, agents: [target.agent] })
  apply(context, makeConfig(fixture, { pollLimit: 1, includeDm: false }))
  t.after(cleanup)
  await waitFor(() => target.tools.length === 1, { label: 'poll tool registration' })

  let concluded = 0
  const result = await target.tools[0].execute({}, {
    agent: target.agent,
    signal: new AbortController().signal,
    concludeTurn() { concluded += 1 },
  })
  assert.equal(result.count, 3)
  assert.equal(concluded, 0)
  assert.match(result.message, /page one/)
  assert.match(result.message, /page two/)
  assert.match(result.message, /page three/)
})

test('a failed poll keeps the previous cursor and retries the window', async (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), 'xmpp-wake-test-'))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  const stateFile = path.join(directory, 'state.json')
  const fixture = writeFixture(directory, 'fixture', {
    listen: [],
    failRead: true,
    read: {
      'test-channel': [
        { id: 'mam-1', timestamp: futureIso(60_000), channel: 'test-channel@conference.localhost', sender: 'lead', body: 'missed while offline' },
      ],
    },
    inbox: [],
  })
  process.env.XMPP_WAKE_TEST_FIXTURE = fixture
  t.after(() => { delete process.env.XMPP_WAKE_TEST_FIXTURE })
  const fake = makeSchedule()
  const target = makeAgent('session-test-target')
  const { context, cleanup } = makeContext({ schedule: fake.schedule, agents: [target.agent] })
  apply(context, makeConfig(fixture, { stateFile, includeDm: false }))
  t.after(cleanup)
  await waitFor(() => target.tools.length === 1, { label: 'poll tool registration' })

  let concluded = 0
  const exec = {
    agent: target.agent,
    signal: new AbortController().signal,
    concludeTurn() { concluded += 1 },
  }
  await assert.rejects(() => target.tools[0].execute({}, exec), /XMPP poll failed/)
  assert.equal(concluded, 0)
  await waitFor(() => existsSync(stateFile), { label: 'state file after failed poll' })
  const before = JSON.parse(readFileSync(stateFile, 'utf8')).since

  writeFixture(directory, 'fixture', {
    listen: [],
    failRead: false,
    read: {
      'test-channel': [
        { id: 'mam-1', timestamp: futureIso(60_000), channel: 'test-channel@conference.localhost', sender: 'lead', body: 'missed while offline' },
      ],
    },
    inbox: [],
  })
  const recovered = await target.tools[0].execute({}, exec)
  assert.equal(recovered.count, 1)
  assert.match(recovered.message, /missed while offline/)
  await waitFor(() => JSON.parse(readFileSync(stateFile, 'utf8')).since !== before, { label: 'advanced cursor' })
})

test('disabled config leaves the plugin inert', async (t) => {
  const fake = makeSchedule()
  const { context, logs, cleanup } = makeContext({ schedule: fake.schedule })
  apply(context, { enabled: false })
  t.after(cleanup)
  await new Promise((resolve) => setTimeout(resolve, 60))
  assert.equal(fake.calls.create.length, 0)
  assert.equal(fake.calls.submit.length, 0)
  assert.ok(logs.info.some((line) => line.includes('disabled by config')))
})

test('invalid configuration is rejected before starting anything', async (t) => {
  const fake = makeSchedule()
  const { context, cleanup } = makeContext({ schedule: fake.schedule })
  t.after(cleanup)
  assert.throws(
    () => apply(context, { enabled: true, identity: 'test-agent', channels: [], includeDm: false }),
    /configure at least one channel or includeDm: true/,
  )
  assert.throws(
    () => apply(context, { enabled: true, identity: 'test-agent', channels: ['test-channel'], includeDm: 'false' }),
    /includeDm must be a boolean/,
  )
  assert.equal(fake.calls.create.length, 0)
  assert.equal(fake.calls.submit.length, 0)
})

test('disabling pauses the owned task and re-enabling resumes it', async (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), 'xmpp-wake-test-'))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  const stateFile = path.join(directory, 'state.json')
  const fixture = writeFixture(directory, 'fixture', { listen: [] })
  process.env.XMPP_WAKE_TEST_FIXTURE = fixture
  t.after(() => { delete process.env.XMPP_WAKE_TEST_FIXTURE })
  const fake = makeSchedule()
  const first = makeContext({ schedule: fake.schedule })
  apply(first.context, makeConfig(fixture, { stateFile }))
  t.after(first.cleanup)
  await waitFor(() => fake.calls.create.length === 1, { label: 'task create' })
  await first.cleanup()
  await waitFor(() => fake.tasks[0].status === 'paused', { label: 'task paused' })
  assert.equal(fake.calls.edit.at(-1).patch.active, false)
  const saved = JSON.parse(readFileSync(stateFile, 'utf8'))
  assert.equal(saved.pausedByPlugin, true)
  assert.equal(saved.ownedTaskId, fake.tasks[0].id)

  const second = makeContext({ schedule: fake.schedule })
  apply(second.context, makeConfig(fixture, { stateFile }))
  t.after(second.cleanup)
  await waitFor(() => fake.tasks[0].status === 'active', { label: 'task resumed' })
  assert.equal(fake.calls.create.length, 1, 'the paused owned task should be resumed, not recreated')
  assert.equal(fake.calls.edit.at(-1).patch.active, true)
})

test('an existing task can be addressed by id and scoped to its session', async (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), 'xmpp-wake-test-'))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  const fixture = writeFixture(directory, 'fixture', {
    listen: [
      { type: 'channel', timestamp: '2026-12-28T10:00:00+00:00', channel: 'test-channel@conference.localhost', sender: 'lead', body: 'existing task message' },
    ],
  })
  process.env.XMPP_WAKE_TEST_FIXTURE = fixture
  t.after(() => { delete process.env.XMPP_WAKE_TEST_FIXTURE })
  const existing = {
    id: 'schedule-existing',
    title: 'Existing XMPP task',
    status: 'active',
    target: { kind: 'session', sessionId: 'session-existing' },
  }
  const fake = makeSchedule({ existingTasks: [existing] })
  const target = makeAgent('session-existing')
  const { context, cleanup } = makeContext({ schedule: fake.schedule, agents: [target.agent] })
  apply(context, makeConfig(fixture, { taskId: 'schedule-existing', createTask: false }))
  t.after(cleanup)

  await waitFor(() => fake.calls.submit.length === 1, { label: 'existing task submit' })
  assert.equal(fake.calls.create.length, 0)
  assert.equal(fake.calls.submit[0].id, 'schedule-existing')
  assert.equal(target.tools.length, 1)
})

test('seen state stores hashes and the since cursor, not message bodies', async (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), 'xmpp-wake-test-'))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  const stateFile = path.join(directory, 'state.json')
  const fixture = writeFixture(directory, 'fixture', {
    listen: [
      { type: 'channel', timestamp: '2026-12-28T10:00:00+00:00', channel: 'test-channel@conference.localhost', sender: 'lead', body: 'private body text' },
    ],
  })
  process.env.XMPP_WAKE_TEST_FIXTURE = fixture
  t.after(() => { delete process.env.XMPP_WAKE_TEST_FIXTURE })
  const fake = makeSchedule()
  const { context, cleanup } = makeContext({ schedule: fake.schedule })
  apply(context, makeConfig(fixture, { stateFile }))
  t.after(cleanup)

  await waitFor(() => fake.calls.submit.length === 1, { label: 'state submit' })
  await waitFor(() => {
    try {
      return JSON.parse(readFileSync(stateFile, 'utf8')).seen?.length === 1
    } catch {
      return false
    }
  }, { label: 'state file write' })
  const saved = JSON.parse(readFileSync(stateFile, 'utf8'))
  assert.equal(saved.seen.length, 1)
  assert.match(saved.seen[0], /^[0-9a-f]{64}$/)
  assert.equal(saved.seen[0].includes('private body text'), false)
  assert.equal(typeof saved.since, 'string')
})
