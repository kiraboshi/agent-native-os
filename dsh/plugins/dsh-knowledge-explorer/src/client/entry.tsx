import React from 'react'
import { KnowledgePanel } from './KnowledgePanel'
import { en, zh, NS } from './locales'

export { NS }

/** Sidebar icon & main panel share this exact id. */
export const PANEL_ID = 'knowledge-explorer'

export const name = '@local/dsh-knowledge-explorer'

export const inject = ['slots', 'locale', 'layout']

/**
 * Sidebar glyph: open book + linked knowledge nodes.
 * Inherits currentColor from sidebar active/inactive state.
 */
export function KnowledgeIcon({ size, active }: { size?: number; active?: boolean }) {
  void active
  return (
    <svg
      width={size ?? 20}
      height={size ?? 20}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={1.7}
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
      style={{ color: 'currentColor' }}
    >
      <path d="M3.5 7.2c2.1-.8 4.3-.7 6 0.2v10.8c-1.7-.9-3.9-1-6-.2V7.2z" />
      <path d="M11 7.4c1.7-.9 3.9-1 6-.2v7.3" />
      <path d="M9.5 7.2v10.8" />
      <circle cx="18.5" cy="4.2" r="2" />
      <circle cx="20.5" cy="10.2" r="1.6" />
      <circle cx="16" cy="19.5" r="2" />
      <path d="M19.6 5.6l1.2 3.2M17.5 17.6l2.2-6" />
    </svg>
  )
}

export function apply(ctx: any): void {
  ctx.effect(() => ctx.locale.register(NS, { en, zh }), 'knowledge-explorer: dictionaries')
  const t = ctx.locale.bind(NS)

  const selectPanelSafe = (panelId: string | null): void => {
    try {
      ctx.layout.selectPanel(panelId)
    } catch (err) {
      try { console.warn('[knowledge-explorer] selectPanel failed:', err) } catch { /* ignore */ }
    }
  }

  const startSessionDraft = (prompt: string): boolean => {
    try {
      let ws: any = null
      try {
        if (typeof ctx.get === 'function') ws = ctx.get('uiWorkspace')
      } catch {
        ws = null
      }
      if (!ws) {
        try { ws = ctx.uiWorkspace } catch { ws = null }
      }
      if (!ws || typeof ws.startSession !== 'function') return false
      ws.startSession(undefined, { prompt, whenDraftExists: 'append' })
      return true
    } catch {
      return false
    }
  }

  ctx.effect(() => {
    const d1 = ctx.slots.inject('main', () => ctx.slots.register({
      name: 'main',
      key: PANEL_ID,
      locale: NS,
      inject: () => ({ onSelectPanel: selectPanelSafe, startSessionDraft }),
    }, KnowledgePanel))

    const d2 = ctx.slots.inject('sidebar.panellist', () => ctx.slots.register({
      name: 'sidebar.panellist',
      id: PANEL_ID,
      order: 10,
      label: () => t('navLabel'),
      locale: NS,
    }, KnowledgeIcon))

    return () => {
      try { d1() } catch { /* already disposed */ }
      try { d2() } catch { /* already disposed */ }
    }
  }, 'knowledge-explorer: main panel + sidebar entry')

  // Optional client slash command `/kb` — never blocks slot registration.
  try {
    ctx.inject(['commandUi'], (c: any) => {
      c.effect(() => {
        try {
          return c.commandUi.register({
            name: 'kb',
            label: () => t('commandLabel'),
            description: () => t('commandDesc'),
            available: () => true,
            ui: { kind: 'action', run: () => { selectPanelSafe(PANEL_ID) } },
          })
        } catch {
          return () => {}
        }
      }, 'knowledge-explorer: /kb command')
    })
  } catch {
    // commandUi unavailable in this profile; sidebar and main panel still work.
  }
}
