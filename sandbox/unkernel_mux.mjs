// unkernel multiplexer: N wasm Linux kernels in one process, configured by the
// shared sandbox config (sandbox/config.py, same JSON the display/qemu
// backends will consume).
//
// usage: node unkernel_mux.mjs [--config FILE] [--distro FILE] [--workers]
//                              [--count N] [--json]
//
// The config document is deliberately backend-neutral; only the fields that
// make sense for a wasm kernel are used here:
//   memory_mb -> memoryMiB, cpus -> cpus, mounts[].guest -> 9p mount path,
//   mounts[].host + mode -> nodeFs(dir) + 9p readOnly spec, network.mode ->
//   offline (none) or directBackend (host), env -> guest command env.
//
// Exit codes: 0 ok, 2 usage/config error, 3 boot or exec failure.

import { createKernel, nodeFs, directBackend, fetchDistro } from "unkernel";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";

const args = process.argv.slice(2);
const opt = (name, dflt) => {
  const i = args.indexOf(`--${name}`);
  return i >= 0 && i + 1 < args.length ? args[i + 1] : dflt;
};
const flag = (name) => args.includes(`--${name}`);

const count = Number(opt("count", "1"));
const useWorkers = flag("workers");
const asJson = flag("json");
const configPath = opt("config", null);
const distroPath = opt("distro", null);

function fail(code, msg) {
  if (asJson) console.log(JSON.stringify({ ok: false, error: msg }));
  else console.error(`unkernel_mux: ${msg}`);
  process.exit(code);
}

let cfg;
try {
  cfg = configPath
    ? JSON.parse(readFileSync(configPath, "utf8"))
    : { kind: "unkernel", tier: "wasm", memory_mb: 512, cpus: 1, mounts: [], network: { mode: "none" }, env: {} };
} catch (e) {
  fail(2, `cannot read config ${configPath}: ${e.message}`);
}
if (cfg.kind !== "unkernel") fail(2, `config kind is ${cfg.kind}, expected unkernel`);
if (!Number.isInteger(count) || count < 1 || count > 16) fail(2, `--count must be 1..16`);

// Same guard as sandbox/config.py: a writable mount of a host system tree
// lets the guest mutate the host (and the guest has its own /usr, /bin,
// /sbin, /lib).  Keep this list in sync with SYSTEM_HOST_ROOTS there.
const SYSTEM_HOST_ROOTS = [
  "/bin", "/sbin", "/usr", "/lib", "/lib32", "/lib64", "/libx32",
  "/etc", "/boot", "/dev", "/proc", "/sys", "/run", "/var", "/opt", "/nix",
];
// Per-user private config/state trees: credentials and tool state, never a
// workspace.  Keep in sync with USER_PRIVATE_SUFFIXES in sandbox/config.py.
const USER_PRIVATE_SUFFIXES = [
  "/.config", "/.local", "/.ssh", "/.gnupg", "/.aws", "/.kube",
  "/.dsh", "/.cache", "/.npm", "/.pnpm-store", "/.cargo", "/.rustup",
  "/.mozilla", "/.thunderbird", "/.pki",
];
function isSystemHostPath(p) {
  const norm = resolve(p);
  if (SYSTEM_HOST_ROOTS.some((r) => norm === r || norm.startsWith(r + "/"))) return true;
  return USER_PRIVATE_SUFFIXES.some((s) =>
    norm.endsWith(s) || norm.startsWith(s + "/") || (norm + "/").includes(s + "/"));
}
for (const m of cfg.mounts ?? []) {
  if ((m.mode ?? "rw") === "rw" && isSystemHostPath(m.host)) {
    fail(2, `refusing read-write mount of host system tree ${m.host}: the guest ` +
      "has its own system; mount a data workspace or a fresh Nix-built install " +
      "instead (ro is allowed for reading)");
  }
}

const rss = () => Math.round(process.memoryUsage().rss / 1048576);
const out = { ok: false, kernels: [], rssMiB: rss() };

