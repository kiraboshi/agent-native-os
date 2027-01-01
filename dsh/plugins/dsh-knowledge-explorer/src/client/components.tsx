import React, { useEffect, useId, useRef, useState } from 'react'

export type IconName =
  | 'book' | 'folder' | 'folder-open' | 'file' | 'chevron-right' | 'chevron-down'
  | 'search' | 'close' | 'arrow-left' | 'arrow-right' | 'home' | 'copy' | 'check'
  | 'external' | 'refresh' | 'graph' | 'info' | 'alert' | 'panel-left' | 'panel-left-close'
  | 'link' | 'list' | 'plus' | 'minus' | 'chat' | 'pin' | 'filter' | 'star'

const ICON_PATHS: Record<IconName, React.ReactNode> = {
  book: (
    <>
      <path d="M4 4.5C6.8 3.6 9.6 3.8 12 5.2c2.4-1.4 5.2-1.6 8-.7v14.3c-2.8-.9-5.6-.7-8 .7-2.4-1.4-5.2-1.6-8-.7V4.5z" />
      <path d="M12 5.2v14.3" />
    </>
  ),
  folder: <path d="M3 6.5A1.5 1.5 0 0 1 4.5 5h4l2 2h9A1.5 1.5 0 0 1 21 8.5v9A1.5 1.5 0 0 1 19.5 19h-15A1.5 1.5 0 0 1 3 17.5v-11z" />,
  'folder-open': <path d="M3 8V6.5A1.5 1.5 0 0 1 4.5 5h4l2 2h8.5A1.5 1.5 0 0 1 20.5 8.5V10M2.8 18l2-7.5A1.5 1.5 0 0 1 6.3 9.5H21a.8.8 0 0 1 .77 1.02l-2.1 6.5a1.5 1.5 0 0 1-1.42 1H4.2A1.5 1.5 0 0 1 2.8 18z" />,
  file: (
    <>
      <path d="M6 3.5h8l4 4V20a.5.5 0 0 1-.5.5h-11A.5.5 0 0 1 6 20V3.5z" />
      <path d="M14 3.5V8h4" />
    </>
  ),
  'chevron-right': <path d="m9 6 6 6-6 6" />,
  'chevron-down': <path d="m6 9 6 6 6-6" />,
  search: (
    <>
      <circle cx="11" cy="11" r="6.5" />
      <path d="m16 16 4.5 4.5" />
    </>
  ),
  close: <path d="M6 6l12 12M18 6L6 18" />,
  'arrow-left': <path d="M19 12H5m6-6-6 6 6 6" />,
  'arrow-right': <path d="M5 12h14m-6-6 6 6-6 6" />,
  home: (
    <>
      <path d="m3.5 10.5 8.5-7 8.5 7" />
      <path d="M5.5 9v11h13V9M10 20v-6h4v6" />
    </>
  ),
  copy: (
    <>
      <rect x="8.5" y="8.5" width="11" height="11" rx="1.8" />
      <path d="M15.5 8.5V5.8A1.3 1.3 0 0 0 14.2 4.5H5.8A1.3 1.3 0 0 0 4.5 5.8v8.4a1.3 1.3 0 0 0 1.3 1.3h2.7" />
    </>
  ),
  check: <path d="m5 12.5 4.5 4.5L19 7.5" />,
  external: (
    <>
      <path d="M14 4h6v6M20 4l-9 9" />
      <path d="M19 14v5.5a.5.5 0 0 1-.5.5h-14a.5.5 0 0 1-.5-.5v-14a.5.5 0 0 1 .5-.5H10" />
    </>
  ),
  refresh: (
    <>
      <path d="M20 11a8 8 0 0 0-14.3-4.9L3.5 8.5M3.5 3.8v4.7h4.7" />
      <path d="M4 13a8 8 0 0 0 14.3 4.9l2.2-2.4m0 4.7v-4.7h-4.7" />
    </>
  ),
  graph: (
    <>
      <circle cx="6" cy="6" r="2.5" />
      <circle cx="18" cy="7" r="2.5" />
      <circle cx="12" cy="18" r="2.5" />
      <path d="m8.3 7 7.3-.6M7.4 8.3l3.5 7.4m6-7.2-3.8 7.1" />
    </>
  ),
  info: (
    <>
      <circle cx="12" cy="12" r="8.5" />
      <path d="M12 11v5.5M12 7.8v.2" />
    </>
  ),
  alert: (
    <>
      <path d="M12 3.8 2.8 19.5h18.4L12 3.8z" />
      <path d="M12 9.5v4.5M12 17.2v.2" />
    </>
  ),
  'panel-left': (
    <>
      <rect x="3.5" y="4.5" width="17" height="15" rx="2" />
      <path d="M9.5 4.5v15" />
    </>
  ),
  'panel-left-close': (
    <>
      <rect x="3.5" y="4.5" width="17" height="15" rx="2" />
      <path d="M9.5 4.5v15M15 9.5l-2.5 2.5 2.5 2.5" />
    </>
  ),
  link: (
    <>
      <path d="M10 13.5a4 4 0 0 0 5.7.2l3-3a4 4 0 0 0-5.6-5.6l-1.2 1.2" />
      <path d="M14 10.5a4 4 0 0 0-5.7-.2l-3 3a4 4 0 0 0 5.6 5.6l1.2-1.2" />
    </>
  ),
  list: <path d="M8 6h12M8 12h12M8 18h12M3.5 6h.2M3.5 12h.2M3.5 18h.2" />,
  plus: <path d="M12 5v14M5 12h14" />,
  minus: <path d="M5 12h14" />,
  chat: <path d="M4 5.5A1.5 1.5 0 0 1 5.5 4h13A1.5 1.5 0 0 1 20 5.5v10a1.5 1.5 0 0 1-1.5 1.5H9l-5 3.5v-15z" />,
  pin: <path d="M9 4h6l-1 5 3 3v1H7v-1l3-3-1-5zm3 9v7" />,
  filter: <path d="M4 6h16l-6.2 7.2V19l-3.6-2v-3.8L4 6z" />,
  star: <path d="m12 4 2.4 4.9 5.4.8-3.9 3.8.9 5.4L12 16.3 7.2 18.9l.9-5.4-3.9-3.8 5.4-.8L12 4z" />,
}

