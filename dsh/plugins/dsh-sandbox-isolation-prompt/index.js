/**
 * Sandbox isolation options prompt section.
 *
 * Keeps the model-facing prompt aware that the workspace has several
 * isolation tiers available, with unkernel (wasm Linux) as the lightweight
 * process OS for typical execution and test environments.
 */

export const name = 'sandbox-isolation-prompt'
export const inject = ['systemPrompt']

const ISOLATION = `<sandbox_isolation>
The workspace supports several sandbox isolation tiers. Prefer the lightest tier that fits the job, and escalate only when the task needs it.

- unkernel (wasm Linux): a lightweight process OS that boots a wasm-compiled Linux kernel inside the host Node process. Use it for typical command execution and test environments: fast startup, low memory, and host directories mounted over 9p with ro/rw modes. It is the default isolation option for ordinary shell work and tests.
- QEMU: a full virtual machine when the workload needs a real kernel, device emulation, or its own disk image (for example, disk quota or boot-time behavior).
- display tier: the agent's private Linux desktop session (per-agent UID, X display, Chromium) for GUI/browser work.
- host: no isolation; use only when the task explicitly requires the host.

All tiers use the same sandbox policy (memory, cpus, pids, mounts, network mode, and egress rules). Never assume host access from inside an isolated tier.
</sandbox_isolation>`

export function apply(ctx) {
  ctx.systemPrompt.section({
    name: 'sandbox-isolation',
    order: 700,
    text: ISOLATION,
    interpolate: false,
    retirement: 'The sandbox isolation guidance no longer applies.',
  })
}
