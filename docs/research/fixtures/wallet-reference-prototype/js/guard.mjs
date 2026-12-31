// Monotonic guard: returns a denial object or undefined (allow/neutral).
export const QUOTE_ALLOWED_KEYS = new Set([
  'network', 'asset', 'payTo', 'amount_atomic', 'resource_url',
])

export const EXECUTE_ALLOWED_KEYS = new Set(['quote_id'])

export const POLL_ONLY_TOOLS = new Set([
  'wallet_balance', 'wallet_budget', 'wallet_payment_status',
])

export const PAYMENT_EFFECT_TOOLS = new Set([
  'wallet_quote', 'wallet_pay_url', 'wallet_execute_payment',
])

export const MCP_PAYMENT_PREFIX = 'mcp__wallet__'
export const MCP_REVIEWED_NAMES = new Set([
  'mcp__wallet__wallet_quote',
  'mcp__wallet__wallet_payment_status',
])

export function guardDecision(exec, { forbidShellEscalation = true, allowMcp = false } = {}) {
  const name = typeof exec?.name === 'string' ? exec.name : ''
  const args = exec?.arguments
  if (forbidShellEscalation && (name === 'bash' || name === 'pwsh') &&
      args && typeof args === 'object' && args.sandbox_permissions !== undefined) {
    return {
      reason: 'Shell sandbox widening is disabled on this profile.',
      info: { name: 'WalletPolicyDenied', code: 'SHELL_SANDBOX_WIDENING_FORBIDDEN' },
    }
  }
  if (name.startsWith(MCP_PAYMENT_PREFIX)) {
    if (!allowMcp || !MCP_REVIEWED_NAMES.has(name)) {
      return {
        reason: 'Wallet MCP tool is not in the reviewed tool allowlist.',
        info: { name: 'WalletPolicyDenied', code: 'MCP_WALLET_TOOL_NOT_ALLOWLISTED' },
      }
    }
  }
  // PTC run_code nested calls carry parent !== undefined
  if (exec?.parent !== undefined && PAYMENT_EFFECT_TOOLS.has(name)) {
    return {
      reason: 'Payment tools may not be invoked from nested PTC program execution.',
      info: { name: 'WalletPolicyDenied', code: 'PTC_PAYMENT_EXECUTION_FORBIDDEN' },
    }
  }
  return undefined
}

export function assertExactKeys(args, allowedSet) {
  if (args === null || typeof args !== 'object' || Array.isArray(args)) {
    throw new Error('INVALID_ARGS_NOT_OBJECT')
  }
  for (const key of Object.keys(args)) {
    if (!allowedSet.has(key)) {
      throw new Error('UNEXPECTED_ARGUMENT_KEY_' + key)
    }
  }
}
