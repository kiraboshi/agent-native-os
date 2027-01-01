import { QUOTE_ALLOWED_KEYS, EXECUTE_ALLOWED_KEYS, assertExactKeys } from './guard.mjs'
import { quoteParams, quoteOut, executeParams, statusOut } from './tool-schemas.mjs'

export function formatApprovalText(q) {
  // Constructed only from server-fetched immutable quote fields (never model prose).
  const auditReason = 'Quote=' + q.quoteId
    + ' network=' + q.network
    + ' payTo=' + q.payTo
    + ' amount_atomic=' + q.amount_atomic
    + ' expires=' + q.expiresAt
    + ' sha256=' + q.quoteDigest
  const displayEn = 'Approve ' + q.formattedAmount + ' USDC on ' + q.network
    + ' to ' + q.payTo + ' (expires ' + q.expiresAt + ' UTC). Digest: ' + q.quoteDigest
  return { auditReason, displayEn }
}

export function buildWalletTools(defineTool, ctx, transport) {
  const quoteTool = defineTool({
    name: 'wallet_quote',
    description: 'Create a server-stored USDC payment quote. Principal identity is derived server-side, never taken from arguments.',
    host: 'independent',
    timeoutMs: 15_000,
    parameters: quoteParams,
    output: { schema: quoteOut, render: (_args, value) => [{ type: 'text', text: JSON.stringify(value) }] },
    async execute(args, exec) {
      assertExactKeys(args, QUOTE_ALLOWED_KEYS)
      if (!/^0x[0-9a-fA-F]{40}$/.test(args.payTo)) throw new Error('INVALID_PAY_TO')
      if (!/^[1-9][0-9]{0,17}$/.test(args.amount_atomic)) throw new Error('INVALID_AMOUNT_ATOMIC')
      const body = {
        network: args.network, asset: args.asset,
        payTo: args.payTo, amountAtomic: args.amount_atomic,
      }
      if (args.resource_url !== undefined) body.resourceUrl = args.resource_url
      const q = await transport.createQuote(body, exec.signal)
      // Explicit canonical projection MUST match output.schema exactly. Returning raw `q`
      // fails pipeline output validation (ToolOutputError) AFTER a quote was persisted!
      return {
        quoteId: q.quoteId, quoteDigest: q.quoteDigest, expiresAt: q.expiresAt,
        requiresHumanReview: q.requiresHumanReview === true,
        network: q.network, payTo: q.payTo,
        amountAtomic: q.amount_atomic, formattedAmount: q.formattedAmount,
      }
    },
  })

  const execTool = defineTool({
    name: 'wallet_execute_payment',
    description: 'Settle an existing server quote once by its id. No recipient or amount overrides are accepted.',
    host: 'independent',
    timeoutMs: 90_000,
    parameters: executeParams,
    output: { schema: statusOut, render: (_args, value) => [{ type: 'text', text: JSON.stringify(value) }] },
    async execute(args, exec) {
      assertExactKeys(args, EXECUTE_ALLOWED_KEYS)
      const q = await transport.getQuote(args.quote_id, exec.signal)
      if (!q.requiresHumanReview) {
        return transport.executeQuote(q.quoteId, q.quoteDigest, exec.signal)
      }
      if (!exec.agent) {
        return { quoteId: q.quoteId, state: 'HUMAN_REQUIRED_WITHOUT_AGENT', txHash: '' }
      }
      const approval = typeof ctx.get === 'function' ? ctx.get('approval') : undefined
      if (!approval) return { quoteId: q.quoteId, state: 'APPROVAL_SERVICE_UNAVAILABLE', txHash: '' }

      const expiresMs = Date.parse(q.expiresAt)
      if (!Number.isFinite(expiresMs) || expiresMs <= Date.now()) {
        return { quoteId: q.quoteId, state: 'QUOTE_EXPIRED_ON_FETCH', txHash: '' }
      }
      const waitMs = Math.max(1_000, Math.min(expiresMs - Date.now(), 60_000))
      const signal = AbortSignal.any([exec.signal, AbortSignal.timeout(waitMs)])
      const prompt = formatApprovalText(q)
      let outcome = 'unavailable'
      try {
        outcome = await approval.request({
          agent: exec.agent,
          toolName: 'wallet_execute_payment',
          callId: exec.callId,
          reason: prompt.auditReason,
          displayReason: { en: prompt.displayEn },
          signal,
        })
      } catch (_err) {
        outcome = 'unavailable'
      }
      if (outcome !== 'allowed-once') {
        return {
          quoteId: q.quoteId,
          state: 'DENIED_APPROVAL_' + String(outcome).toUpperCase(),
          txHash: '',
        }
      }
      return transport.executeQuote(q.quoteId, q.quoteDigest, exec.signal)
    },
  })

  return [quoteTool, execTool]
}

