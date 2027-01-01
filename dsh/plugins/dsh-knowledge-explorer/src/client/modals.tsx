import React, { useEffect, useMemo, useState } from 'react'
import type { OpenArgs, OverviewValue, StatusValue, TFunc } from './types'
import { Badge, Button, CopyButton, ErrorBanner, Modal, Spinner } from './components'
// @ts-ignore -- plain ESM JS module
import { looksLikeKindHandle, buildAskPrompt, formatDateTime } from './format.js'

export function JumpModal({ open, onClose, t, onJump, onSearchInstead }: {
  open: boolean
  onClose: () => void
  t: TFunc
  onJump: (body: OpenArgs) => Promise<{ ok: boolean; error?: string }>
  onSearchInstead: (query: string) => void
}) {
  const [value, setValue] = useState('')
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    if (open) {
      setValue('')
      setLoading(false)
      setError(null)
    }
  }, [open])

  const trimmed = value.trim()
  const kindHandle = trimmed ? looksLikeKindHandle(trimmed) : false

  const submit = async () => {
    if (!trimmed || loading) return
    setLoading(true)
    setError(null)
    try {
      const body: OpenArgs = trimmed.startsWith('kb://')
        ? { source: 'kb', ref: trimmed }
        : { source: 'agentkb', ref: trimmed }
      const res = await onJump(body)
      if (res.ok) {
        onClose()
      } else if (res.error) {
        setError(res.error)
      }
    } catch (err) {
      if ((err as { name?: string } | null)?.name !== 'AbortError') {
        setError(err instanceof Error ? err.message : String(err))
      }
    } finally {
      setLoading(false)
    }
  }

  return (
    <Modal
      open={open}
      title={t('jumpModalTitle')}
      onClose={onClose}
      closeLabel={t('close')}
      footer={(
        <>
          {trimmed ? (
            <Button variant="ghost" size="md" onClick={() => { onClose(); onSearchInstead(trimmed) }}>
              {t('searchForInput', { query: trimmed.length > 40 ? trimmed.slice(0, 40) + '…' : trimmed })}
            </Button>
          ) : null}
          <div className="kbx-spacer" />
          <Button variant="ghost" size="md" onClick={onClose}>{t('cancel')}</Button>
          <Button variant="primary" size="md" onClick={() => void submit()} loading={loading} loadingLabel={t('loading')} disabled={!trimmed}>
            {t('go')}
          </Button>
        </>
      )}
    >
      <div className="kbx-small kbx-muted">{t('jumpHint')}</div>
      <input
        type="text"
        className="kbx-input kbx-mono"
        data-autofocus
        value={value}
        placeholder={t('jumpPlaceholder')}
        aria-label={t('jumpModalTitle')}
        onChange={(e) => { setValue(e.target.value); if (error) setError(null) }}
        onKeyDown={(e) => {
          if (e.key === 'Enter') {
            e.preventDefault()
            void submit()
          }
        }}
      />
      {kindHandle ? (
        <div className="kbx-banner kbx-banner-warn" style={{ margin: 0 }}>
          <div className="kbx-banner-body">{t('kindHandleHint')}</div>
        </div>
      ) : null}
      {error ? <ErrorBanner message={error} /> : null}
    </Modal>
  )
}

