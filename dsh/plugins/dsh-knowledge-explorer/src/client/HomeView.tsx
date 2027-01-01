import React from 'react'
import type { BaseInfo, OverviewValue, TFunc } from './types'
import { Badge, Button, EmptyState, ErrorBanner } from './components'
import { Icon } from './components'
// @ts-ignore -- plain ESM JS module
import { formatNumber } from './format.js'

export interface HomeViewProps {
  t: TFunc
  overview: OverviewValue | null
  overviewLoading: boolean
  overviewError: string | null
  onRetryOverview: () => void
  onBrowseBase: (baseName: string) => void
  onOpenBaseStart: (baseName: string) => void
  onOpenMemoryTab: () => void
  onSearchMemory: () => void
  onBrowseKb: () => void
  onSearchKb: () => void
}

export function HomeView(props: HomeViewProps) {
  const { t, overview, overviewError } = props
  const bases: BaseInfo[] = overview ? overview.bases.filter((b) => b.cls !== 'memory') : []
  const offline = overview ? overview.service.reachable === false : false

  return (
    <div className="kbx-pane-scroll" data-testid="kbx-home">
      <div className="kbx-page-pad">
        <div className="kbx-page-inner">
          <h1 className="kbx-home-title">{t('welcomeTitle')}</h1>
          <p className="kbx-home-sub">{t('welcomeSubtitle')}</p>

          {overviewError ? (
            <ErrorBanner message={overviewError} onRetry={props.onRetryOverview} retryLabel={t('retry')} />
          ) : null}
          {offline ? (
            <ErrorBanner
              tone="warn"
              message={t('serviceOfflineBanner') + (overview?.service.error ? ` — ${overview.service.error}` : '')}
              onRetry={props.onRetryOverview}
              retryLabel={t('retry')}
            />
          ) : null}

          <div className="kbx-home-grid">
            {bases.map((base) => (
              <section key={base.name} className="kbx-card" aria-label={base.name}>
                <div className="kbx-row" style={{ alignItems: 'flex-start' }}>
                  <span className="kbx-brand-icon"><Icon name="book" size={17} /></span>
                  <div className="kbx-card-title kbx-ellipsis" style={{ flex: 1 }} title={base.name}>{base.name}</div>
                  <span className={`kbx-dot ${base.sourceStatus === 'synced' ? 'kbx-dot-success' : 'kbx-dot-warn'}`} />
                </div>
                <div className="kbx-small kbx-muted">
                  {t('pagesCount', { count: formatNumber(base.pageCount) })} · {t('wordsCount', { count: formatNumber(base.wordCount) })}
                </div>
                {base.description ? (
                  <div className="kbx-small kbx-muted kbx-clamp-2" title={base.description}>{base.description}</div>
                ) : null}
                <div className="kbx-card-actions">
                  <Button size="sm" variant="primary" onClick={() => props.onBrowseBase(base.name)}>{t('openBase')}</Button>
                  <Button size="sm" onClick={() => props.onOpenBaseStart(base.name)}>{t('startEntryPointsAction')}</Button>
                </div>
              </section>
            ))}

            <section className="kbx-card" aria-label={t('memoryCardTitle')}>
              <div className="kbx-row" style={{ justifyContent: 'space-between' }}>
                <span className="kbx-card-title">{t('memoryCardTitle')}</span>
                <Badge variant="memory">{t('groupMemory')}</Badge>
              </div>
              <div className="kbx-row">
                {overview ? (
                  <Badge variant={overview.tokens?.memory ? 'success' : 'warn'}>
                    {overview.tokens?.memory ? t('tokenAvailable') : t('tokenMayBeRequired')}
                  </Badge>
                ) : null}
              </div>
              <div className="kbx-small kbx-muted">{t('memoryCardDesc')}</div>
              <div className="kbx-card-actions">
                <Button size="sm" onClick={props.onOpenMemoryTab}>{t('memoryWake')}</Button>
                <Button size="sm" onClick={props.onSearchMemory}>{t('searchMemory')}</Button>
              </div>
            </section>

            {overview ? (
              <section className="kbx-card" aria-label={t('sourceKb')}>
                <div className="kbx-row" style={{ justifyContent: 'space-between' }}>
                  <span className="kbx-card-title">{t('sourceKb')}</span>
                  {overview.sharedKb ? (
                    <Badge variant={overview.sharedKb.available ? 'success' : 'warn'}>{overview.sharedKb.available ? t('connected') : t('offline')}</Badge>
                  ) : null}
                </div>
                <div className="kbx-small kbx-muted">{t('kbCardDesc')}</div>
                {overview.sharedKb ? (
                  <div className="kbx-small kbx-muted kbx-wrap kbx-row">
                    <span>{t('notesStat', { count: formatNumber(overview.sharedKb.docCount) })}</span>
                    <span>·</span>
                    <span>{t('tagsStat', { count: formatNumber(overview.sharedKb.tagCount) })}</span>
                    <span>·</span>
                    <span>{t('clustersStat', { count: formatNumber(overview.sharedKb.clusterCount) })}</span>
                  </div>
                ) : null}
                <div className="kbx-card-actions">
                  <Button size="sm" onClick={props.onBrowseKb}>{t('browseNotes')}</Button>
                  <Button size="sm" onClick={props.onSearchKb}>{t('searchKb')}</Button>
                </div>
              </section>
            ) : null}

            {overview && bases.length === 0 ? (
              <div style={{ gridColumn: '1 / -1' }}>
                <EmptyState title={t('noLibraryBasesHome')} icon="book" />
              </div>
            ) : null}
          </div>

          <section className="kbx-card" aria-label={t('quickGuide')}>
            <div className="kbx-card-title">{t('quickGuide')}</div>
            <div className="kbx-guide-list">
              <div className="kbx-guide-row">
                <span className="kbx-kbd">/</span>
                <span>{t('tipFocusSearch')}</span>
              </div>
              <div className="kbx-guide-row">
                <span className="kbx-kbd">Alt + ←</span>
                <span className="kbx-kbd">Alt + →</span>
                <span>{t('tipHistory')}</span>
              </div>
              <div className="kbx-guide-row">
                <span className="kbx-kbd">/kb</span>
                <span>{t('tipSlashCommand')}</span>
              </div>
              <div className="kbx-guide-row">
                <span className="kbx-kbd">{t('askAgent')}</span>
                <span>{t('tipAskAgent')}</span>
              </div>
            </div>
          </section>
        </div>
      </div>
    </div>
  )
}