export function Icon({ name, size = 16, className }: { name: IconName; size?: number; className?: string }) {
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={1.7}
      strokeLinecap="round"
      strokeLinejoin="round"
      className={className}
      aria-hidden="true"
      focusable="false"
    >
      {ICON_PATHS[name]}
    </svg>
  )
}

export type BadgeVariant = 'neutral' | 'brand' | 'warn' | 'success' | 'error' | 'memory'

export function Badge({ variant = 'neutral', children, title, className }: {
  variant?: BadgeVariant
  children?: React.ReactNode
  title?: string
  className?: string
}) {
  return (
    <span className={`kbx-badge kbx-badge-${variant}${className ? ' ' + className : ''}`} title={title}>
      {children}
    </span>
  )
}

export function Spinner({ label, size = 14, className }: { label: string; size?: number; className?: string }) {
  return (
    <span
      role="status"
      aria-label={label}
      className={`kbx-spinner${className ? ' ' + className : ''}`}
      style={{ width: size, height: size }}
    />
  )
}

export type ButtonVariant = 'primary' | 'default' | 'ghost' | 'danger'
export type ButtonSize = 'sm' | 'md'

export interface ButtonProps extends React.ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: ButtonVariant
  size?: ButtonSize
  loading?: boolean
  loadingLabel?: string
  leftIcon?: IconName
}

export const Button = React.forwardRef<HTMLButtonElement, ButtonProps>(function Button(props, ref) {
  const { variant = 'default', size = 'md', loading = false, loadingLabel, leftIcon, className, children, disabled, ...rest } = props
  const cls = [
    'kbx-btn',
    size === 'sm' ? 'kbx-btn-sm' : 'kbx-btn-md',
    variant !== 'default' ? `kbx-btn-${variant}` : '',
    className || '',
  ].filter(Boolean).join(' ')
  const spinnerLabel = loadingLabel || (typeof children === 'string' && children ? children : '…')
  return (
    <button ref={ref} type="button" className={cls} disabled={disabled || loading} aria-busy={loading || undefined} {...rest}>
      {loading ? <Spinner label={spinnerLabel} size={12} /> : leftIcon ? <Icon name={leftIcon} size={size === 'sm' ? 13 : 14} /> : null}
      {children !== undefined && children !== null ? <span>{children}</span> : null}
    </button>
  )
})

