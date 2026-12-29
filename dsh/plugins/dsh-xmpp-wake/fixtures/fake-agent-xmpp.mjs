#!/usr/bin/env node
/**
 * Test double for the agent-xmpp CLI.
 *
 * Reads a JSON fixture named by XMPP_WAKE_TEST_FIXTURE:
 *   { "listen": [event or raw line, ...], "listenDelayMs": 20,
 *     "listenChunked": true, "read": { "channel": [message, ...] },
 *     "inbox": [message, ...] }
 */
import { readFileSync } from 'node:fs'

const fixturePath = process.env.XMPP_WAKE_TEST_FIXTURE
if (!fixturePath) {
  console.error('XMPP_WAKE_TEST_FIXTURE is required')
  process.exit(2)
}

const fixture = JSON.parse(readFileSync(fixturePath, 'utf8'))
const args = process.argv.slice(2)
const commandIndex = args.findIndex((arg) => ['listen', 'read', 'inbox'].includes(arg))
const command = commandIndex === -1 ? '' : args[commandIndex]
const limitIndex = args.findIndex((arg) => arg === '-n' || arg === '--limit')
const sinceIndex = args.findIndex((arg) => arg === '--since')
const limit = limitIndex === -1 ? Number.POSITIVE_INFINITY : Number(args[limitIndex + 1])
const since = sinceIndex === -1 ? null : args[sinceIndex + 1]

function page(messages) {
  let list = Array.isArray(messages) ? messages : []
  if (since) {
    const start = Date.parse(since)
    if (Number.isFinite(start)) {
      list = list.filter((message) => {
        const at = Date.parse(message?.timestamp)
        return !Number.isFinite(at) || at >= start
      })
    }
  }
  return list.slice(0, Number.isFinite(limit) ? limit : list.length)
}

if (command === 'read') {
  if (fixture.failRead) {
    console.error('fake read failure')
    process.exit(1)
  }
  const channel = args[commandIndex + 1]
  process.stdout.write(JSON.stringify(page(fixture.read?.[channel] ?? [])))
  process.exit(0)
}

if (command === 'inbox') {
  if (fixture.failInbox) {
    console.error('fake inbox failure')
    process.exit(1)
  }
  process.stdout.write(JSON.stringify(page(fixture.inbox ?? [])))
  process.exit(0)
}

if (command === 'listen') {
  const lines = fixture.listen ?? []
  const delay = fixture.listenDelayMs ?? 20
  let index = 0
  const timer = setInterval(() => {
    if (index >= lines.length) return
    const item = lines[index]
    index += 1
    const line = typeof item === 'string' ? item : JSON.stringify(item)
    if (fixture.listenChunked) {
      const middle = Math.max(1, Math.floor(line.length / 2))
      process.stdout.write(line.slice(0, middle))
      setTimeout(() => process.stdout.write(`${line.slice(middle)}\n`), 3)
    } else {
      process.stdout.write(`${line}\n`)
    }
  }, delay)
  process.on('SIGTERM', () => {
    clearInterval(timer)
    process.exit(0)
  })
  process.on('SIGINT', () => {
    clearInterval(timer)
    process.exit(0)
  })
} else {
  console.error(`unsupported fake command: ${args.join(' ')}`)
  process.exit(2)
}