export function StatusModal({ open, onClose, t, overview, statusData, loading, error, onRefresh }: {
  open: boolean
  onClose: () => void
  t: TFunc
  overview: OverviewValue | null
  statusData: StatusValue | null
  loading: boolean
  error: string | null
  onRefresh: () => void
}) {
  const jobs = statusData?.jobs
  const counts = jobs?.counts ? Object.entries(jobs.counts) : []
  const items = jobs?.items || []

  return (
    <Modal
      open={open}
      title={t('statusModalTitle')}
      onClose={onClose}
      closeLabel={t('close')}
      wide
      footer={(
        <>
          <Button variant="default" size="md" onClick={onRefresh} loading={loading} loadingLabel={t('loading')} leftIcon="refresh">{t('refreshStatus')}</Button>
          <div className="kbx-spacer" />
          <Button variant="default" size="md" onClick={onClose}>{t('close')}</Button>
        </>
      )}
    >
      {overview ? (
        <div className="kbx-card" style={{ padding: 12, gap: 8 }}>
          <div className="kbx-row kbx-wrap" style={{ justifyContent: 'space-between' }}>
            <div className="kbx-row">
              <span className={`kbx-dot ${overview.service.reachable ? 'kbx-dot-success' : 'kbx-dot-error'}`} />
              <strong style={{ fontSize: 13 }}>{overview.service.reachable ? t('connected') : t('offline')}</strong>
            </div>
            <span className="kbx-small kbx-muted">{t('serviceUrlLabel')}: <code className="kbx-mono">{overview.service.serviceUrl}</code></span>
          </div>
          {overview.service.databaseState != null ? (
            <div className="kbx-small kbx-muted">{t('databaseStateLabel')}: <code className="kbx-mono">{String(overview.service.databaseState)}</code></div>
          ) : null}
          {overview.service.error ? (
            <div className="kbx-small" style={{ color: 'var(--dsw-alias-state-error-primary)' }}>{t('serviceErrorLabel')}: {overview.service.error}</div>
          ) : null}
          <div className="kbx-row kbx-wrap" style={{ gap: 8 }}>
            <span className="kbx-small kbx-muted">{t('tokensLabel')}:</span>
            <Badge variant={overview.tokens?.library ? 'success' : 'warn'}>{t('tokenLibrary')}: {overview.tokens?.library ? t('tokenPresent') : t('tokenMissing')}</Badge>
            <Badge variant={overview.tokens?.memory ? 'success' : 'warn'}>{t('tokenMemory')}: {overview.tokens?.memory ? t('tokenPresent') : t('tokenMissing')}</Badge>
          </div>
        </div>
      ) : null}

      {error ? <ErrorBanner message={error} onRetry={onRefresh} retryLabel={t('retry')} /> : null}
      {statusData?.error?.message ? <ErrorBanner message={statusData.error.message} onRetry={onRefresh} retryLabel={t('retry')} /> : null}

      <div>
        <div className="kbx-row kbx-wrap" style={{ justifyContent: 'space-between', marginBottom: 6 }}>
          <strong style={{ fontSize: 13 }}>{t('jobsTitle')}</strong>
          <div className="kbx-row kbx-wrap">
            {counts.map(([k, v]) => (
              <Badge key={k} variant={k === 'failed' ? 'error' : k === 'done' || k === 'succeeded' ? 'success' : 'neutral'}>{k}: {v}</Badge>
            ))}
          </div>
        </div>
        {items.length === 0 ? (
          <div className="kbx-small kbx-muted">{t('noJobs')}</div>
        ) : (
          items.slice(0, 30).map((job) => (
            <div key={job.id} className="kbx-link-card">
              <div className="kbx-row kbx-wrap">
                <Badge variant="neutral">{job.kind}</Badge>
                <Badge variant={job.status === 'failed' ? 'error' : job.status === 'done' || job.status === 'succeeded' ? 'success' : job.status === 'running' ? 'brand' : 'neutral'}>{job.status}</Badge>
                {job.baseId ? <code className="kbx-mono kbx-small kbx-muted">{job.baseId}</code> : null}
                {typeof job.createdAt === 'number' && Number.isFinite(job.createdAt) && job.createdAt > 0 ? (
                  <span className="kbx-small kbx-muted">{formatDateTime(new Date(job.createdAt < 1e12 ? job.createdAt * 1000 : job.createdAt).toISOString())}</span>
                ) : null}
                {job.attempts > 1 ? <span className="kbx-small kbx-muted">{t('attemptsLabel', { attempts: job.attempts, max: job.maxAttempts })}</span> : null}
              </div>
              {job.errorSummary ? <div className="kbx-small kbx-clamp-2" style={{ color: 'var(--dsw-alias-state-error-primary)' }}>{job.errorSummary}</div> : null}
              {job.resultSummary ? <div className="kbx-small kbx-muted kbx-clamp-2">{job.resultSummary}</div> : null}
            </div>
          ))
        )}
      </div>

      {overview && overview.projects && overview.projects.length > 0 ? (
        <div>
          <strong style={{ fontSize: 13 }}>{t('projectsTitle')} ({overview.projects.length})</strong>
          <div className="kbx-row kbx-wrap" style={{ marginTop: 6 }}>
            {overview.projects.slice(0, 20).map((p) => (
              <Badge key={p.slug} variant="neutral" title={p.root}>{p.slug}</Badge>
            ))}
          </div>
        </div>
      ) : null}

      {statusData ? (
        <details className="kbx-details">
          <summary>{t('rawStatusDetails')}</summary>
          <pre className="kbx-code-block">{JSON.stringify(statusData.status ?? {}, null, 2).slice(0, 20000)}</pre>
        </details>
      ) : null}
      {loading && !statusData ? <Spinner label={t('loading')} size={18} /> : null}
    </Modal>
  )
}

export interface AskContext {
  title: string
  citeRef: string
  navRef?: string
  base?: string
  path?: string
  sourcePath?: string | null
  sha256?: string | null
  isHostKb?: boolean
  isMemory?: boolean
  selectionText?: string
}

