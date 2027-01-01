// Official DSH ValueSchemaSpec DSL (NOT raw JSON Schema here: no pattern/minimum).
// Per-property `required: true` is how requiredness is declared in this DSL.

export const quoteParams = {
  network: { type: 'string', required: true, enum: ['eip155:84532', 'eip155:8453'] },
  asset: { type: 'string', required: true, enum: ['USDC'] },
  payTo: { type: 'string', required: true, description: '42-char 0x recipient address (validated in code).' },
  amount_atomic: { type: 'string', required: true, description: 'Positive integer atomic units; "1000000" is 1 USDC.' },
  resource_url: { type: 'string', description: 'Optional intended paid URL bound to quote context.' },
}

export const quoteOut = {
  type: 'object',
  additionalProperties: false,
  properties: {
    quoteId: { type: 'string', required: true },
    quoteDigest: { type: 'string', required: true },
    expiresAt: { type: 'string', required: true },
    requiresHumanReview: { type: 'boolean', required: true },
    network: { type: 'string', required: true },
    payTo: { type: 'string', required: true },
    amountAtomic: { type: 'string', required: true },
    formattedAmount: { type: 'string', required: true },
  },
}

export const executeParams = {
  // Quote lookup only: no amount, recipient, chain, or calldata parameter exists to override!
  quote_id: { type: 'string', required: true, description: 'Opaque server-generated quote ID.' },
}

export const statusOut = {
  type: 'object',
  additionalProperties: false,
  properties: {
    quoteId: { type: 'string', required: true },
    state: { type: 'string', required: true },
    txHash: { type: 'string', required: true },
  },
}
