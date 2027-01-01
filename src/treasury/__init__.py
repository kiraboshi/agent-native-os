"""Treasury / Reserve Bank subsystem for agent-native-os.

A human-controlled hardware wallet funds an on-chain reserve pool (or directly
funds per-account Taproot addresses).  Each agent principal owns a budget
account with its own BIP-340 key material held only inside ``treasuryd`` (never
inside the model context or sandbox), and may allocate its true unencumbered
balance recursively into its direct child accounts' own bank accounts.

Value is never created inside the ledger: every non-clearing account has a
non-negative integer sat oracle enforced by SQLite triggers, journal entries
have zero net posting sum, ``CLEARING`` contra-account tracks blockchain-settled
sats, and a hash-chained append-only journal records every movement.
"""

__version__ = "0.1.0"