export function AskModal({ open, onClose, t, mode, context, onSubmitPrompt, onToast }: {
  open: boolean
  onClose: () => void
  t: TFunc
  mode: 'ask' | 'edit' | 'selection' | 'item'
  context: AskContext | null
  onSubmitPrompt: (prompt: string) => Promise<boolean>
  onToast?: (msg: string) => void
}) {
  const [question, setQuestion] = useState('')
  const [submitting, setSubmitting] = useState(false)

  useEffect(() => {
    if (open) setQuestion('')
  }, [open, mode, context?.citeRef])

  const fullPrompt = useMemo(() => {
    return buildAskPrompt(t, mode, context, question)
  }, [mode, context, question, t])

  const title = mode === 'selection'
    ? t('askSelectionTitle')
    : mode === 'edit'
      ? t('askEditTitle')
      : mode === 'item'
        ? t('askItemTitle')
        : t('askModalTitle')

  const handleSubmit = async () => {
    if (submitting || !fullPrompt) return
    setSubmitting(true)
    try {
      const ok = await onSubmitPrompt(fullPrompt)
      if (ok) onClose()
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <Modal
      open={open}
      title={title}
      onClose={onClose}
      closeLabel={t('close')}
      wide
      footer={(
        <>
          <div className="kbx-spacer" />
          <Button variant="ghost" size="md" onClick={onClose}>{t('cancel')}</Button>
          <CopyButton text={fullPrompt} label={t('copyPrompt')} copiedLabel={t('copied')} size="md" variant="default" onCopied={(ok) => { if (ok) onToast?.(t('promptCopiedToast')) }} />
          <Button variant="primary" size="md" onClick={() => void handleSubmit()} loading={submitting} loadingLabel={t('loading')} disabled={!fullPrompt}>
            {t('openSessionDraft')}
          </Button>
        </>
      )}
    >
      {context ? (
        <div>
        <div className="kbx-small kbx-muted" style={{ marginBottom: 4 }}>{context.isHostKb ? t('askContextLabelKb') : t('askContextLabel')}</div>
        <div className="kbx-card" style={{ padding: 10, gap: 4 }}>
          <div className="kbx-row kbx-wrap">
            <div style={{ fontSize: 13, fontWeight: 600, flex: 1, minWidth: 0 }}>{context.title}</div>
            <CopyButton text={context.citeRef} label={t('copyCitation')} copiedLabel={t('copied')} size="sm" variant="ghost" iconOnly />
          </div>
          <div className="kbx-row" style={{ flexWrap: 'nowrap', alignItems: 'flex-start' }}>
            <code className="kbx-mono kbx-small kbx-muted" style={{ overflowWrap: 'anywhere' }}>{context.citeRef}</code>
          </div>
          {context.isHostKb && context.sha256 ? (
            <div className="kbx-mono kbx-tiny kbx-muted" style={{ overflowWrap: 'anywhere' }}>sha256:{context.sha256}</div>
          ) : null}
        </div>
        </div>
      ) : null}

      <div className="kbx-small kbx-muted">{context?.isHostKb ? t('askAgentHintKb') : t('askAgentHint')}</div>
      {mode === 'edit' ? (
        <div className="kbx-banner kbx-banner-info" style={{ margin: 0 }}>
          <div className="kbx-banner-body">{t('proposeEditHint')}</div>
        </div>
      ) : null}

      <label className="kbx-field-label" htmlFor="kbx-ask-question">{t('askQuestionLabel')}</label>
      <textarea
        id="kbx-ask-question"
        className="kbx-textarea"
        data-autofocus
        rows={3}
        value={question}
        onChange={(e) => setQuestion(e.target.value)}
        placeholder={mode === 'edit' ? t('askEditPlaceholder') : t('askQuestionPlaceholder')}
      />

      <div>
        <div className="kbx-small kbx-muted" style={{ marginBottom: 4 }}>{t('askDraftPreviewLabel')}</div>
        <pre className="kbx-code-block" style={{ maxHeight: 190 }}>{fullPrompt}</pre>
      </div>
    </Modal>
  )
}

export function SyncResultModal({ open, onClose, t, baseName, result }: {
  open: boolean
  onClose: () => void
  t: TFunc
  baseName: string
  result: Record<string, unknown> | null
}) {
  const text = useMemo(() => {
    if (!result) return ''
    try {
      return JSON.stringify(result, null, 2).slice(0, 30000)
    } catch {
      return String(result)
    }
  }, [result])

  return (
    <Modal
      open={open}
      onClose={onClose}
      closeLabel={t('close')}
      title={t('syncDoneTitle', { base: baseName })}
      footer={<Button variant="primary" size="md" onClick={onClose}>{t('close')}</Button>}
    >
      {result && typeof result === 'object' ? (
        <div className="kbx-row kbx-wrap" style={{ marginBottom: 8 }}>
          {Object.entries(result)
            .filter(([, v]) => typeof v === 'number' || typeof v === 'boolean' || (typeof v === 'string' && v.length < 80))
            .slice(0, 8)
            .map(([k, v]) => <Badge key={k} variant="neutral">{k}: {String(v)}</Badge>)}
        </div>
      ) : null}
      <CopyButton text={text} label={t('copyResult')} copiedLabel={t('copied')} size="sm" variant="default" />
      <pre className="kbx-code-block" style={{ maxHeight: '50vh', marginTop: 8 }}>{text}</pre>
    </Modal>
  )
}
