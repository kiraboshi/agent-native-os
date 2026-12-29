# Sandbox isolation options prompt

Adds a static `sandbox-isolation` system-prompt section that tells the model
which isolation tiers the workspace offers:

- **unkernel (wasm Linux)** — the lightweight process OS for typical execution
  and test environments (fast boot, low memory, 9p workspace mounts).
- **QEMU** — a full VM for kernel, device, or disk-quota work.
- **display tier** — the agent's private Linux desktop session.
- **host** — no isolation; only when explicitly required.

The section uses `interpolate: false` so literal `{{...}}` text is preserved,
and registers a retirement notice so a profile that removes the bundle gets a
clean prompt update.
