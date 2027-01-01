/**
 * `@local/dsh-knowledge-explorer` — Host half.
 *
 * Registers `/api/knowledge-explorer/*` exact Fetch routes on the shared API
 * channel (owner-only access enforced by DSH Connection). Never exports a
 * default export or a Config schema.
 */
import { createHandlers } from './src/host/api.js'
import { normalizeConfig } from './src/host/service.js'
import { registerRoutes } from './src/host/routes.js'

export const inject = ['connection']

export function apply(ctx, rawConfig = {}) {
  if (!ctx?.connection?.fetch || typeof ctx.connection.fetch.register !== 'function') {
    throw new Error('knowledge-explorer: ctx.connection.fetch.register is required')
  }
  if (typeof ctx.effect !== 'function') {
    throw new Error('knowledge-explorer: ctx.effect is required')
  }
  const cfg = normalizeConfig(rawConfig)
  const handlers = createHandlers(ctx, cfg)
  registerRoutes(ctx, handlers)
}
