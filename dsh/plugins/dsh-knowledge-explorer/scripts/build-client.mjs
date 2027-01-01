/**
 * Build client.js (browser loader bundle) from src/client/entry.tsx.
 * Zero runtime dependencies in the browser beyond the baseline module table
 * (react, react/jsx-runtime, react-dom). Markdown parsing libraries are bundled
 * statically from local pnpm stores so the shipped package needs no npm install.
 */
import fs from 'node:fs'
import path from 'node:path'
import { createRequire } from 'node:module'
import { fileURLToPath } from 'node:url'

const here = path.dirname(path.dirname(fileURLToPath(import.meta.url)))
const require = createRequire(import.meta.url)
const PACKAGE_NAME = '@local/dsh-knowledge-explorer'

function loadEsbuild() {
  const installRoot = process.env.DSH_INSTALL_DIR
    || '/home/kirakira/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh'
  const candidates = [
    path.join(installRoot, 'node_modules', 'esbuild'),
    path.join(installRoot, 'node_modules', '@deepseek-ai', 'dsh', 'node_modules', 'esbuild'),
    'esbuild',
  ]
  for (const c of candidates) {
    try { return require(c) } catch { /* next */ }
  }
  throw new Error('esbuild not found; set DSH_INSTALL_DIR to the running DSH installation directory')
}

/** Find a package directory inside local pnpm virtual stores. */
function findPnpmPackage(name, extraDirs = []) {
  const roots = [
    process.env.KB_EXPLORER_PNPM_DIR,
    '/home/kirakira/code/dsh-shell-kit/node_modules/.pnpm',
    '/home/kirakira/code/infinitary-apps/node_modules/.pnpm',
    ...extraDirs,
  ].filter(Boolean)
  for (const root of roots) {
    let entries = []
    try { entries = fs.readdirSync(root) } catch { continue }
    const prefix = `${name}@`
    const matches = entries.filter(e => e.startsWith(prefix)).sort()
    for (const entry of matches.reverse()) {
      const candidate = path.join(root, entry, 'node_modules', name)
      if (fs.existsSync(path.join(candidate, 'package.json'))) return candidate
    }
  }
  try { return path.dirname(require.resolve(`${name}/package.json`)) } catch { /* next */ }
  try { return path.dirname(require.resolve(name)) } catch { return null }
}

const esbuild = loadEsbuild()
const markdownDeps = ['mdast-util-from-markdown', 'mdast-util-gfm', 'micromark-extension-gfm', 'mdast-util-to-string']
const alias = {}
const missing = []
for (const dep of markdownDeps) {
  const dir = findPnpmPackage(dep)
  if (dir) alias[dep] = dir
  else missing.push(dep)
}
if (missing.length) {
  throw new Error(`Missing markdown build dependencies in local pnpm stores: ${missing.join(', ')}. Set KB_EXPLORER_PNPM_DIR.`)
}

const res = await esbuild.build({
  entryPoints: [path.join(here, 'src', 'client', 'entry.tsx')],
  bundle: true,
  write: false,
  format: 'cjs',
  platform: 'browser',
  target: ['es2022'],
  jsx: 'automatic',
  external: ['react', 'react/jsx-runtime', 'react-dom', 'react-dom/client'],
  define: { 'process.env.NODE_ENV': '"production"' },
  minify: false,
  logLevel: 'warning',
  alias,
})

const body = res.outputFiles[0].text
const bareRequires = new Set()
for (const m of body.matchAll(/\brequire\(\s*["']([^"']+)["']\s*\)/g)) bareRequires.add(m[1])
const allowed = new Set(['react', 'react/jsx-runtime', 'react-dom', 'react-dom/client'])
const bad = [...bareRequires].filter(id => !allowed.has(id))
if (bad.length) {
  throw new Error(`Bundle would call require() for non-baseline modules: ${bad.join(', ')}`)
}

const out = `window.__ModuleLoader__.load({
  id: ${JSON.stringify(PACKAGE_NAME)},
  factory(require) {
    var module = { exports: {} };
    var exports = module.exports;
${body}
    return module.exports;
  },
});
`
const dest = path.join(here, 'client.js')
fs.writeFileSync(dest, out, 'utf8')
console.log(`Built ${dest} (${out.length} bytes); externals: ${[...bareRequires].join(', ') || '(none)'}`)
