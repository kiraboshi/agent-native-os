// Opt-in in-process runtime test of the compiled headscale-ops bundle against the installed DSH runtime.
// Uses a scripted LlmAdapter (ZERO LLM API calls, ZERO external network) and a fresh temporary DSH_HOME.
//
// Run:
//   DSH_RUNTIME_NODE_MODULES=/home/kirakira/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh/node_modules \
//     node --test ops/headscale/scripts/tests/test_runtime_bundle.mjs

import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const pkgRoot = process.env.DSH_RUNTIME_NODE_MODULES;
const runtimeTest = pkgRoot ? test : test.skip;
const rt = (name) => import(pathToFileURL(path.join(pkgRoot, '@deepseek-ai', name, 'lib', 'index.js')).href);

const here = path.dirname(fileURLToPath(import.meta.url));
const opsDir = path.resolve(here, '..', '..');
const bundleSrc = path.join(opsDir, 'bundle');
const model = JSON.parse(readFileSync(path.join(bundleSrc, 'manifest.generated.json'), 'utf8'));

runtimeTest('strict headscale-ops presets mount real allowlists, delegation scope, and bundled hand-written skills', { timeout: 90_000 }, async () => {
  const { Context } = await rt('cordis');
  const { default: Loader } = await rt('cordis-plugin-loader');
  const {
    mountRootInclude, auditStartupEntries, PluginPackages, createRuntimeResolution,
    loadProfileDirectory, readProfilePatches, initProfile,
  } = await rt('dsh-app-boot');
  const { default: LlmRuntime, LlmAdapter } = await rt('dsh-llm');
  const { default: SessionStore } = await rt('dsh-session-store');
  const SessionPersistence = await rt('dsh-session-persistence-jsonl');
  const { default: SessionData } = await rt('dsh-session-data-persisted');
  const { default: Projections } = await rt('dsh-session-projection');
  const { default: SystemPrompt } = await rt('dsh-system-prompt');
  const { default: Tools } = await rt('dsh-tools');
  const { NativeToolRegistry } = await rt('dsh-tool-registry-native');
  const { default: AgentRegistry } = await rt('dsh-agent');
  const { default: Loop } = await rt('dsh-agent-loop');
  const { default: WorkingDirectory } = await rt('dsh-working-directory');
  const { default: Skills } = await rt('dsh-skill');
  const { AgentPresetRegistry: Presets } = await rt('dsh-agent-preset-registry');
  const { default: LocalFs } = await rt('dsh-fs-local');
  const { default: LocalSubprocess } = await rt('dsh-subprocess-local');
  const { default: BashLocal } = await rt('dsh-bash-local');
  const ShellEnvMod = await rt('dsh-shell-env');
  const { default: Web } = await rt('dsh-web');
  const { default: Subagents } = await rt('dsh-subagent');
  const SpawnProvider = await rt('dsh-subagent-spawn-in-process');
  const { default: Attachments } = await rt('dsh-attachment-local');
  // Sandbox local for bash provider if dsh-tool-bash expects ctx.sandbox — check below when loaded.

  class Script extends LlmAdapter {
    constructor() { super(); this.requests = []; }
    async resolveModel(provider, model) {
      return { provider, id: model, name: model, inputModalities: ['text'], context: { contextWindow: 8192 }, defaultMaxTokens: 256 };
    }
    async *stream(opts) {
      this.requests.push(opts);
      yield { type: 'block-start', index: 0, blockType: 'text' };
      yield { type: 'text-delta', index: 0, text: 'scripted completion' };
      yield { type: 'block-end', index: 0, block: { type: 'text', text: 'scripted completion' } };
      yield { type: 'usage', usage: { inputTokens: 1, outputTokens: 1, totalTokens: 2 } };
      yield { type: 'finish', reason: 'stop' };
    }
  }

  const tmp = mkdtempSync(path.join(os.tmpdir(), 'hs-ops-runtime-test-'));
  const cwd = path.join(tmp, 'work');
  mkdirSync(cwd);
  const priorCwd = process.cwd();
  const ctx = new Context();
  ctx.provide('dshHomePath', (rel = '') => path.join(tmp, rel));
  ctx.provide('dshPath', (rel = '') => path.join(tmp, rel));
  const handles = [];
  const prev = { DSH_HOME: process.env.DSH_HOME, DSH_WEB_SEARCH_PROVIDER: process.env.DSH_WEB_SEARCH_PROVIDER, DSH_WEB_FETCH_PROVIDER: process.env.DSH_WEB_FETCH_PROVIDER };
  process.env.DSH_HOME = tmp;
  process.env.DSH_WEB_SEARCH_PROVIDER = 'fixture-search';
  process.env.DSH_WEB_FETCH_PROVIDER = 'fixture-fetch';
  let cleanupFailure;

  try {
    process.chdir(cwd);
    const profile = path.join(tmp, 'profiles', 'hs-ops-test');
    initProfile(profile, []);
    const rootConfig = path.join(profile, 'cordis.yml');
    writeFileSync(rootConfig, '[]\n');
    const rootBase = pathToFileURL(rootConfig).href;
    ctx.baseUrl = rootBase;
    await ctx.plugin(Loader, { baseUrl: rootBase });
    const adapter = new Script();
    await ctx.plugin(LlmRuntime);
    await ctx.plugin(SessionStore).await();
    await ctx.plugin(SessionPersistence, { root: path.join(tmp, 'sessions') }).await();
    await ctx.plugin(SessionData).await();
    await ctx.plugin(Projections).await();
    await ctx.plugin(SystemPrompt).await();
    await ctx.plugin(Tools).await();
    await ctx.plugin(AgentRegistry).await();
    await ctx.plugin(Loop).await();
    await ctx.plugin(WorkingDirectory, { defaultDirectory: cwd }).await();
    await ctx.plugin(Skills).await();
    await ctx.plugin(Presets).await();
    await ctx.plugin(LocalFs, { cwd }).await();
    await ctx.plugin(LocalSubprocess).await();
    await ctx.plugin(ShellEnvMod);
    await ctx.plugin(BashLocal).await();
    await ctx.plugin(Web, { fetchProvider: 'fixture-fetch', searchProvider: 'fixture-search' }).await();
    await ctx.plugin(Subagents).await();
    await ctx.plugin(SpawnProvider).await();
    await ctx.plugin(Attachments, { dshHome: tmp }).await();
    await ctx.plugin(NativeToolRegistry).await();
    ctx.llm.registerAdapter(['script'], adapter);
    ctx.web.registerSearchProvider({ id: 'fixture-search', available: () => true, search: async () => ({ content: 'fixture', sources: [], truncated: false }) });
    ctx.web.registerFetchProvider({ id: 'fixture-fetch', available: () => true, fetch: async (req) => ({ url: req.url, statusCode: 200, body: { kind: 'text', content: 'fixture' }, truncated: false }) });

    mkdirSync(path.join(profile, 'node_modules', '@local'), { recursive: true });
    symlinkSync(bundleSrc, path.join(profile, 'node_modules', '@local', 'headscale-ops-bundle'), 'dir');
    const manifestPath = path.join(profile, 'package.json');
    const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
    manifest.dependencies['@local/headscale-ops-bundle'] = 'link:' + bundleSrc;
    manifest.dsh.profile.bundles.push('@local/headscale-ops-bundle');
    writeFileSync(manifestPath, JSON.stringify(manifest, null, 2));

    const appAnchor = path.resolve(pkgRoot, '..', 'package.json');
    const loadedProfile = loadProfileDirectory('hs-ops-test', profile, appAnchor, { userLayer: false });
    assert.ok(loadedProfile.layers.some((layer) => layer.packageName === '@local/headscale-ops-bundle'));
    const profileInfo = {
      name: 'hs-ops-test', dir: profile, patchPath: path.join(profile, 'cordis.patch.yml'),
      installAnchor: appAnchor, startedBundles: loadedProfile.layers.map((layer) => layer.bundle),
      cwd, home: tmp, overlayPaths: [],
    };
    ctx.provide('profileContext', profileInfo);
    const overlay = readProfilePatches('hs-ops-test', profileInfo, loadedProfile);
    const resolution = await createRuntimeResolution({ installAnchor: appAnchor, profile: loadedProfile, home: tmp });
    await ctx.plugin(PluginPackages, { resolution });
    await mountRootInclude(ctx, rootConfig, overlay);
    await ctx.loader.await();
    await auditStartupEntries(ctx, 'hs-ops-test');

    const expectedPresets = Object.values(model.roles).map((r) => r.preset).sort();
    const actualPresets = (await ctx.agentPresets.list()).map((p) => p.id).sort();
    assert.deepEqual(actualPresets, expectedPresets, 'all 6 headscale-ops presets registered');

    const expectedMarkers = {
      'hs-policy-governance': '0.29 APPLIES a policy',
      'hs-backup-restore': 'online backup API',
      'hs-release-intel': 'clients before coordinator',
      'hs-migration-rehearsal': '100.115.92.0/23',
      'hs-operator-gates': 'openssl dgst',
      'hs-incident-verify': 'RestartPreventExitStatus=78',
      'hs-maintenance-playbook': 'presets are NOT sandboxes',
    };

    let idx = 0;
    for (const [roleId, role] of Object.entries(model.roles)) {
      idx += 1;
      const handle = await ctx.agents.create({
        sessionId: `hs-ops-test-${roleId}-${idx}`,
        meta: { cwd },
        agentOptions: { provider: 'script', model: 'test' },
        setup: async (agentCtx) => { await agentCtx.get('agentPresets').mount(agentCtx, role.preset); },
      });
      handles.push(handle);
      const { agent } = handle;
      const toolNames = ctx.tools.getAll(agent).map((t) => t.name).sort();
      assert.deepEqual(toolNames, role.allow.toSorted(), `preset ${role.preset} offered tools == allowlist`);

      if (roleId === 'lead') {
        assert.ok(toolNames.includes('subagent'), 'lead has subagent');
        const sp = ctx.tools.get('subagent', agent) ?? ctx.tools.get('subagent');
        assert.ok(sp, 'subagent callable for lead');
      } else {
        assert.ok(!toolNames.includes('subagent'), `leaf ${roleId} must NOT have subagent (hard delegation prevention)`);
      }
      if (roleId === 'verifier' || roleId === 'release-scout') {
        assert.ok(!toolNames.includes('write'), `${roleId} must not have write tool`);
        assert.ok(!toolNames.includes('edit'), `${roleId} must not have edit tool`);
      }

      // Execute bundled skill tool for each skill and verify our real hand-written body (not placeholder).
      for (const sk of role.skills) {
        const batch = await ctx.tools.execute({
          agent, signal: new AbortController().signal,
          calls: [{ type: 'tool-call', id: `sk-${roleId}-${sk}`, name: 'skill', arguments: JSON.stringify({ name: sk }) }],
        });
        assert.equal(batch.results[0].isError ?? false, false, `skill ${sk} failed on ${roleId}: ${JSON.stringify(batch.results[0])}`);
        const text = batch.results[0].result.content.filter((b) => b.type === 'text').map((b) => b.text).join('\n');
        assert.ok(!text.includes('Generated guidance for headscale-ops'), `placeholder skill leaked into bundle for ${sk}`);
        assert.ok(text.includes(expectedMarkers[sk]), `skill ${sk} on ${roleId} missing expected marker '${expectedMarkers[sk]}'`);
      }
    }
  } catch (err) {
    cleanupFailure = err;
    throw err;
  } finally {
    for (const handle of handles.reverse()) {
      try { await handle.dispose(); } catch (e) { cleanupFailure ??= e; }
    }
    try { await ctx.fiber.dispose(); } catch (e) { cleanupFailure ??= e; }
    process.chdir(priorCwd);
    for (const [k, v] of Object.entries(prev)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
    try { rmSync(tmp, { recursive: true, force: true }); } catch (e) { cleanupFailure ??= e; }
  }
  assert.equal(cleanupFailure, undefined);
});