export interface IconButtonProps extends React.ButtonHTMLAttributes<HTMLButtonElement> {
  icon: IconName
  label: string
  size?: number
}

export const IconButton = React.forwardRef<HTMLButtonElement, IconButtonProps>(function IconButton(props, ref) {
  const { icon, label, size = 15, className, ...rest } = props
  return (
    <button
      ref={ref}
      type="button"
      className={`kbx-icon-btn${className ? ' ' + className : ''}`}
      title={label}
      aria-label={label}
      {...rest}
    >
      <Icon name={icon} size={size} />
    </button>
  )
})

export function EmptyState({ title, hint, actionLabel, onAction, actionLoading = false, actions, icon = 'search' }: {
  title: string
  hint?: string
  actionLabel?: string
  onAction?: () => void
  actionLoading?: boolean
  actions?: React.ReactNode
  icon?: IconName
}) {
  return (
    <div className="kbx-empty">
      <div className="kbx-empty-icon"><Icon name={icon} size={28} /></div>
      <div className="kbx-empty-title">{title}</div>
      {hint ? <div className="kbx-empty-hint">{hint}</div> : null}
      {actions ? <div className="kbx-empty-actions">{actions}</div> : null}
      {!actions && actionLabel && onAction ? (
        <div className="kbx-empty-actions">
          <Button variant="primary" size="sm" onClick={onAction} loading={actionLoading}>{actionLabel}</Button>
        </div>
      ) : null}
    </div>
  )
}

export function ErrorBanner({ message, onRetry, retryLabel, onDismiss, dismissLabel, tone = 'error' }: {
  message: string
  onRetry?: () => void
  retryLabel?: string
  onDismiss?: () => void
  dismissLabel?: string
  tone?: 'error' | 'warn'
}) {
  return (
    <div className={`kbx-banner ${tone === 'warn' ? 'kbx-banner-warn' : 'kbx-banner-error'}`} role={tone === 'error' ? 'alert' : undefined}>
      <div className="kbx-banner-body">{message}</div>
      <div className="kbx-row">
        {onRetry && retryLabel ? <Button size="sm" onClick={onRetry}>{retryLabel}</Button> : null}
        {onDismiss ? (
          <IconButton icon="close" label={dismissLabel || retryLabel || '×'} onClick={onDismiss} size={13} />
        ) : null}
      </div>
    </div>
  )
}

export async function copyTextToClipboard(text: string, scopeEl: HTMLElement | null): Promise<boolean> {
  if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
    try {
      await navigator.clipboard.writeText(text)
      return true
    } catch {
      // fall through to textarea fallback
    }
  }
  try {
    const ta = document.createElement('textarea')
    ta.value = text
    ta.setAttribute('readonly', '')
    ta.style.position = 'fixed'
    ta.style.top = '-1000px'
    ta.style.opacity = '0'
    const host = scopeEl?.closest('.kbx-root') || scopeEl?.parentElement || document.documentElement
    host.appendChild(ta)
    ta.focus()
    ta.select()
    const ok = document.execCommand('copy')
    host.removeChild(ta)
    return ok
  } catch {
    return false
  }
}

export function CopyButton({ text, label, copiedLabel, title, size = 'sm', variant = 'ghost', iconOnly = false, onCopied }: {
  text: string
  label: string
  copiedLabel: string
  title?: string
  size?: ButtonSize
  variant?: ButtonVariant
  iconOnly?: boolean
  onCopied?: (ok: boolean) => void
}) {
  const [copied, setCopied] = useState(false)
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const spanRef = useRef<HTMLSpanElement | null>(null)

  useEffect(() => () => {
    if (timerRef.current) clearTimeout(timerRef.current)
  }, [])

  const handleClick = async (e: React.MouseEvent) => {
    e.preventDefault()
    e.stopPropagation()
    const ok = await copyTextToClipboard(text, spanRef.current)
    if (timerRef.current) clearTimeout(timerRef.current)
    setCopied(ok)
    if (ok) {
      timerRef.current = setTimeout(() => setCopied(false), 1500)
    }
    onCopied?.(ok)
  }

  return (
    <span ref={spanRef} className="kbx-row" style={{ display: 'inline-flex' }} onClick={(e) => e.stopPropagation()}>
      {iconOnly ? (
        <IconButton
          icon={copied ? 'check' : 'copy'}
          label={title || label}
          size={14}
          onClick={handleClick}
          aria-live="polite"
        />
      ) : (
        <Button size={size} variant={variant} onClick={handleClick} title={title || label} leftIcon={copied ? 'check' : 'copy'}>
          {copied ? copiedLabel : label}
        </Button>
      )}
      {copied && iconOnly ? <span className="kbx-sr-only" aria-live="polite">{copiedLabel}</span> : null}
    </span>
  )
}

