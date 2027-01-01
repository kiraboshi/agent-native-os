/**
 * Client API wrapper for Host `/api/knowledge-explorer/<op>` POST endpoints.
 * Uses mount-relative URL (`api/...` without leading slash) so `<base href="./">`
 * resolves to `<mount>/api/...`. Domain failures return HTTP 200 with `{ ok: false }`.
 */
import type {
  DocValue,
  KbCatalogValue,
  OpenArgs,
  OrientValue,
  OverviewValue,
  PageEntry,
  PagesDirValue,
  PagesFlatValue,
  SearchRequest,
  SearchValue,
  StatusValue,
  UnresolvedValue,
  WakeValue,
} from './types'

export class ApiError extends Error {
  code: string
  status?: number

  constructor(code: string, message: string, status?: number) {
    super(message)
    this.name = 'ApiError'
    this.code = code
    if (status !== undefined) this.status = status
  }
}

export function isAbortError(err: unknown): boolean {
  return Boolean(err && typeof err === 'object' && (err as { name?: string }).name === 'AbortError')
}

function errorMessage(err: unknown, fallback: string): string {
  if (err && typeof err === 'object' && typeof (err as { message?: unknown }).message === 'string') {
    return (err as { message: string }).message
  }
  return fallback
}

export async function apiCall<T = unknown>(op: string, body?: unknown, signal?: AbortSignal): Promise<T> {
  let res: Response
  try {
    res = await fetch('api/knowledge-explorer/' + op, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(body ?? {}),
      signal,
      credentials: 'same-origin',
    })
  } catch (err) {
    if (isAbortError(err)) throw err
    throw new ApiError('network_error', errorMessage(err, 'Network request failed'))
  }

  const rawText = await res.text()
  let parsed: any = null
  try {
    parsed = rawText ? JSON.parse(rawText) : null
  } catch {
    parsed = null
  }

  if (!res.ok || !parsed || typeof parsed !== 'object' || parsed.ok !== true) {
    const code = parsed?.error?.code || 'http_' + res.status
    const message = parsed?.error?.message || 'Request failed (HTTP ' + res.status + ')'
    const status = typeof parsed?.error?.status === 'number' ? parsed.error.status : res.status
    throw new ApiError(String(code), String(message), status)
  }

  return parsed.value as T
}

export const api = {
  overview: (signal?: AbortSignal) => apiCall<OverviewValue>('overview', {}, signal),
  search: (body: SearchRequest, signal?: AbortSignal) => apiCall<SearchValue>('search', body, signal),
  pagesDir: (kbName: string, path: string, offset = 0, limit = 300, signal?: AbortSignal) =>
    apiCall<PagesDirValue>('pages', { kbName, path, limit, offset, mode: 'dir' }, signal),
  pagesFlat: (kbName: string, limit = 2000, signal?: AbortSignal) =>
    apiCall<PagesFlatValue>('pages', { kbName, mode: 'flat', limit }, signal),
  read: (body: OpenArgs, signal?: AbortSignal) => apiCall<DocValue>('read', body, signal),
  orient: (kbName: string, signal?: AbortSignal) => apiCall<OrientValue>('orient', { kbName }, signal),
  unresolved: (kbName: string, limit = 300, signal?: AbortSignal) =>
    apiCall<UnresolvedValue>('unresolved', { kbName, limit }, signal),
  status: (signal?: AbortSignal) => apiCall<StatusValue>('status', {}, signal),
  sync: (kbName: string, force = false, signal?: AbortSignal) =>
    apiCall<Record<string, unknown>>('sync', { kbName, force }, signal),
  wake: (body: { project?: string; cwd?: string; maxLines?: number; maxBytes?: number; verbatimLines?: number }, signal?: AbortSignal) =>
    apiCall<WakeValue>('wake', body, signal),
  kbCatalog: (signal?: AbortSignal) => apiCall<KbCatalogValue>('kbCatalog', {}, signal),
}

export type { PageEntry }
