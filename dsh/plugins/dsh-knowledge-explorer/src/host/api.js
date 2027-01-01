/**
 * Composition of the 10 `knowledge-explorer` endpoint handlers from the
 * agentkb HTTP client and the local shared host notes library (`kb`).
 */
import {
  callService,
  domainError,
  normalizeConfig,
  readToken,
  resolveServiceUrl,
} from './service.js'
import {
  listBases,
  orientAgentkb,
  overviewBasesMap,
  overviewProjectsMap,
  pagesAgentkb,
  readAgentkb,
  searchAgentkb,
  statusAgentkb,
  syncAgentkb,
  unresolvedAgentkb,
  wakeAgentkb,
} from './agentkb.js'
import { kbCatalog, readKb, searchKb, sharedKbSummary } from './sharedkb.js'

export function createHandlers(ctx, rawConfig = {}) {
  const cfg = normalizeConfig(rawConfig)

  const overview = async (_req, signal) => {
    const [basesRes, statusRes, projRes, libTok, memTok, sharedKb] = await Promise.all([
      listBases(ctx, cfg, signal).then(
        list => ({ ok: true, list }),
        err => ({ ok: false, err }),
      ),
      callService(ctx, cfg, { method: 'GET', path: '/kb/v1/status', signal }).then(
        body => ({ ok: true, body }),
        err => ({ ok: false, err }),
      ),
      callService(ctx, cfg, { method: 'GET', path: '/kb/v1/projects', signal }).then(
        body => ({ ok: true, body }),
        err => ({ ok: false, err }),
      ),
      readToken(ctx, cfg.tokenEnv),
      readToken(ctx, cfg.memoryTokenEnv),
      cfg.sharedKbEnabled
        ? sharedKbSummary(cfg)
        : Promise.resolve({
            available: false,
            dir: cfg.sharedKbDir,
            docCount: 0,
            noteCount: 0,
            tagCount: 0,
            clusterCount: 0,
            indexedAt: null,
            error: 'Shared host notes source is disabled (sharedKbEnabled: false)',
          }),
    ])

    const databaseState = statusRes.ok ? (statusRes.body?.database?.state ?? null) : null
    const service = {
      reachable: basesRes.ok,
      serviceUrl: resolveServiceUrl(cfg),
      ...(basesRes.ok ? {} : { error: basesRes.err?.message || 'knowledge service unreachable' }),
      databaseState,
    }

    return {
      service,
      bases: basesRes.ok ? overviewBasesMap(basesRes.list) : [],
      tokens: { library: Boolean(libTok), memory: Boolean(memTok) },
      projects: projRes.ok ? overviewProjectsMap(projRes.body) : [],
      sharedKb,
    }
  }

  const search = async (req = {}, signal) => {
    const query = typeof req?.query === 'string' ? req.query.trim() : ''
    if (!query) throw domainError('bad_query', 'query must not be empty')
    const source = req.source === 'kb' || req.source === 'all' ? req.source : 'agentkb'
    // `includeMemory` defaults to false for agentkb scope searches; for a combined
    // `source: 'all'` search it defaults to true unless explicitly set to false.
    const includeMemory = req.includeMemory === undefined ? source === 'all' : req.includeMemory === true
    const reqNorm = { ...req, query, includeMemory }

    if (source === 'kb') {
      if (!cfg.sharedKbEnabled) {
        return {
          groups: [{
            key: 'kb',
            label: 'Shared host notes (kb)',
            kind: 'kb',
            items: [],
            error: { code: 'shared_kb_disabled', message: 'Shared host notes source is disabled (sharedKbEnabled: false)' },
          }],
        }
      }
      const g = await searchKb(cfg, { ...reqNorm, signal })
      return { groups: [g] }
    }

    if (source === 'agentkb') {
      const res = await searchAgentkb(ctx, cfg, reqNorm, { signal })
      return {
        groups: res.groups || [],
        ...(res.partialFailures && res.partialFailures.length > 0 ? { partialFailures: res.partialFailures } : {}),
      }
    }

    // source === 'all': merge agentkb groups followed by shared kb group
    const [agentRes, kbGroup] = await Promise.all([
      searchAgentkb(ctx, cfg, reqNorm, { signal }).catch(err => ({
        groups: [{
          key: 'library',
          label: 'Project libraries',
          kind: 'library',
          items: [],
          error: { code: err?.code || 'kb_error', message: err?.message || String(err) },
        }],
        partialFailures: [],
      })),
      cfg.sharedKbEnabled ? searchKb(cfg, { ...reqNorm, signal }) : Promise.resolve(null),
    ])
    return {
      groups: kbGroup ? [...(agentRes.groups || []), kbGroup] : (agentRes.groups || []),
      ...(agentRes.partialFailures && agentRes.partialFailures.length > 0
        ? { partialFailures: agentRes.partialFailures }
        : {}),
    }
  }

  const pages = async (req = {}, signal) => pagesAgentkb(ctx, cfg, req || {}, { signal })

  const read = async (req = {}, signal) => {
    const body = req || {}
    const source = body.source === 'kb'
      || (body.source !== 'agentkb' && typeof body.ref === 'string' && body.ref.trim().startsWith('kb://'))
      ? 'kb'
      : 'agentkb'
    if (source === 'kb') {
      if (!cfg.sharedKbEnabled) throw domainError('shared_kb_disabled', 'Shared host notes source is disabled (sharedKbEnabled: false)')
      return readKb(cfg, body)
    }
    return readAgentkb(ctx, cfg, body, { signal })
  }

  const orient = async (req = {}, signal) => orientAgentkb(ctx, cfg, req || {}, { signal })
  const unresolved = async (req = {}, signal) => unresolvedAgentkb(ctx, cfg, req || {}, { signal })
  const status = async (req = {}, signal) => statusAgentkb(ctx, cfg, req || {}, { signal })
  const sync = async (req = {}, signal) => syncAgentkb(ctx, cfg, req || {}, { signal })
  const wake = async (req = {}, signal) => wakeAgentkb(ctx, cfg, req || {}, { signal })
  const kbCatalogHandler = async () => cfg.sharedKbEnabled
    ? kbCatalog(cfg)
    : {
        available: false,
        dir: cfg.sharedKbDir,
        indexedAt: null,
        tags: [],
        clusters: [],
        docs: [],
        error: 'Shared host notes source is disabled (sharedKbEnabled: false)',
      }

  return {
    cfg,
    overview,
    search,
    pages,
    read,
    orient,
    unresolved,
    status,
    sync,
    wake,
    kbCatalog: kbCatalogHandler,
  }
}