const FOCUSABLE_SELECTOR = [
  'a[href]',
  'button:not([disabled])',
  'input:not([disabled])',
  'select:not([disabled])',
  'textarea:not([disabled])',
  '[tabindex]:not([tabindex="-1"])',
].join(',')

export function Modal({ open, title, onClose, children, footer, wide = false, closeLabel }: {
  open: boolean
  title: string
  onClose: () => void
  children: React.ReactNode
  footer?: React.ReactNode
  wide?: boolean
  closeLabel: string
}) {
  const dialogRef = useRef<HTMLDivElement | null>(null)
  const restoreFocusRef = useRef<HTMLElement | null>(null)
  const onCloseRef = useRef(onClose)
  onCloseRef.current = onClose
  const titleId = useId()

  useEffect(() => {
    if (!open) return
    restoreFocusRef.current = (typeof document !== 'undefined' ? document.activeElement : null) as HTMLElement | null
    const dialog = dialogRef.current
    const focusTimer = setTimeout(() => {
      if (!dialog) return
      const auto = dialog.querySelector<HTMLElement>('[data-autofocus]')
      const firstInput = dialog.querySelector<HTMLElement>('input:not([disabled]), textarea:not([disabled]), select:not([disabled])')
      const firstAny = dialog.querySelector<HTMLElement>(FOCUSABLE_SELECTOR)
      const target = auto || firstInput || firstAny || dialog
      target.focus?.()
    }, 0)

    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault()
        e.stopPropagation()
        onCloseRef.current()
        return
      }
      if (e.key === 'Tab' && dialog) {
        const nodes = Array.from(dialog.querySelectorAll<HTMLElement>(FOCUSABLE_SELECTOR))
          .filter((n) => n.offsetParent !== null || n === document.activeElement)
        if (nodes.length === 0) {
          e.preventDefault()
          dialog.focus()
          return
        }
        const first = nodes[0]
        const last = nodes[nodes.length - 1]
        const active = document.activeElement as HTMLElement | null
        if (e.shiftKey && (active === first || !dialog.contains(active))) {
          e.preventDefault()
          last.focus()
        } else if (!e.shiftKey && (active === last || !dialog.contains(active))) {
          e.preventDefault()
          first.focus()
        }
      }
    }

    document.addEventListener('keydown', onKeyDown, true)
    return () => {
      clearTimeout(focusTimer)
      document.removeEventListener('keydown', onKeyDown, true)
      const prev = restoreFocusRef.current
      if (prev && prev.isConnected) {
        setTimeout(() => { try { prev.focus() } catch { /* ignore */ } }, 0)
      }
    }
  }, [open])

  if (!open) return null

  return (
    <div
      className="kbx-modal-backdrop"
      onMouseDown={(e) => { if (e.target === e.currentTarget) onClose() }}
    >
      <div
        ref={dialogRef}
        className={`kbx-modal${wide ? ' kbx-modal-wide' : ''}`}
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        tabIndex={-1}
      >
        <div className="kbx-modal-head">
          <h2 className="kbx-modal-title" id={titleId}>{title}</h2>
          <IconButton icon="close" label={closeLabel} onClick={onClose} />
        </div>
        <div className="kbx-modal-body">{children}</div>
        {footer ? <div className="kbx-modal-foot">{footer}</div> : null}
      </div>
    </div>
  )
}

import { highlightSegments as _highlightSegments } from './format.js'

export function HighlightedText({ text, terms }: { text: string; terms: string[] }) {
  const segs = _highlightSegments(text, terms) as Array<{ text: string; mark: boolean }>
  return (
    <>
      {segs.map((seg, i) =>
        seg.mark
          ? <mark key={i}>{seg.text}</mark>
          : <React.Fragment key={i}>{seg.text}</React.Fragment>)}
    </>
  )
}