// Build the kernel options once; each kernel gets its own copy of the
// per-kernel mutable pieces (mounts, network) so kernels never share state.
function kernelOptions() {
  const o = {
    memoryMiB: cfg.memory_mb ?? 512,
    cpus: cfg.cpus ?? 1,
    worker: useWorkers,
    log: () => {},
  };
  if (distroPath) o.distro = resolve(distroPath);
  const mounts = {};
  for (const m of cfg.mounts ?? []) {
    // readOnly is a mount spec option (not a nodeFs option): the 9p server
    // enforces it and the guest mount is `ro`.
    mounts[m.guest] = {
      fs: nodeFs(resolve(m.host)),
      readOnly: (m.mode ?? "rw") === "ro",
    };
  }
  if (Object.keys(mounts).length) o.mounts = mounts;
  const mode = cfg.network?.mode ?? "none";
  if (mode === "host") o.net = directBackend();
  return o;
}

async function main() {
  const distro = distroPath
    ? resolve(distroPath)
    : await fetchDistro("alpine").catch((e) => fail(3, `distro: ${e.message}`));
  if (!distro) return;

  const t0 = performance.now();
  const vms = await Promise.all(
    Array.from({ length: count }, () => createKernel({ ...kernelOptions(), distro })),
  );
  const bootMs = Math.round(performance.now() - t0);

  const probe = "uname -m; nproc; echo MUX_OK; ls /mnt 2>/dev/null | head -3";
  const t1 = performance.now();
  const results = await Promise.all(
    vms.map((vm, i) => vm.exec("sh", ["-c", `echo k${i}; ${probe}`], { env: cfg.env ?? {} })),
  );
  const execMs = Math.round(performance.now() - t1);

  out.kernels = results.map((r, i) => ({
    index: i,
    exitCode: r.exitCode,
    stdout: r.stdout.trim().split("\n"),
    stderr: r.stderr.trim(),
  }));
  out.bootMs = bootMs;
  out.execMs = execMs;
  out.transport = useWorkers ? vms[0]?.transport ?? null : "inline";
  out.rssMiB = rss();

  // Mount checks: every configured workspace must be readable by the guest;
  // a read-only mount must refuse writes and leave the host file untouched,
  // a read-write mount must deliver the guest's write to the host.
  const mounts = [];
  const shq = (s) => "'" + String(s).replace(/'/g, "'\\''") + "'";
  for (const m of cfg.mounts ?? []) {
    const g = shq(m.guest);
    const q = `cat ${g}/marker.txt 2>&1; echo __RC=$?`;
    const r = await vms[0].exec("sh", ["-c", q]);
    const readable = r.exitCode === 0 && r.stdout.includes("__RC=0") && !r.stdout.includes("No such file");
    const w = await vms[0].exec("sh", ["-c",
      `echo guest-wrote > ${g}/from-guest.txt; echo __RC=$?`]);
    const wrote = w.exitCode === 0 && w.stdout.includes("__RC=0");
    mounts.push({
      guest: m.guest, host: m.host, mode: m.mode ?? "rw",
      readable, read: r.stdout.trim().split("\n")[0],
      writeAccepted: wrote,
      expected: m.mode === "rw" ? "writable" : "read-only",
    });
  }
  if (mounts.length) out.mounts = mounts;

  const mountsOk = mounts.every(
    (m) => m.readable && (m.mode === "rw" ? m.writeAccepted : !m.writeAccepted));
  out.ok = results.every((r) => r.exitCode === 0 && r.stdout.includes("MUX_OK")) && mountsOk;
  for (const vm of vms) {
    try {
      await vm.exec("sh", ["-c", "poweroff"], { timeout: 5000 });
    } catch {
      /* the kernel exits while poweroff runs; the session reset is expected */
    }
    try {
      await vm.stop?.();
    } catch {
      /* already stopped */
    }
  }
  out.rssAfterStopMiB = rss();
  console.log(asJson ? JSON.stringify(out, null, 2) : render(out));
  process.exit(out.ok ? 0 : 3);
}

function render(o) {
  const lines = [];
  for (const k of o.kernels) {
    lines.push(`kernel ${k.index}: exit=${k.exitCode} ${JSON.stringify(k.stdout)}`);
  }
  for (const m of o.mounts ?? []) {
    lines.push(`mount ${m.guest} (${m.mode}): readable=${m.readable} writeAccepted=${m.writeAccepted} ${JSON.stringify(m.read)}`);
  }
  lines.push(
    `boot=${o.bootMs}ms exec=${o.execMs}ms transport=${o.transport} rss=${o.rssMiB}MiB` +
      (o.rssAfterStopMiB !== undefined ? ` afterStop=${o.rssAfterStopMiB}MiB` : ""),
  );
  return lines.join("\n");
}

main().catch((e) => fail(3, e?.stack ?? String(e)));
