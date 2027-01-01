window.__ModuleLoader__.load({
  id: "@local/dsh-knowledge-explorer",
  factory(require) {
    var module = { exports: {} };
    var exports = module.exports;
var __create = Object.create;
var __defProp = Object.defineProperty;
var __getOwnPropDesc = Object.getOwnPropertyDescriptor;
var __getOwnPropNames = Object.getOwnPropertyNames;
var __getProtoOf = Object.getPrototypeOf;
var __hasOwnProp = Object.prototype.hasOwnProperty;
var __export = (target, all2) => {
  for (var name2 in all2)
    __defProp(target, name2, { get: all2[name2], enumerable: true });
};
var __copyProps = (to, from, except, desc) => {
  if (from && typeof from === "object" || typeof from === "function") {
    for (let key of __getOwnPropNames(from))
      if (!__hasOwnProp.call(to, key) && key !== except)
        __defProp(to, key, { get: () => from[key], enumerable: !(desc = __getOwnPropDesc(from, key)) || desc.enumerable });
  }
  return to;
};
var __toESM = (mod, isNodeMode, target) => (target = mod != null ? __create(__getProtoOf(mod)) : {}, __copyProps(
  // If the importer is in node compatibility mode or this is not an ESM
  // file that has been converted to a CommonJS file using a Babel-
  // compatible transform (i.e. "__esModule" has not been set), then set
  // "default" to the CommonJS "module.exports" for node compatibility.
  isNodeMode || !mod || !mod.__esModule ? __defProp(target, "default", { value: mod, enumerable: true }) : target,
  mod
));
var __toCommonJS = (mod) => __copyProps(__defProp({}, "__esModule", { value: true }), mod);

// src/client/entry.tsx
var entry_exports = {};
__export(entry_exports, {
  KnowledgeIcon: () => KnowledgeIcon,
  NS: () => NS,
  PANEL_ID: () => PANEL_ID,
  apply: () => apply,
  inject: () => inject,
  name: () => name
});
module.exports = __toCommonJS(entry_exports);

// src/client/KnowledgePanel.tsx
var import_react9 = require("react");

// src/client/api.ts
var ApiError = class extends Error {
  code;
  status;
  constructor(code2, message, status) {
    super(message);
    this.name = "ApiError";
    this.code = code2;
    if (status !== void 0) this.status = status;
  }
};
function isAbortError(err) {
  return Boolean(err && typeof err === "object" && err.name === "AbortError");
}
function errorMessage(err, fallback) {
  if (err && typeof err === "object" && typeof err.message === "string") {
    return err.message;
  }
  return fallback;
}
async function apiCall(op, body, signal) {
  let res;
  try {
    res = await fetch("api/knowledge-explorer/" + op, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(body ?? {}),
      signal,
      credentials: "same-origin"
    });
  } catch (err) {
    if (isAbortError(err)) throw err;
    throw new ApiError("network_error", errorMessage(err, "Network request failed"));
  }
  const rawText = await res.text();
  let parsed = null;
  try {
    parsed = rawText ? JSON.parse(rawText) : null;
  } catch {
    parsed = null;
  }
  if (!res.ok || !parsed || typeof parsed !== "object" || parsed.ok !== true) {
    const code2 = parsed?.error?.code || "http_" + res.status;
    const message = parsed?.error?.message || "Request failed (HTTP " + res.status + ")";
    const status = typeof parsed?.error?.status === "number" ? parsed.error.status : res.status;
    throw new ApiError(String(code2), String(message), status);
  }
  return parsed.value;
}
var api = {
  overview: (signal) => apiCall("overview", {}, signal),
  search: (body, signal) => apiCall("search", body, signal),
  pagesDir: (kbName, path2, offset = 0, limit = 300, signal) => apiCall("pages", { kbName, path: path2, limit, offset, mode: "dir" }, signal),
  pagesFlat: (kbName, limit = 2e3, signal) => apiCall("pages", { kbName, mode: "flat", limit }, signal),
  read: (body, signal) => apiCall("read", body, signal),
  orient: (kbName, signal) => apiCall("orient", { kbName }, signal),
  unresolved: (kbName, limit = 300, signal) => apiCall("unresolved", { kbName, limit }, signal),
  status: (signal) => apiCall("status", {}, signal),
  sync: (kbName, force = false, signal) => apiCall("sync", { kbName, force }, signal),
  wake: (body, signal) => apiCall("wake", body, signal),
  kbCatalog: (signal) => apiCall("kbCatalog", {}, signal)
};

// src/client/styles.ts
var CSS_TEXT = `
.kbx-root, .kbx-root *, .kbx-root *::before, .kbx-root *::after { box-sizing: border-box; }
.kbx-root {
  height: 100%;
  width: 100%;
  min-height: 0;
  display: flex;
  flex-direction: column;
  background: var(--dsw-alias-bg-base);
  color: var(--dsw-alias-label-primary);
  overflow: hidden;
  font-family: inherit;
  font-size: var(--dsh-content-font-size, 14px);
  line-height: 1.5;
  position: relative;
  text-align: left;
}
.kbx-root button, .kbx-root input, .kbx-root select, .kbx-root textarea {
  font-family: inherit;
}
.kbx-root :focus-visible {
  outline: 2px solid var(--dsw-focus-ring-color, var(--dsw-alias-state-business-primary));
  outline-offset: 1px;
}
.kbx-root ::selection {
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 22%, transparent);
}
.kbx-sr-only {
  position: absolute;
  width: 1px;
  height: 1px;
  padding: 0;
  margin: -1px;
  overflow: hidden;
  clip: rect(0, 0, 0, 0);
  white-space: nowrap;
  border: 0;
}
.kbx-scroll {
  overflow: auto;
  min-height: 0;
  overscroll-behavior: contain;
}
.kbx-muted { color: var(--dsw-alias-label-secondary); }
.kbx-small { font-size: 12px; }
.kbx-tiny { font-size: 11px; }
.kbx-mono {
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: var(--dsh-code-font-size, 12px);
}
.kbx-ellipsis {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.kbx-clamp-2 {
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow: hidden;
}
.kbx-row {
  display: flex;
  align-items: center;
  gap: 6px;
  min-width: 0;
}
.kbx-wrap { flex-wrap: wrap; }
.kbx-spacer { flex: 1 1 auto; min-width: 4px; }

/* Header */
.kbx-header {
  height: 52px;
  min-height: 52px;
  flex-shrink: 0;
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 0 12px;
  border-bottom: 1px solid var(--dsw-alias-border-l1);
  background: var(--dsw-alias-bg-base);
}
.kbx-brand {
  display: inline-flex;
  align-items: center;
  gap: 7px;
  background: transparent;
  border: 0;
  padding: 4px 6px;
  border-radius: 6px;
  color: var(--dsw-alias-label-primary);
  font-size: 15px;
  font-weight: 650;
  cursor: pointer;
  min-height: 32px;
  white-space: nowrap;
}
.kbx-brand:hover { background: color-mix(in srgb, var(--dsw-alias-brand-primary) 8%, transparent); }
.kbx-brand-icon { color: var(--dsw-alias-brand-primary); display: inline-flex; align-items: center; }
.kbx-status-pill {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  min-height: 28px;
  padding: 2px 9px;
  border-radius: 999px;
  border: 1px solid var(--dsw-alias-border-l1);
  background: var(--dsw-alias-bg-base);
  color: var(--dsw-alias-label-secondary);
  font-size: 12px;
  cursor: pointer;
  white-space: nowrap;
}
.kbx-status-pill:hover { background: var(--dsw-alias-bg-layer-2); color: var(--dsw-alias-label-primary); }
.kbx-dot {
  display: inline-block;
  width: 8px;
  height: 8px;
  border-radius: 50%;
  flex-shrink: 0;
}
.kbx-dot-success { background: var(--dsw-alias-state-success-primary); }
.kbx-dot-warn { background: var(--dsw-alias-state-warn-primary); }
.kbx-dot-error { background: var(--dsw-alias-state-error-primary); }
.kbx-dot-idle { background: var(--dsw-alias-state-idle-primary); }

.kbx-search-form {
  flex: 1 1 auto;
  max-width: 680px;
  min-width: 140px;
  display: flex;
  align-items: center;
  gap: 6px;
}
.kbx-search-input-wrap {
  flex: 1 1 auto;
  min-width: 90px;
  display: flex;
  align-items: center;
  gap: 6px;
  height: 32px;
  padding: 0 8px;
  border: 1px solid var(--dsw-alias-border-l2);
  border-radius: 6px;
  background: var(--dsw-alias-bg-base);
  color: var(--dsw-alias-label-secondary);
}
.kbx-search-input-wrap:focus-within {
  border-color: var(--dsw-alias-brand-primary);
}
.kbx-search-input {
  flex: 1 1 auto;
  min-width: 40px;
  border: 0;
  outline: none;
  background: transparent;
  color: var(--dsw-alias-label-primary);
  font-size: 13px;
  height: 100%;
  padding: 0;
}
.kbx-search-input::placeholder { color: var(--dsw-alias-label-secondary); }
.kbx-search-input::-webkit-search-cancel-button { display: none; }
.kbx-input {
  height: 32px;
  min-width: 0;
  padding: 0 9px;
  border: 1px solid var(--dsw-alias-border-l2);
  border-radius: 6px;
  background: var(--dsw-alias-bg-base);
  color: var(--dsw-alias-label-primary);
  font-size: 13px;
}
.kbx-input::placeholder { color: var(--dsw-alias-label-secondary); }
.kbx-select {
  height: 32px;
  min-width: 0;
  max-width: 210px;
  padding: 0 6px;
  border: 1px solid var(--dsw-alias-border-l2);
  border-radius: 6px;
  background: var(--dsw-alias-bg-base);
  color: var(--dsw-alias-label-primary);
  font-size: 12px;
  cursor: pointer;
}
.kbx-textarea {
  width: 100%;
  min-height: 84px;
  resize: vertical;
  padding: 8px 10px;
  border: 1px solid var(--dsw-alias-border-l2);
  border-radius: 6px;
  background: var(--dsw-alias-bg-base);
  color: var(--dsw-alias-label-primary);
  font-size: var(--dsh-content-font-size, 14px);
  line-height: 1.5;
}
.kbx-header-actions {
  display: flex;
  align-items: center;
  gap: 6px;
  margin-left: auto;
  flex-shrink: 0;
}

/* Buttons */
.kbx-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 6px;
  border: 1px solid var(--dsw-alias-border-l2);
  border-radius: 6px;
  background: var(--dsw-alias-bg-layer-1);
  color: var(--dsw-alias-label-primary);
  font-weight: 500;
  cursor: pointer;
  white-space: nowrap;
  user-select: none;
  transition: background-color 120ms ease, border-color 120ms ease;
}
.kbx-btn-md { min-height: 30px; padding: 0 11px; font-size: 13px; }
.kbx-btn-sm { min-height: 26px; padding: 0 8px; font-size: 12px; }
.kbx-btn:hover:not(:disabled) { background: color-mix(in srgb, var(--dsw-alias-brand-primary) 8%, var(--dsw-alias-bg-base)); border-color: color-mix(in srgb, var(--dsw-alias-brand-primary) 30%, transparent); }
.kbx-btn:disabled { opacity: 0.55; cursor: not-allowed; }
.kbx-btn-primary {
  background: var(--dsw-alias-brand-primary);
  border-color: var(--dsw-alias-brand-primary);
  color: var(--dsw-alias-bg-base);
}
.kbx-btn-primary:hover:not(:disabled) {
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 86%, var(--dsw-alias-bg-base));
  border-color: var(--dsw-alias-brand-primary);
  color: var(--dsw-alias-bg-base);
}
.kbx-btn-ghost {
  background: transparent;
  border-color: transparent;
  color: var(--dsw-alias-label-secondary);
}
.kbx-btn-ghost:hover:not(:disabled) {
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 9%, transparent);
  color: var(--dsw-alias-label-primary);
  border-color: transparent;
}
.kbx-btn-danger {
  background: color-mix(in srgb, var(--dsw-alias-state-error-primary) 10%, transparent);
  border-color: color-mix(in srgb, var(--dsw-alias-state-error-primary) 32%, transparent);
  color: var(--dsw-alias-state-error-primary);
}
.kbx-btn-danger:hover:not(:disabled) {
  background: color-mix(in srgb, var(--dsw-alias-state-error-primary) 16%, transparent);
}
.kbx-btn[aria-pressed="true"]:not(.kbx-btn-primary) {
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 13%, transparent);
  border-color: color-mix(in srgb, var(--dsw-alias-brand-primary) 36%, transparent);
  color: var(--dsw-alias-label-primary);
}
.kbx-btn-ghost[aria-pressed="true"] { border-color: transparent; }
.kbx-icon-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 30px;
  min-width: 30px;
  height: 30px;
  padding: 0;
  border-radius: 6px;
  border: 1px solid transparent;
  background: transparent;
  color: var(--dsw-alias-label-secondary);
  cursor: pointer;
  flex-shrink: 0;
}
.kbx-icon-btn:hover:not(:disabled) {
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 9%, transparent);
  color: var(--dsw-alias-label-primary);
}
.kbx-icon-btn:disabled { opacity: 0.45; cursor: not-allowed; }
.kbx-icon-btn[aria-pressed="true"] {
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 12%, transparent);
  color: var(--dsw-alias-label-primary);
  border-color: color-mix(in srgb, var(--dsw-alias-brand-primary) 26%, transparent);
}

/* Spinner */
.kbx-spinner {
  display: inline-block;
  width: 14px;
  height: 14px;
  border-radius: 50%;
  border: 2px solid color-mix(in srgb, currentColor 25%, transparent);
  border-top-color: currentColor;
  animation: kbx-spin 0.75s linear infinite;
  flex-shrink: 0;
}
@keyframes kbx-spin { to { transform: rotate(360deg); } }
@media (prefers-reduced-motion: reduce) {
  .kbx-spinner { animation: none; }
}

/* Badges & chips */
.kbx-badge {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  padding: 1px 7px;
  border-radius: 999px;
  font-size: 11px;
  line-height: 1.5;
  font-weight: 500;
  white-space: nowrap;
  border: 1px solid transparent;
}
.kbx-badge-neutral {
  background: var(--dsw-alias-bg-layer-2);
  color: var(--dsw-alias-label-secondary);
  border-color: var(--dsw-alias-border-l1);
}
.kbx-badge-brand {
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 12%, transparent);
  color: var(--dsw-alias-brand-primary);
  border-color: color-mix(in srgb, var(--dsw-alias-brand-primary) 24%, transparent);
}
.kbx-badge-warn {
  background: color-mix(in srgb, var(--dsw-alias-state-warn-primary) 16%, transparent);
  color: var(--dsw-alias-label-primary);
  border-color: color-mix(in srgb, var(--dsw-alias-state-warn-primary) 42%, transparent);
}
.kbx-badge-success {
  background: color-mix(in srgb, var(--dsw-alias-state-success-primary) 14%, transparent);
  color: var(--dsw-alias-label-primary);
  border-color: color-mix(in srgb, var(--dsw-alias-state-success-primary) 40%, transparent);
}
.kbx-badge-error {
  background: color-mix(in srgb, var(--dsw-alias-state-error-primary) 11%, transparent);
  color: var(--dsw-alias-state-error-primary);
  border-color: color-mix(in srgb, var(--dsw-alias-state-error-primary) 30%, transparent);
}
.kbx-badge-memory {
  background: color-mix(in srgb, var(--dsw-alias-state-warn-primary) 15%, transparent);
  color: var(--dsw-alias-label-primary);
  border-color: color-mix(in srgb, var(--dsw-alias-state-warn-primary) 38%, transparent);
}
.kbx-chip {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  min-height: 26px;
  padding: 2px 10px;
  border-radius: 999px;
  border: 1px solid var(--dsw-alias-border-l2);
  background: var(--dsw-alias-bg-base);
  color: var(--dsw-alias-label-primary);
  font-size: 12px;
  cursor: pointer;
  max-width: 100%;
}
.kbx-chip:hover { border-color: color-mix(in srgb, var(--dsw-alias-brand-primary) 40%, transparent); }
.kbx-chip[aria-pressed="true"] {
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 13%, transparent);
  border-color: color-mix(in srgb, var(--dsw-alias-brand-primary) 40%, transparent);
  color: var(--dsw-alias-label-primary);
  font-weight: 500;
}

/* Banners */
.kbx-banner {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 10px;
  padding: 9px 12px;
  border-radius: 8px;
  border: 1px solid var(--dsw-alias-border-l2);
  margin: 8px 0;
  font-size: 12px;
  line-height: 1.5;
  color: var(--dsw-alias-label-primary);
}
.kbx-banner-body { flex: 1 1 auto; min-width: 0; overflow-wrap: anywhere; }
.kbx-banner-error {
  background: color-mix(in srgb, var(--dsw-alias-state-error-primary) 9%, var(--dsw-alias-bg-base));
  border-color: color-mix(in srgb, var(--dsw-alias-state-error-primary) 34%, transparent);
}
.kbx-banner-warn {
  background: color-mix(in srgb, var(--dsw-alias-state-warn-primary) 13%, var(--dsw-alias-bg-base));
  border-color: color-mix(in srgb, var(--dsw-alias-state-warn-primary) 38%, transparent);
}
.kbx-banner-info {
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 6%, var(--dsw-alias-bg-base));
  border-color: var(--dsw-alias-border-l1);
}
.kbx-banner-warn-left {
  border-left: 3px solid var(--dsw-alias-state-warn-primary);
}

/* EmptyState */
.kbx-empty {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  text-align: center;
  padding: 28px 20px;
  gap: 8px;
  color: var(--dsw-alias-label-primary);
}
.kbx-empty-icon { color: var(--dsw-alias-label-secondary); display: flex; margin-bottom: 2px; }
.kbx-empty-title { font-size: 14px; font-weight: 600; }
.kbx-empty-hint { font-size: 12px; color: var(--dsw-alias-label-secondary); max-width: 460px; line-height: 1.55; }
.kbx-empty-actions { display: flex; flex-wrap: wrap; gap: 8px; justify-content: center; margin-top: 6px; }

/* Layout body & left navigation */
.kbx-body { flex: 1; min-height: 0; display: flex; width: 100%; }
.kbx-left {
  width: 280px;
  min-width: 230px;
  max-width: 360px;
  flex-shrink: 0;
  display: flex;
  flex-direction: column;
  min-height: 0;
  background: var(--dsw-specific-sidebar-fill);
  border-right: 1px solid var(--dsw-alias-border-l1);
  overflow: hidden;
}
.kbx-left-rail {
  width: 38px;
  flex-shrink: 0;
  display: flex;
  flex-direction: column;
  align-items: center;
  padding-top: 8px;
  background: var(--dsw-specific-sidebar-fill);
  border-right: 1px solid var(--dsw-alias-border-l1);
}
.kbx-left-top {
  padding: 8px 8px 6px;
  border-bottom: 1px solid var(--dsw-alias-border-l1);
  display: flex;
  flex-direction: column;
  gap: 6px;
  flex-shrink: 0;
}
.kbx-seg {
  display: flex;
  gap: 2px;
  padding: 2px;
  border-radius: 8px;
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 7%, transparent);
  border: 1px solid var(--dsw-alias-border-l1);
}
.kbx-seg-btn {
  flex: 1 1 0;
  min-width: 0;
  min-height: 28px;
  border: 0;
  background: transparent;
  color: var(--dsw-alias-label-secondary);
  border-radius: 6px;
  font-size: 12px;
  font-weight: 500;
  cursor: pointer;
  padding: 0 8px;
}
.kbx-seg-btn:hover { color: var(--dsw-alias-label-primary); }
.kbx-seg-btn[aria-pressed="true"] {
  background: var(--dsw-alias-bg-base);
  color: var(--dsw-alias-label-primary);
  box-shadow: 0 1px 3px color-mix(in srgb, var(--dsw-alias-label-primary) 12%, transparent);
}
.kbx-nav-list { flex: 1; min-height: 0; overflow: auto; overscroll-behavior: contain; padding: 6px; }
.kbx-subnav {
  display: flex;
  align-items: center;
  gap: 4px;
  padding: 6px 8px;
  border-bottom: 1px solid var(--dsw-alias-border-l1);
  flex-wrap: wrap;
  flex-shrink: 0;
}
.kbx-section-label {
  font-size: 11px;
  font-weight: 600;
  text-transform: uppercase;
  letter-spacing: 0.04em;
  color: var(--dsw-alias-label-secondary);
  padding: 10px 8px 4px;
}
.kbx-tree-row {
  width: 100%;
  display: flex;
  align-items: center;
  gap: 6px;
  min-height: 30px;
  padding: 4px 8px;
  border: 0;
  background: transparent;
  color: var(--dsw-alias-label-primary);
  font-size: 13px;
  text-align: left;
  cursor: pointer;
  border-radius: 5px;
  position: relative;
}
.kbx-tree-row:hover { background: color-mix(in srgb, var(--dsw-alias-brand-primary) 7%, transparent); }
.kbx-tree-row-active, .kbx-tree-row-active:hover {
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 12%, transparent);
  color: var(--dsw-alias-label-primary);
}
.kbx-tree-row-active::before {
  content: "";
  position: absolute;
  left: 0;
  top: 5px;
  bottom: 5px;
  width: 3px;
  border-radius: 2px;
  background: var(--dsw-alias-brand-primary);
}
.kbx-base-row-title { font-weight: 500; flex: 1 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.kbx-dir-label { flex: 1 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.kbx-file-label { flex: 1 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.kbx-chevron { display: inline-flex; width: 14px; flex-shrink: 0; color: var(--dsw-alias-label-secondary); align-items: center; justify-content: center; }
.kbx-row-icon { color: var(--dsw-alias-label-secondary); display: inline-flex; flex-shrink: 0; align-items: center; }
.kbx-nav-filter-row { padding: 6px 8px 2px; display: flex; flex-direction: column; gap: 6px; }
.kbx-concept-card {
  margin: 4px 4px 8px;
  padding: 10px;
  border-radius: 8px;
  border: 1px solid var(--dsw-alias-border-l2);
  background: var(--dsw-alias-bg-base);
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.kbx-path-chip {
  display: flex;
  width: 100%;
  text-align: left;
  align-items: center;
  gap: 6px;
  min-height: 28px;
  padding: 3px 6px;
  border: 0;
  border-radius: 5px;
  background: transparent;
  color: var(--dsw-alias-label-primary);
  cursor: pointer;
  font-size: 12px;
}
.kbx-path-chip:hover { background: color-mix(in srgb, var(--dsw-alias-brand-primary) 8%, transparent); }
.kbx-ep-row {
  display: flex;
  flex-direction: column;
  align-items: stretch;
  width: 100%;
  gap: 3px;
  padding: 8px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--dsw-alias-label-primary);
  text-align: left;
  cursor: pointer;
}
.kbx-ep-row:hover { background: color-mix(in srgb, var(--dsw-alias-brand-primary) 7%, transparent); }
.kbx-unres-card {
  display: flex;
  flex-direction: column;
  gap: 5px;
  padding: 8px;
  margin-bottom: 6px;
  border: 1px solid var(--dsw-alias-border-l1);
  border-radius: 6px;
  background: var(--dsw-alias-bg-base);
}
.kbx-wake-card { padding: 8px; }
.kbx-wake-row {
  display: flex;
  flex-direction: column;
  align-items: stretch;
  gap: 4px;
  width: 100%;
  padding: 8px;
  margin-bottom: 6px;
  border: 1px solid var(--dsw-alias-border-l1);
  border-radius: 6px;
  background: var(--dsw-alias-bg-base);
  color: var(--dsw-alias-label-primary);
  text-align: left;
  cursor: pointer;
}
.kbx-wake-row:hover { border-color: color-mix(in srgb, var(--dsw-alias-brand-primary) 35%, transparent); }
.kbx-cluster-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 6px;
  width: 100%;
  min-height: 28px;
  padding: 3px 8px;
  border-radius: 6px;
  border: 0;
  background: transparent;
  color: var(--dsw-alias-label-primary);
  font-size: 12px;
  cursor: pointer;
  text-align: left;
}
.kbx-cluster-row:hover { background: color-mix(in srgb, var(--dsw-alias-brand-primary) 7%, transparent); }
.kbx-cluster-row[aria-pressed="true"] {
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 13%, transparent);
  font-weight: 500;
}

/* Center pane */
.kbx-center {
  flex: 1 1 auto;
  min-width: 0;
  min-height: 0;
  display: flex;
  flex-direction: column;
  position: relative;
  overflow: hidden;
  background: var(--dsw-alias-bg-base);
}
.kbx-pane-scroll { flex: 1 1 auto; min-height: 0; overflow: auto; overscroll-behavior: contain; }
.kbx-page-pad { padding: 20px 26px 32px; }
.kbx-page-inner { max-width: 920px; margin: 0 auto; }

/* Home */
.kbx-home-title { font-size: 22px; font-weight: 650; margin: 0 0 6px; line-height: 1.3; }
.kbx-home-sub { color: var(--dsw-alias-label-secondary); margin: 0 0 18px; font-size: 13px; max-width: 680px; }
.kbx-home-grid {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(250px, 1fr));
  gap: 14px;
  margin-bottom: 20px;
}
.kbx-card {
  background: var(--dsw-alias-bg-layer-1);
  border: 1px solid var(--dsw-alias-border-l1);
  border-radius: 10px;
  padding: 14px;
  display: flex;
  flex-direction: column;
  gap: 10px;
  min-width: 0;
}
.kbx-card-title { font-size: 14px; font-weight: 600; color: var(--dsw-alias-label-primary); overflow-wrap: anywhere; }
.kbx-card-actions { display: flex; flex-wrap: wrap; gap: 6px; margin-top: auto; padding-top: 2px; }
.kbx-guide-list { display: flex; flex-direction: column; gap: 10px; }
.kbx-guide-row { display: flex; align-items: center; gap: 10px; font-size: 12px; color: var(--dsw-alias-label-primary); flex-wrap: wrap; }
.kbx-kbd {
  display: inline-block;
  min-width: 22px;
  text-align: center;
  padding: 2px 6px;
  border: 1px solid var(--dsw-alias-border-l2);
  border-bottom-width: 2px;
  border-radius: 5px;
  background: var(--dsw-alias-bg-layer-1);
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11px;
  color: var(--dsw-alias-label-primary);
}

/* Search results */
.kbx-search-topbar {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 10px 16px;
  border-bottom: 1px solid var(--dsw-alias-border-l1);
  flex-shrink: 0;
  flex-wrap: wrap;
  background: var(--dsw-alias-bg-base);
}
.kbx-search-heading { font-size: 14px; font-weight: 600; margin: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; }
.kbx-results-scroll { flex: 1; min-height: 0; overflow: auto; overscroll-behavior: contain; padding: 14px 18px 28px; }
.kbx-results-inner { max-width: 920px; margin: 0 auto; }
.kbx-group { margin-bottom: 20px; }
.kbx-group-head { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; margin-bottom: 8px; }
.kbx-group-title { font-size: 13px; font-weight: 600; }
.kbx-hit {
  display: flex;
  flex-direction: column;
  gap: 7px;
  padding: 12px 14px;
  border: 1px solid var(--dsw-alias-border-l1);
  border-radius: 8px;
  background: var(--dsw-alias-bg-layer-1);
  margin-bottom: 10px;
}
.kbx-hit:hover { border-color: var(--dsw-alias-border-l2); }
.kbx-hit-top { display: flex; align-items: flex-start; justify-content: space-between; gap: 10px; flex-wrap: wrap; }
.kbx-hit-title-wrap { display: flex; align-items: center; gap: 6px; flex-wrap: wrap; flex: 1 1 auto; min-width: 0; }
.kbx-link-btn {
  background: transparent;
  border: 0;
  padding: 0;
  color: var(--dsw-alias-label-primary);
  font-size: 14px;
  font-weight: 600;
  text-align: left;
  cursor: pointer;
  line-height: 1.4;
  overflow-wrap: anywhere;
}
.kbx-link-btn:hover { text-decoration: underline; text-underline-offset: 2px; }
.kbx-match-line {
  border-left: 2px solid var(--dsw-alias-border-l2);
  padding: 2px 0 2px 10px;
  margin: 2px 0;
  color: var(--dsw-alias-label-secondary);
  font-size: 12px;
  line-height: 1.5;
  overflow-wrap: anywhere;
}
.kbx-hit-foot { display: flex; align-items: center; justify-content: space-between; gap: 8px; flex-wrap: wrap; margin-top: 2px; }

mark, .kbx-mark {
  background: color-mix(in srgb, var(--dsw-alias-state-warn-primary) 30%, transparent);
  color: inherit;
  border-radius: 2px;
  padding: 0 1px;
}

/* Reader */
.kbx-reader {
  flex: 1 1 auto;
  min-width: 0;
  min-height: 0;
  display: flex;
  flex-direction: column;
  position: relative;
  overflow: hidden;
  background: var(--dsw-alias-bg-base);
}
.kbx-reader-toolbar {
  display: flex;
  align-items: center;
  gap: 5px;
  flex-wrap: wrap;
  padding: 7px 12px;
  border-bottom: 1px solid var(--dsw-alias-border-l1);
  background: var(--dsw-alias-bg-base);
  flex-shrink: 0;
}
.kbx-breadcrumb {
  font-size: 12px;
  color: var(--dsw-alias-label-secondary);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  min-width: 60px;
  max-width: 280px;
  padding: 0 4px;
}
.kbx-loading-bar {
  height: 2px;
  flex-shrink: 0;
  position: relative;
  overflow: hidden;
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 12%, transparent);
}
.kbx-loading-bar::after {
  content: "";
  position: absolute;
  top: 0;
  bottom: 0;
  left: 0;
  width: 35%;
  background: var(--dsw-alias-brand-primary);
  animation: kbx-slide 1.05s ease-in-out infinite;
}
@keyframes kbx-slide {
  0% { transform: translateX(-110%); }
  100% { transform: translateX(320%); }
}
@media (prefers-reduced-motion: reduce) {
  .kbx-loading-bar::after { animation: none; width: 100%; }
}
.kbx-reader-scroll {
  flex: 1 1 auto;
  min-height: 0;
  overflow: auto;
  overscroll-behavior: contain;
  padding: 18px 28px 32px;
}
.kbx-reader-col { max-width: 860px; margin: 0 auto; }
.kbx-doc-head { margin-bottom: 12px; }
.kbx-doc-title { font-size: 21px; font-weight: 650; line-height: 1.3; margin: 0 0 9px; overflow-wrap: anywhere; }
.kbx-doc-chips { display: flex; align-items: center; gap: 6px; flex-wrap: wrap; }
.kbx-section-strip {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  flex-wrap: wrap;
  padding: 7px 10px;
  border-radius: 6px;
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 6%, transparent);
  border: 1px solid var(--dsw-alias-border-l1);
  margin: 10px 0;
  font-size: 12px;
}
.kbx-highlight-strip {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding: 5px 10px;
  margin: 0 0 12px;
  border-radius: 6px;
  background: color-mix(in srgb, var(--dsw-alias-state-warn-primary) 12%, transparent);
  border: 1px solid color-mix(in srgb, var(--dsw-alias-state-warn-primary) 30%, transparent);
  font-size: 12px;
}
.kbx-kv { width: 100%; border-collapse: collapse; font-size: 12px; margin-top: 6px; }
.kbx-kv td { padding: 5px 6px; border-bottom: 1px solid var(--dsw-alias-border-l1); vertical-align: top; overflow-wrap: anywhere; }
.kbx-kv td:first-child { width: 130px; color: var(--dsw-alias-label-secondary); font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; font-size: 11px; }
.kbx-details {
  border: 1px solid var(--dsw-alias-border-l1);
  border-radius: 8px;
  padding: 6px 10px;
  margin: 10px 0;
  background: var(--dsw-alias-bg-layer-1);
}
.kbx-details summary { cursor: pointer; min-height: 24px; color: var(--dsw-alias-label-secondary); font-size: 12px; font-weight: 500; }
.kbx-raw {
  margin: 0;
  padding: 14px;
  border-radius: 8px;
  border: 1px solid var(--dsw-alias-border-l1);
  background: var(--dsw-alias-bg-layer-2);
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: var(--dsh-code-font-size, 12px);
  line-height: 1.55;
  white-space: pre-wrap;
  overflow-wrap: anywhere;
  color: var(--dsw-alias-label-primary);
}
.kbx-turn-row {
  display: flex;
  align-items: center;
  gap: 10px;
  width: 100%;
  min-height: 36px;
  padding: 8px 10px;
  border: 1px solid var(--dsw-alias-border-l1);
  border-radius: 8px;
  background: var(--dsw-alias-bg-layer-1);
  color: var(--dsw-alias-label-primary);
  cursor: pointer;
  text-align: left;
  margin-bottom: 8px;
}
.kbx-turn-row:hover { border-color: color-mix(in srgb, var(--dsw-alias-brand-primary) 35%, transparent); }
.kbx-flash-anchor {
  animation: kbx-flash 1.6s ease-out 1;
}
@keyframes kbx-flash {
  0% { background: color-mix(in srgb, var(--dsw-alias-state-warn-primary) 36%, transparent); }
  100% { background: transparent; }
}
.kbx-selection-bar {
  position: absolute;
  bottom: 16px;
  left: 50%;
  transform: translateX(-50%);
  z-index: 15;
  display: flex;
  align-items: center;
  gap: 6px;
  padding: 6px 8px;
  border-radius: 10px;
  background: var(--dsw-alias-bg-overlay);
  color: var(--dsw-alias-label-primary);
  border: 1px solid var(--dsw-alias-border-l2);
  box-shadow: 0 6px 24px color-mix(in srgb, var(--dsw-alias-label-primary) 18%, transparent);
  white-space: nowrap;
}

/* Markdown */
.kbx-md { color: var(--dsw-alias-label-primary); line-height: 1.65; overflow-wrap: break-word; }
.kbx-md > :first-child { margin-top: 0; }
.kbx-md h1, .kbx-md h2, .kbx-md h3, .kbx-md h4, .kbx-md h5, .kbx-md h6 {
  color: var(--dsw-alias-label-primary);
  font-weight: 650;
  line-height: 1.35;
  margin: 1.35em 0 0.55em;
  scroll-margin-top: 12px;
  display: flex;
  align-items: baseline;
  gap: 8px;
  flex-wrap: wrap;
}
.kbx-md h1 { font-size: 1.55em; padding-bottom: 0.25em; border-bottom: 1px solid var(--dsw-alias-border-l1); }
.kbx-md h2 { font-size: 1.3em; padding-bottom: 0.2em; border-bottom: 1px solid var(--dsw-alias-border-l1); }
.kbx-md h3 { font-size: 1.13em; }
.kbx-md h4 { font-size: 1em; }
.kbx-md h5, .kbx-md h6 { font-size: 0.93em; color: var(--dsw-alias-label-secondary); }
.kbx-heading-text { min-width: 0; }
.kbx-heading-anchor {
  opacity: 0;
  background: transparent;
  border: 0;
  color: var(--dsw-alias-label-secondary);
  cursor: pointer;
  font-size: 0.8em;
  font-weight: 500;
  padding: 0 4px;
  border-radius: 4px;
}
.kbx-md h1:hover .kbx-heading-anchor,
.kbx-md h2:hover .kbx-heading-anchor,
.kbx-md h3:hover .kbx-heading-anchor,
.kbx-md h4:hover .kbx-heading-anchor,
.kbx-md h5:hover .kbx-heading-anchor,
.kbx-md h6:hover .kbx-heading-anchor,
.kbx-heading-anchor:focus-visible { opacity: 1; }
.kbx-md p { margin: 9px 0; }
.kbx-md ul, .kbx-md ol { margin: 8px 0; padding-left: 24px; }
.kbx-li > p { margin: 0.25em 0; }
.kbx-task-li { list-style: none; margin-left: -18px; }
.kbx-task-cb { margin-right: 8px; vertical-align: middle; accent-color: var(--dsw-alias-brand-primary); }
.kbx-bq {
  margin: 12px 0;
  padding: 8px 14px;
  border-left: 3px solid var(--dsw-alias-brand-primary);
  background: color-mix(in srgb, var(--dsw-alias-brand-primary) 5%, transparent);
  border-radius: 0 6px 6px 0;
  color: var(--dsw-alias-label-primary);
}
.kbx-hr { border: 0; border-top: 1px solid var(--dsw-alias-border-l2); margin: 18px 0; }
.kbx-inline-code {
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 0.88em;
  background: var(--dsw-alias-bg-layer-2);
  border: 1px solid var(--dsw-alias-border-l1);
  border-radius: 4px;
  padding: 0.06em 0.32em;
  overflow-wrap: anywhere;
}
.kbx-codeblock {
  margin: 12px 0;
  border: 1px solid var(--dsw-alias-border-l1);
  border-radius: 8px;
  overflow: hidden;
  background: var(--dsw-alias-bg-layer-2);
}
.kbx-codehead {
  display: flex;
  justify-content: space-between;
  align-items: center;
  padding: 3px 6px 3px 12px;
  border-bottom: 1px solid var(--dsw-alias-border-l1);
  font-size: 11px;
  color: var(--dsw-alias-label-secondary);
  background: var(--dsw-alias-bg-layer-1);
}
.kbx-codeblock pre {
  margin: 0;
  padding: 12px;
  overflow-x: auto;
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: var(--dsh-code-font-size, 12px);
  line-height: 1.55;
  color: var(--dsw-alias-label-primary);
}
.kbx-codeblock code { font-family: inherit; font-size: inherit; }
.kbx-table-wrap {
  overflow-x: auto;
  margin: 12px 0;
  border: 1px solid var(--dsw-alias-border-l1);
  border-radius: 8px;
}
.kbx-table { border-collapse: collapse; width: 100%; font-size: 13px; }
.kbx-table th, .kbx-table td {
  padding: 6px 10px;
  border: 1px solid var(--dsw-alias-border-l1);
  text-align: left;
  vertical-align: top;
}
.kbx-table th { background: var(--dsw-alias-bg-layer-1); font-weight: 600; }
.kbx-md-link {
  color: var(--dsw-alias-link, var(--dsw-alias-brand-primary));
  text-decoration: underline;
  text-underline-offset: 2px;
  cursor: pointer;
}
.kbx-md-link:hover { color: var(--dsw-alias-link, var(--dsw-alias-brand-primary)); text-decoration-thickness: 2px; }
.kbx-link-plain {
  color: var(--dsw-alias-label-primary);
  text-decoration: underline dotted;
  text-underline-offset: 2px;
}
.kbx-wikilink {
  background: transparent;
  border: 0;
  padding: 0;
  margin: 0;
  font: inherit;
  color: var(--dsw-alias-link, var(--dsw-alias-brand-primary));
  text-decoration: underline;
  text-underline-offset: 3px;
  cursor: pointer;
}
.kbx-wikilink[data-exists="false"] {
  color: var(--dsw-alias-label-secondary);
  text-decoration-style: dotted;
}
.kbx-ext-icon { font-size: 0.8em; margin-left: 2px; display: inline-block; }
.kbx-img { max-width: 100%; height: auto; border-radius: 8px; border: 1px solid var(--dsw-alias-border-l1); }
.kbx-img-figure { margin: 12px 0; display: block; }
.kbx-img-placeholder {
  display: inline-block;
  padding: 4px 8px;
  border-radius: 6px;
  border: 1px dashed var(--dsw-alias-border-l2);
  color: var(--dsw-alias-label-secondary);
  font-size: 12px;
}

/* Inspector */
.kbx-inspector {
  width: 300px;
  flex-shrink: 0;
  border-left: 1px solid var(--dsw-alias-border-l1);
  background: var(--dsw-specific-sidebar-fill);
  display: flex;
  flex-direction: column;
  min-height: 0;
  overflow: hidden;
}
.kbx-inspector-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 4px 6px 0 10px;
  border-bottom: 1px solid var(--dsw-alias-border-l1);
  flex-shrink: 0;
}
.kbx-inspector-tabs { display: flex; align-items: stretch; flex: 1 1 auto; gap: 2px; min-width: 0; }
.kbx-tab {
  flex: 0 1 auto;
  min-height: 34px;
  padding: 0 8px;
  background: transparent;
  border: 0;
  border-bottom: 2px solid transparent;
  color: var(--dsw-alias-label-secondary);
  font-size: 12px;
  cursor: pointer;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.kbx-tab:hover { color: var(--dsw-alias-label-primary); }
.kbx-tab[aria-selected="true"] {
  border-bottom-color: var(--dsw-alias-brand-primary);
  color: var(--dsw-alias-label-primary);
  font-weight: 600;
}
.kbx-inspector-filters {
  display: flex;
  flex-wrap: wrap;
  gap: 4px;
  padding: 8px 10px;
  border-bottom: 1px solid var(--dsw-alias-border-l1);
  flex-shrink: 0;
}
.kbx-inspector-scroll { flex: 1 1 auto; min-height: 0; overflow: auto; overscroll-behavior: contain; padding: 8px; }
.kbx-outline-item {
  display: flex;
  align-items: flex-start;
  gap: 6px;
  width: 100%;
  min-height: 28px;
  padding: 4px 6px;
  border: 0;
  border-radius: 5px;
  background: transparent;
  color: var(--dsw-alias-label-primary);
  font-size: 12px;
  line-height: 1.4;
  text-align: left;
  cursor: pointer;
}
.kbx-outline-item:hover { background: color-mix(in srgb, var(--dsw-alias-brand-primary) 8%, transparent); }
.kbx-link-card {
  padding: 8px;
  margin-bottom: 6px;
  border: 1px solid var(--dsw-alias-border-l1);
  border-radius: 6px;
  background: var(--dsw-alias-bg-base);
  display: flex;
  flex-direction: column;
  gap: 5px;
}
.kbx-link-row {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 6px;
  width: 100%;
  padding: 0;
  border: 0;
  background: transparent;
  color: var(--dsw-alias-label-primary);
  font-size: 12px;
  font-weight: 500;
  text-align: left;
  cursor: pointer;
  overflow-wrap: anywhere;
}
.kbx-link-row:hover { text-decoration: underline; text-underline-offset: 2px; }
.kbx-external-a {
  color: var(--dsw-alias-label-primary);
  text-decoration: underline;
  text-underline-offset: 2px;
  font-size: 12px;
  font-weight: 500;
  overflow-wrap: anywhere;
}
.kbx-subheading {
  font-size: 11px;
  font-weight: 600;
  color: var(--dsw-alias-label-secondary);
  margin: 10px 2px 6px;
  text-transform: uppercase;
  letter-spacing: 0.03em;
}

/* Graph */
.kbx-graph-wrap { flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; position: relative; overflow: hidden; }
.kbx-graph-toolbar {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px 8px;
  padding: 8px 12px;
  border-bottom: 1px solid var(--dsw-alias-border-l1);
  flex-shrink: 0;
  background: var(--dsw-alias-bg-base);
}
.kbx-graph-chips {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 4px;
  padding: 0 12px 8px;
  border-bottom: 1px solid var(--dsw-alias-border-l1);
  flex-shrink: 0;
}
.kbx-graph-canvas-wrap {
  flex: 1 1 auto;
  min-height: 0;
  position: relative;
  background: var(--dsw-alias-bg-base);
  overflow: hidden;
}
.kbx-graph-svg {
  width: 100%;
  height: 100%;
  display: block;
  touch-action: none;
  cursor: grab;
  user-select: none;
}
.kbx-graph-svg.kbx-graph-panning { cursor: grabbing; }
.kbx-graph-node { cursor: pointer; }
.kbx-graph-detail {
  position: absolute;
  left: 12px;
  bottom: 12px;
  width: min(320px, calc(100% - 24px));
  max-height: 45%;
  overflow: auto;
  background: var(--dsw-alias-bg-overlay);
  color: var(--dsw-alias-label-primary);
  border: 1px solid var(--dsw-alias-border-l2);
  border-radius: 10px;
  padding: 10px 12px;
  box-shadow: 0 8px 24px color-mix(in srgb, var(--dsw-alias-label-primary) 16%, transparent);
  z-index: 5;
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.kbx-graph-legend {
  position: absolute;
  top: 10px;
  left: 12px;
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  max-width: calc(100% - 24px);
  padding: 5px 9px;
  border-radius: 8px;
  background: color-mix(in srgb, var(--dsw-alias-bg-base) 92%, transparent);
  border: 1px solid var(--dsw-alias-border-l1);
  font-size: 11px;
  color: var(--dsw-alias-label-secondary);
  pointer-events: none;
  z-index: 2;
}
.kbx-legend-item { display: inline-flex; align-items: center; gap: 5px; }
.kbx-legend-swatch { width: 9px; height: 9px; border-radius: 50%; display: inline-block; }
.kbx-nodes-drawer {
  flex-shrink: 0;
  max-height: 210px;
  display: flex;
  flex-direction: column;
  border-top: 1px solid var(--dsw-alias-border-l1);
  background: var(--dsw-specific-sidebar-fill);
}
.kbx-nodes-list { overflow: auto; min-height: 0; padding: 4px 8px 8px; overscroll-behavior: contain; }
.kbx-node-list-row {
  display: flex;
  align-items: center;
  gap: 8px;
  width: 100%;
  min-height: 28px;
  padding: 3px 8px;
  border: 0;
  border-radius: 5px;
  background: transparent;
  color: var(--dsw-alias-label-primary);
  font-size: 12px;
  text-align: left;
  cursor: pointer;
}
.kbx-node-list-row:hover { background: color-mix(in srgb, var(--dsw-alias-brand-primary) 8%, transparent); }

/* Modal, toast, key-value */
.kbx-modal-backdrop {
  position: fixed;
  inset: 0;
  z-index: 1000;
  background: color-mix(in srgb, var(--dsw-alias-label-primary) 24%, transparent);
  display: flex;
  align-items: center;
  justify-content: center;
  padding: 24px;
}
.kbx-modal {
  width: 100%;
  max-width: 560px;
  max-height: min(84vh, 760px);
  display: flex;
  flex-direction: column;
  background: var(--dsw-alias-bg-base);
  color: var(--dsw-alias-label-primary);
  border: 1px solid var(--dsw-alias-border-l2);
  border-radius: 12px;
  box-shadow: 0 18px 52px color-mix(in srgb, var(--dsw-alias-label-primary) 24%, transparent);
  overflow: hidden;
}
.kbx-modal-wide { max-width: 780px; }
.kbx-modal-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding: 14px 18px 10px;
  border-bottom: 1px solid var(--dsw-alias-border-l1);
  flex-shrink: 0;
}
.kbx-modal-title { margin: 0; font-size: 15px; font-weight: 650; }
.kbx-modal-body { padding: 14px 18px; overflow: auto; min-height: 0; display: flex; flex-direction: column; gap: 10px; }
.kbx-modal-foot {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  gap: 8px;
  flex-wrap: wrap;
  padding: 10px 18px 14px;
  border-top: 1px solid var(--dsw-alias-border-l1);
  flex-shrink: 0;
}
.kbx-field-label { font-size: 12px; font-weight: 600; color: var(--dsw-alias-label-primary); }
.kbx-code-block {
  max-height: 240px;
  overflow: auto;
  padding: 10px 12px;
  border-radius: 8px;
  border: 1px solid var(--dsw-alias-border-l1);
  background: var(--dsw-alias-bg-layer-2);
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: var(--dsh-code-font-size, 12px);
  line-height: 1.5;
  white-space: pre-wrap;
  overflow-wrap: anywhere;
  color: var(--dsw-alias-label-primary);
}
.kbx-toast-stack {
  position: absolute;
  top: 60px;
  right: 16px;
  z-index: 1100;
  display: flex;
  flex-direction: column;
  gap: 8px;
  max-width: min(390px, calc(100% - 32px));
  pointer-events: none;
}
.kbx-toast {
  pointer-events: auto;
  background: var(--dsw-alias-bg-overlay);
  color: var(--dsw-alias-label-primary);
  border: 1px solid var(--dsw-alias-border-l2);
  border-left: 3px solid var(--dsw-alias-brand-primary);
  padding: 9px 12px;
  border-radius: 8px;
  box-shadow: 0 8px 24px color-mix(in srgb, var(--dsw-alias-label-primary) 16%, transparent);
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 10px;
  font-size: 12px;
  line-height: 1.45;
}
.kbx-toast-text { min-width: 0; overflow-wrap: anywhere; white-space: pre-wrap; }

@media (max-width: 980px) {
  .kbx-header { flex-wrap: wrap; height: auto; min-height: 52px; padding: 6px 10px; row-gap: 6px; }
  .kbx-search-form { order: 3; flex-basis: 100%; max-width: none; }
  .kbx-header-actions { margin-left: auto; }
  .kbx-header-btn-text { display: none; }
  .kbx-reader-scroll { padding: 14px 16px 28px; }
  .kbx-breadcrumb { max-width: 150px; }
}
`;

// src/client/locales.ts
var NS = "knowledgeExplorer";
var en = {
  title: "Knowledge",
  navLabel: "Knowledge",
  commandLabel: "Open Knowledge",
  commandDesc: "Open the interactive Knowledge workbench",
  backToChat: "Back to chat",
  connected: "Connected",
  offline: "Offline",
  connecting: "Connecting\u2026",
  serviceStatusTitle: "Service status",
  status: "Status",
  jumpToRef: "Jump to ref",
  jumpModalTitle: "Jump to reference",
  jumpPlaceholder: "agentos://\u2026, <base>:path.md, thread:\u2026#turn-2, kb://id",
  jumpHint: "Paste a page URI, short handle, thread turn or kb:// id.",
  kindHandleHint: "Kind handles like plan:\u2026 are resolved by the agent tool; try a page path or search for the title.",
  go: "Go",
  searchForInput: 'Search for "{query}" instead',
  searchPlaceholder: "Search knowledge, memory, notes\u2026",
  search: "Search",
  clearSearch: "Clear search",
  scopeCurrentBase: "This base: {name}",
  scopeLibraries: "All libraries",
  scopeLibrariesMemory: "Libraries + session memory",
  scopeMemory: "Session memory only",
  scopeKb: "Shared host notes (kb)",
  scopeAllSources: "Everywhere (all sources)",
  collapseNav: "Collapse navigation",
  expandNav: "Expand navigation",
  sourceLibraries: "Libraries",
  sourceMemory: "Memory",
  sourceKb: "Host kb",
  retry: "Retry",
  cancel: "Cancel",
  close: "Close",
  loading: "Loading\u2026",
  noResults: "No results",
  pagesCount: "{count} pages",
  wordsCount: "{count} words",
  selectBaseHint: "Select a library to browse its files",
  noLibraryBases: "No project libraries found",
  libViewFiles: "Tree",
  libViewStart: "Start",
  libViewLinks: "Links",
  openGraph: "Graph",
  syncBase: "Sync base from source (git mirror)",
  syncing: "Syncing\u2026",
  syncDone: "Sync finished for {base}",
  syncDoneTitle: "Sync result for {base}",
  filterFilesPlaceholder: "Filter files\u2026",
  matchingFiles: "{count} matching files",
  matchingFilesTruncated: "Showing {shown} of {count} matching files",
  flatIndexTruncated: "File list is capped by host limit",
  noMatchingFiles: "No matching files",
  emptyDirectory: "Empty directory",
  loadMore: "Load more",
  expandDir: "Expand {name}",
  collapseDir: "Collapse {name}",
  openPageLabel: "Open {name}",
  entryPoints: "Entry points",
  topConcepts: "Top concepts",
  metricsInOut: "in: {inbound} \xB7 out: {outbound}",
  scoreLabel: "score {score}",
  pagesShort: "{count} pages",
  searchThisConcept: "Search this concept",
  openFullGraph: "Open full graph",
  openPageFromConcept: "Open page {path}",
  discoveryUnavailable: "Topic discovery is not ready for this base yet ({status}). Small or newly synced corpora can still be browsed via Files or searched directly. Snapshots are read-only here; admin reindex is managed by the host.",
  startEmpty: "No ranked entry points yet. Browse the file tree or search this base.",
  startEntryPointHint: "Ranked pages with the most inbound and outbound links.",
  unresolvedTitle: "Unresolved links",
  internalBroken: "Internal broken ({count})",
  allLinksCount: "All ({count})",
  externalUncheckedBadge: "external (unchecked)",
  lineLabel: "L{line}",
  noUnresolvedInternal: "No unresolved internal links",
  noUnresolvedInternalHint: "All internal page and anchor targets resolve in this snapshot.",
  noUnresolvedAll: "Nothing to show in this filter",
  unresolvedEmptyHint: "Try searching for the target title or opening the source page to inspect the link.",
  openSourcePage: "Open source page {path}",
  memoryBanner: "Session memory is provisional history, never authority. Confirm against the library.",
  allProjects: "All projects",
  projectLabel: "Project",
  engineLabel: "Engine",
  allEngines: "All engines",
  sessionWake: "Session-start wake",
  refresh: "Refresh",
  wakeSummary: "Showing {returned} of {total} turns \xB7 {base}",
  tierSummary: "Summary",
  tierTurn: "Turn",
  wakeEmpty: "No session-start turns matched",
  wakeEmptyHint: "Try another project or search session memory directly.",
  searchMemory: "Search memory",
  memoryBases: "Memory bases",
  searchInBase: "Search in {name}",
  typeQueryForBase: "Type query for {base}",
  memoryTokenNote: "Memory search/wake may require a memory token capability.",
  kbUnavailable: "Shared host knowledge library is unavailable",
  kbDocsCount: "{count} documents",
  kbIndexedAt: "Indexed {time}",
  kbFilterPlaceholder: "Filter by title, tag or id\u2026",
  sortTitle: "Title",
  sortRecent: "Recent",
  tagsLabel: "Tags",
  clearTagFilter: "Clear tag filter",
  clustersLabel: "Clusters",
  noteKind: "Note",
  sourceKind: "Source",
  showingXofY: "Showing {shown} of {total}",
  noKbDocs: "No notes match the current filters",
  welcomeTitle: "Knowledge workbench",
  welcomeSubtitle: "Browse project libraries, session memory, and shared notes directly \u2014 or hand pinned citations to an agent in a new session.",
  serviceOfflineBanner: "Knowledge service is offline. Direct browsing may be unavailable until it reconnects.",
  openBase: "Browse files",
  startEntryPointsAction: "Entry points",
  memoryCardTitle: "Session memory",
  memoryCardDesc: "Provisional conversation turns from past sessions, grouped by project. Always verify against curated libraries.",
  tokenAvailable: "Token configured",
  tokenMayBeRequired: "Token may be required",
  memoryWake: "Memory wake",
  kbCardDesc: "Shared host library of curated notes and external sources (~/.agents/knowledge).",
  notesStat: "{count} notes",
  tagsStat: "{count} tags",
  clustersStat: "{count} clusters",
  browseNotes: "Browse notes",
  searchKb: "Search kb",
  quickGuide: "Quick guide",
  tipFocusSearch: "Focus global search from anywhere in this page",
  tipHistory: "Navigate reader history back and forward",
  tipSlashCommand: "Type /kb in any chat composer to open Knowledge",
  tipAskAgent: "Hands a pinned contentRef citation to a new session draft",
  noLibraryBasesHome: "No project libraries are currently registered with the service.",
  resultsFor: "Results for \u201C{query}\u201D",
  backToReader: "Back to reader",
  closeResults: "Close search results",
  groupLibrary: "Library",
  groupMemory: "Memory \xB7 provisional",
  groupKb: "Host notes",
  hitsCount: "{count} hits",
  searchEmptyTitle: "No matching results",
  searchEmptyHint: "Search ranks exact corpus tokens, not full prose questions. Try 2\u20133 specific identifiers, function names, or headings (for example pg_textsearch or locale.register), or rephrase with different domain terms.",
  partialFailuresNote: "{count} base(s) were skipped due to capability or availability limits.",
  copyCitation: "Copy citation",
  askAgent: "Ask agent",
  memoryBadge: "Memory",
  matchingLines: "Matching lines",
  graphTitle: "Knowledge graph",
  graphPageLinks: "Page links",
  graphConceptMap: "Concept map",
  allTypes: "All types",
  showOutOfScope: "Include external & out-of-scope targets",
  zoomIn: "Zoom in",
  zoomOut: "Zoom out",
  zoomReset: "Reset view",
  rerunLayout: "Re-run layout",
  graphInternalStats: "{shown} links \xB7 {nodes} nodes",
  graphExternalHidden: "{count} external links hidden",
  graphOutOfScopeHidden: "{count} out-of-scope targets hidden",
  openExternalLink: "Open external link",
  graphConceptStats: "Showing {nodes} concepts \xB7 {edges} links",
  edgeTypesLabel: "Edge types",
  graphEmptyTitle: "No concept graph yet for this base",
  graphEmptyHint: "This snapshot has no extracted concept links yet. You can still browse the file tree or open ranked entry points.",
  browseFiles: "Browse files",
  back: "Back",
  forward: "Forward",
  nodesList: "Nodes list ({count})",
  graphHintLinks: "Drag background to pan \xB7 scroll to zoom \xB7 click node to open page",
  graphHintConcepts: "Drag background to pan \xB7 scroll to zoom \xB7 click concept to inspect pages",
  openFirstPage: "Open first page",
  graphLegendExternal: "out-of-scope",
  searchConcept: "Search concept",
  home: "Home",
  rendered: "Rendered",
  raw: "Raw",
  linksAndOutline: "Links & outline",
  copyRef: "Copy ref",
  copyCite: "Copy citation",
  refCopied: "Copied",
  citeTooltip: "Copy pinned contentRef (exact content snapshot for agent citations)",
  refTooltip: "Copy navigation ref (latest address of this page)",
  proposeEdit: "Propose edit",
  proposeEditTooltip: "Draft a Git PR edit proposal with an agent \u2014 library changes land via Git PR, not direct KB writes",
  kindLibrary: "Library",
  kindMemory: "Memory \xB7 provisional",
  truncatedBanner: "Content truncated at size limit ({bytes}). Use the Outline to jump within the page, or open a specific section with path#anchor.",
  sectionLabel: "Section #{anchor}",
  sectionPinHint: "contentRef pins this section",
  viewSection: "Section",
  viewFullPage: "Full page",
  provisionalMemoryBanner: "Provisional session history \u2014 verify against the library before relying on it.",
  previousTurn: "\u2190 Previous turn",
  nextTurn: "Next turn \u2192",
  allTurns: "All turns",
  frontMatter: "Front matter",
  sourcePathLabel: "Source file",
  turnLabel: "Turn {n}",
  openNewestTurn: "Open newest turn",
  threadTurnsTitle: "Thread turns",
  candidatesTitle: "Multiple records match \u201C{query}\u201D",
  candidatesHint: "Choose a record to open:",
  highlightingTerms: "Highlighting search terms",
  clearHighlight: "Clear highlight",
  askAboutSelection: "Ask about selection",
  copyQuote: "Copy quote",
  copied: "Copied",
  jumpToSection: "Jump to section",
  imageLabel: "Image",
  copyCode: "Copy code",
  plainText: "text",
  taskItemLabel: "Task item",
  openPageAction: "Open page",
  outline: "Outline",
  linksTab: "Links ({count})",
  backlinksTab: "Backlinks ({count})",
  filterAll: "All",
  filterInternal: "Internal",
  filterExternal: "External",
  filterUnresolved: "Unresolved",
  missingBadge: "Missing",
  externalBadge: "External",
  externalUncheckedNote: "External URLs are not checked for availability",
  emptyOutline: "No headings in the displayed content",
  emptyLinks: "No links match this filter",
  emptyBacklinks: "No backlinks to this page yet",
  wikiLinksSection: "Wikilinks",
  dbLinksSection: "Links",
  memoryMentions: "Memory mentions (provisional)",
  memoryMentionHint: "Best-effort mention from session memory; open via search if target moved.",
  inspectorTitle: "Document details",
  statusModalTitle: "Service & sync status",
  serviceUrlLabel: "Service URL",
  databaseStateLabel: "Database state",
  serviceErrorLabel: "Service error",
  tokensLabel: "Capability tokens",
  tokenLibrary: "Library token",
  tokenMemory: "Memory token",
  tokenPresent: "present",
  tokenMissing: "not configured",
  jobsTitle: "Background jobs",
  noJobs: "No recent background jobs",
  attemptsLabel: "attempt {attempts}/{max}",
  rawStatusDetails: "Raw service status JSON",
  projectsTitle: "Registered projects",
  askModalTitle: "Ask agent about this page",
  askSelectionTitle: "Ask about selection",
  askEditTitle: "Propose an edit with an agent",
  askItemTitle: "Ask agent about this result",
  askQuestionLabel: "What would you like the agent to do?",
  askQuestionPlaceholder: "Optional question \u2014 leave blank to summarize key points\u2026",
  askEditPlaceholder: "Optional edit instructions \u2014 leave blank for a general edit proposal\u2026",
  askContextLabel: "Pinned context citation",
  askDraftPreviewLabel: "Draft prompt preview",
  openSessionDraft: "Draft in new session",
  copyPrompt: "Copy prompt",
  draftOpenedToast: "Opened a new session draft with the pinned citation",
  promptCopiedToast: "Prompt copied to clipboard \u2014 paste it into any chat",
  draftFallbackToast: "Direct draft handoff unavailable; prompt copied to clipboard",
  askAgentHint: "Opens a new session with a prefilled draft citing the pinned contentRef \u2014 nothing is sent until you review and submit.",
  proposeEditHint: "Library edits are proposed through Git branches and pull requests, never written directly to the knowledge service.",
  searchInstead: "Search instead",
  readerLoadError: "Could not open this reference",
  restoreFailedWarning: "Your previously open page could not be restored; showing Home.",
  dismiss: "Dismiss",
  actionUnavailable: "This action is not available in the current layout",
  openingBase: "Opening first file of {base}\u2026",
  baseEmptyToast: "This base has no root files to open \u2014 try entry points or search",
  promptRoleLine: "Pinned knowledge context:",
  promptCitationLabel: "Citation (contentRef):",
  promptNavRefLabel: "Navigation ref:",
  promptSourceLabel: "Source page:",
  promptQuestionLead: "Question / request:",
  promptDefaultAsk: "Summarize the key points of this reference and explain how they connect. Cite the pinned contentRef in your answer.",
  promptEditIntro: "Help me propose a documentation edit via a Git branch and pull request. Do NOT write directly to the knowledge service \u2014 library changes land via Git PR.",
  promptEditLead: "Proposed change:",
  promptDefaultEdit: "Inspect the pinned reference above, identify what should improve or be corrected, and propose a concrete Git PR plan with file paths and a diff summary.",
  promptSelectionLead: "Selected excerpt:",
  searchScopeLabel: "Search scope",
  backToResults: "Back to results",
  backToGraph: "Back to graph",
  viewModeLabel: "Reader view mode",
  noPreviousTurn: "No earlier turn in this thread",
  noNextTurn: "This is the newest turn in this thread",
  hitsShownOfTotal: "{shown} of {total} hits",
  staleDocUnderError: "Your previously opened page is still shown below. Retry re-attempts the failed target.",
  syncShort: "Sync",
  refreshStatus: "Refresh status",
  copyResult: "Copy result",
  promptKbIntro: "Read this note from the host knowledge library (kb, ~/.agents/knowledge) and answer my question about it. IMPORTANT: it is in the host kb library, NOT agentkb \u2014 do NOT call knowledge_read_ref on kb:// addresses. Read it with the `kb show <id>` command (or your kb skill) or read the Markdown file path below.",
  promptKbRefLabel: "Host note ref:",
  promptKbShaLabel: "Content sha256:",
  promptKbFileLabel: "Markdown file path:",
  promptDefaultAskKb: "Summarize the key points of this host kb note and how it connects to linked notes. Cite its kb:// id in your answer.",
  askContextLabelKb: "Host note reference (kb:// id + sha256)",
  askAgentHintKb: "Opens a new session with a prefilled draft citing this kb:// id and sha256 (agent reads it with the kb CLI, not knowledge_read_ref) \u2014 nothing is sent until you review and submit.",
  kbSearchModeLabel: "Host kb search mode",
  kbModeBm25: "Relevance (BM25)",
  kbModeExact: "Exact match",
  promptProvisionalNote: "Note: this reference is session memory (provisional history). Verify against the curated library before relying on it."
};
var zh = {
  title: "\u77E5\u8BC6\u5E93",
  navLabel: "\u77E5\u8BC6\u5E93",
  commandLabel: "\u6253\u5F00\u77E5\u8BC6\u5E93",
  commandDesc: "\u6253\u5F00\u4EA4\u4E92\u5F0F\u77E5\u8BC6\u5DE5\u4F5C\u53F0",
  backToChat: "\u8FD4\u56DE\u5BF9\u8BDD",
  connected: "\u5DF2\u8FDE\u63A5",
  offline: "\u79BB\u7EBF",
  connecting: "\u8FDE\u63A5\u4E2D\u2026",
  serviceStatusTitle: "\u670D\u52A1\u72B6\u6001",
  status: "\u72B6\u6001",
  jumpToRef: "\u8DF3\u8F6C\u5F15\u7528",
  jumpModalTitle: "\u8DF3\u8F6C\u5230\u5F15\u7528",
  jumpPlaceholder: "agentos://\u2026, <base>:path.md, thread:\u2026#turn-2, kb://id",
  jumpHint: "\u7C98\u8D34\u9875\u9762 URI\u3001\u77ED\u53E5\u67C4\u3001\u4F1A\u8BDD\u8F6E\u6B21\u5F15\u7528\u6216 kb:// ID\u3002",
  kindHandleHint: "plan:\u2026 \u8FD9\u7C7B\u7C7B\u578B\u53E5\u67C4\u9700\u7531\u667A\u80FD\u4F53\u5DE5\u5177\u89E3\u6790\uFF1B\u8BF7\u6539\u7528\u9875\u9762\u8DEF\u5F84\uFF0C\u6216\u641C\u7D22\u6807\u9898\u3002",
  go: "\u6253\u5F00",
  searchForInput: "\u6539\u4E3A\u641C\u7D22\u201C{query}\u201D",
  searchPlaceholder: "\u641C\u7D22\u77E5\u8BC6\u5E93\u3001\u4F1A\u8BDD\u8BB0\u5FC6\u3001\u7B14\u8BB0\u2026",
  search: "\u641C\u7D22",
  clearSearch: "\u6E05\u7A7A\u641C\u7D22",
  scopeCurrentBase: "\u5F53\u524D\u5E93\uFF1A{name}",
  scopeLibraries: "\u6240\u6709\u9879\u76EE\u5E93",
  scopeLibrariesMemory: "\u9879\u76EE\u5E93 + \u4F1A\u8BDD\u8BB0\u5FC6",
  scopeMemory: "\u4EC5\u4F1A\u8BDD\u8BB0\u5FC6",
  scopeKb: "\u5171\u4EAB\u4E3B\u673A\u7B14\u8BB0 (kb)",
  scopeAllSources: "\u5168\u90E8\u6765\u6E90\uFF08\u8DE8\u5E93\u641C\u7D22\uFF09",
  collapseNav: "\u6536\u8D77\u5BFC\u822A\u680F",
  expandNav: "\u5C55\u5F00\u5BFC\u822A\u680F",
  sourceLibraries: "\u9879\u76EE\u5E93",
  sourceMemory: "\u8BB0\u5FC6",
  sourceKb: "\u4E3B\u673A\u7B14\u8BB0",
  retry: "\u91CD\u8BD5",
  cancel: "\u53D6\u6D88",
  close: "\u5173\u95ED",
  loading: "\u52A0\u8F7D\u4E2D\u2026",
  noResults: "\u65E0\u7ED3\u679C",
  pagesCount: "{count} \u9875",
  wordsCount: "{count} \u8BCD",
  selectBaseHint: "\u9009\u62E9\u4E00\u4E2A\u9879\u76EE\u5E93\u4EE5\u6D4F\u89C8\u6587\u4EF6",
  noLibraryBases: "\u672A\u627E\u5230\u9879\u76EE\u5E93",
  libViewFiles: "\u76EE\u5F55",
  libViewStart: "\u8D77\u70B9",
  libViewLinks: "\u94FE\u63A5",
  openGraph: "\u56FE\u8C31",
  syncBase: "\u4ECE\u6E90\u540C\u6B65\u9879\u76EE\u5E93\uFF08git \u955C\u50CF\uFF09",
  syncing: "\u540C\u6B65\u4E2D\u2026",
  syncDone: "{base} \u540C\u6B65\u5B8C\u6210",
  syncDoneTitle: "{base} \u540C\u6B65\u7ED3\u679C",
  filterFilesPlaceholder: "\u7B5B\u9009\u6587\u4EF6\u2026",
  matchingFiles: "{count} \u4E2A\u5339\u914D\u6587\u4EF6",
  matchingFilesTruncated: "\u663E\u793A {shown} / {count} \u4E2A\u5339\u914D\u6587\u4EF6",
  flatIndexTruncated: "\u6587\u4EF6\u5217\u8868\u53D7\u4E3B\u673A\u4E0A\u9650\u9650\u5236",
  noMatchingFiles: "\u65E0\u5339\u914D\u6587\u4EF6",
  emptyDirectory: "\u7A7A\u76EE\u5F55",
  loadMore: "\u52A0\u8F7D\u66F4\u591A",
  expandDir: "\u5C55\u5F00 {name}",
  collapseDir: "\u6536\u8D77 {name}",
  openPageLabel: "\u6253\u5F00 {name}",
  entryPoints: "\u5165\u53E3\u9875\u9762",
  topConcepts: "\u6838\u5FC3\u6982\u5FF5",
  metricsInOut: "\u5165\u94FE {inbound} \xB7 \u51FA\u94FE {outbound}",
  scoreLabel: "\u8BC4\u5206 {score}",
  pagesShort: "{count} \u9875",
  searchThisConcept: "\u641C\u7D22\u6B64\u6982\u5FF5",
  openFullGraph: "\u6253\u5F00\u5B8C\u6574\u56FE\u8C31",
  openPageFromConcept: "\u6253\u5F00\u9875\u9762 {path}",
  discoveryUnavailable: "\u6B64\u5E93\u7684\u4E3B\u9898\u53D1\u73B0\u5C1A\u672A\u5C31\u7EEA\uFF08{status}\uFF09\u3002\u5C0F\u578B\u6216\u521A\u540C\u6B65\u7684\u8BED\u6599\u4ECD\u53EF\u901A\u8FC7\u76EE\u5F55\u6D4F\u89C8\u6216\u76F4\u63A5\u641C\u7D22\u3002\u6B64\u5904\u5FEB\u7167\u4E3A\u53EA\u8BFB\uFF1B\u7BA1\u7406\u7AEF\u91CD\u5EFA\u7D22\u5F15\u7531\u4E3B\u673A\u8D1F\u8D23\u3002",
  startEmpty: "\u6682\u65E0\u6392\u5E8F\u5165\u53E3\u9875\u9762\u3002\u53EF\u6D4F\u89C8\u6587\u4EF6\u6811\u6216\u76F4\u63A5\u641C\u7D22\u6B64\u5E93\u3002",
  startEntryPointHint: "\u6309\u5185\u5916\u94FE\u8FDE\u63A5\u5EA6\u6392\u5E8F\u7684\u6838\u5FC3\u9875\u9762\u3002",
  unresolvedTitle: "\u672A\u89E3\u6790\u94FE\u63A5",
  internalBroken: "\u5185\u90E8\u5931\u6548 ({count})",
  allLinksCount: "\u5168\u90E8 ({count})",
  externalUncheckedBadge: "\u5916\u90E8\u94FE\u63A5\uFF08\u672A\u68C0\u67E5\uFF09",
  lineLabel: "\u7B2C {line} \u884C",
  noUnresolvedInternal: "\u6CA1\u6709\u672A\u89E3\u6790\u7684\u5185\u90E8\u94FE\u63A5",
  noUnresolvedInternalHint: "\u5F53\u524D\u5FEB\u7167\u4E2D\u7684\u6240\u6709\u5185\u90E8\u9875\u9762\u4E0E\u951A\u70B9\u76EE\u6807\u5747\u53EF\u89E3\u6790\u3002",
  noUnresolvedAll: "\u5F53\u524D\u7B5B\u9009\u4E0B\u6CA1\u6709\u6761\u76EE",
  unresolvedEmptyHint: "\u53EF\u5C1D\u8BD5\u6309\u6807\u9898\u641C\u7D22\u76EE\u6807\uFF0C\u6216\u6253\u5F00\u6765\u6E90\u9875\u9762\u68C0\u67E5\u94FE\u63A5\u3002",
  openSourcePage: "\u6253\u5F00\u6765\u6E90\u9875\u9762 {path}",
  memoryBanner: "\u4F1A\u8BDD\u8BB0\u5FC6\u662F\u4E34\u65F6\u5386\u53F2\u8BB0\u5F55\uFF0C\u4E0D\u5177\u5907\u6743\u5A01\u6027\u3002\u8BF7\u4EE5\u77E5\u8BC6\u5E93\u4E2D\u7684\u6B63\u5F0F\u6587\u6863\u4E3A\u51C6\u3002",
  allProjects: "\u6240\u6709\u9879\u76EE",
  projectLabel: "\u9879\u76EE",
  engineLabel: "\u5F15\u64CE",
  allEngines: "\u6240\u6709\u5F15\u64CE",
  sessionWake: "\u4F1A\u8BDD\u542F\u52A8\u8BB0\u5FC6\u5524\u9192",
  refresh: "\u5237\u65B0",
  wakeSummary: "\u663E\u793A {returned} / {total} \u8F6E \xB7 {base}",
  tierSummary: "\u6458\u8981",
  tierTurn: "\u8F6E\u6B21",
  wakeEmpty: "\u6CA1\u6709\u5339\u914D\u7684\u4F1A\u8BDD\u542F\u52A8\u8F6E\u6B21",
  wakeEmptyHint: "\u5C1D\u8BD5\u5207\u6362\u9879\u76EE\uFF0C\u6216\u76F4\u63A5\u641C\u7D22\u4F1A\u8BDD\u8BB0\u5FC6\u3002",
  searchMemory: "\u641C\u7D22\u8BB0\u5FC6",
  memoryBases: "\u8BB0\u5FC6\u5E93",
  searchInBase: "\u5728 {name} \u4E2D\u641C\u7D22",
  typeQueryForBase: "\u8F93\u5165\u5173\u952E\u8BCD\u641C\u7D22 {base}",
  memoryTokenNote: "\u8BB0\u5FC6\u641C\u7D22\u6216\u5524\u9192\u53EF\u80FD\u9700\u8981\u914D\u7F6E\u8BB0\u5FC6\u4EE4\u724C\u6743\u9650\u3002",
  kbUnavailable: "\u5171\u4EAB\u4E3B\u673A\u77E5\u8BC6\u5E93\u4E0D\u53EF\u7528",
  kbDocsCount: "{count} \u7BC7\u6587\u6863",
  kbIndexedAt: "\u7D22\u5F15\u65F6\u95F4 {time}",
  kbFilterPlaceholder: "\u6309\u6807\u9898\u3001\u6807\u7B7E\u6216 ID \u7B5B\u9009\u2026",
  sortTitle: "\u6807\u9898",
  sortRecent: "\u6700\u8FD1\u66F4\u65B0",
  tagsLabel: "\u6807\u7B7E",
  clearTagFilter: "\u6E05\u9664\u6807\u7B7E\u7B5B\u9009",
  clustersLabel: "\u4E3B\u9898\u805A\u7C7B",
  noteKind: "\u7B14\u8BB0",
  sourceKind: "\u8D44\u6599",
  showingXofY: "\u663E\u793A {shown} / {total}",
  noKbDocs: "\u6CA1\u6709\u7B26\u5408\u5F53\u524D\u7B5B\u9009\u7684\u7B14\u8BB0",
  welcomeTitle: "\u77E5\u8BC6\u5DE5\u4F5C\u53F0",
  welcomeSubtitle: "\u76F4\u63A5\u6D4F\u89C8\u9879\u76EE\u5E93\u3001\u4F1A\u8BDD\u8BB0\u5FC6\u4E0E\u5171\u4EAB\u7B14\u8BB0\uFF0C\u6216\u5C06\u5E26\u56FA\u5B9A\u7248\u672C\u5F15\u7528\u7684\u5185\u5BB9\u4E00\u952E\u4EA4\u7ED9\u65B0\u4F1A\u8BDD\u4E2D\u7684\u667A\u80FD\u4F53\u3002",
  serviceOfflineBanner: "\u77E5\u8BC6\u670D\u52A1\u5F53\u524D\u79BB\u7EBF\u3002\u91CD\u65B0\u8FDE\u63A5\u524D\uFF0C\u90E8\u5206\u6D4F\u89C8\u529F\u80FD\u53EF\u80FD\u4E0D\u53EF\u7528\u3002",
  openBase: "\u6D4F\u89C8\u6587\u4EF6",
  startEntryPointsAction: "\u5165\u53E3\u9875\u9762",
  memoryCardTitle: "\u4F1A\u8BDD\u8BB0\u5FC6",
  memoryCardDesc: "\u5386\u53F2\u4F1A\u8BDD\u4E2D\u7684\u5BF9\u8BDD\u8F6E\u6B21\u8BB0\u5F55\uFF08\u6309\u9879\u76EE\u5206\u7EC4\uFF09\u3002\u4F7F\u7528\u524D\u8BF7\u52A1\u5FC5\u4E0E\u7CBE\u9009\u77E5\u8BC6\u5E93\u6838\u5BF9\u3002",
  tokenAvailable: "\u4EE4\u724C\u5DF2\u914D\u7F6E",
  tokenMayBeRequired: "\u53EF\u80FD\u9700\u8981\u4EE4\u724C",
  memoryWake: "\u5524\u9192\u9884\u89C8",
  kbCardDesc: "\u4E3B\u673A\u5171\u4EAB\u7684\u7CBE\u9009\u7B14\u8BB0\u4E0E\u5916\u90E8\u8D44\u6599\u5E93\uFF08~/.agents/knowledge\uFF09\u3002",
  notesStat: "{count} \u7BC7\u7B14\u8BB0",
  tagsStat: "{count} \u4E2A\u6807\u7B7E",
  clustersStat: "{count} \u4E2A\u805A\u7C7B",
  browseNotes: "\u6D4F\u89C8\u7B14\u8BB0",
  searchKb: "\u641C\u7D22 kb",
  quickGuide: "\u5FEB\u6377\u6307\u5357",
  tipFocusSearch: "\u5728\u672C\u9875\u4EFB\u610F\u4F4D\u7F6E\u805A\u7126\u5168\u5C40\u641C\u7D22\u6846",
  tipHistory: "\u5728\u9605\u8BFB\u5386\u53F2\u4E2D\u540E\u9000\u4E0E\u524D\u8FDB",
  tipSlashCommand: "\u5728\u4EFB\u610F\u5BF9\u8BDD\u8F93\u5165\u6846\u8F93\u5165 /kb \u6253\u5F00\u77E5\u8BC6\u5E93",
  tipAskAgent: "\u5C06\u5E26\u56FA\u5B9A contentRef \u5F15\u7528\u7684\u5185\u5BB9\u4EA4\u7ED9\u65B0\u4F1A\u8BDD\u8349\u7A3F",
  noLibraryBasesHome: "\u77E5\u8BC6\u670D\u52A1\u5F53\u524D\u672A\u6CE8\u518C\u4EFB\u4F55\u9879\u76EE\u5E93\u3002",
  resultsFor: "\u201C{query}\u201D\u7684\u641C\u7D22\u7ED3\u679C",
  backToReader: "\u8FD4\u56DE\u9605\u8BFB\u5668",
  closeResults: "\u5173\u95ED\u641C\u7D22\u7ED3\u679C",
  groupLibrary: "\u9879\u76EE\u5E93",
  groupMemory: "\u8BB0\u5FC6 \xB7 \u4E34\u65F6",
  groupKb: "\u4E3B\u673A\u7B14\u8BB0",
  hitsCount: "{count} \u6761\u7ED3\u679C",
  searchEmptyTitle: "\u6CA1\u6709\u627E\u5230\u5339\u914D\u7ED3\u679C",
  searchEmptyHint: "\u641C\u7D22\u6309\u8BED\u6599\u4E2D\u7684\u7CBE\u786E\u8BCD\u9879\u6392\u5E8F\uFF0C\u800C\u975E\u7406\u89E3\u81EA\u7136\u8BED\u8A00\u957F\u53E5\u3002\u8BF7\u5C1D\u8BD5 2\u20133 \u4E2A\u5177\u4F53\u6807\u8BC6\u7B26\u3001\u51FD\u6570\u540D\u6216\u6807\u9898\uFF08\u4F8B\u5982 pg_textsearch \u6216 locale.register\uFF09\uFF0C\u6216\u6362\u7528\u4E0D\u540C\u9886\u57DF\u8BCD\u6C47\u91CD\u8BD5\u3002",
  partialFailuresNote: "\u6709 {count} \u4E2A\u5E93\u56E0\u6743\u9650\u6216\u53EF\u7528\u6027\u9650\u5236\u88AB\u8DF3\u8FC7\u3002",
  copyCitation: "\u590D\u5236\u5F15\u7528",
  askAgent: "\u8BE2\u95EE\u667A\u80FD\u4F53",
  memoryBadge: "\u8BB0\u5FC6",
  matchingLines: "\u5339\u914D\u884C",
  graphTitle: "\u77E5\u8BC6\u56FE\u8C31",
  graphPageLinks: "\u9875\u9762\u94FE\u63A5",
  graphConceptMap: "\u6982\u5FF5\u56FE",
  allTypes: "\u5168\u90E8\u7C7B\u578B",
  showOutOfScope: "\u663E\u793A\u5916\u90E8\u4E0E\u5E93\u5916\u76EE\u6807",
  zoomIn: "\u653E\u5927",
  zoomOut: "\u7F29\u5C0F",
  zoomReset: "\u91CD\u7F6E\u89C6\u56FE",
  rerunLayout: "\u91CD\u65B0\u5E03\u5C40",
  graphInternalStats: "{shown} \u6761\u94FE\u63A5 \xB7 {nodes} \u4E2A\u8282\u70B9",
  graphExternalHidden: "\u5DF2\u9690\u85CF {count} \u6761\u5916\u90E8\u94FE\u63A5",
  graphOutOfScopeHidden: "\u5DF2\u9690\u85CF {count} \u4E2A\u5E93\u5916\u76EE\u6807",
  openExternalLink: "\u6253\u5F00\u5916\u90E8\u94FE\u63A5",
  graphConceptStats: "\u663E\u793A {nodes} \u4E2A\u6982\u5FF5 \xB7 {edges} \u6761\u5173\u8054",
  edgeTypesLabel: "\u8FB9\u7C7B\u578B",
  graphEmptyTitle: "\u6B64\u5E93\u6682\u65E0\u6982\u5FF5\u56FE\u8C31\u6570\u636E",
  graphEmptyHint: "\u5F53\u524D\u5FEB\u7167\u5C1A\u672A\u63D0\u53D6\u6982\u5FF5\u94FE\u63A5\u3002\u60A8\u4ECD\u53EF\u6D4F\u89C8\u6587\u4EF6\u76EE\u5F55\u6216\u6253\u5F00\u63A8\u8350\u5165\u53E3\u9875\u9762\u3002",
  browseFiles: "\u6D4F\u89C8\u6587\u4EF6",
  back: "\u8FD4\u56DE",
  forward: "\u524D\u8FDB",
  nodesList: "\u8282\u70B9\u5217\u8868 ({count})",
  graphHintLinks: "\u62D6\u52A8\u80CC\u666F\u5E73\u79FB \xB7 \u6EDA\u8F6E\u7F29\u653E \xB7 \u70B9\u51FB\u8282\u70B9\u6253\u5F00\u9875\u9762",
  graphHintConcepts: "\u62D6\u52A8\u80CC\u666F\u5E73\u79FB \xB7 \u6EDA\u8F6E\u7F29\u653E \xB7 \u70B9\u51FB\u6982\u5FF5\u67E5\u770B\u76F8\u5173\u9875\u9762",
  openFirstPage: "\u6253\u5F00\u9996\u4E2A\u9875\u9762",
  graphLegendExternal: "\u5E93\u5916\u76EE\u6807",
  searchConcept: "\u641C\u7D22\u6982\u5FF5",
  home: "\u9996\u9875",
  rendered: "\u6E32\u67D3",
  raw: "\u539F\u6587",
  linksAndOutline: "\u94FE\u63A5\u4E0E\u5927\u7EB2",
  copyRef: "\u590D\u5236\u5F15\u7528\u5730\u5740",
  copyCite: "\u590D\u5236\u5F15\u7528",
  refCopied: "\u5DF2\u590D\u5236",
  citeTooltip: "\u590D\u5236\u56FA\u5B9A contentRef\uFF08\u7528\u4E8E\u667A\u80FD\u4F53\u5F15\u7528\u7684\u7CBE\u786E\u5185\u5BB9\u5FEB\u7167\uFF09",
  refTooltip: "\u590D\u5236\u5BFC\u822A\u5F15\u7528\u5730\u5740\uFF08\u8BE5\u9875\u9762\u7684\u6700\u65B0\u5730\u5740\uFF09",
  proposeEdit: "\u63D0\u8BAE\u4FEE\u6539",
  proposeEditTooltip: "\u8BA9\u667A\u80FD\u4F53\u8D77\u8349 Git PR \u4FEE\u6539\u65B9\u6848\u2014\u2014\u77E5\u8BC6\u5E93\u53D8\u66F4\u901A\u8FC7 Git PR \u5408\u5165\uFF0C\u800C\u975E\u76F4\u63A5\u5199\u5165",
  kindLibrary: "\u9879\u76EE\u5E93",
  kindMemory: "\u8BB0\u5FC6 \xB7 \u4E34\u65F6",
  truncatedBanner: "\u5185\u5BB9\u5DF2\u6309\u5927\u5C0F\u4E0A\u9650\u622A\u65AD\uFF08{bytes}\uFF09\u3002\u8BF7\u901A\u8FC7\u5927\u7EB2\u5728\u9875\u5185\u8DF3\u8F6C\uFF0C\u6216\u7528\u8DEF\u5F84#\u951A\u70B9\u6253\u5F00\u5177\u4F53\u5C0F\u8282\u3002",
  sectionLabel: "\u5C0F\u8282 #{anchor}",
  sectionPinHint: "contentRef \u56FA\u5B9A\u5230\u5F53\u524D\u5C0F\u8282",
  viewSection: "\u5C0F\u8282",
  viewFullPage: "\u5B8C\u6574\u9875\u9762",
  provisionalMemoryBanner: "\u4F1A\u8BDD\u4E34\u65F6\u5386\u53F2\u8BB0\u5F55\u2014\u2014\u91C7\u4FE1\u524D\u8BF7\u4E0E\u77E5\u8BC6\u5E93\u6838\u5BF9\u3002",
  previousTurn: "\u2190 \u4E0A\u4E00\u8F6E",
  nextTurn: "\u4E0B\u4E00\u8F6E \u2192",
  allTurns: "\u5168\u90E8\u8F6E\u6B21",
  frontMatter: "Front matter \u5143\u6570\u636E",
  sourcePathLabel: "\u6E90\u6587\u4EF6",
  turnLabel: "\u7B2C {n} \u8F6E",
  openNewestTurn: "\u6253\u5F00\u6700\u65B0\u4E00\u8F6E",
  threadTurnsTitle: "\u4F1A\u8BDD\u8F6E\u6B21\u5217\u8868",
  candidatesTitle: "\u6709\u591A\u6761\u8BB0\u5F55\u5339\u914D\u201C{query}\u201D",
  candidatesHint: "\u8BF7\u9009\u62E9\u8981\u6253\u5F00\u7684\u8BB0\u5F55\uFF1A",
  highlightingTerms: "\u6B63\u5728\u9AD8\u4EAE\u641C\u7D22\u8BCD",
  clearHighlight: "\u6E05\u9664\u9AD8\u4EAE",
  askAboutSelection: "\u8BE2\u95EE\u9009\u4E2D\u5185\u5BB9",
  copyQuote: "\u590D\u5236\u5F15\u7528\u7247\u6BB5",
  copied: "\u5DF2\u590D\u5236",
  jumpToSection: "\u8DF3\u8F6C\u5230\u6B64\u5C0F\u8282",
  imageLabel: "\u56FE\u7247",
  copyCode: "\u590D\u5236\u4EE3\u7801",
  plainText: "\u6587\u672C",
  taskItemLabel: "\u4EFB\u52A1\u9879",
  openPageAction: "\u6253\u5F00\u9875\u9762",
  outline: "\u5927\u7EB2",
  linksTab: "\u94FE\u63A5 ({count})",
  backlinksTab: "\u53CD\u5411\u94FE\u63A5 ({count})",
  filterAll: "\u5168\u90E8",
  filterInternal: "\u5185\u90E8",
  filterExternal: "\u5916\u90E8",
  filterUnresolved: "\u672A\u89E3\u6790",
  missingBadge: "\u4E0D\u5B58\u5728",
  externalBadge: "\u5916\u90E8\u94FE\u63A5",
  externalUncheckedNote: "\u5916\u90E8 URL \u672A\u505A\u53EF\u8FBE\u6027\u68C0\u67E5",
  emptyOutline: "\u5F53\u524D\u663E\u793A\u5185\u5BB9\u4E2D\u6CA1\u6709\u6807\u9898",
  emptyLinks: "\u6CA1\u6709\u7B26\u5408\u7B5B\u9009\u6761\u4EF6\u7684\u94FE\u63A5",
  emptyBacklinks: "\u6B64\u9875\u9762\u6682\u65E0\u53CD\u5411\u94FE\u63A5",
  wikiLinksSection: "\u7EF4\u57FA\u94FE\u63A5",
  dbLinksSection: "\u94FE\u63A5",
  memoryMentions: "\u8BB0\u5FC6\u4E2D\u7684\u63D0\u53CA\uFF08\u4E34\u65F6\uFF09",
  memoryMentionHint: "\u6765\u81EA\u4F1A\u8BDD\u8BB0\u5FC6\u7684\u63D0\u53CA\uFF08\u5C3D\u529B\u5339\u914D\uFF09\uFF1B\u82E5\u76EE\u6807\u5DF2\u79FB\u52A8\u53EF\u6539\u7528\u641C\u7D22\u3002",
  inspectorTitle: "\u6587\u6863\u8BE6\u60C5",
  statusModalTitle: "\u670D\u52A1\u4E0E\u540C\u6B65\u72B6\u6001",
  serviceUrlLabel: "\u670D\u52A1\u5730\u5740",
  databaseStateLabel: "\u6570\u636E\u5E93\u72B6\u6001",
  serviceErrorLabel: "\u670D\u52A1\u9519\u8BEF",
  tokensLabel: "\u80FD\u529B\u4EE4\u724C",
  tokenLibrary: "\u77E5\u8BC6\u5E93\u4EE4\u724C",
  tokenMemory: "\u8BB0\u5FC6\u4EE4\u724C",
  tokenPresent: "\u5DF2\u914D\u7F6E",
  tokenMissing: "\u672A\u914D\u7F6E",
  jobsTitle: "\u540E\u53F0\u4EFB\u52A1",
  noJobs: "\u8FD1\u671F\u6CA1\u6709\u540E\u53F0\u4EFB\u52A1",
  attemptsLabel: "\u5C1D\u8BD5 {attempts}/{max}",
  rawStatusDetails: "\u539F\u59CB\u670D\u52A1\u72B6\u6001 JSON",
  projectsTitle: "\u5DF2\u6CE8\u518C\u9879\u76EE",
  askModalTitle: "\u8BA9\u667A\u80FD\u4F53\u89E3\u7B54\u6B64\u9875\u95EE\u9898",
  askSelectionTitle: "\u8BE2\u95EE\u5173\u4E8E\u9009\u4E2D\u5185\u5BB9",
  askEditTitle: "\u4E0E\u667A\u80FD\u4F53\u4E00\u8D77\u63D0\u8BAE\u4FEE\u6539",
  askItemTitle: "\u5C31\u8FD9\u6761\u7ED3\u679C\u8BE2\u95EE\u667A\u80FD\u4F53",
  askQuestionLabel: "\u5E0C\u671B\u667A\u80FD\u4F53\u505A\u4EC0\u4E48\uFF1F",
  askQuestionPlaceholder: "\u53EF\u9009\u95EE\u9898\u2014\u2014\u7559\u7A7A\u5219\u603B\u7ED3\u8981\u70B9\u2026",
  askEditPlaceholder: "\u53EF\u9009\u4FEE\u6539\u8BF4\u660E\u2014\u2014\u7559\u7A7A\u5219\u63D0\u51FA\u901A\u7528\u4FEE\u6539\u5EFA\u8BAE\u2026",
  askContextLabel: "\u56FA\u5B9A\u4E0A\u4E0B\u6587\u5F15\u7528",
  askDraftPreviewLabel: "\u8349\u7A3F\u63D0\u793A\u8BCD\u9884\u89C8",
  openSessionDraft: "\u653E\u5165\u65B0\u4F1A\u8BDD\u8349\u7A3F",
  copyPrompt: "\u590D\u5236\u63D0\u793A\u8BCD",
  draftOpenedToast: "\u5DF2\u521B\u5EFA\u5305\u542B\u56FA\u5B9A\u5F15\u7528\u7684\u65B0\u4F1A\u8BDD\u8349\u7A3F",
  promptCopiedToast: "\u63D0\u793A\u8BCD\u5DF2\u590D\u5236\u5230\u526A\u8D34\u677F\u2014\u2014\u53EF\u7C98\u8D34\u5230\u4EFB\u610F\u5BF9\u8BDD",
  draftFallbackToast: "\u5F53\u524D\u73AF\u5883\u4E0D\u652F\u6301\u76F4\u63A5\u521B\u5EFA\u8349\u7A3F\uFF0C\u5DF2\u5C06\u63D0\u793A\u8BCD\u590D\u5236\u5230\u526A\u8D34\u677F",
  askAgentHint: "\u5C06\u6253\u5F00\u4E00\u4E2A\u65B0\u4F1A\u8BDD\u5E76\u9884\u586B\u5F15\u7528 contentRef \u7684\u8349\u7A3F\u2014\u2014\u5728\u60A8\u68C0\u67E5\u5E76\u53D1\u9001\u4E4B\u524D\u4E0D\u4F1A\u53D1\u51FA\u4EFB\u4F55\u6D88\u606F\u3002",
  proposeEditHint: "\u77E5\u8BC6\u5E93\u4FEE\u6539\u901A\u8FC7 Git \u5206\u652F\u4E0E Pull Request \u63D0\u8BAE\u5408\u5165\uFF0C\u7EDD\u4E0D\u76F4\u63A5\u5199\u5165\u77E5\u8BC6\u670D\u52A1\u3002",
  searchInstead: "\u6539\u4E3A\u641C\u7D22",
  readerLoadError: "\u65E0\u6CD5\u6253\u5F00\u8BE5\u5F15\u7528",
  restoreFailedWarning: "\u65E0\u6CD5\u6062\u590D\u4E0A\u6B21\u6253\u5F00\u7684\u9875\u9762\uFF0C\u5DF2\u663E\u793A\u9996\u9875\u3002",
  dismiss: "\u5FFD\u7565",
  actionUnavailable: "\u5F53\u524D\u5E03\u5C40\u4E0D\u652F\u6301\u6B64\u64CD\u4F5C",
  openingBase: "\u6B63\u5728\u6253\u5F00 {base} \u7684\u9996\u4E2A\u6587\u4EF6\u2026",
  baseEmptyToast: "\u6B64\u5E93\u6839\u76EE\u5F55\u6682\u65E0\u53EF\u6253\u5F00\u7684\u6587\u4EF6\u2014\u2014\u8BF7\u5C1D\u8BD5\u5165\u53E3\u9875\u9762\u6216\u641C\u7D22",
  promptRoleLine: "\u56FA\u5B9A\u7684\u77E5\u8BC6\u5E93\u4E0A\u4E0B\u6587\uFF1A",
  promptCitationLabel: "\u5F15\u7528\uFF08contentRef\uFF09\uFF1A",
  promptNavRefLabel: "\u5BFC\u822A\u5F15\u7528\uFF1A",
  promptSourceLabel: "\u6765\u6E90\u9875\u9762\uFF1A",
  promptQuestionLead: "\u95EE\u9898 / \u8BF7\u6C42\uFF1A",
  promptDefaultAsk: "\u8BF7\u603B\u7ED3\u8BE5\u5F15\u7528\u5185\u5BB9\u7684\u6838\u5FC3\u8981\u70B9\u5E76\u89E3\u91CA\u5176\u4E2D\u7684\u8054\u7CFB\u3002\u56DE\u7B54\u65F6\u8BF7\u5F15\u7528\u56FA\u5B9A\u7684 contentRef\u3002",
  promptEditIntro: "\u8BF7\u534F\u52A9\u6211\u901A\u8FC7 Git \u5206\u652F\u4E0E Pull Request \u63D0\u8BAE\u4E00\u6B21\u6587\u6863\u4FEE\u6539\u3002\u8BF7\u52FF\u76F4\u63A5\u5199\u5165\u77E5\u8BC6\u670D\u52A1\u2014\u2014\u77E5\u8BC6\u5E93\u53D8\u66F4\u987B\u901A\u8FC7 Git PR \u5408\u5165\u3002",
  promptEditLead: "\u5E0C\u671B\u63D0\u51FA\u7684\u4FEE\u6539\uFF1A",
  promptDefaultEdit: "\u8BF7\u67E5\u770B\u4E0A\u65B9\u56FA\u5B9A\u5F15\u7528\u5185\u5BB9\uFF0C\u6307\u51FA\u503C\u5F97\u6539\u8FDB\u6216\u4FEE\u6B63\u4E4B\u5904\uFF0C\u5E76\u7ED9\u51FA\u5177\u4F53\u7684 Git PR \u65B9\u6848\uFF08\u5305\u542B\u6587\u4EF6\u8DEF\u5F84\u4E0E\u4FEE\u6539\u6458\u8981\uFF09\u3002",
  promptSelectionLead: "\u9009\u4E2D\u7684\u539F\u6587\u7247\u6BB5\uFF1A",
  searchScopeLabel: "\u641C\u7D22\u8303\u56F4",
  backToResults: "\u8FD4\u56DE\u641C\u7D22\u7ED3\u679C",
  backToGraph: "\u8FD4\u56DE\u56FE\u8C31",
  viewModeLabel: "\u9605\u8BFB\u89C6\u56FE\u6A21\u5F0F",
  noPreviousTurn: "\u6B64\u4F1A\u8BDD\u6CA1\u6709\u66F4\u65E9\u7684\u8F6E\u6B21",
  noNextTurn: "\u8FD9\u662F\u6B64\u4F1A\u8BDD\u6700\u65B0\u7684\u4E00\u8F6E",
  hitsShownOfTotal: "\u5171 {total} \u6761\uFF0C\u663E\u793A {shown} \u6761",
  staleDocUnderError: "\u4E0B\u65B9\u4ECD\u4FDD\u7559\u6B64\u524D\u6253\u5F00\u7684\u9875\u9762\u3002\u91CD\u8BD5\u5C06\u91CD\u65B0\u5C1D\u8BD5\u6253\u5F00\u521A\u624D\u5931\u8D25\u7684\u76EE\u6807\u3002",
  syncShort: "\u540C\u6B65",
  refreshStatus: "\u5237\u65B0\u72B6\u6001",
  copyResult: "\u590D\u5236\u7ED3\u679C",
  promptKbIntro: "\u8BF7\u9605\u8BFB\u4E3B\u673A\u5171\u4EAB\u77E5\u8BC6\u5E93\uFF08kb\uFF0C~/.agents/knowledge\uFF09\u4E2D\u7684\u8FD9\u7BC7\u7B14\u8BB0\u5E76\u56DE\u7B54\u6211\u7684\u95EE\u9898\u3002\u6CE8\u610F\uFF1A\u5B83\u5C5E\u4E8E\u4E3B\u673A kb \u77E5\u8BC6\u5E93\uFF0C\u4E0D\u5728 agentkb \u670D\u52A1\u4E2D\u2014\u2014\u8BF7\u52FF\u5BF9 kb:// \u5730\u5740\u8C03\u7528 knowledge_read_ref\u3002\u8BF7\u4F7F\u7528 `kb show <id>` \u547D\u4EE4\uFF08\u6216 kb \u6280\u80FD\uFF09\u6216\u9605\u8BFB\u4E0B\u65B9\u7684 Markdown \u6587\u4EF6\u8DEF\u5F84\u6765\u8BFB\u53D6\u5B83\u3002",
  promptKbRefLabel: "\u4E3B\u673A\u7B14\u8BB0\u5F15\u7528\uFF1A",
  promptKbShaLabel: "\u5185\u5BB9 sha256\uFF1A",
  promptKbFileLabel: "Markdown \u6587\u4EF6\u8DEF\u5F84\uFF1A",
  promptDefaultAskKb: "\u8BF7\u603B\u7ED3\u8FD9\u7BC7\u4E3B\u673A kb \u7B14\u8BB0\u7684\u6838\u5FC3\u8981\u70B9\u53CA\u5176\u4E0E\u76F8\u5173\u7B14\u8BB0\u7684\u8054\u7CFB\uFF0C\u5E76\u5728\u56DE\u7B54\u4E2D\u5F15\u7528\u5176 kb:// \u7F16\u53F7\u3002",
  askContextLabelKb: "\u4E3B\u673A\u7B14\u8BB0\u5F15\u7528\uFF08kb:// \u7F16\u53F7 + sha256\uFF09",
  askAgentHintKb: "\u6253\u5F00\u65B0\u4F1A\u8BDD\u5E76\u9884\u586B\u5F15\u7528\u8BE5 kb:// \u7F16\u53F7\u4E0E sha256 \u7684\u8349\u7A3F\uFF08\u667A\u80FD\u4F53\u4F7F\u7528 kb \u547D\u4EE4\u884C\u800C\u975E knowledge_read_ref \u8BFB\u53D6\uFF09\u2014\u2014\u5BA1\u9605\u5E76\u63D0\u4EA4\u524D\u4E0D\u4F1A\u53D1\u9001\u3002",
  kbSearchModeLabel: "\u4E3B\u673A\u77E5\u8BC6\u5E93\u641C\u7D22\u65B9\u5F0F",
  kbModeBm25: "\u76F8\u5173\u5EA6\uFF08BM25\uFF09",
  kbModeExact: "\u7CBE\u786E\u5339\u914D",
  promptProvisionalNote: "\u6CE8\u610F\uFF1A\u8BE5\u5F15\u7528\u6765\u81EA\u4F1A\u8BDD\u8BB0\u5FC6\uFF08\u4E34\u65F6\u5386\u53F2\uFF09\u3002\u91C7\u4FE1\u524D\u8BF7\u4E0E\u7CBE\u9009\u77E5\u8BC6\u5E93\u6838\u5BF9\u3002"
};
function createFallbackT(dict = en) {
  return (key, params) => {
    const template = dict[key] ?? en[key] ?? key;
    if (!params) return template;
    return template.replace(/\{(\w+)\}/g, (_, name2) => params[name2] !== void 0 ? String(params[name2]) : `{${name2}}`);
  };
}

// src/client/components.tsx
var import_react = __toESM(require("react"), 1);

// src/client/format.js
function parseMarkedSnippet(snippet) {
  const parts = String(snippet ?? "").split(/[\u0001\u0002]/);
  const out = [];
  for (let i = 0; i < parts.length; i++) {
    const text4 = parts[i];
    if (!text4) continue;
    out.push({ text: text4, mark: i % 2 === 1 });
  }
  if (out.length === 0) return [];
  return out;
}
function escapeRegExp(text4) {
  return String(text4 ?? "").replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}
function highlightSegments(text4, terms) {
  const str = String(text4 ?? "");
  if (!str) return [];
  const cleaned = [];
  const seen = /* @__PURE__ */ new Set();
  for (const raw of Array.isArray(terms) ? terms : []) {
    const term = String(raw ?? "").trim();
    if (!term) continue;
    const lower = term.toLowerCase();
    if (seen.has(lower)) continue;
    seen.add(lower);
    cleaned.push(term);
  }
  if (cleaned.length === 0) return [{ text: str, mark: false }];
  cleaned.sort((a, b) => b.length - a.length);
  const pattern = cleaned.map(escapeRegExp).join("|");
  let re;
  try {
    re = new RegExp("(" + pattern + ")", "gi");
  } catch {
    return [{ text: str, mark: false }];
  }
  const parts = str.split(re);
  const out = [];
  for (let i = 0; i < parts.length; i++) {
    const part = parts[i];
    if (!part) continue;
    const mark = i % 2 === 1;
    const last = out[out.length - 1];
    if (last && last.mark === mark) last.text += part;
    else out.push({ text: part, mark });
  }
  return out;
}
function safeHttpUrl(url) {
  try {
    const u = new URL(String(url ?? "").trim());
    if (u.protocol === "http:" || u.protocol === "https:") return u.href;
    return null;
  } catch {
    return null;
  }
}
function formatBytes(bytes) {
  if (bytes === null || bytes === void 0 || bytes === "") return "";
  const n = Number(bytes);
  if (!Number.isFinite(n) || n < 0) return "";
  if (n < 1024) return `${Math.round(n)} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1).replace(/\.0$/, "")} KB`;
  return `${(n / (1024 * 1024)).toFixed(1).replace(/\.0$/, "")} MB`;
}
function formatNumber(n) {
  const num = Number(n);
  if (!Number.isFinite(num)) return "0";
  return Math.round(num).toLocaleString("en-US");
}
function formatDateTime(value) {
  if (value === null || value === void 0 || value === "") return "";
  let input = value;
  if (typeof input === "string") {
    const s = input.trim();
    if (!s) return "";
    const normalized = s.replace(/([+-]\d{2})(\d{2})$/, "$1:$2");
    const ms = Date.parse(normalized);
    if (!Number.isNaN(ms)) {
      input = ms;
    } else {
      return s.slice(0, 16).replace("T", " ");
    }
  }
  if (typeof input === "number") {
    if (!Number.isFinite(input)) return "";
    const ms = Math.abs(input) < 1e11 ? input * 1e3 : input;
    const d = new Date(ms);
    if (Number.isNaN(d.getTime())) return "";
    const pad = (x) => String(x).padStart(2, "0");
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }
  return String(value).slice(0, 16);
}
function stripMdExt(name2) {
  return String(name2 ?? "").replace(/\.md$/i, "");
}
function shortHash(address) {
  return String(address ?? "").replace(/^sha256:/i, "").slice(0, 10);
}
function anchorFromUri(uri) {
  const s = String(uri ?? "");
  const idx = s.indexOf("#");
  if (idx < 0 || idx === s.length - 1) return null;
  const raw = s.slice(idx + 1);
  try {
    return decodeURIComponent(raw);
  } catch {
    return raw;
  }
}
function turnNumberFromPath(path2, fallback = 0) {
  const m = String(path2 ?? "").match(/turn-(\d+)(?:\D*$)/i);
  if (m) return Number(m[1]);
  const trailing = String(path2 ?? "").match(/(\d+)(?!.*\d)/);
  return trailing ? Number(trailing[1]) : fallback;
}
function sortThreadTurns(turns) {
  return (Array.isArray(turns) ? turns : []).map((turn, index2) => ({ turn, index: index2, order: turnNumberFromPath(turn?.path, index2) })).sort((a, b) => a.order - b.order || a.index - b.index).map((entry) => entry.turn);
}
var KIND_HANDLE_PREFIXES = ["plan:", "decision:", "task:", "spec:", "issue:", "proposal:"];
function looksLikeKindHandle(input) {
  const s = String(input ?? "").trim().toLowerCase();
  return KIND_HANDLE_PREFIXES.some((prefix) => s.startsWith(prefix));
}
function filterFlatFiles(files, query, maxResults = 200) {
  const tokens = String(query ?? "").toLowerCase().split(/\s+/).filter(Boolean);
  const list2 = Array.isArray(files) ? files : [];
  if (tokens.length === 0) {
    return { items: [], totalMatches: 0, limitReached: false };
  }
  const matched = [];
  for (const file of list2) {
    const hay = `${String(file?.path ?? "")}
${String(file?.name ?? "")}`.toLowerCase();
    if (tokens.every((t) => hay.includes(t))) matched.push(file);
  }
  const limit = Number.isFinite(maxResults) && maxResults > 0 ? maxResults : 200;
  return {
    items: matched.slice(0, limit),
    totalMatches: matched.length,
    limitReached: matched.length > limit
  };
}
function getOutboundLinks(doc) {
  if (!doc || typeof doc !== "object") return [];
  const out = [];
  if (doc.kind === "kb") {
    const wikis = Array.isArray(doc.wikilinks) ? doc.wikilinks : [];
    for (let i = 0; i < wikis.length; i++) {
      const w = wikis[i] || {};
      out.push({
        key: `wiki-${i}`,
        section: "wiki",
        kind: "wikilink",
        label: String(w.label || w.target || w.raw || ""),
        target: String(w.target || ""),
        targetRef: null,
        kbId: w.exists && w.resolvedId ? String(w.resolvedId) : null,
        targetPath: null,
        targetKnowledgeBase: null,
        anchor: w.anchor ? String(w.anchor) : null,
        line: null,
        context: String(w.raw || ""),
        exists: typeof w.exists === "boolean" ? w.exists : null,
        isExternal: false,
        isWiki: true
      });
    }
    const links2 = Array.isArray(doc.links) ? doc.links : [];
    for (let i = 0; i < links2.length; i++) {
      const l = links2[i] || {};
      const target = String(l.dst || "");
      const isExternal = /^https?:\/\//i.test(target);
      const resolved = l.exists && l.resolvedId ? String(l.resolvedId) : null;
      out.push({
        key: `link-${i}`,
        section: "links",
        kind: String(l.kind || "link"),
        label: String(l.label || l.title || target),
        target,
        targetRef: !isExternal ? resolved : null,
        kbId: !isExternal ? resolved : null,
        targetPath: null,
        targetKnowledgeBase: null,
        anchor: null,
        line: null,
        context: String(l.title || ""),
        exists: isExternal ? null : typeof l.exists === "boolean" ? l.exists : null,
        isExternal,
        isWiki: false
      });
    }
    return out;
  }
  const links = Array.isArray(doc.links) ? doc.links : [];
  for (let i = 0; i < links.length; i++) {
    const l = links[i] || {};
    const target = String(l.target || "");
    const isExternal = Boolean(l.isExternal) || /^https?:\/\//i.test(target);
    out.push({
      key: `link-${i}`,
      section: "links",
      kind: String(l.kind || "link"),
      label: String(l.label || target),
      target,
      targetRef: l.targetRef ? String(l.targetRef) : null,
      kbId: null,
      targetPath: l.targetPath ? String(l.targetPath) : null,
      targetKnowledgeBase: l.targetKnowledgeBase ? String(l.targetKnowledgeBase) : null,
      anchor: l.anchor ? String(l.anchor) : null,
      line: l.line != null ? Number(l.line) : null,
      context: String(l.context || ""),
      exists: typeof l.exists === "boolean" ? l.exists : null,
      isExternal,
      isWiki: false
    });
  }
  return out;
}
function filterLinksByKind(links, filter) {
  const list2 = Array.isArray(links) ? links : [];
  switch (filter) {
    case "internal":
      return list2.filter((l) => !l.isExternal);
    case "external":
      return list2.filter((l) => l.isExternal);
    case "unresolved":
      return list2.filter((l) => !l.isExternal && l.exists === false);
    default:
      return list2;
  }
}
function stripMd(p) {
  return String(p || "").replace(/\.md$/i, "");
}
function buildPageLinkGraph(graph, options = {}) {
  const concepts = Array.isArray(graph?.concepts) ? graph.concepts : [];
  const rawEdges = Array.isArray(graph?.edges) ? graph.edges : [];
  const typeFilter = options.typeFilter || "all";
  const enabledEdgeTypes = options.enabledEdgeTypes ? new Set(options.enabledEdgeTypes) : null;
  const showOutOfScope = Boolean(options.showOutOfScope);
  const byId = /* @__PURE__ */ new Map();
  const byAlias = /* @__PURE__ */ new Map();
  for (const c of concepts) {
    const id = String(c?.conceptId || c?.path || c?.ref || "");
    if (!id) continue;
    if (!byId.has(id)) byId.set(id, c);
    if (c?.path && !byId.has(c.path)) byId.set(c.path, c);
    const aliases = [
      c?.conceptId,
      c?.path,
      stripMd(c?.conceptId || ""),
      stripMd(c?.path || "")
    ];
    for (const a of aliases) {
      const key = String(a || "");
      if (key && !byAlias.has(key)) byAlias.set(key, c);
    }
  }
  for (const c of concepts) {
    for (const a of [c?.conceptId, c?.path]) {
      const key = stripMd(String(a || "")).replace(/^\/+/, "");
      if (!key) continue;
      const parts = key.split("/");
      for (let s = 1; s < parts.length; s++) {
        const suf = `suffix:${parts.slice(s).join("/")}`;
        if (!byAlias.has(suf)) byAlias.set(suf, c);
      }
    }
  }
  const resolveKnownConcept = (id, path2) => {
    const candidates = [id, stripMd(id), path2, stripMd(path2)];
    for (const key of candidates) {
      if (key && byId.has(key)) return byId.get(key);
    }
    for (const key of candidates) {
      if (key && byAlias.has(key)) return byAlias.get(key);
    }
    for (const r of candidates) {
      const clean = stripMd(String(r || "")).replace(/^\/+/, "");
      if (!clean) continue;
      const suffixKey = `suffix:${clean}`;
      if (byAlias.has(suffixKey)) return byAlias.get(suffixKey);
    }
    return null;
  };
  const types = [...new Set(concepts.map((c) => String(c?.type || "concept")).filter(Boolean))].sort();
  const isExternalTargetEdge = (e) => {
    if (e?.targetPath) return false;
    const res = e?.targetResource;
    if (typeof res === "string" && res.trim() !== "" && (e?.targetConceptId == null || e?.targetConceptId === "")) return true;
    return !e?.targetConceptId && e?.edgeType === "markdown_link";
  };
  const allEdgeTypesSorted = [...new Set(rawEdges.map((e) => String(e?.edgeType || "link")).filter(Boolean))].sort();
  const internalEdgeTypesSorted = [...new Set(rawEdges.filter((e) => !isExternalTargetEdge(e)).map((e) => String(e?.edgeType || "link")).filter(Boolean))].sort();
  const edgeTypes = showOutOfScope ? allEdgeTypesSorted : internalEdgeTypesSorted;
  const visibleConcepts = /* @__PURE__ */ new Map();
  const visibleNodeIds = /* @__PURE__ */ new Set();
  for (const c of concepts) {
    const type = String(c?.type || "concept");
    if (typeFilter !== "all" && type !== typeFilter) continue;
    const id = String(c?.conceptId || c?.path || c?.ref || "");
    if (!id || visibleNodeIds.has(id)) continue;
    visibleConcepts.set(id, c);
    visibleNodeIds.add(id);
  }
  const nodes = [];
  const nodeIndex = /* @__PURE__ */ new Map();
  const pushNode = (node2) => {
    if (nodeIndex.has(node2.id)) return nodeIndex.get(node2.id);
    nodeIndex.set(node2.id, node2);
    nodes.push(node2);
    return node2;
  };
  for (const [id, c] of visibleConcepts) {
    pushNode({
      id,
      label: String(c.title || c.conceptId || id),
      type: String(c.type || "concept"),
      path: String(c.path || ""),
      ref: String(c.ref || ""),
      description: String(c.description || ""),
      ghost: false,
      targetPath: null,
      conceptKey: null,
      pageCount: void 0,
      score: void 0,
      tags: Array.isArray(c.tags) ? c.tags : []
    });
  }
  const edges = [];
  const edgeKeys = /* @__PURE__ */ new Set();
  let hiddenOutOfScopeEdges = 0;
  let hiddenExternalEdges = 0;
  let selfLoopEdges = 0;
  const hiddenOutOfScopeNodeIds = /* @__PURE__ */ new Set();
  let hiddenByFilterEdges = 0;
  for (let i = 0; i < rawEdges.length; i++) {
    const e = rawEdges[i] || {};
    const edgeType = String(e.edgeType || "link");
    if (enabledEdgeTypes && !enabledEdgeTypes.has(edgeType)) {
      hiddenByFilterEdges += 1;
      continue;
    }
    const srcConcept = resolveKnownConcept(String(e.sourceConceptId || ""), String(e.sourcePath || ""));
    const dstConcept = resolveKnownConcept(String(e.targetConceptId || ""), String(e.targetPath || ""));
    const srcKnownId = srcConcept ? String(srcConcept.conceptId || srcConcept.path) : null;
    const dstKnownId = dstConcept ? String(dstConcept.conceptId || dstConcept.path) : null;
    const srcInVisible = srcKnownId !== null && visibleConcepts.has(srcKnownId);
    const dstInVisible = dstKnownId !== null && visibleConcepts.has(dstKnownId);
    const srcExcludedByType = srcConcept !== null && !srcInVisible;
    const dstExcludedByType = dstConcept !== null && !dstInVisible;
    if (srcExcludedByType || dstExcludedByType) {
      hiddenByFilterEdges += 1;
      continue;
    }
    const externalTarget = !dstInVisible && isExternalTargetEdge(e);
    const tentativeSrcId = srcInVisible ? srcKnownId : `ghost:${String(e.sourcePath || e.sourceConceptId || "source")}`;
    const tentativeDstId = dstInVisible ? dstKnownId : externalTarget ? `ext:${String(e.targetResource)}` : `ghost:${String(e.targetPath || e.targetConceptId || "target")}`;
    if (tentativeSrcId === tentativeDstId) {
      selfLoopEdges += 1;
      continue;
    }
    if (externalTarget && !showOutOfScope) {
      hiddenExternalEdges += 1;
      continue;
    }
    const unresolvedIds = [];
    if (!srcInVisible) unresolvedIds.push(String(e.sourcePath || e.sourceConceptId || ""));
    if (!dstInVisible && !externalTarget) unresolvedIds.push(String(e.targetPath || e.targetConceptId || ""));
    const cleanUnresolved = unresolvedIds.filter(Boolean);
    if (!showOutOfScope && cleanUnresolved.length > 0) {
      cleanUnresolved.forEach((u) => {
        hiddenOutOfScopeNodeIds.add(u);
      });
      hiddenOutOfScopeEdges += 1;
      continue;
    }
    const srcId = srcInVisible ? srcKnownId : `ghost:${String(e.sourcePath || e.sourceConceptId || "source")}`;
    const dstId = dstInVisible ? dstKnownId : `ghost:${String(e.targetPath || e.targetConceptId || "target")}`;
    if (!srcInVisible) {
      pushNode({
        id: srcId,
        label: String(e.sourcePath || e.sourceConceptId || "source"),
        type: "external",
        path: "",
        ref: "",
        description: "",
        ghost: true,
        targetPath: e.sourcePath ? String(e.sourcePath) : null,
        conceptKey: null
      });
    }
    if (!dstInVisible) {
      pushNode({
        id: dstId,
        label: externalTarget ? String(e.label || e.targetResource || "external") : String(e.targetPath || e.targetConceptId || "target"),
        type: "external",
        path: "",
        ref: "",
        description: externalTarget ? String(e.targetResource || "") : "",
        ghost: true,
        targetPath: e.targetPath ? String(e.targetPath) : null,
        externalUrl: externalTarget ? String(e.targetResource) : null,
        conceptKey: null
      });
    }
    const dedupeKey = srcId + "::" + dstId + "::" + edgeType;
    if (edgeKeys.has(dedupeKey)) continue;
    edgeKeys.add(dedupeKey);
    edges.push({
      id: `e-${edges.length}`,
      source: srcId,
      target: dstId,
      edgeType,
      label: e.label ? String(e.label) : edgeType,
      weight: 1
    });
  }
  return {
    mode: "links",
    nodes,
    edges,
    types,
    edgeTypes,
    stats: {
      totalLinks: rawEdges.length,
      shownLinks: edges.length,
      hiddenLinks: rawEdges.length - edges.length,
      hiddenOutOfScopeLinks: hiddenOutOfScopeEdges,
      hiddenExternalLinks: hiddenExternalEdges,
      selfLoopLinks: selfLoopEdges,
      hiddenFilterLinks: hiddenByFilterEdges,
      outOfScopeTargetsHidden: showOutOfScope ? 0 : hiddenOutOfScopeNodeIds.size,
      ghostNodeCount: nodes.filter((n) => n.ghost).length
    }
  };
}
function buildConceptMapGraph(discovery, options = {}) {
  const maxNodes = Number.isFinite(options.maxNodes) && options.maxNodes > 0 ? options.maxNodes : 80;
  const d = discovery || {};
  const top = Array.isArray(d.topConcepts) ? d.topConcepts : [];
  const catalog = Array.isArray(d.catalog) ? d.catalog : [];
  const seeds = top.length > 0 ? top : catalog.slice(0, 12);
  const rawEdges = Array.isArray(d.conceptEdges) ? d.conceptEdges : [];
  const byKey = /* @__PURE__ */ new Map();
  for (const c of [...top, ...catalog]) {
    if (!c) continue;
    const key = String(c.key || c.label || "");
    if (key && !byKey.has(key)) byKey.set(key, c);
    const label = String(c.label || "");
    if (label && !byKey.has(label)) byKey.set(label, c);
  }
  const included = /* @__PURE__ */ new Map();
  for (const c of seeds) {
    if (included.size >= maxNodes) break;
    const id = String(c.key || c.label || "");
    if (id && !included.has(id)) included.set(id, c);
  }
  for (const e of rawEdges) {
    if (included.size >= maxNodes) break;
    for (const endpoint of [e?.source, e?.target]) {
      if (included.size >= maxNodes) break;
      const key = String(endpoint ?? "");
      if (!key || included.has(key)) continue;
      const found = byKey.get(key);
      if (found) {
        included.set(String(found.key || found.label || key), found);
      }
    }
  }
  for (const c of catalog) {
    if (included.size >= maxNodes) break;
    const id = String(c?.key || c?.label || "");
    if (id && !included.has(id)) {
      const touched = rawEdges.some((e) => String(e?.source) === id || String(e?.target) === id || String(e?.source) === c.label || String(e?.target) === c.label);
      if (touched) included.set(id, c);
    }
  }
  const aliasToId = /* @__PURE__ */ new Map();
  for (const [id, c] of included) {
    aliasToId.set(id, id);
    if (c.label && !aliasToId.has(String(c.label))) aliasToId.set(String(c.label), id);
    if (c.key && !aliasToId.has(String(c.key))) aliasToId.set(String(c.key), id);
  }
  const nodes = [];
  for (const [id, c] of included) {
    nodes.push({
      id,
      label: String(c.label || c.key || id),
      type: "concept",
      path: Array.isArray(c.pagePaths) && c.pagePaths[0] ? String(c.pagePaths[0]) : "",
      ref: "",
      description: "",
      ghost: false,
      targetPath: null,
      conceptKey: id,
      pageCount: Number(c.pageCount ?? 0),
      score: c.score != null ? Number(c.score) : void 0,
      pagePaths: Array.isArray(c.pagePaths) ? c.pagePaths.map(String) : [],
      tags: []
    });
  }
  const edges = [];
  for (let i = 0; i < rawEdges.length; i++) {
    const e = rawEdges[i] || {};
    const s = aliasToId.get(String(e.source ?? ""));
    const t = aliasToId.get(String(e.target ?? ""));
    if (!s || !t || s === t) continue;
    edges.push({
      id: `ce-${i}`,
      source: s,
      target: t,
      edgeType: String(e.relation || "cooccurs"),
      label: e.relation ? String(e.relation) : "",
      weight: Math.max(0.5, Number(e.weight) || 1)
    });
  }
  return {
    mode: "concepts",
    nodes,
    edges,
    types: ["concept"],
    edgeTypes: [],
    stats: {
      totalLinks: rawEdges.length,
      shownLinks: edges.length,
      hiddenLinks: Math.max(0, rawEdges.length - edges.length),
      hiddenOutOfScopeLinks: 0,
      hiddenFilterLinks: 0,
      outOfScopeTargetsHidden: 0,
      ghostNodeCount: 0
    }
  };
}
function computeForceLayout(nodes, edges, seed = 0) {
  const n = Array.isArray(nodes) ? nodes.length : 0;
  const result = {};
  if (n === 0) return result;
  const xs = new Float64Array(n);
  const ys = new Float64Array(n);
  const dxs = new Float64Array(n);
  const dys = new Float64Array(n);
  const goldenAngle = Math.PI * (3 - Math.sqrt(5));
  const hash = (str) => {
    let h = 2166136261;
    const s = String(str);
    for (let i = 0; i < s.length; i++) {
      h ^= s.charCodeAt(i);
      h = Math.imul(h, 16777619);
    }
    return h >>> 0;
  };
  for (let i = 0; i < n; i++) {
    const jitter = (hash(nodes[i]?.id) % 1e3 / 1e3 - 0.5) * 0.5;
    const angle = i * goldenAngle + seed * 0.9 + jitter;
    const radius = 95 + 42 * Math.sqrt(i);
    xs[i] = Math.cos(angle) * radius;
    ys[i] = Math.sin(angle) * radius;
  }
  const idxById = /* @__PURE__ */ new Map();
  nodes.forEach((node2, i) => idxById.set(node2.id, i));
  const links = [];
  for (const e of Array.isArray(edges) ? edges : []) {
    const s = idxById.get(e.source);
    const t = idxById.get(e.target);
    if (s === void 0 || t === void 0 || s === t) continue;
    links.push([s, t, Math.max(0.4, Math.min(4, e.weight || 1))]);
  }
  const K = 175;
  const iterations = n <= 90 ? 280 : n <= 180 ? 190 : n <= 320 ? 120 : 80;
  const collisionMin = 96;
  for (let iter = 0; iter < iterations; iter++) {
    const alpha = 1 - iter / iterations;
    dxs.fill(0);
    dys.fill(0);
    for (let i = 0; i < n; i++) {
      for (let j = i + 1; j < n; j++) {
        let dx = xs[i] - xs[j];
        let dy = ys[i] - ys[j];
        let d2 = dx * dx + dy * dy;
        if (d2 < 0.01) {
          dx = (i % 2 === 0 ? 1 : -1) * (0.5 + i * 0.1);
          dy = (j % 2 === 0 ? 1 : -1) * (0.5 + j * 0.1);
          d2 = dx * dx + dy * dy;
        }
        const d = Math.sqrt(d2);
        if (d > 1800) continue;
        let push2 = K * K / Math.max(d, 24) * 0.06 * alpha;
        if (d < collisionMin) push2 += (collisionMin - d) * 0.45 * alpha;
        push2 = Math.min(push2, 28);
        const ux = dx / d;
        const uy = dy / d;
        dxs[i] += ux * push2;
        dys[i] += uy * push2;
        dxs[j] -= ux * push2;
        dys[j] -= uy * push2;
      }
    }
    for (const [s, t, weight] of links) {
      const dx = xs[t] - xs[s];
      const dy = ys[t] - ys[s];
      const d = Math.sqrt(dx * dx + dy * dy) || 0.01;
      const targetLen = K * (weight > 1 ? Math.max(0.8, 1.2 - weight * 0.08) : 1);
      const pull = Math.max(-22, Math.min(22, (d - targetLen) * 0.08 * Math.sqrt(weight) * alpha));
      const ux = dx / d;
      const uy = dy / d;
      dxs[s] += ux * pull;
      dys[s] += uy * pull;
      dxs[t] -= ux * pull;
      dys[t] -= uy * pull;
    }
    const maxStep = Math.max(2, 22 * alpha);
    for (let i = 0; i < n; i++) {
      dxs[i] -= xs[i] * 0.025 * alpha;
      dys[i] -= ys[i] * 0.025 * alpha;
      const mag = Math.sqrt(dxs[i] * dxs[i] + dys[i] * dys[i]) || 1;
      const scale = mag > maxStep ? maxStep / mag : 1;
      xs[i] += dxs[i] * scale;
      ys[i] += dys[i] * scale;
    }
  }
  for (let i = 0; i < n; i++) {
    result[nodes[i].id] = { x: Math.round(xs[i] * 10) / 10, y: Math.round(ys[i] * 10) / 10 };
  }
  return result;
}
function buildAskPrompt(t, mode, context, question) {
  if (!context) return "";
  const q = String(question || "").trim();
  const lines = [];
  if (context.isHostKb || String(context.citeRef || "").startsWith("kb://")) {
    const kbRef = context.navRef && String(context.navRef).startsWith("kb://") ? context.navRef : String(context.citeRef || "");
    lines.push(t("promptKbIntro"));
    lines.push("");
    lines.push(`${t("promptKbRefLabel")} ${kbRef}`);
    if (context.sha256) lines.push(`${t("promptKbShaLabel")} ${context.sha256}`);
    const filePath = context.sourcePath || context.path;
    if (filePath) lines.push(`${t("promptKbFileLabel")} ${filePath}`);
    if (context.title) lines.push(`${t("promptSourceLabel")} ${context.title}${context.base ? ` (${context.base})` : ""}`);
    if (mode === "selection" && context.selectionText) {
      const clipped = context.selectionText.length > 1500 ? context.selectionText.slice(0, 1500) + "\u2026" : context.selectionText;
      lines.push("");
      lines.push(`${t("promptSelectionLead")}`);
      lines.push(`> ${clipped.split("\n").join("\n> ")}`);
    }
    lines.push("");
    lines.push(`${t("promptQuestionLead")}`);
    lines.push(q || t("promptDefaultAskKb"));
    return lines.join("\n");
  }
  if (mode === "edit") lines.push(t("promptEditIntro"));
  else lines.push(t("promptRoleLine"));
  lines.push("");
  lines.push(`${t("promptCitationLabel")} ${context.citeRef}`);
  if (context.navRef && context.navRef !== context.citeRef) lines.push(`${t("promptNavRefLabel")} ${context.navRef}`);
  if (context.title) lines.push(`${t("promptSourceLabel")} ${context.title}${context.base ? ` (${context.base})` : ""}`);
  if (context.isMemory) lines.push(t("promptProvisionalNote"));
  if (mode === "selection" && context.selectionText) {
    const clipped = context.selectionText.length > 1500 ? context.selectionText.slice(0, 1500) + "\u2026" : context.selectionText;
    lines.push("");
    lines.push(`${t("promptSelectionLead")}`);
    lines.push(`> ${clipped.split("\n").join("\n> ")}`);
  }
  lines.push("");
  if (mode === "edit") {
    lines.push(`${t("promptEditLead")}`);
    lines.push(q || t("promptDefaultEdit"));
  } else {
    lines.push(`${t("promptQuestionLead")}`);
    lines.push(q || t("promptDefaultAsk"));
  }
  return lines.join("\n");
}

// src/client/components.tsx
var import_jsx_runtime = require("react/jsx-runtime");
var ICON_PATHS = {
  book: /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M4 4.5C6.8 3.6 9.6 3.8 12 5.2c2.4-1.4 5.2-1.6 8-.7v14.3c-2.8-.9-5.6-.7-8 .7-2.4-1.4-5.2-1.6-8-.7V4.5z" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M12 5.2v14.3" })
  ] }),
  folder: /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M3 6.5A1.5 1.5 0 0 1 4.5 5h4l2 2h9A1.5 1.5 0 0 1 21 8.5v9A1.5 1.5 0 0 1 19.5 19h-15A1.5 1.5 0 0 1 3 17.5v-11z" }),
  "folder-open": /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M3 8V6.5A1.5 1.5 0 0 1 4.5 5h4l2 2h8.5A1.5 1.5 0 0 1 20.5 8.5V10M2.8 18l2-7.5A1.5 1.5 0 0 1 6.3 9.5H21a.8.8 0 0 1 .77 1.02l-2.1 6.5a1.5 1.5 0 0 1-1.42 1H4.2A1.5 1.5 0 0 1 2.8 18z" }),
  file: /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M6 3.5h8l4 4V20a.5.5 0 0 1-.5.5h-11A.5.5 0 0 1 6 20V3.5z" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M14 3.5V8h4" })
  ] }),
  "chevron-right": /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "m9 6 6 6-6 6" }),
  "chevron-down": /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "m6 9 6 6 6-6" }),
  search: /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("circle", { cx: "11", cy: "11", r: "6.5" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "m16 16 4.5 4.5" })
  ] }),
  close: /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M6 6l12 12M18 6L6 18" }),
  "arrow-left": /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M19 12H5m6-6-6 6 6 6" }),
  "arrow-right": /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M5 12h14m-6-6 6 6-6 6" }),
  home: /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "m3.5 10.5 8.5-7 8.5 7" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M5.5 9v11h13V9M10 20v-6h4v6" })
  ] }),
  copy: /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("rect", { x: "8.5", y: "8.5", width: "11", height: "11", rx: "1.8" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M15.5 8.5V5.8A1.3 1.3 0 0 0 14.2 4.5H5.8A1.3 1.3 0 0 0 4.5 5.8v8.4a1.3 1.3 0 0 0 1.3 1.3h2.7" })
  ] }),
  check: /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "m5 12.5 4.5 4.5L19 7.5" }),
  external: /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M14 4h6v6M20 4l-9 9" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M19 14v5.5a.5.5 0 0 1-.5.5h-14a.5.5 0 0 1-.5-.5v-14a.5.5 0 0 1 .5-.5H10" })
  ] }),
  refresh: /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M20 11a8 8 0 0 0-14.3-4.9L3.5 8.5M3.5 3.8v4.7h4.7" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M4 13a8 8 0 0 0 14.3 4.9l2.2-2.4m0 4.7v-4.7h-4.7" })
  ] }),
  graph: /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("circle", { cx: "6", cy: "6", r: "2.5" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("circle", { cx: "18", cy: "7", r: "2.5" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("circle", { cx: "12", cy: "18", r: "2.5" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "m8.3 7 7.3-.6M7.4 8.3l3.5 7.4m6-7.2-3.8 7.1" })
  ] }),
  info: /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("circle", { cx: "12", cy: "12", r: "8.5" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M12 11v5.5M12 7.8v.2" })
  ] }),
  alert: /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M12 3.8 2.8 19.5h18.4L12 3.8z" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M12 9.5v4.5M12 17.2v.2" })
  ] }),
  "panel-left": /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("rect", { x: "3.5", y: "4.5", width: "17", height: "15", rx: "2" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M9.5 4.5v15" })
  ] }),
  "panel-left-close": /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("rect", { x: "3.5", y: "4.5", width: "17", height: "15", rx: "2" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M9.5 4.5v15M15 9.5l-2.5 2.5 2.5 2.5" })
  ] }),
  link: /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(import_jsx_runtime.Fragment, { children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M10 13.5a4 4 0 0 0 5.7.2l3-3a4 4 0 0 0-5.6-5.6l-1.2 1.2" }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M14 10.5a4 4 0 0 0-5.7-.2l-3 3a4 4 0 0 0 5.6 5.6l1.2-1.2" })
  ] }),
  list: /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M8 6h12M8 12h12M8 18h12M3.5 6h.2M3.5 12h.2M3.5 18h.2" }),
  plus: /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M12 5v14M5 12h14" }),
  minus: /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M5 12h14" }),
  chat: /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M4 5.5A1.5 1.5 0 0 1 5.5 4h13A1.5 1.5 0 0 1 20 5.5v10a1.5 1.5 0 0 1-1.5 1.5H9l-5 3.5v-15z" }),
  pin: /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M9 4h6l-1 5 3 3v1H7v-1l3-3-1-5zm3 9v7" }),
  filter: /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "M4 6h16l-6.2 7.2V19l-3.6-2v-3.8L4 6z" }),
  star: /* @__PURE__ */ (0, import_jsx_runtime.jsx)("path", { d: "m12 4 2.4 4.9 5.4.8-3.9 3.8.9 5.4L12 16.3 7.2 18.9l.9-5.4-3.9-3.8 5.4-.8L12 4z" })
};
function Icon({ name: name2, size = 16, className }) {
  return /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
    "svg",
    {
      width: size,
      height: size,
      viewBox: "0 0 24 24",
      fill: "none",
      stroke: "currentColor",
      strokeWidth: 1.7,
      strokeLinecap: "round",
      strokeLinejoin: "round",
      className,
      "aria-hidden": "true",
      focusable: "false",
      children: ICON_PATHS[name2]
    }
  );
}
function Badge({ variant = "neutral", children, title, className }) {
  return /* @__PURE__ */ (0, import_jsx_runtime.jsx)("span", { className: `kbx-badge kbx-badge-${variant}${className ? " " + className : ""}`, title, children });
}
function Spinner({ label, size = 14, className }) {
  return /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
    "span",
    {
      role: "status",
      "aria-label": label,
      className: `kbx-spinner${className ? " " + className : ""}`,
      style: { width: size, height: size }
    }
  );
}
var Button = import_react.default.forwardRef(function Button2(props, ref) {
  const { variant = "default", size = "md", loading = false, loadingLabel, leftIcon, className, children, disabled, ...rest } = props;
  const cls = [
    "kbx-btn",
    size === "sm" ? "kbx-btn-sm" : "kbx-btn-md",
    variant !== "default" ? `kbx-btn-${variant}` : "",
    className || ""
  ].filter(Boolean).join(" ");
  const spinnerLabel = loadingLabel || (typeof children === "string" && children ? children : "\u2026");
  return /* @__PURE__ */ (0, import_jsx_runtime.jsxs)("button", { ref, type: "button", className: cls, disabled: disabled || loading, "aria-busy": loading || void 0, ...rest, children: [
    loading ? /* @__PURE__ */ (0, import_jsx_runtime.jsx)(Spinner, { label: spinnerLabel, size: 12 }) : leftIcon ? /* @__PURE__ */ (0, import_jsx_runtime.jsx)(Icon, { name: leftIcon, size: size === "sm" ? 13 : 14 }) : null,
    children !== void 0 && children !== null ? /* @__PURE__ */ (0, import_jsx_runtime.jsx)("span", { children }) : null
  ] });
});
var IconButton = import_react.default.forwardRef(function IconButton2(props, ref) {
  const { icon, label, size = 15, className, ...rest } = props;
  return /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
    "button",
    {
      ref,
      type: "button",
      className: `kbx-icon-btn${className ? " " + className : ""}`,
      title: label,
      "aria-label": label,
      ...rest,
      children: /* @__PURE__ */ (0, import_jsx_runtime.jsx)(Icon, { name: icon, size })
    }
  );
});
function EmptyState({ title, hint, actionLabel, onAction, actionLoading = false, actions, icon = "search" }) {
  return /* @__PURE__ */ (0, import_jsx_runtime.jsxs)("div", { className: "kbx-empty", children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("div", { className: "kbx-empty-icon", children: /* @__PURE__ */ (0, import_jsx_runtime.jsx)(Icon, { name: icon, size: 28 }) }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("div", { className: "kbx-empty-title", children: title }),
    hint ? /* @__PURE__ */ (0, import_jsx_runtime.jsx)("div", { className: "kbx-empty-hint", children: hint }) : null,
    actions ? /* @__PURE__ */ (0, import_jsx_runtime.jsx)("div", { className: "kbx-empty-actions", children: actions }) : null,
    !actions && actionLabel && onAction ? /* @__PURE__ */ (0, import_jsx_runtime.jsx)("div", { className: "kbx-empty-actions", children: /* @__PURE__ */ (0, import_jsx_runtime.jsx)(Button, { variant: "primary", size: "sm", onClick: onAction, loading: actionLoading, children: actionLabel }) }) : null
  ] });
}
function ErrorBanner({ message, onRetry, retryLabel, onDismiss, dismissLabel, tone = "error" }) {
  return /* @__PURE__ */ (0, import_jsx_runtime.jsxs)("div", { className: `kbx-banner ${tone === "warn" ? "kbx-banner-warn" : "kbx-banner-error"}`, role: tone === "error" ? "alert" : void 0, children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)("div", { className: "kbx-banner-body", children: message }),
    /* @__PURE__ */ (0, import_jsx_runtime.jsxs)("div", { className: "kbx-row", children: [
      onRetry && retryLabel ? /* @__PURE__ */ (0, import_jsx_runtime.jsx)(Button, { size: "sm", onClick: onRetry, children: retryLabel }) : null,
      onDismiss ? /* @__PURE__ */ (0, import_jsx_runtime.jsx)(IconButton, { icon: "close", label: dismissLabel || retryLabel || "\xD7", onClick: onDismiss, size: 13 }) : null
    ] })
  ] });
}
async function copyTextToClipboard(text4, scopeEl) {
  if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
    try {
      await navigator.clipboard.writeText(text4);
      return true;
    } catch {
    }
  }
  try {
    const ta = document.createElement("textarea");
    ta.value = text4;
    ta.setAttribute("readonly", "");
    ta.style.position = "fixed";
    ta.style.top = "-1000px";
    ta.style.opacity = "0";
    const host = scopeEl?.closest(".kbx-root") || scopeEl?.parentElement || document.documentElement;
    host.appendChild(ta);
    ta.focus();
    ta.select();
    const ok3 = document.execCommand("copy");
    host.removeChild(ta);
    return ok3;
  } catch {
    return false;
  }
}
function CopyButton({ text: text4, label, copiedLabel, title, size = "sm", variant = "ghost", iconOnly = false, onCopied }) {
  const [copied, setCopied] = (0, import_react.useState)(false);
  const timerRef = (0, import_react.useRef)(null);
  const spanRef = (0, import_react.useRef)(null);
  (0, import_react.useEffect)(() => () => {
    if (timerRef.current) clearTimeout(timerRef.current);
  }, []);
  const handleClick = async (e) => {
    e.preventDefault();
    e.stopPropagation();
    const ok3 = await copyTextToClipboard(text4, spanRef.current);
    if (timerRef.current) clearTimeout(timerRef.current);
    setCopied(ok3);
    if (ok3) {
      timerRef.current = setTimeout(() => setCopied(false), 1500);
    }
    onCopied?.(ok3);
  };
  return /* @__PURE__ */ (0, import_jsx_runtime.jsxs)("span", { ref: spanRef, className: "kbx-row", style: { display: "inline-flex" }, onClick: (e) => e.stopPropagation(), children: [
    iconOnly ? /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
      IconButton,
      {
        icon: copied ? "check" : "copy",
        label: title || label,
        size: 14,
        onClick: handleClick,
        "aria-live": "polite"
      }
    ) : /* @__PURE__ */ (0, import_jsx_runtime.jsx)(Button, { size, variant, onClick: handleClick, title: title || label, leftIcon: copied ? "check" : "copy", children: copied ? copiedLabel : label }),
    copied && iconOnly ? /* @__PURE__ */ (0, import_jsx_runtime.jsx)("span", { className: "kbx-sr-only", "aria-live": "polite", children: copiedLabel }) : null
  ] });
}
var FOCUSABLE_SELECTOR = [
  "a[href]",
  "button:not([disabled])",
  "input:not([disabled])",
  "select:not([disabled])",
  "textarea:not([disabled])",
  '[tabindex]:not([tabindex="-1"])'
].join(",");
function Modal({ open, title, onClose, children, footer, wide = false, closeLabel }) {
  const dialogRef = (0, import_react.useRef)(null);
  const restoreFocusRef = (0, import_react.useRef)(null);
  const onCloseRef = (0, import_react.useRef)(onClose);
  onCloseRef.current = onClose;
  const titleId = (0, import_react.useId)();
  (0, import_react.useEffect)(() => {
    if (!open) return;
    restoreFocusRef.current = typeof document !== "undefined" ? document.activeElement : null;
    const dialog = dialogRef.current;
    const focusTimer = setTimeout(() => {
      if (!dialog) return;
      const auto = dialog.querySelector("[data-autofocus]");
      const firstInput = dialog.querySelector("input:not([disabled]), textarea:not([disabled]), select:not([disabled])");
      const firstAny = dialog.querySelector(FOCUSABLE_SELECTOR);
      const target = auto || firstInput || firstAny || dialog;
      target.focus?.();
    }, 0);
    const onKeyDown = (e) => {
      if (e.key === "Escape") {
        e.preventDefault();
        e.stopPropagation();
        onCloseRef.current();
        return;
      }
      if (e.key === "Tab" && dialog) {
        const nodes = Array.from(dialog.querySelectorAll(FOCUSABLE_SELECTOR)).filter((n) => n.offsetParent !== null || n === document.activeElement);
        if (nodes.length === 0) {
          e.preventDefault();
          dialog.focus();
          return;
        }
        const first = nodes[0];
        const last = nodes[nodes.length - 1];
        const active = document.activeElement;
        if (e.shiftKey && (active === first || !dialog.contains(active))) {
          e.preventDefault();
          last.focus();
        } else if (!e.shiftKey && (active === last || !dialog.contains(active))) {
          e.preventDefault();
          first.focus();
        }
      }
    };
    document.addEventListener("keydown", onKeyDown, true);
    return () => {
      clearTimeout(focusTimer);
      document.removeEventListener("keydown", onKeyDown, true);
      const prev = restoreFocusRef.current;
      if (prev && prev.isConnected) {
        setTimeout(() => {
          try {
            prev.focus();
          } catch {
          }
        }, 0);
      }
    };
  }, [open]);
  if (!open) return null;
  return /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
    "div",
    {
      className: "kbx-modal-backdrop",
      onMouseDown: (e) => {
        if (e.target === e.currentTarget) onClose();
      },
      children: /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(
        "div",
        {
          ref: dialogRef,
          className: `kbx-modal${wide ? " kbx-modal-wide" : ""}`,
          role: "dialog",
          "aria-modal": "true",
          "aria-labelledby": titleId,
          tabIndex: -1,
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime.jsxs)("div", { className: "kbx-modal-head", children: [
              /* @__PURE__ */ (0, import_jsx_runtime.jsx)("h2", { className: "kbx-modal-title", id: titleId, children: title }),
              /* @__PURE__ */ (0, import_jsx_runtime.jsx)(IconButton, { icon: "close", label: closeLabel, onClick: onClose })
            ] }),
            /* @__PURE__ */ (0, import_jsx_runtime.jsx)("div", { className: "kbx-modal-body", children }),
            footer ? /* @__PURE__ */ (0, import_jsx_runtime.jsx)("div", { className: "kbx-modal-foot", children: footer }) : null
          ]
        }
      )
    }
  );
}
function HighlightedText({ text: text4, terms }) {
  const segs = highlightSegments(text4, terms);
  return /* @__PURE__ */ (0, import_jsx_runtime.jsx)(import_jsx_runtime.Fragment, { children: segs.map((seg, i) => seg.mark ? /* @__PURE__ */ (0, import_jsx_runtime.jsx)("mark", { children: seg.text }, i) : /* @__PURE__ */ (0, import_jsx_runtime.jsx)(import_react.default.Fragment, { children: seg.text }, i)) });
}

// src/client/LeftNav.tsx
var import_react2 = require("react");
var import_jsx_runtime2 = require("react/jsx-runtime");
function isDirEntry(e) {
  const t = String(e.type || "").toLowerCase();
  return t === "dir" || t === "directory" || t === "folder";
}
function sortEntries(entries) {
  return [...entries].sort((a, b) => {
    const ad = isDirEntry(a) ? 0 : 1;
    const bd = isDirEntry(b) ? 0 : 1;
    if (ad !== bd) return ad - bd;
    return a.name.localeCompare(b.name);
  });
}
function LeftNav(props) {
  const { t } = props;
  const libraryBases = (0, import_react2.useMemo)(() => props.overviewBases.filter((b) => b.cls !== "memory"), [props.overviewBases]);
  const memoryBases = (0, import_react2.useMemo)(() => props.overviewBases.filter((b) => b.cls === "memory"), [props.overviewBases]);
  const [dirs, setDirs] = (0, import_react2.useState)({});
  const [expandedDirs, setExpandedDirs] = (0, import_react2.useState)({});
  const [fileFilter, setFileFilter] = (0, import_react2.useState)("");
  const [debouncedFilter, setDebouncedFilter] = (0, import_react2.useState)("");
  const [flat, setFlat] = (0, import_react2.useState)({});
  const [unresolvedMap, setUnresolvedMap] = (0, import_react2.useState)({});
  const [showAllUnresolved, setShowAllUnresolved] = (0, import_react2.useState)(false);
  const [expandedConcept, setExpandedConcept] = (0, import_react2.useState)(null);
  const [syncing, setSyncing] = (0, import_react2.useState)(false);
  (0, import_react2.useEffect)(() => {
    if (!props.treeRefreshToken || !props.selectedBase) return;
    void loadDir(props.selectedBase, "", 0, false);
    setFlat((prev) => {
      const next = { ...prev };
      delete next[props.selectedBase];
      return next;
    });
  }, [props.treeRefreshToken]);
  const [kbFilter, setKbFilter] = (0, import_react2.useState)("");
  const [kbSort, setKbSort] = (0, import_react2.useState)("title");
  const [clustersOpen, setClustersOpen] = (0, import_react2.useState)(true);
  const dirKey = (kb, path2) => `${kb}
${path2}`;
  const loadDir = (0, import_react2.useCallback)(async (kbName, path2, offset = 0, append = false) => {
    const key = dirKey(kbName, path2);
    setDirs((prev) => ({
      ...prev,
      [key]: {
        entries: append && prev[key] ? prev[key].entries : prev[key]?.entries || [],
        total: prev[key]?.total ?? 0,
        loading: true,
        loaded: prev[key]?.loaded ?? false,
        error: void 0
      }
    }));
    try {
      const res = await api.pagesDir(kbName, path2, offset, 300);
      setDirs((prev) => {
        const old = append ? prev[key]?.entries || [] : [];
        const seen = new Set(old.map((e) => e.path));
        const merged = [...old, ...res.entries.filter((e) => !seen.has(e.path))];
        return {
          ...prev,
          [key]: {
            entries: merged,
            total: typeof res.total === "number" ? res.total : merged.length,
            loading: false,
            loaded: true
          }
        };
      });
    } catch (err) {
      if (isAbortError(err)) return;
      const msg = err instanceof Error ? err.message : String(err);
      setDirs((prev) => ({
        ...prev,
        [key]: {
          entries: prev[key]?.entries || [],
          total: prev[key]?.total || 0,
          loading: false,
          loaded: prev[key]?.loaded || false,
          error: msg
        }
      }));
    }
  }, []);
  (0, import_react2.useEffect)(() => {
    if (!props.selectedBase || props.sourceTab !== "libraries" || props.libSubView !== "files") return;
    const key = dirKey(props.selectedBase, "");
    setDirs((prev) => {
      if (prev[key]?.loaded || prev[key]?.loading) return prev;
      return prev;
    });
    if (!dirs[key]?.loaded && !dirs[key]?.loading) {
      void loadDir(props.selectedBase, "", 0, false);
    }
  }, [props.selectedBase, props.sourceTab, props.libSubView, loadDir]);
  (0, import_react2.useEffect)(() => {
    const timer = setTimeout(() => setDebouncedFilter(fileFilter), 250);
    return () => clearTimeout(timer);
  }, [fileFilter]);
  (0, import_react2.useEffect)(() => {
    const q = debouncedFilter.trim();
    const kb = props.selectedBase;
    if (!q || !kb) return;
    setFlat((prev) => {
      if (prev[kb]?.loaded || prev[kb]?.loading) return prev;
      return prev;
    });
    if (!flat[kb]?.loaded && !flat[kb]?.loading) {
      setFlat((prev) => ({
        ...prev,
        [kb]: { files: prev[kb]?.files || [], truncated: prev[kb]?.truncated || false, loading: true, loaded: false }
      }));
      api.pagesFlat(kb, 2e3).then((res) => {
        setFlat((prev) => ({
          ...prev,
          [kb]: { files: res.files || [], truncated: Boolean(res.truncated), loading: false, loaded: true }
        }));
      }).catch((err) => {
        setFlat((prev) => ({
          ...prev,
          [kb]: { files: prev[kb]?.files || [], truncated: false, loading: false, loaded: false, error: err instanceof Error ? err.message : String(err) }
        }));
      });
    }
  }, [debouncedFilter, props.selectedBase, flat]);
  (0, import_react2.useEffect)(() => {
    const kb = props.selectedBase;
    if (!kb || props.sourceTab !== "libraries" || props.libSubView !== "links") return;
    const entry = unresolvedMap[kb];
    if (entry?.data || entry?.loading) return;
    setUnresolvedMap((prev) => ({ ...prev, [kb]: { ...prev[kb], loading: true, error: void 0 } }));
    api.unresolved(kb, 300).then((res) => setUnresolvedMap((prev) => ({ ...prev, [kb]: { data: res, loading: false } }))).catch((err) => setUnresolvedMap((prev) => ({ ...prev, [kb]: { loading: false, error: err instanceof Error ? err.message : String(err) } })));
  }, [props.selectedBase, props.sourceTab, props.libSubView, unresolvedMap]);
  (0, import_react2.useEffect)(() => {
    const kb = props.selectedBase;
    if (!kb || props.sourceTab !== "libraries" || props.libSubView !== "start") return;
    const cached = props.orientCache[kb];
    if (!cached?.data && !cached?.loading && !cached?.error) props.onEnsureOrient(kb);
  }, [props.selectedBase, props.sourceTab, props.libSubView, props.orientCache, props.onEnsureOrient]);
  (0, import_react2.useEffect)(() => {
    setExpandedConcept(null);
  }, [props.selectedBase]);
  const toggleDir = (path2) => {
    const kb = props.selectedBase;
    if (!kb) return;
    const key = `${kb}::${path2}`;
    const next = !expandedDirs[key];
    setExpandedDirs((prev) => ({ ...prev, [key]: next }));
    if (next) {
      const st = dirs[dirKey(kb, path2)];
      if (!st?.loaded && !st?.loading) void loadDir(kb, path2, 0, false);
    }
  };
  const handleSyncClick = async () => {
    if (!props.selectedBase || syncing) return;
    setSyncing(true);
    try {
      await props.onSyncBase(props.selectedBase);
    } finally {
      setSyncing(false);
    }
  };
  const renderTreeLevel = (kbName, path2, depth) => {
    const st = dirs[dirKey(kbName, path2)];
    if (!st && path2 !== "") return null;
    const entries = sortEntries(st?.entries || []);
    return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { role: path2 === "" ? void 0 : "group", children: entries.map((entry) => {
      if (isDirEntry(entry)) {
        const expKey = `${kbName}::${entry.path}`;
        const expanded = Boolean(expandedDirs[expKey]);
        const childKey = dirKey(kbName, entry.path);
        const childState = dirs[childKey];
        return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { children: [
          /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
            "button",
            {
              type: "button",
              className: "kbx-tree-row",
              "aria-expanded": expanded,
              "aria-label": expanded ? t("collapseDir", { name: entry.name }) : t("expandDir", { name: entry.name }),
              title: entry.path,
              style: { paddingLeft: 6 + depth * 14 },
              onClick: () => toggleDir(entry.path),
              children: [
                /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-chevron", children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Icon, { name: expanded ? "chevron-down" : "chevron-right", size: 13 }) }),
                /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-row-icon", children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Icon, { name: expanded ? "folder-open" : "folder", size: 14 }) }),
                /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-dir-label", children: entry.name }),
                childState?.loading ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Spinner, { label: t("loading"), size: 11 }) : null
              ]
            }
          ),
          expanded ? /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { children: [
            childState?.error ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { style: { paddingLeft: 18 + depth * 14, paddingRight: 8 }, children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
              ErrorBanner,
              {
                message: childState.error,
                tone: "warn",
                onRetry: () => void loadDir(kbName, entry.path, 0, false),
                retryLabel: t("retry")
              }
            ) }) : null,
            childState?.loaded && childState.entries.length === 0 && !childState.loading ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted", style: { padding: "3px 8px 3px", marginLeft: 18 + depth * 14 }, children: t("emptyDirectory") }) : null,
            renderTreeLevel(kbName, entry.path, depth + 1),
            childState && childState.entries.length < childState.total ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { style: { marginLeft: 22 + depth * 14, padding: "2px 0 4px" }, children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
              Button,
              {
                size: "sm",
                variant: "ghost",
                loading: childState.loading,
                loadingLabel: t("loading"),
                onClick: () => void loadDir(kbName, entry.path, childState.entries.length, true),
                children: t("loadMore")
              }
            ) }) : null
          ] }) : null
        ] }, entry.path);
      }
      const isActive = props.activePagePath === entry.path && props.activeBase === kbName;
      return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
        "button",
        {
          type: "button",
          className: `kbx-tree-row${isActive ? " kbx-tree-row-active" : ""}`,
          "aria-current": isActive ? "page" : void 0,
          "aria-label": t("openPageLabel", { name: entry.name }),
          title: entry.path,
          style: { paddingLeft: 24 + depth * 14 },
          onClick: () => props.onOpenPage(kbName, entry.path),
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-row-icon", children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Icon, { name: "file", size: 13 }) }),
            /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-file-label", children: stripMdExt(entry.name) })
          ]
        },
        entry.path
      );
    }) });
  };
  const renderFilesView = () => {
    const kb = props.selectedBase;
    if (!kb) {
      return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(EmptyState, { title: t("selectBaseHint"), icon: "folder" });
    }
    const rootState = dirs[dirKey(kb, "")];
    const flatState = flat[kb];
    const hasFilter = debouncedFilter.trim().length > 0;
    if (hasFilter) {
      if (flatState?.loading && !flatState?.loaded) {
        return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-empty", children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Spinner, { label: t("loading"), size: 18 }) });
      }
      if (flatState?.error) {
        return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { style: { padding: 8 }, children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(ErrorBanner, { message: flatState.error, retryLabel: t("retry"), onRetry: () => {
          setFlat((prev) => {
            const next = { ...prev };
            delete next[kb];
            return next;
          });
        } }) });
      }
      const res = filterFlatFiles(flatState?.files || [], debouncedFilter, 200);
      return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-small kbx-muted", style: { padding: "6px 8px" }, children: [
          res.limitReached ? t("matchingFilesTruncated", { shown: res.items.length, count: res.totalMatches }) : t("matchingFiles", { count: res.totalMatches }),
          flatState?.truncated ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { children: t("flatIndexTruncated") }) : null
        ] }),
        res.items.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(EmptyState, { title: t("noMatchingFiles"), icon: "search" }) : res.items.map((file) => {
          const isActive = props.activePagePath === file.path && props.activeBase === kb;
          return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
            "button",
            {
              type: "button",
              className: `kbx-tree-row${isActive ? " kbx-tree-row-active" : ""}`,
              "aria-current": isActive ? "page" : void 0,
              title: file.path,
              onClick: () => props.onOpenPage(kb, file.path),
              children: [
                /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-row-icon", children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Icon, { name: "file", size: 13 }) }),
                /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-file-label", children: stripMdExt(file.path) })
              ]
            },
            file.path
          );
        })
      ] });
    }
    return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { children: [
      rootState?.error ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { style: { padding: "4px 6px" }, children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
        ErrorBanner,
        {
          message: rootState.error,
          onRetry: () => void loadDir(kb, "", 0, false),
          retryLabel: t("retry")
        }
      ) }) : null,
      rootState?.loading && !rootState.loaded ? /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", style: { padding: 10, gap: 8 }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Spinner, { label: t("loading"), size: 14 }),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-small kbx-muted", children: t("loading") })
      ] }) : null,
      rootState?.loaded && rootState.entries.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(EmptyState, { title: t("emptyDirectory"), icon: "folder" }) : null,
      renderTreeLevel(kb, "", 0),
      rootState && rootState.entries.length < rootState.total ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { style: { padding: "4px 10px" }, children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
        Button,
        {
          size: "sm",
          variant: "ghost",
          loading: rootState.loading,
          loadingLabel: t("loading"),
          onClick: () => void loadDir(kb, "", rootState.entries.length, true),
          children: t("loadMore")
        }
      ) }) : null
    ] });
  };
  const renderStartView = () => {
    const kb = props.selectedBase;
    if (!kb) return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(EmptyState, { title: t("selectBaseHint"), icon: "folder" });
    const oc = props.orientCache[kb];
    if (oc?.loading && !oc.data) {
      return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-empty", children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Spinner, { label: t("loading"), size: 20 }) });
    }
    if (oc?.error && !oc.data) {
      return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { style: { padding: 8 }, children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(ErrorBanner, { message: oc.error, retryLabel: t("retry"), onRetry: () => props.onEnsureOrient(kb, true) }) });
    }
    const data = oc?.data;
    if (!data) return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(EmptyState, { title: t("selectBaseHint"), icon: "folder" });
    const concepts = data.discovery.topConcepts?.length ? data.discovery.topConcepts.slice(0, 16) : (data.discovery.catalog || []).slice(0, 12);
    const status = data.discovery.status || "\u2014";
    const showDiscoveryHint = data.discovery.status !== "ready" || concepts.length === 0 && data.entrypoints.length === 0;
    const expandedConceptObj = concepts.find((c) => c.key === expandedConcept) || null;
    return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { style: { paddingBottom: 12 }, children: [
      showDiscoveryHint ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-banner kbx-banner-info", style: { margin: "6px 8px" }, children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-banner-body", children: t("discoveryUnavailable", { status }) }) }) : null,
      /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-section-label", children: t("entryPoints") }),
      /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted", style: { padding: "0 8px 4px", fontSize: 11 }, children: t("startEntryPointHint") }),
      data.entrypoints.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(EmptyState, { title: t("startEmpty"), icon: "file" }) : data.entrypoints.map((ep) => /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
        "button",
        {
          type: "button",
          className: "kbx-ep-row",
          onClick: () => props.onOpenRef(ep.ref),
          title: ep.path,
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { style: { fontWeight: 500, fontSize: 13 }, children: ep.title || ep.path }),
            /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-mono kbx-muted kbx-ellipsis", style: { fontSize: 11 }, children: ep.path }),
            /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("span", { className: "kbx-small kbx-muted", style: { fontSize: 11 }, children: [
              t("metricsInOut", { inbound: ep.inboundLinks, outbound: ep.outboundLinks }),
              " \xB7 ",
              t("scoreLabel", { score: Number(ep.score || 0).toFixed(1) })
            ] })
          ]
        },
        ep.ref || ep.path
      )),
      concepts.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(import_jsx_runtime2.Fragment, { children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", style: { justifyContent: "space-between", padding: "10px 8px 4px" }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-section-label", style: { padding: 0 }, children: t("topConcepts") }),
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Button, { size: "sm", variant: "ghost", onClick: () => props.onOpenGraph(kb), children: t("openFullGraph") })
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-row kbx-wrap", style: { padding: "4px 8px", alignItems: "flex-start" }, children: concepts.map((c) => /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
          "button",
          {
            type: "button",
            className: "kbx-chip",
            "aria-pressed": expandedConcept === c.key,
            onClick: () => setExpandedConcept((prev) => prev === c.key ? null : c.key),
            title: `${c.label} (${t("pagesShort", { count: c.pageCount })})`,
            children: [
              /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { children: c.label }),
              /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-muted kbx-tiny", children: c.pageCount })
            ]
          },
          c.key
        )) }),
        expandedConceptObj ? /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-concept-card", children: [
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { style: { fontWeight: 600, fontSize: 13 }, children: expandedConceptObj.label }),
          /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-small kbx-muted", children: [
            t("pagesShort", { count: expandedConceptObj.pageCount }),
            expandedConceptObj.score !== void 0 ? ` \xB7 ${t("scoreLabel", { score: Number(expandedConceptObj.score).toFixed(2) })}` : ""
          ] }),
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { style: { display: "flex", flexDirection: "column", gap: 2 }, children: (expandedConceptObj.pagePaths || []).slice(0, 10).map((pp) => /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
            "button",
            {
              type: "button",
              className: "kbx-path-chip",
              onClick: () => props.onOpenPage(kb, pp),
              title: t("openPageFromConcept", { path: pp }),
              children: [
                /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Icon, { name: "file", size: 12 }),
                /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-ellipsis", children: stripMdExt(pp) })
              ]
            },
            pp
          )) }),
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Button, { size: "sm", variant: "default", onClick: () => props.onSearchConceptInBase(kb, expandedConceptObj.key), children: t("searchThisConcept") }) })
        ] }) : null
      ] }) : null
    ] });
  };
  const renderLinksView = () => {
    const kb = props.selectedBase;
    if (!kb) return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(EmptyState, { title: t("selectBaseHint"), icon: "folder" });
    const entry = unresolvedMap[kb];
    if (entry?.loading && !entry.data) {
      return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-empty", children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Spinner, { label: t("loading"), size: 20 }) });
    }
    if (entry?.error && !entry.data) {
      return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { style: { padding: 8 }, children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(ErrorBanner, { message: entry.error, retryLabel: t("retry"), onRetry: () => {
        setUnresolvedMap((prev) => {
          const next = { ...prev };
          delete next[kb];
          return next;
        });
      } }) });
    }
    const items = entry?.data?.items || [];
    const internalItems = items.filter((it) => !it.isExternal);
    const shown = showAllUnresolved ? items : internalItems;
    const refreshUnresolved = () => {
      setUnresolvedMap((prev) => {
        const next = { ...prev };
        delete next[kb];
        return next;
      });
    };
    return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { style: { padding: 8 }, children: [
      /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted", style: { padding: "2px 2px 6px" }, children: t("unresolvedTitle") }),
      /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", style: { flexWrap: "wrap", marginBottom: 6, justifyContent: "space-between" }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", children: [
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Button, { size: "sm", "aria-pressed": !showAllUnresolved, onClick: () => setShowAllUnresolved(false), children: t("internalBroken", { count: internalItems.length }) }),
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Button, { size: "sm", "aria-pressed": showAllUnresolved, onClick: () => setShowAllUnresolved(true), children: t("allLinksCount", { count: items.length }) })
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(IconButton, { icon: "refresh", label: t("refresh"), size: 14, onClick: refreshUnresolved })
      ] }),
      shown.length === 0 ? !showAllUnresolved ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(EmptyState, { title: t("noUnresolvedInternal"), hint: t("noUnresolvedInternalHint"), icon: "check" }) : /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(EmptyState, { title: t("noUnresolvedAll"), hint: t("unresolvedEmptyHint"), icon: "search" }) : shown.map((item, i) => /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-unres-card", children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", style: { justifyContent: "space-between", alignItems: "flex-start" }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
            "button",
            {
              type: "button",
              className: "kbx-link-btn kbx-mono",
              style: { fontSize: 12, fontWeight: 500, flex: 1, minWidth: 0, wordBreak: "break-all" },
              title: t("openSourcePage", { path: item.sourcePath }),
              onClick: () => props.onOpenPage(kb, item.sourcePath),
              children: item.sourcePath
            }
          ),
          item.isExternal ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Badge, { variant: "neutral", children: t("externalUncheckedBadge") }) : null
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-mono kbx-muted kbx-ellipsis", title: item.target, style: { fontSize: 11 }, children: item.target }),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row kbx-small kbx-muted kbx-wrap", children: [
          item.label ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { children: item.label }) : null,
          item.line != null ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Badge, { variant: "neutral", children: t("lineLabel", { line: item.line }) }) : null
        ] }),
        item.context ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted kbx-clamp-2", title: item.context, children: item.context }) : null
      ] }, `${item.sourcePath}:${item.target}:${item.line ?? i}`))
    ] });
  };
  const renderLibraries = () => /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-scroll", style: { flex: 1, display: "flex", flexDirection: "column", minHeight: 0 }, children: [
    /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-nav-list", style: { flex: props.selectedBase ? "0 0 auto" : 1, maxHeight: props.selectedBase ? 230 : void 0, overflowY: "auto" }, children: libraryBases.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted", style: { padding: 10 }, children: t("noLibraryBases") }) : libraryBases.map((base) => {
      const active = props.selectedBase === base.name;
      const synced = base.sourceStatus === "synced";
      return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
        "button",
        {
          type: "button",
          className: `kbx-tree-row${active ? " kbx-tree-row-active" : ""}`,
          "aria-pressed": active,
          onClick: () => props.onSelectBase(base.name),
          title: base.lastRevision ? `${base.sourceStatus || ""} \xB7 ${base.lastRevision}` : base.sourceStatus || base.name,
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: `kbx-dot ${synced ? "kbx-dot-success" : "kbx-dot-warn"}` }),
            /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-row-icon", children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Icon, { name: "book", size: 14 }) }),
            /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-base-row-title", children: base.name }),
            /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Badge, { variant: "neutral", children: formatNumber(base.pageCount) })
          ]
        },
        base.name
      );
    }) }),
    props.selectedBase ? /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(import_jsx_runtime2.Fragment, { children: [
      /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-subnav", style: { justifyContent: "space-between" }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", style: { gap: 3 }, children: [
          ["files", "start", "links"].map((v) => /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
            Button,
            {
              size: "sm",
              variant: "ghost",
              "aria-pressed": props.libSubView === v,
              onClick: () => props.onLibSubViewChange(v),
              children: v === "files" ? t("libViewFiles") : v === "start" ? t("libViewStart") : t("libViewLinks")
            },
            v
          )),
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Button, { size: "sm", variant: "ghost", onClick: () => props.onOpenGraph(props.selectedBase), children: t("openGraph") })
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
          Button,
          {
            size: "sm",
            variant: "ghost",
            loading: syncing,
            loadingLabel: t("syncing"),
            leftIcon: "refresh",
            title: t("syncBase"),
            onClick: () => void handleSyncClick(),
            children: t("syncShort")
          }
        )
      ] }),
      props.libSubView === "files" ? /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(import_jsx_runtime2.Fragment, { children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-nav-filter-row", children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
          "input",
          {
            type: "search",
            className: "kbx-input",
            value: fileFilter,
            onChange: (e) => setFileFilter(e.target.value),
            placeholder: t("filterFilesPlaceholder"),
            "aria-label": t("filterFilesPlaceholder")
          }
        ) }),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-scroll", style: { flex: 1 }, children: renderFilesView() })
      ] }) : /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-scroll", style: { flex: 1 }, children: props.libSubView === "start" ? renderStartView() : renderLinksView() })
    ] }) : /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(EmptyState, { title: t("selectBaseHint"), icon: "book" })
  ] });
  const renderMemory = () => /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-scroll", style: { flex: 1 }, children: /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { style: { padding: 8 }, children: [
    /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted", style: { margin: "2px 2px 10px" }, children: t("memoryBanner") }),
    /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { style: { display: "flex", flexDirection: "column", gap: 6, marginBottom: 10 }, children: [
      /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("label", { className: "kbx-small kbx-muted", style: { display: "flex", flexDirection: "column", gap: 3 }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { children: t("projectLabel") }),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("select", { className: "kbx-select", style: { maxWidth: "100%", width: "100%" }, value: props.memProject, onChange: (e) => props.onMemProjectChange(e.target.value), children: [
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("option", { value: "", children: t("allProjects") }),
          props.projects.map((p) => /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("option", { value: p.slug, children: p.name || p.slug }, p.slug))
        ] })
      ] }),
      /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("label", { className: "kbx-small kbx-muted", style: { display: "flex", flexDirection: "column", gap: 3 }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { children: t("engineLabel") }),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("select", { className: "kbx-select", style: { maxWidth: "100%", width: "100%" }, value: props.memEngine, onChange: (e) => props.onMemEngineChange(e.target.value), children: [
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("option", { value: "", children: t("allEngines") }),
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("option", { value: "dsh", children: "dsh" }),
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("option", { value: "codex", children: "codex" }),
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("option", { value: "pi", children: "pi" }),
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("option", { value: "omp", children: "omp" })
        ] })
      ] })
    ] }),
    /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", style: { justifyContent: "space-between", padding: "0 2px 4px" }, children: [
      /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("strong", { style: { fontSize: 13 }, children: t("sessionWake") }),
      /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Button, { size: "sm", variant: "ghost", loading: props.wakeLoading, loadingLabel: t("loading"), onClick: props.onRefreshWake, leftIcon: "refresh", children: t("refresh") })
    ] }),
    props.wakeError ? /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { children: [
      /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(ErrorBanner, { message: props.wakeError, onRetry: props.onRefreshWake, retryLabel: t("retry") }),
      /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted", style: { padding: "0 4px 8px" }, children: t("memoryTokenNote") })
    ] }) : props.wakeLoading && !props.wakeData ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-empty", children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Spinner, { label: t("loading"), size: 18 }) }) : props.wakeData ? /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-wake-card", style: { padding: 2 }, children: [
      /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted", style: { marginBottom: 8 }, children: t("wakeSummary", { returned: props.wakeData.returned, total: props.wakeData.totalTurns, base: props.wakeData.base }) }),
      props.wakeData.entries.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
        EmptyState,
        {
          title: t("wakeEmpty"),
          hint: t("wakeEmptyHint"),
          actionLabel: t("searchMemory"),
          onAction: () => props.onScopeSearchMemory({ project: props.memProject || void 0, engine: props.memEngine || void 0 })
        }
      ) : props.wakeData.entries.map((entry, i) => {
        const isSummary = entry.tier === "summary";
        const titleText = (entry.title || entry.ref).trim();
        const rawExcerpt = !isSummary && entry.excerpt ? entry.excerpt.trim() : "";
        const cleanExcerpt = rawExcerpt && rawExcerpt !== titleText && !rawExcerpt.startsWith(titleText.slice(0, 60)) ? rawExcerpt : !isSummary && entry.summary && entry.summary.trim() !== titleText ? entry.summary.trim() : "";
        const shortExcerpt = cleanExcerpt.length > 150 ? cleanExcerpt.slice(0, 150) + "\u2026" : cleanExcerpt;
        return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
          "button",
          {
            type: "button",
            className: "kbx-wake-row",
            onClick: () => props.onOpenRef(entry.ref),
            title: entry.handle || entry.ref,
            children: [
              /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", style: { alignItems: "flex-start" }, children: [
                /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Badge, { variant: isSummary ? "neutral" : "memory", children: isSummary ? t("tierSummary") : t("tierTurn") }),
                /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { style: { fontSize: 12, fontWeight: 500, lineHeight: 1.4, flex: 1 }, children: titleText })
              ] }),
              shortExcerpt ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted", children: shortExcerpt }) : null
            ]
          },
          entry.ref || `${entry.handle || "turn"}-${i}`
        );
      })
    ] }) : null,
    /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { style: { marginTop: 12 }, children: [
      /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-section-label", style: { paddingLeft: 2 }, children: t("memoryBases") }),
      memoryBases.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted", style: { padding: 6 }, children: t("noResults") }) : memoryBases.map((base) => /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { style: { marginBottom: 6 }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
          "button",
          {
            type: "button",
            className: "kbx-tree-row",
            onClick: () => props.onScopeSearchInMemoryBase(base.name),
            title: t("typeQueryForBase", { base: base.name }),
            children: [
              /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-row-icon", children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Icon, { name: "search", size: 13 }) }),
              /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-base-row-title", children: base.name }),
              /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Badge, { variant: "memory", children: base.boundaryType || "memory" })
            ]
          }
        ),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted", style: { padding: "0 8px 2px", display: "flex", justifyContent: "flex-end" }, children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Button, { size: "sm", variant: "ghost", onClick: () => props.onScopeSearchInMemoryBase(base.name), children: t("searchInBase", { name: base.name }) }) })
      ] }, base.name))
    ] })
  ] }) });
  const renderHostKb = () => {
    if (props.kbCatalogLoading && !props.kbCatalog) {
      return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-empty", style: { flex: 1 }, children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Spinner, { label: t("loading"), size: 22 }) });
    }
    if (props.kbCatalogError || props.kbCatalog && props.kbCatalog.available === false) {
      const msg = props.kbCatalogError || props.kbCatalog?.error || t("kbUnavailable");
      return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-scroll", style: { flex: 1, padding: 10 }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(ErrorBanner, { message: msg, onRetry: props.onRetryKbCatalog, retryLabel: t("retry") }),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(EmptyState, { title: t("kbUnavailable"), actionLabel: t("retry"), onAction: props.onRetryKbCatalog, icon: "alert" })
      ] });
    }
    const cat = props.kbCatalog;
    if (!cat) {
      return /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-empty", style: { flex: 1 }, children: /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Button, { size: "sm", onClick: props.onRetryKbCatalog, children: t("retry") }) });
    }
    const tokens = kbFilter.toLowerCase().split(/\s+/).filter(Boolean);
    const filtered = cat.docs.filter((d) => {
      if (props.kbTagFilter && !(d.tags || []).includes(props.kbTagFilter)) return false;
      if (props.kbClusterFilter) {
        const cluster = cat.clusters.find((c) => c.key === props.kbClusterFilter);
        const ids = cluster ? [props.kbClusterFilter, cluster.clusterId] : [props.kbClusterFilter];
        if (!ids.some((id) => (d.clusterIds || []).includes(id))) return false;
      }
      if (tokens.length === 0) return true;
      const hay = [d.title, d.id, ...d.tags || [], ...d.aliases || []].join("\n").toLowerCase();
      return tokens.every((tok) => hay.includes(tok));
    });
    const sorted = [...filtered].sort((a, b) => {
      if (kbSort === "recent") return (b.mtime || 0) - (a.mtime || 0);
      return String(a.title || a.id).localeCompare(String(b.title || b.id));
    });
    const shownDocs = sorted.slice(0, 300);
    const topTags = cat.tags.slice(0, 30);
    const docCount = props.sharedKbDocCount ?? cat.docs.length;
    return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-scroll", style: { flex: 1 }, children: [
      /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { style: { padding: "8px 10px 4px", display: "flex", flexDirection: "column", gap: 6 }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", style: { justifyContent: "space-between" }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("strong", { style: { fontSize: 13 }, children: t("kbDocsCount", { count: formatNumber(docCount) }) }),
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(IconButton, { icon: "refresh", label: t("refresh"), size: 13, onClick: props.onRetryKbCatalog })
        ] }),
        cat.indexedAt ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted", children: t("kbIndexedAt", { time: formatDateTime(cat.indexedAt) }) }) : null,
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
          "input",
          {
            type: "search",
            className: "kbx-input",
            value: kbFilter,
            onChange: (e) => setKbFilter(e.target.value),
            placeholder: t("kbFilterPlaceholder"),
            "aria-label": t("kbFilterPlaceholder")
          }
        ),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", children: [
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Button, { size: "sm", variant: "ghost", "aria-pressed": kbSort === "title", onClick: () => setKbSort("title"), children: t("sortTitle") }),
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Button, { size: "sm", variant: "ghost", "aria-pressed": kbSort === "recent", onClick: () => setKbSort("recent"), children: t("sortRecent") })
        ] })
      ] }),
      topTags.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { style: { padding: "4px 10px" }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", style: { justifyContent: "space-between" }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-section-label", style: { paddingLeft: 0 }, children: t("tagsLabel") }),
          props.kbTagFilter ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Button, { size: "sm", variant: "ghost", onClick: () => props.onKbTagFilterChange(null), children: t("clearTagFilter") }) : null
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-row kbx-wrap", style: { alignItems: "flex-start", gap: 4 }, children: topTags.map((tg) => /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
          "button",
          {
            type: "button",
            className: "kbx-chip",
            style: { fontSize: 11, minHeight: 23, padding: "1px 8px" },
            "aria-pressed": props.kbTagFilter === tg.tag,
            onClick: () => props.onKbTagFilterChange(props.kbTagFilter === tg.tag ? null : tg.tag),
            children: [
              /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { children: tg.tag }),
              /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-muted", children: tg.count })
            ]
          },
          tg.tag
        )) })
      ] }) : null,
      cat.clusters.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { style: { padding: "4px 10px" }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
          "button",
          {
            type: "button",
            className: "kbx-row",
            "aria-expanded": clustersOpen,
            onClick: () => setClustersOpen((v) => !v),
            style: { background: "transparent", border: 0, padding: "4px 0", cursor: "pointer", width: "100%", justifyContent: "space-between" },
            children: [
              /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("span", { className: "kbx-section-label", style: { padding: 0 }, children: [
                t("clustersLabel"),
                " (",
                cat.clusters.length,
                ")"
              ] }),
              /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Icon, { name: clustersOpen ? "chevron-down" : "chevron-right", size: 12 })
            ]
          }
        ),
        clustersOpen ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { children: cat.clusters.map((cl) => /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
          "button",
          {
            type: "button",
            className: "kbx-cluster-row",
            "aria-pressed": props.kbClusterFilter === cl.key,
            onClick: () => props.onKbClusterFilterChange(props.kbClusterFilter === cl.key ? null : cl.key),
            title: cl.label,
            children: [
              /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-ellipsis", children: cl.label || cl.key }),
              /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Badge, { variant: "neutral", children: cl.count })
            ]
          },
          cl.key
        )) }) : null
      ] }) : null,
      /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { style: { padding: "6px 10px 4px", display: "flex", flexDirection: "column", gap: 4 }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted", children: t("showingXofY", { shown: shownDocs.length, total: filtered.length }) }),
        shownDocs.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(EmptyState, { title: t("noKbDocs"), icon: "search" }) : shownDocs.map((d) => {
          const active = props.activeKbId === d.id;
          return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)(
            "button",
            {
              type: "button",
              "data-testid": "kbx-kb-doc",
              className: `kbx-tree-row${active ? " kbx-tree-row-active" : ""}`,
              style: { height: "auto", minHeight: 32, alignItems: "flex-start", flexDirection: "column", gap: 3, padding: "5px 8px" },
              "aria-current": active ? "page" : void 0,
              onClick: () => props.onOpenKbDoc(d.id),
              title: d.title,
              children: [
                /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", style: { width: "100%" }, children: [
                  /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(Badge, { variant: d.kind === "note" ? "brand" : "neutral", children: d.kind === "note" ? t("noteKind") : t("sourceKind") }),
                  /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("span", { className: "kbx-ellipsis", style: { flex: 1, fontWeight: 500, fontSize: 12 }, children: d.title || d.id })
                ] }),
                (d.tags || []).length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-small kbx-muted kbx-ellipsis", style: { width: "100%", fontSize: 11 }, children: (d.tags || []).slice(0, 4).join(" \xB7 ") }) : null
              ]
            },
            d.id
          );
        })
      ] })
    ] });
  };
  return /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("aside", { className: "kbx-left", "data-testid": "kbx-left-nav", "aria-label": t("title"), children: [
    /* @__PURE__ */ (0, import_jsx_runtime2.jsx)("div", { className: "kbx-left-top", children: /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-row", style: { justifyContent: "space-between", marginBottom: 2 }, children: [
      /* @__PURE__ */ (0, import_jsx_runtime2.jsxs)("div", { className: "kbx-seg", role: "group", "aria-label": t("title"), style: { flex: 1 }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
          "button",
          {
            type: "button",
            className: "kbx-seg-btn",
            "data-testid": "kbx-source-libraries",
            "aria-pressed": props.sourceTab === "libraries",
            onClick: () => props.onSourceTabChange("libraries"),
            children: t("sourceLibraries")
          }
        ),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
          "button",
          {
            type: "button",
            className: "kbx-seg-btn",
            "data-testid": "kbx-source-memory",
            "aria-pressed": props.sourceTab === "memory",
            onClick: () => props.onSourceTabChange("memory"),
            children: t("sourceMemory")
          }
        ),
        /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(
          "button",
          {
            type: "button",
            className: "kbx-seg-btn",
            "data-testid": "kbx-source-kb",
            "aria-pressed": props.sourceTab === "kb",
            onClick: () => props.onSourceTabChange("kb"),
            children: t("sourceKb")
          }
        )
      ] }),
      /* @__PURE__ */ (0, import_jsx_runtime2.jsx)(IconButton, { icon: "panel-left-close", label: t("collapseNav"), size: 14, onClick: props.onCollapse })
    ] }) }),
    props.sourceTab === "libraries" ? renderLibraries() : props.sourceTab === "memory" ? renderMemory() : renderHostKb()
  ] });
}

// src/client/HomeView.tsx
var import_jsx_runtime3 = require("react/jsx-runtime");
function HomeView(props) {
  const { t, overview, overviewError } = props;
  const bases = overview ? overview.bases.filter((b) => b.cls !== "memory") : [];
  const offline = overview ? overview.service.reachable === false : false;
  return /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("div", { className: "kbx-pane-scroll", "data-testid": "kbx-home", children: /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("div", { className: "kbx-page-pad", children: /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-page-inner", children: [
    /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("h1", { className: "kbx-home-title", children: t("welcomeTitle") }),
    /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("p", { className: "kbx-home-sub", children: t("welcomeSubtitle") }),
    overviewError ? /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(ErrorBanner, { message: overviewError, onRetry: props.onRetryOverview, retryLabel: t("retry") }) : null,
    offline ? /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(
      ErrorBanner,
      {
        tone: "warn",
        message: t("serviceOfflineBanner") + (overview?.service.error ? ` \u2014 ${overview.service.error}` : ""),
        onRetry: props.onRetryOverview,
        retryLabel: t("retry")
      }
    ) : null,
    /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-home-grid", children: [
      bases.map((base) => /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("section", { className: "kbx-card", "aria-label": base.name, children: [
        /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-row", style: { alignItems: "flex-start" }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { className: "kbx-brand-icon", children: /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(Icon, { name: "book", size: 17 }) }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("div", { className: "kbx-card-title kbx-ellipsis", style: { flex: 1 }, title: base.name, children: base.name }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { className: `kbx-dot ${base.sourceStatus === "synced" ? "kbx-dot-success" : "kbx-dot-warn"}` })
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-small kbx-muted", children: [
          t("pagesCount", { count: formatNumber(base.pageCount) }),
          " \xB7 ",
          t("wordsCount", { count: formatNumber(base.wordCount) })
        ] }),
        base.description ? /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("div", { className: "kbx-small kbx-muted kbx-clamp-2", title: base.description, children: base.description }) : null,
        /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-card-actions", children: [
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(Button, { size: "sm", variant: "primary", onClick: () => props.onBrowseBase(base.name), children: t("openBase") }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(Button, { size: "sm", onClick: () => props.onOpenBaseStart(base.name), children: t("startEntryPointsAction") })
        ] })
      ] }, base.name)),
      /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("section", { className: "kbx-card", "aria-label": t("memoryCardTitle"), children: [
        /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-row", style: { justifyContent: "space-between" }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { className: "kbx-card-title", children: t("memoryCardTitle") }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(Badge, { variant: "memory", children: t("groupMemory") })
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("div", { className: "kbx-row", children: overview ? /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(Badge, { variant: overview.tokens?.memory ? "success" : "warn", children: overview.tokens?.memory ? t("tokenAvailable") : t("tokenMayBeRequired") }) : null }),
        /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("div", { className: "kbx-small kbx-muted", children: t("memoryCardDesc") }),
        /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-card-actions", children: [
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(Button, { size: "sm", onClick: props.onOpenMemoryTab, children: t("memoryWake") }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(Button, { size: "sm", onClick: props.onSearchMemory, children: t("searchMemory") })
        ] })
      ] }),
      overview ? /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("section", { className: "kbx-card", "aria-label": t("sourceKb"), children: [
        /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-row", style: { justifyContent: "space-between" }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { className: "kbx-card-title", children: t("sourceKb") }),
          overview.sharedKb ? /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(Badge, { variant: overview.sharedKb.available ? "success" : "warn", children: overview.sharedKb.available ? t("connected") : t("offline") }) : null
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("div", { className: "kbx-small kbx-muted", children: t("kbCardDesc") }),
        overview.sharedKb ? /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-small kbx-muted kbx-wrap kbx-row", children: [
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { children: t("notesStat", { count: formatNumber(overview.sharedKb.docCount) }) }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { children: "\xB7" }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { children: t("tagsStat", { count: formatNumber(overview.sharedKb.tagCount) }) }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { children: "\xB7" }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { children: t("clustersStat", { count: formatNumber(overview.sharedKb.clusterCount) }) })
        ] }) : null,
        /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-card-actions", children: [
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(Button, { size: "sm", onClick: props.onBrowseKb, children: t("browseNotes") }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(Button, { size: "sm", onClick: props.onSearchKb, children: t("searchKb") })
        ] })
      ] }) : null,
      overview && bases.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("div", { style: { gridColumn: "1 / -1" }, children: /* @__PURE__ */ (0, import_jsx_runtime3.jsx)(EmptyState, { title: t("noLibraryBasesHome"), icon: "book" }) }) : null
    ] }),
    /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("section", { className: "kbx-card", "aria-label": t("quickGuide"), children: [
      /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("div", { className: "kbx-card-title", children: t("quickGuide") }),
      /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-guide-list", children: [
        /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-guide-row", children: [
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { className: "kbx-kbd", children: "/" }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { children: t("tipFocusSearch") })
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-guide-row", children: [
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { className: "kbx-kbd", children: "Alt + \u2190" }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { className: "kbx-kbd", children: "Alt + \u2192" }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { children: t("tipHistory") })
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-guide-row", children: [
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { className: "kbx-kbd", children: "/kb" }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { children: t("tipSlashCommand") })
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime3.jsxs)("div", { className: "kbx-guide-row", children: [
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { className: "kbx-kbd", children: t("askAgent") }),
          /* @__PURE__ */ (0, import_jsx_runtime3.jsx)("span", { children: t("tipAskAgent") })
        ] })
      ] })
    ] })
  ] }) }) });
}

// src/client/SearchView.tsx
var import_react3 = __toESM(require("react"), 1);

// src/shared/text.js
function anchorOfText(text4) {
  let s = "";
  for (const ch of String(text4 ?? "")) {
    const code2 = ch.codePointAt(0);
    if (ch >= "a" && ch <= "z" || ch >= "A" && ch <= "Z" || ch >= "0" && ch <= "9" || ch === "_") {
      s += ch.toLowerCase();
    } else if (ch === " " || ch === "	" || ch === "\n" || ch === "\r") {
      s += " ";
    } else if (ch === "-" || ch === "-") {
      s += "-";
    }
    void code2;
  }
  let out = "";
  let prevDash = true;
  for (const ch of s) {
    if (ch === " " || ch === "-") {
      if (!prevDash) {
        out += "-";
        prevDash = true;
      }
    } else {
      out += ch;
      prevDash = false;
    }
  }
  while (out.endsWith("-")) out = out.slice(0, -1);
  return out;
}
function plainInlineText(md) {
  let s = String(md ?? "");
  s = s.replace(/!\[([^\]]*)\]\([^)]*\)/g, "$1");
  s = s.replace(/\[([^\]]+)\]\([^)]*\)/g, "$1");
  s = s.replace(/\[([^\]]+)\]\[[^\]]*\]/g, "$1");
  s = s.replace(/`+([^`]+)`+/g, "$1");
  s = s.replace(/<[^>\n]+>/g, "");
  s = s.replace(/\*\*|\*|~~/g, "").replace(/(?<![\p{L}\p{N}])__|__(?![\p{L}\p{N}])|(?<![\p{L}\p{N}])_|_(?![\p{L}\p{N}])/gu, "");
  return s.trim();
}
function extractHeadings(markdown) {
  const lines = String(markdown ?? "").split(/\r?\n/);
  const result = [];
  const seen = /* @__PURE__ */ new Map();
  let fence = null;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const fenceMatch = line.match(/^ {0,3}(`{3,}|~{3,})(.*)$/);
    if (fenceMatch) {
      const markerChar = fenceMatch[1][0];
      const len = fenceMatch[1].length;
      if (!fence) {
        fence = { marker: markerChar, len };
        continue;
      }
      if (fence.marker === markerChar && len >= fence.len && fenceMatch[2].trim() === "") {
        fence = null;
      }
      continue;
    }
    if (fence) continue;
    let level = 0;
    let text4 = "";
    const atx = line.match(/^ {0,3}(#{1,6})(?:[ \t]+(.*)|$)/);
    if (atx) {
      level = atx[1].length;
      text4 = (atx[2] ?? "").replace(/[ \t]+#+[ \t]*$/, "").trim();
    } else if (i + 1 < lines.length && line.trim() !== "" && /^ {0,3}(=+|-+)[ \t]*$/.test(lines[i + 1])) {
      level = lines[i + 1].trim()[0] === "=" ? 1 : 2;
      text4 = line.trim();
      i++;
    } else {
      continue;
    }
    const plain = plainInlineText(text4);
    const baseRaw = anchorOfText(plain);
    const base = baseRaw === "" ? "section" : baseRaw;
    const count = seen.get(base) ?? 0;
    seen.set(base, count + 1);
    const anchor = count === 0 ? base : `${base}-${count}`;
    result.push({ level, text: plain, anchor, line: i + 1 });
  }
  return result;
}
function extractQueryTerms(query) {
  const tokens = String(query ?? "").toLowerCase().match(/[\p{L}\p{N}_][\p{L}\p{N}_-]*/gu) || [];
  const out = [];
  for (const t of tokens) {
    if (t.length === 0 || out.includes(t)) continue;
    out.push(t);
    if (out.length >= 12) break;
  }
  return out;
}
function classifyHref(basePath, href) {
  const raw = String(href ?? "").trim();
  if (!raw) return { kind: "external", href: raw, url: "" };
  if (raw.startsWith("#")) return { kind: "anchor", href: raw, anchor: decodeSafe(raw.slice(1)) };
  if (/^(https?:|mailto:|tel:)/i.test(raw)) return { kind: "external", href: raw, url: raw };
  if (/^(agentos|decodex):\/\//.test(raw) || raw.startsWith("kb://") || raw.startsWith("thread:")) {
    return { kind: "ref", href: raw, ref: raw };
  }
  if (/^[A-Za-z0-9][A-Za-z0-9_-]*:[^\s]+$/.test(raw) && !raw.startsWith("data:")) {
    return { kind: "ref", href: raw, ref: raw };
  }
  const hashIdx = raw.indexOf("#");
  const beforeHash = hashIdx >= 0 ? raw.slice(0, hashIdx) : raw;
  const anchor = hashIdx >= 0 ? decodeSafe(raw.slice(hashIdx + 1)) : void 0;
  if (beforeHash === "") return { kind: "anchor", href: raw, anchor: anchor || "" };
  if (beforeHash.startsWith("/")) {
    const p = normalizePosix(beforeHash.replace(/^\/+/, ""));
    return { kind: "page", href: raw, path: p, anchor };
  }
  const baseDir = posixDirname(String(basePath || ""));
  const joined = posixJoin(baseDir, decodeSafe(beforeHash));
  return { kind: "page", href: raw, path: normalizePosix(joined), anchor };
}
function decodeSafe(s) {
  try {
    return decodeURIComponent(s);
  } catch {
    return s;
  }
}
function normalizePosix(p) {
  const parts = [];
  for (const seg of String(p).split("/")) {
    if (seg === "" || seg === ".") continue;
    if (seg === "..") {
      parts.pop();
      continue;
    }
    parts.push(seg);
  }
  return parts.join("/");
}
function posixDirname(p) {
  const i = String(p).lastIndexOf("/");
  return i < 0 ? "" : String(p).slice(0, i);
}
function posixJoin(a, b) {
  if (!a) return b;
  return `${a}/${b}`;
}

// src/client/text-utils.ts
function anchorOfText2(text4) {
  return anchorOfText(text4);
}
function extractHeadings2(markdown) {
  return extractHeadings(markdown);
}
function classifyHref2(basePath, href) {
  return classifyHref(basePath, href);
}
function extractQueryTerms2(query) {
  return extractQueryTerms(query);
}

// src/client/SearchView.tsx
var import_jsx_runtime4 = require("react/jsx-runtime");
function SnippetText({ snippet, terms }) {
  const segs = parseMarkedSnippet(snippet);
  return /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(import_jsx_runtime4.Fragment, { children: segs.map((seg, i) => {
    if (seg.mark) return /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("mark", { children: seg.text }, i);
    const sub = highlightSegments(seg.text, terms);
    return /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(import_react3.default.Fragment, { children: sub.map((s, j) => s.mark ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("mark", { children: s.text }, j) : /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(import_react3.default.Fragment, { children: s.text }, j)) }, i);
  }) });
}
function SearchView(props) {
  const { t, results } = props;
  const terms = extractQueryTerms2(props.query);
  const groups = results?.groups || [];
  const allEmpty = groups.length === 0 || groups.every((g) => g.items.length === 0 && !g.error);
  const visibleGroups = groups.filter((g) => g.error || g.items.length > 0);
  const groupRefs = (0, import_react3.useRef)({});
  const groupKeyAt = (key, idx) => `${key}-${idx}`;
  return /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)("div", { style: { flex: 1, minHeight: 0, display: "flex", flexDirection: "column", overflow: "hidden" }, "data-testid": "kbx-search-results", children: [
    /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)("div", { className: "kbx-search-topbar", children: [
      /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(IconButton, { icon: "arrow-left", label: t("backToReader"), disabled: !props.hasOpenDoc, onClick: props.onBackToReader }),
      /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("h2", { className: "kbx-search-heading", title: props.query, children: t("resultsFor", { query: props.query }) }),
      /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(Badge, { variant: "brand", children: props.scopeLabel }),
      props.loading ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(Spinner, { label: t("loading"), size: 14 }) : null,
      /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("div", { className: "kbx-spacer" }),
      /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(IconButton, { icon: "close", label: t("closeResults"), onClick: props.onClose })
    ] }),
    /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("div", { className: "kbx-results-scroll", children: /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)("div", { className: "kbx-results-inner", children: [
      props.error ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(ErrorBanner, { message: props.error, onRetry: props.onRetry, retryLabel: t("retry") }) : null,
      props.loading && !results ? /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)("div", { className: "kbx-empty", children: [
        /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(Spinner, { label: t("loading"), size: 24 }),
        /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("div", { className: "kbx-small kbx-muted", children: t("loading") })
      ] }) : null,
      !props.loading && !props.error && allEmpty ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(EmptyState, { title: t("searchEmptyTitle"), hint: t("searchEmptyHint"), icon: "search" }) : null,
      visibleGroups.length > 1 ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("div", { className: "kbx-row kbx-wrap", style: { marginBottom: 8, gap: 4 }, role: "group", "aria-label": t("resultsFor", { query: props.query }), children: visibleGroups.map((g, gi) => /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)(
        "button",
        {
          type: "button",
          className: "kbx-chip",
          style: { minHeight: 22, padding: "1px 8px", fontSize: 11 },
          onClick: () => {
            const el = groupRefs.current[groupKeyAt(g.key, gi)];
            if (el) el.scrollIntoView({ block: "start" });
          },
          children: [
            g.label,
            " (",
            g.items.length,
            ")"
          ]
        },
        `jump-${groupKeyAt(g.key, gi)}`
      )) }) : null,
      /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("div", { "aria-busy": props.loading, style: { opacity: props.loading && results ? 0.55 : 1, pointerEvents: props.loading && results ? "none" : void 0 }, children: visibleGroups.map((group, gi) => /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)(
        "section",
        {
          ref: (el) => {
            groupRefs.current[groupKeyAt(group.key, gi)] = el;
          },
          className: "kbx-group",
          "aria-label": group.label,
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)("div", { className: "kbx-group-head", children: [
              /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("span", { className: "kbx-group-title", children: group.label }),
              group.kind === "memory" ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(Badge, { variant: "memory", children: t("groupMemory") }) : group.kind === "kb" ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(Badge, { variant: "brand", children: t("groupKb") }) : /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(Badge, { variant: "brand", children: t("groupLibrary") }),
              typeof group.total === "number" && group.total > group.items.length ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(Badge, { variant: "neutral", children: t("hitsShownOfTotal", { shown: group.items.length, total: group.total }) }) : /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(Badge, { variant: "neutral", children: t("hitsCount", { count: group.items.length }) })
            ] }),
            group.error ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(ErrorBanner, { tone: "warn", message: group.error.message, onRetry: props.onRetry, retryLabel: t("retry") }) : null,
            group.items.map((item, i) => {
              const cite = item.contentRef || item.ref;
              const subPath = item.path || item.handle || item.ref;
              return /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)("div", { className: "kbx-hit", "data-testid": "kbx-hit", children: [
                /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("div", { className: "kbx-hit-top", children: /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)("div", { className: "kbx-hit-title-wrap", children: [
                  /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("button", { type: "button", className: "kbx-link-btn", onClick: () => props.onOpenItem(item), title: item.ref, children: /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(HighlightedText, { text: item.title || item.ref, terms }) }),
                  item.kind === "memory" ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(Badge, { variant: "memory", children: t("memoryBadge") }) : null,
                  item.base ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(Badge, { variant: "neutral", className: "kbx-mono", children: item.base }) : null,
                  (item.tags || []).slice(0, 3).map((tg) => /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(Badge, { variant: "neutral", children: tg }, tg))
                ] }) }),
                item.metadata ? /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)("div", { className: "kbx-small kbx-muted kbx-row kbx-wrap", style: { fontSize: 11, gap: 5 }, children: [
                  item.metadata.engine ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("span", { children: item.metadata.engine }) : null,
                  item.metadata.origin ? /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)(import_jsx_runtime4.Fragment, { children: [
                    /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("span", { children: "\xB7" }),
                    /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("span", { children: item.metadata.origin })
                  ] }) : null,
                  item.metadata.project ? /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)(import_jsx_runtime4.Fragment, { children: [
                    /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("span", { children: "\xB7" }),
                    /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("span", { children: item.metadata.project })
                  ] }) : null,
                  item.metadata.model ? /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)(import_jsx_runtime4.Fragment, { children: [
                    /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("span", { children: "\xB7" }),
                    /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("span", { children: item.metadata.model.split("/").pop() })
                  ] }) : null,
                  item.metadata.startedAt ? /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)(import_jsx_runtime4.Fragment, { children: [
                    /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("span", { children: "\xB7" }),
                    /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("span", { children: formatDateTime(item.metadata.startedAt) })
                  ] }) : null
                ] }) : null,
                item.snippet ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("div", { className: "kbx-match-line", style: { color: "var(--dsw-alias-label-primary)" }, children: /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(SnippetText, { snippet: item.snippet, terms }) }) : null,
                (item.matches || []).length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("div", { role: "group", "aria-label": t("matchingLines"), children: (item.matches || []).slice(0, 5).map((line, idx) => /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("div", { className: "kbx-match-line", children: /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(HighlightedText, { text: line, terms }) }, idx)) }) : null,
                /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)("div", { className: "kbx-hit-foot", children: [
                  /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)("div", { className: "kbx-row", style: { flex: 1, minWidth: 120, overflow: "hidden" }, children: [
                    /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("span", { className: "kbx-mono kbx-muted kbx-ellipsis", style: { fontSize: 11 }, title: subPath, children: subPath }),
                    typeof item.score === "number" ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("span", { className: "kbx-small kbx-muted", style: { fontSize: 11 }, children: item.score.toFixed(2) }) : null
                  ] }),
                  /* @__PURE__ */ (0, import_jsx_runtime4.jsxs)("div", { className: "kbx-row", children: [
                    /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(CopyButton, { text: cite, label: t("copyCitation"), copiedLabel: t("copied"), size: "sm", variant: "ghost" }),
                    /* @__PURE__ */ (0, import_jsx_runtime4.jsx)(Button, { size: "sm", variant: "ghost", onClick: () => props.onAskItem(item), children: t("askAgent") })
                  ] })
                ] })
              ] }, `${item.ref || item.kbId || item.title}-${i}`);
            })
          ]
        },
        groupKeyAt(group.key, gi)
      )) }),
      results?.partialFailures && results.partialFailures.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime4.jsx)("div", { className: "kbx-small kbx-muted", style: { padding: "4px 2px 12px" }, children: t("partialFailuresNote", { count: results.partialFailures.length }) }) : null
    ] }) })
  ] });
}

// src/client/ReaderView.tsx
var import_react5 = require("react");

// src/client/markdown.tsx
var import_react4 = __toESM(require("react"), 1);

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/mdast-util-to-string@4.0.0/node_modules/mdast-util-to-string/lib/index.js
var emptyOptions = {};
function toString(value, options) {
  const settings = options || emptyOptions;
  const includeImageAlt = typeof settings.includeImageAlt === "boolean" ? settings.includeImageAlt : true;
  const includeHtml = typeof settings.includeHtml === "boolean" ? settings.includeHtml : true;
  return one(value, includeImageAlt, includeHtml);
}
function one(value, includeImageAlt, includeHtml) {
  if (node(value)) {
    if ("value" in value) {
      return value.type === "html" && !includeHtml ? "" : value.value;
    }
    if (includeImageAlt && "alt" in value && value.alt) {
      return value.alt;
    }
    if ("children" in value) {
      return all(value.children, includeImageAlt, includeHtml);
    }
  }
  if (Array.isArray(value)) {
    return all(value, includeImageAlt, includeHtml);
  }
  return "";
}
function all(values, includeImageAlt, includeHtml) {
  const result = [];
  let index2 = -1;
  while (++index2 < values.length) {
    result[index2] = one(values[index2], includeImageAlt, includeHtml);
  }
  return result.join("");
}
function node(value) {
  return Boolean(value && typeof value === "object");
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/decode-named-character-reference@1.3.0/node_modules/decode-named-character-reference/index.dom.js
var element = document.createElement("i");
function decodeNamedCharacterReference(value) {
  const characterReference2 = "&" + value + ";";
  element.innerHTML = characterReference2;
  const character = element.textContent;
  if (character.charCodeAt(character.length - 1) === 59 && value !== "semi") {
    return false;
  }
  return character === characterReference2 ? false : character;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-util-chunked@2.0.1/node_modules/micromark-util-chunked/index.js
function splice(list2, start, remove, items) {
  const end = list2.length;
  let chunkStart = 0;
  let parameters;
  if (start < 0) {
    start = -start > end ? 0 : end + start;
  } else {
    start = start > end ? end : start;
  }
  remove = remove > 0 ? remove : 0;
  if (items.length < 1e4) {
    parameters = Array.from(items);
    parameters.unshift(start, remove);
    list2.splice(...parameters);
  } else {
    if (remove) list2.splice(start, remove);
    while (chunkStart < items.length) {
      parameters = items.slice(chunkStart, chunkStart + 1e4);
      parameters.unshift(start, 0);
      list2.splice(...parameters);
      chunkStart += 1e4;
      start += 1e4;
    }
  }
}
function push(list2, items) {
  if (list2.length > 0) {
    splice(list2, list2.length, 0, items);
    return list2;
  }
  return items;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-util-combine-extensions@2.0.1/node_modules/micromark-util-combine-extensions/index.js
var hasOwnProperty = {}.hasOwnProperty;
function combineExtensions(extensions) {
  const all2 = {};
  let index2 = -1;
  while (++index2 < extensions.length) {
    syntaxExtension(all2, extensions[index2]);
  }
  return all2;
}
function syntaxExtension(all2, extension2) {
  let hook;
  for (hook in extension2) {
    const maybe = hasOwnProperty.call(all2, hook) ? all2[hook] : void 0;
    const left = maybe || (all2[hook] = {});
    const right = extension2[hook];
    let code2;
    if (right) {
      for (code2 in right) {
        if (!hasOwnProperty.call(left, code2)) left[code2] = [];
        const value = right[code2];
        constructs(
          // @ts-expect-error Looks like a list.
          left[code2],
          Array.isArray(value) ? value : value ? [value] : []
        );
      }
    }
  }
}
function constructs(existing, list2) {
  let index2 = -1;
  const before = [];
  while (++index2 < list2.length) {
    ;
    (list2[index2].add === "after" ? existing : before).push(list2[index2]);
  }
  splice(existing, 0, 0, before);
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-util-decode-numeric-character-reference@2.0.2/node_modules/micromark-util-decode-numeric-character-reference/index.js
function decodeNumericCharacterReference(value, base) {
  const code2 = Number.parseInt(value, base);
  if (
    // C0 except for HT, LF, FF, CR, space.
    code2 < 9 || code2 === 11 || code2 > 13 && code2 < 32 || // Control character (DEL) of C0, and C1 controls.
    code2 > 126 && code2 < 160 || // Lone high surrogates and low surrogates.
    code2 > 55295 && code2 < 57344 || // Noncharacters.
    code2 > 64975 && code2 < 65008 || /* eslint-disable no-bitwise */
    (code2 & 65535) === 65535 || (code2 & 65535) === 65534 || /* eslint-enable no-bitwise */
    // Out of range
    code2 > 1114111
  ) {
    return "\uFFFD";
  }
  return String.fromCodePoint(code2);
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-util-normalize-identifier@2.0.1/node_modules/micromark-util-normalize-identifier/index.js
function normalizeIdentifier(value) {
  return value.replace(/[\t\n\r ]+/g, " ").replace(/^ | $/g, "").toLowerCase().toUpperCase();
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-util-character@2.1.1/node_modules/micromark-util-character/index.js
var asciiAlpha = regexCheck(/[A-Za-z]/);
var asciiAlphanumeric = regexCheck(/[\dA-Za-z]/);
var asciiAtext = regexCheck(/[#-'*+\--9=?A-Z^-~]/);
function asciiControl(code2) {
  return (
    // Special whitespace codes (which have negative values), C0 and Control
    // character DEL
    code2 !== null && (code2 < 32 || code2 === 127)
  );
}
var asciiDigit = regexCheck(/\d/);
var asciiHexDigit = regexCheck(/[\dA-Fa-f]/);
var asciiPunctuation = regexCheck(/[!-/:-@[-`{-~]/);
function markdownLineEnding(code2) {
  return code2 !== null && code2 < -2;
}
function markdownLineEndingOrSpace(code2) {
  return code2 !== null && (code2 < 0 || code2 === 32);
}
function markdownSpace(code2) {
  return code2 === -2 || code2 === -1 || code2 === 32;
}
var unicodePunctuation = regexCheck(/\p{P}|\p{S}/u);
var unicodeWhitespace = regexCheck(/\s/);
function regexCheck(regex) {
  return check;
  function check(code2) {
    return code2 !== null && code2 > -1 && regex.test(String.fromCharCode(code2));
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-factory-space@2.1.0/node_modules/micromark-factory-space/index.js
function factorySpace(effects, ok3, type, max) {
  const limit = max ? max - 1 : Infinity;
  let size = 0;
  return start;
  function start(code2) {
    if (markdownSpace(code2)) {
      effects.enter(type);
      return prefix(code2);
    }
    return ok3(code2);
  }
  function prefix(code2) {
    if (markdownSpace(code2) && size++ < limit) {
      effects.consume(code2);
      return prefix;
    }
    effects.exit(type);
    return ok3(code2);
  }
}
function factorySpaceMinMax(effects, ok3, nok, type, min, max) {
  let size = 0;
  return start;
  function start(code2) {
    if (max > 0 && markdownSpace(code2)) {
      effects.enter(type);
      return prefix(code2);
    }
    return after(code2);
  }
  function prefix(code2) {
    if (markdownSpace(code2) && size < max) {
      effects.consume(code2);
      size++;
      return prefix;
    }
    effects.exit(type);
    return after(code2);
  }
  function after(code2) {
    return size >= min ? ok3(code2) : nok(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark@4.0.3/node_modules/micromark/lib/initialize/content.js
var content = {
  tokenize: initializeContent
};
function initializeContent(effects) {
  const contentStart = effects.attempt(this.parser.constructs.contentInitial, afterContentStartConstruct, paragraphInitial);
  let previous3;
  return contentStart;
  function afterContentStartConstruct(code2) {
    if (code2 === null) {
      effects.consume(code2);
      return;
    }
    effects.enter("lineEnding");
    effects.consume(code2);
    effects.exit("lineEnding");
    return factorySpace(effects, contentStart, "linePrefix");
  }
  function paragraphInitial(code2) {
    effects.enter("paragraph");
    return lineStart(code2);
  }
  function lineStart(code2) {
    const token = effects.enter("chunkText", {
      contentType: "text",
      previous: previous3
    });
    if (previous3) {
      previous3.next = token;
    }
    previous3 = token;
    return data(code2);
  }
  function data(code2) {
    if (code2 === null) {
      effects.exit("chunkText");
      effects.exit("paragraph");
      effects.consume(code2);
      return;
    }
    if (markdownLineEnding(code2)) {
      effects.consume(code2);
      effects.exit("chunkText");
      return lineStart;
    }
    effects.consume(code2);
    return data;
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-util-edit-map@1.0.0/node_modules/micromark-util-edit-map/index.js
var EditMap = class {
  /**
   * Create a new edit map.
   *
   * @returns
   *   New instance.
   */
  constructor() {
    this.index = /* @__PURE__ */ new Map();
    this.map = [];
  }
  /**
   * Create an edit: a remove and/or add at a certain place.
   *
   * @param {number} index
   *   Index at which to apply the edit.
   * @param {number} remove
   *   Count of items to remove at the index.
   * @param {Array<Event>} add
   *   Items to add at the index.
   * @returns {undefined}
   *   Nothing.
   */
  add(index2, remove, add) {
    addImplementation(this, index2, remove, add, false);
  }
  /**
   * Create an edit: but insert `add` before existing additions, instead of
   * after them.
   *
   * @param {number} index
   *   Index at which to apply the edit.
   * @param {number} remove
   *   Count of items to remove at the index.
   * @param {Array<Event>} add
   *   Items to add at the index.
   * @returns {undefined}
   *   Nothing.
   */
  addBefore(index2, remove, add) {
    addImplementation(this, index2, remove, add, true);
  }
  /**
   * Done, change the events.
   *
   * @param {Array<Event>} events
   *   List of events to apply the edits to.
   * @returns {undefined}
   *   Nothing.
   */
  consume(events) {
    this.map.sort(function(a, b) {
      return a[0] - b[0];
    });
    if (this.map.length === 0) {
      return;
    }
    let index2 = this.map.length;
    const vecs = [];
    while (index2 > 0) {
      index2 -= 1;
      vecs.push(events.slice(this.map[index2][0] + this.map[index2][1]), this.map[index2][2]);
      events.length = this.map[index2][0];
    }
    vecs.push(events.slice());
    events.length = 0;
    let slice = vecs.pop();
    while (slice) {
      for (const element2 of slice) {
        events.push(element2);
      }
      slice = vecs.pop();
    }
    this.map.length = 0;
    this.index.clear();
  }
};
function addImplementation(editMap, at, remove, add, before) {
  if (remove === 0 && add.length === 0) {
    return;
  }
  const existing = editMap.index.get(at);
  if (existing) {
    existing[1] += remove;
    if (before) {
      add.push(...existing[2]);
      existing[2] = add;
    } else {
      existing[2].push(...add);
    }
    return;
  }
  const change = [at, remove, add];
  editMap.map.push(change);
  editMap.index.set(at, change);
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark@4.0.3/node_modules/micromark/lib/initialize/document.js
var document2 = {
  tokenize: initializeDocument
};
var containerConstruct = {
  tokenize: tokenizeContainer
};
function initializeDocument(effects) {
  const self = this;
  const stack = [];
  let continued = 0;
  let childFlow;
  let childToken;
  let lineStartOffset;
  return start;
  function start(code2) {
    if (continued < stack.length) {
      const item = stack[continued];
      self.containerState = item[1];
      return effects.attempt(item[0].continuation, documentContinue, checkNewContainers)(code2);
    }
    return checkNewContainers(code2);
  }
  function documentContinue(code2) {
    continued++;
    if (self.containerState._closeFlow) {
      self.containerState._closeFlow = void 0;
      if (childFlow) {
        closeFlow();
      }
      const indexBeforeExits = self.events.length;
      let indexBeforeFlow = indexBeforeExits;
      let point3;
      while (indexBeforeFlow--) {
        if (self.events[indexBeforeFlow][0] === "exit" && self.events[indexBeforeFlow][1].type === "chunkFlow") {
          point3 = self.events[indexBeforeFlow][1].end;
          break;
        }
      }
      exitContainers(continued);
      let index2 = indexBeforeExits;
      while (index2 < self.events.length) {
        self.events[index2][1].end = {
          ...point3
        };
        index2++;
      }
      const editMap = new EditMap();
      editMap.add(indexBeforeFlow + 1, 0, self.events.slice(indexBeforeExits));
      editMap.add(indexBeforeExits, index2 - indexBeforeExits, []);
      editMap.consume(self.events);
      return checkNewContainers(code2);
    }
    return start(code2);
  }
  function checkNewContainers(code2) {
    if (continued === stack.length) {
      if (!childFlow) {
        return documentContinued(code2);
      }
      if (childFlow.currentConstruct && childFlow.currentConstruct.concrete) {
        return flowStart(code2);
      }
      self.interrupt = Boolean(childFlow.currentConstruct && !childFlow._gfmTableDynamicInterruptHack);
    }
    self.containerState = {};
    return effects.check(containerConstruct, thereIsANewContainer, thereIsNoNewContainer)(code2);
  }
  function thereIsANewContainer(code2) {
    if (childFlow) {
      closeFlow();
    }
    exitContainers(continued);
    return documentContinued(code2);
  }
  function thereIsNoNewContainer(code2) {
    self.parser.lazy[self.now().line] = continued !== stack.length;
    lineStartOffset = self.now().offset;
    return flowStart(code2);
  }
  function documentContinued(code2) {
    self.containerState = {};
    return effects.attempt(containerConstruct, containerContinue, flowStart)(code2);
  }
  function containerContinue(code2) {
    continued++;
    stack.push([self.currentConstruct, self.containerState]);
    return documentContinued(code2);
  }
  function flowStart(code2) {
    if (code2 === null) {
      if (childFlow) {
        closeFlow();
      }
      exitContainers(0);
      effects.consume(code2);
      return;
    }
    childFlow = childFlow || self.parser.flow(self.now());
    effects.enter("chunkFlow", {
      _tokenizer: childFlow,
      contentType: "flow",
      previous: childToken
    });
    return flowContinue(code2);
  }
  function flowContinue(code2) {
    if (code2 === null) {
      writeToChild(effects.exit("chunkFlow"), true);
      exitContainers(0);
      effects.consume(code2);
      return;
    }
    if (markdownLineEnding(code2)) {
      effects.consume(code2);
      writeToChild(effects.exit("chunkFlow"));
      continued = 0;
      self.interrupt = void 0;
      return start;
    }
    effects.consume(code2);
    return flowContinue;
  }
  function writeToChild(token, endOfFile) {
    const stream = self.sliceStream(token);
    if (endOfFile) {
      stream.push(null);
    }
    token.previous = childToken;
    if (childToken) {
      childToken.next = token;
    }
    childToken = token;
    childFlow.defineSkip(token.start);
    childFlow.write(stream);
    if (self.parser.lazy[token.start.line]) {
      let index2 = childFlow.events.length;
      while (index2--) {
        if (
          // The token starts before the line ending…
          childFlow.events[index2][1].start.offset < lineStartOffset && // …and either is not ended yet…
          (!childFlow.events[index2][1].end || // …or ends after it.
          childFlow.events[index2][1].end.offset > lineStartOffset)
        ) {
          return;
        }
      }
      const indexBeforeExits = self.events.length;
      let indexBeforeFlow = indexBeforeExits;
      let seen;
      let point3;
      while (indexBeforeFlow--) {
        if (self.events[indexBeforeFlow][0] === "exit" && self.events[indexBeforeFlow][1].type === "chunkFlow") {
          if (seen) {
            point3 = self.events[indexBeforeFlow][1].end;
            break;
          }
          seen = true;
        }
      }
      exitContainers(continued);
      index2 = indexBeforeExits;
      while (index2 < self.events.length) {
        self.events[index2][1].end = {
          ...point3
        };
        index2++;
      }
      const editMap = new EditMap();
      editMap.add(indexBeforeFlow + 1, 0, self.events.slice(indexBeforeExits));
      editMap.add(indexBeforeExits, index2 - indexBeforeExits, []);
      editMap.consume(self.events);
    }
  }
  function exitContainers(size) {
    let index2 = stack.length;
    while (index2-- > size) {
      const entry = stack[index2];
      self.containerState = entry[1];
      entry[0].exit.call(self, effects);
    }
    stack.length = size;
  }
  function closeFlow() {
    childFlow.write([null]);
    childToken = void 0;
    childFlow = void 0;
    self.containerState._closeFlow = void 0;
  }
}
function tokenizeContainer(effects, ok3, nok) {
  return factorySpace(effects, effects.attempt(this.parser.constructs.document, ok3, nok), "linePrefix", this.parser.constructs.disable.null.includes("codeIndented") ? void 0 : 4);
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-util-classify-character@2.0.1/node_modules/micromark-util-classify-character/index.js
function classifyCharacter(code2) {
  if (code2 === null || markdownLineEndingOrSpace(code2) || unicodeWhitespace(code2)) {
    return 1;
  }
  if (unicodePunctuation(code2)) {
    return 2;
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-util-resolve-all@2.0.1/node_modules/micromark-util-resolve-all/index.js
function resolveAll(constructs2, events, context) {
  const called = [];
  let index2 = -1;
  while (++index2 < constructs2.length) {
    const resolve = constructs2[index2].resolveAll;
    if (resolve && !called.includes(resolve)) {
      events = resolve(events, context);
      called.push(resolve);
    }
  }
  return events;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/attention.js
var attention = {
  name: "attention",
  resolveAll: resolveAllAttention,
  tokenize: tokenizeAttention
};
function resolveAllAttention(events, context) {
  let index2 = -1;
  let nextEvents;
  while (++index2 < events.length) {
    if (events[index2][0] === "enter" && events[index2][1].type === "attentionSequence" && events[index2][1]._close) {
      let open = index2;
      while (open--) {
        if (events[open][0] === "exit" && events[open][1].type === "attentionSequence" && events[open][1]._open && // If the markers are the same:
        context.sliceSerialize(events[open][1]).charCodeAt(0) === context.sliceSerialize(events[index2][1]).charCodeAt(0)) {
          if ((events[open][1]._close || events[index2][1]._open) && (events[index2][1].end.offset - events[index2][1].start.offset) % 3 && !((events[open][1].end.offset - events[open][1].start.offset + events[index2][1].end.offset - events[index2][1].start.offset) % 3)) {
            continue;
          }
          const use = events[open][1].end.offset - events[open][1].start.offset > 1 && events[index2][1].end.offset - events[index2][1].start.offset > 1 ? 2 : 1;
          const start = {
            ...events[open][1].end
          };
          const end = {
            ...events[index2][1].start
          };
          movePoint(start, -use);
          movePoint(end, use);
          const openingSequence = {
            type: use > 1 ? "strongSequence" : "emphasisSequence",
            start,
            end: {
              ...events[open][1].end
            }
          };
          const closingSequence = {
            type: use > 1 ? "strongSequence" : "emphasisSequence",
            start: {
              ...events[index2][1].start
            },
            end
          };
          const text4 = {
            type: use > 1 ? "strongText" : "emphasisText",
            start: {
              ...events[open][1].end
            },
            end: {
              ...events[index2][1].start
            }
          };
          const group = {
            type: use > 1 ? "strong" : "emphasis",
            start: {
              ...openingSequence.start
            },
            end: {
              ...closingSequence.end
            }
          };
          events[open][1].end = {
            ...openingSequence.start
          };
          events[index2][1].start = {
            ...closingSequence.end
          };
          nextEvents = [];
          if (events[open][1].end.offset - events[open][1].start.offset) {
            nextEvents = push(nextEvents, [["enter", events[open][1], context], ["exit", events[open][1], context]]);
          }
          nextEvents = push(nextEvents, [["enter", group, context], ["enter", openingSequence, context], ["exit", openingSequence, context], ["enter", text4, context]]);
          nextEvents = push(nextEvents, resolveAll(context.parser.constructs.insideSpan.null, events.slice(open + 1, index2), context));
          nextEvents = push(nextEvents, [["exit", text4, context], ["enter", closingSequence, context], ["exit", closingSequence, context], ["exit", group, context]]);
          let offset = 0;
          if (events[index2][1].end.offset - events[index2][1].start.offset) {
            offset = 2;
            nextEvents = push(nextEvents, [["enter", events[index2][1], context], ["exit", events[index2][1], context]]);
          }
          splice(events, open - 1, index2 - open + 3, nextEvents);
          index2 = open + nextEvents.length - offset - 2;
          break;
        }
      }
    }
  }
  index2 = -1;
  while (++index2 < events.length) {
    if (events[index2][1].type === "attentionSequence") {
      events[index2][1].type = "data";
    }
  }
  return events;
}
function tokenizeAttention(effects, ok3) {
  const attentionMarkers2 = this.parser.constructs.attentionMarkers.null;
  const previous3 = this.previous;
  const before = classifyCharacter(previous3);
  let marker;
  return start;
  function start(code2) {
    marker = code2;
    effects.enter("attentionSequence");
    return inside(code2);
  }
  function inside(code2) {
    if (code2 === marker) {
      effects.consume(code2);
      return inside;
    }
    const token = effects.exit("attentionSequence");
    const after = classifyCharacter(code2);
    const open = !after || after === 2 && before || attentionMarkers2.includes(code2) && code2 !== 42 && code2 !== 95;
    const close = !before || before === 2 && after || attentionMarkers2.includes(previous3) && previous3 !== 42 && previous3 !== 95;
    token._open = Boolean(marker === 42 ? open : open && (before || !close));
    token._close = Boolean(marker === 42 ? close : close && (after || !open));
    return ok3(code2);
  }
}
function movePoint(point3, offset) {
  point3.column += offset;
  point3.offset += offset;
  point3._bufferIndex += offset;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/autolink.js
var autolink = {
  name: "autolink",
  tokenize: tokenizeAutolink
};
function tokenizeAutolink(effects, ok3, nok) {
  let size = 0;
  return start;
  function start(code2) {
    effects.enter("autolink");
    effects.enter("autolinkMarker");
    effects.consume(code2);
    effects.exit("autolinkMarker");
    effects.enter("autolinkProtocol");
    return open;
  }
  function open(code2) {
    if (asciiAlpha(code2)) {
      effects.consume(code2);
      return schemeOrEmailAtext;
    }
    if (code2 === 64) {
      return nok(code2);
    }
    return emailAtext(code2);
  }
  function schemeOrEmailAtext(code2) {
    if (code2 === 43 || code2 === 45 || code2 === 46 || asciiAlphanumeric(code2)) {
      size = 1;
      return schemeInsideOrEmailAtext(code2);
    }
    return emailAtext(code2);
  }
  function schemeInsideOrEmailAtext(code2) {
    if (code2 === 58) {
      effects.consume(code2);
      size = 0;
      return urlInside;
    }
    if ((code2 === 43 || code2 === 45 || code2 === 46 || asciiAlphanumeric(code2)) && size++ < 32) {
      effects.consume(code2);
      return schemeInsideOrEmailAtext;
    }
    size = 0;
    return emailAtext(code2);
  }
  function urlInside(code2) {
    if (code2 === 62) {
      effects.exit("autolinkProtocol");
      effects.enter("autolinkMarker");
      effects.consume(code2);
      effects.exit("autolinkMarker");
      effects.exit("autolink");
      return ok3;
    }
    if (code2 === null || code2 === 32 || code2 === 60 || asciiControl(code2)) {
      return nok(code2);
    }
    effects.consume(code2);
    return urlInside;
  }
  function emailAtext(code2) {
    if (code2 === 64) {
      effects.consume(code2);
      return emailAtSignOrDot;
    }
    if (asciiAtext(code2)) {
      effects.consume(code2);
      return emailAtext;
    }
    return nok(code2);
  }
  function emailAtSignOrDot(code2) {
    return asciiAlphanumeric(code2) ? emailLabel(code2) : nok(code2);
  }
  function emailLabel(code2) {
    if (code2 === 46) {
      effects.consume(code2);
      size = 0;
      return emailAtSignOrDot;
    }
    if (code2 === 62) {
      effects.exit("autolinkProtocol").type = "autolinkEmail";
      effects.enter("autolinkMarker");
      effects.consume(code2);
      effects.exit("autolinkMarker");
      effects.exit("autolink");
      return ok3;
    }
    return emailValue(code2);
  }
  function emailValue(code2) {
    if ((code2 === 45 || asciiAlphanumeric(code2)) && size++ < 63) {
      const next = code2 === 45 ? emailValue : emailLabel;
      effects.consume(code2);
      return next;
    }
    return nok(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/blank-line.js
var blankLine = {
  partial: true,
  tokenize: tokenizeBlankLine
};
function tokenizeBlankLine(effects, ok3, nok) {
  return start;
  function start(code2) {
    return markdownSpace(code2) ? factorySpace(effects, after, "linePrefix")(code2) : after(code2);
  }
  function after(code2) {
    return code2 === null || markdownLineEnding(code2) ? ok3(code2) : nok(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/block-quote.js
var blockQuote = {
  continuation: {
    tokenize: tokenizeBlockQuoteContinuation
  },
  exit,
  name: "blockQuote",
  tokenize: tokenizeBlockQuoteStart
};
function tokenizeBlockQuoteStart(effects, ok3, nok) {
  const self = this;
  return start;
  function start(code2) {
    if (code2 === 62) {
      const state = self.containerState;
      if (!state.open) {
        effects.enter("blockQuote", {
          _container: true
        });
        state.open = true;
      }
      effects.enter("blockQuotePrefix");
      effects.enter("blockQuoteMarker");
      effects.consume(code2);
      effects.exit("blockQuoteMarker");
      return after;
    }
    return nok(code2);
  }
  function after(code2) {
    if (markdownSpace(code2)) {
      effects.enter("blockQuotePrefixWhitespace");
      effects.consume(code2);
      effects.exit("blockQuotePrefixWhitespace");
      effects.exit("blockQuotePrefix");
      return ok3;
    }
    effects.exit("blockQuotePrefix");
    return ok3(code2);
  }
}
function tokenizeBlockQuoteContinuation(effects, ok3, nok) {
  const self = this;
  return contStart;
  function contStart(code2) {
    if (markdownSpace(code2)) {
      return factorySpace(effects, contBefore, "linePrefix", self.parser.constructs.disable.null.includes("codeIndented") ? void 0 : 4)(code2);
    }
    return contBefore(code2);
  }
  function contBefore(code2) {
    return effects.attempt(blockQuote, ok3, nok)(code2);
  }
}
function exit(effects) {
  effects.exit("blockQuote");
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/character-escape.js
var characterEscape = {
  name: "characterEscape",
  tokenize: tokenizeCharacterEscape
};
function tokenizeCharacterEscape(effects, ok3, nok) {
  return start;
  function start(code2) {
    effects.enter("characterEscape");
    effects.enter("escapeMarker");
    effects.consume(code2);
    effects.exit("escapeMarker");
    return inside;
  }
  function inside(code2) {
    if (asciiPunctuation(code2)) {
      effects.enter("characterEscapeValue");
      effects.consume(code2);
      effects.exit("characterEscapeValue");
      effects.exit("characterEscape");
      return ok3;
    }
    return nok(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/character-reference.js
var characterReference = {
  name: "characterReference",
  tokenize: tokenizeCharacterReference
};
function tokenizeCharacterReference(effects, ok3, nok) {
  const self = this;
  let size = 0;
  let max;
  let test;
  return start;
  function start(code2) {
    effects.enter("characterReference");
    effects.enter("characterReferenceMarker");
    effects.consume(code2);
    effects.exit("characterReferenceMarker");
    return open;
  }
  function open(code2) {
    if (code2 === 35) {
      effects.enter("characterReferenceMarkerNumeric");
      effects.consume(code2);
      effects.exit("characterReferenceMarkerNumeric");
      return numeric;
    }
    effects.enter("characterReferenceValue");
    max = 31;
    test = asciiAlphanumeric;
    return value(code2);
  }
  function numeric(code2) {
    if (code2 === 88 || code2 === 120) {
      effects.enter("characterReferenceMarkerHexadecimal");
      effects.consume(code2);
      effects.exit("characterReferenceMarkerHexadecimal");
      effects.enter("characterReferenceValue");
      max = 6;
      test = asciiHexDigit;
      return value;
    }
    effects.enter("characterReferenceValue");
    max = 7;
    test = asciiDigit;
    return value(code2);
  }
  function value(code2) {
    if (code2 === 59 && size) {
      const token = effects.exit("characterReferenceValue");
      if (test === asciiAlphanumeric && !decodeNamedCharacterReference(self.sliceSerialize(token))) {
        return nok(code2);
      }
      effects.enter("characterReferenceMarker");
      effects.consume(code2);
      effects.exit("characterReferenceMarker");
      effects.exit("characterReference");
      return ok3;
    }
    if (test(code2) && size++ < max) {
      effects.consume(code2);
      return value;
    }
    return nok(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/partial-non-lazy-continuation.js
var nonLazyContinuation = {
  partial: true,
  tokenize: tokenizeNonLazyContinuation
};
function tokenizeNonLazyContinuation(effects, ok3, nok) {
  const self = this;
  return start;
  function start(code2) {
    if (code2 === null) {
      return nok(code2);
    }
    effects.enter("lineEnding");
    effects.consume(code2);
    effects.exit("lineEnding");
    return after;
  }
  function after(code2) {
    return self.parser.lazy[self.now().line] ? nok(code2) : ok3(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/code-fenced.js
var codeFenced = {
  concrete: true,
  name: "codeFenced",
  tokenize: tokenizeCodeFenced
};
function tokenizeCodeFenced(effects, ok3, nok) {
  const self = this;
  const closeStart = {
    partial: true,
    tokenize: tokenizeCloseStart
  };
  let initialPrefix = 0;
  let sizeOpen = 0;
  let marker;
  return start;
  function start(code2) {
    return beforeSequenceOpen(code2);
  }
  function beforeSequenceOpen(code2) {
    const tail = self.events[self.events.length - 1];
    initialPrefix = tail && tail[1].type === "linePrefix" ? tail[2].sliceSerialize(tail[1], true).length : 0;
    marker = code2;
    effects.enter("codeFenced");
    effects.enter("codeFencedFence");
    effects.enter("codeFencedFenceSequence");
    return sequenceOpen(code2);
  }
  function sequenceOpen(code2) {
    if (code2 === marker) {
      sizeOpen++;
      effects.consume(code2);
      return sequenceOpen;
    }
    if (sizeOpen < 3) {
      return nok(code2);
    }
    effects.exit("codeFencedFenceSequence");
    return markdownSpace(code2) ? factorySpace(effects, infoBefore, "whitespace")(code2) : infoBefore(code2);
  }
  function infoBefore(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      effects.exit("codeFencedFence");
      return self.interrupt ? ok3(code2) : effects.check(nonLazyContinuation, atNonLazyBreak, after)(code2);
    }
    effects.enter("codeFencedFenceInfo");
    effects.enter("chunkString", {
      contentType: "string"
    });
    return info(code2);
  }
  function info(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      effects.exit("chunkString");
      effects.exit("codeFencedFenceInfo");
      return infoBefore(code2);
    }
    if (markdownSpace(code2)) {
      effects.exit("chunkString");
      effects.exit("codeFencedFenceInfo");
      return factorySpace(effects, metaBefore, "whitespace")(code2);
    }
    if (code2 === 96 && code2 === marker) {
      return nok(code2);
    }
    effects.consume(code2);
    return info;
  }
  function metaBefore(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      return infoBefore(code2);
    }
    effects.enter("codeFencedFenceMeta");
    effects.enter("chunkString", {
      contentType: "string"
    });
    return meta(code2);
  }
  function meta(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      effects.exit("chunkString");
      effects.exit("codeFencedFenceMeta");
      return infoBefore(code2);
    }
    if (code2 === 96 && code2 === marker) {
      return nok(code2);
    }
    effects.consume(code2);
    return meta;
  }
  function atNonLazyBreak(code2) {
    return effects.attempt(closeStart, after, contentBefore)(code2);
  }
  function contentBefore(code2) {
    effects.enter("lineEnding");
    effects.consume(code2);
    effects.exit("lineEnding");
    return contentStart;
  }
  function contentStart(code2) {
    return initialPrefix > 0 && markdownSpace(code2) ? factorySpace(effects, beforeContentChunk, "linePrefix", initialPrefix + 1)(code2) : beforeContentChunk(code2);
  }
  function beforeContentChunk(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      return effects.check(nonLazyContinuation, atNonLazyBreak, after)(code2);
    }
    effects.enter("codeFlowValue");
    return contentChunk(code2);
  }
  function contentChunk(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      effects.exit("codeFlowValue");
      return beforeContentChunk(code2);
    }
    effects.consume(code2);
    return contentChunk;
  }
  function after(code2) {
    effects.exit("codeFenced");
    return ok3(code2);
  }
  function tokenizeCloseStart(effects2, ok4, nok2) {
    let size = 0;
    return startBefore;
    function startBefore(code2) {
      effects2.enter("lineEnding");
      effects2.consume(code2);
      effects2.exit("lineEnding");
      return start2;
    }
    function start2(code2) {
      effects2.enter("codeFencedFence");
      return markdownSpace(code2) ? factorySpace(effects2, beforeSequenceClose, "linePrefix", self.parser.constructs.disable.null.includes("codeIndented") ? void 0 : 4)(code2) : beforeSequenceClose(code2);
    }
    function beforeSequenceClose(code2) {
      if (code2 === marker) {
        effects2.enter("codeFencedFenceSequence");
        return sequenceClose(code2);
      }
      return nok2(code2);
    }
    function sequenceClose(code2) {
      if (code2 === marker) {
        size++;
        effects2.consume(code2);
        return sequenceClose;
      }
      if (size >= sizeOpen) {
        effects2.exit("codeFencedFenceSequence");
        return markdownSpace(code2) ? factorySpace(effects2, sequenceCloseAfter, "whitespace")(code2) : sequenceCloseAfter(code2);
      }
      return nok2(code2);
    }
    function sequenceCloseAfter(code2) {
      if (code2 === null || markdownLineEnding(code2)) {
        effects2.exit("codeFencedFence");
        return ok4(code2);
      }
      return nok2(code2);
    }
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/code-indented.js
var codeIndented = {
  name: "codeIndented",
  tokenize: tokenizeCodeIndented
};
var furtherStart = {
  partial: true,
  tokenize: tokenizeFurtherStart
};
function tokenizeCodeIndented(effects, ok3, nok) {
  return start;
  function start(code2) {
    effects.enter("codeIndented");
    return factorySpaceMinMax(effects, atBreak, nok, "linePrefix", 4, 4)(code2);
  }
  function atBreak(code2) {
    if (code2 === null) {
      return after(code2);
    }
    if (markdownLineEnding(code2)) {
      return effects.attempt(furtherStart, atBreak, after)(code2);
    }
    effects.enter("codeFlowValue");
    return inside(code2);
  }
  function inside(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      effects.exit("codeFlowValue");
      return atBreak(code2);
    }
    effects.consume(code2);
    return inside;
  }
  function after(code2) {
    effects.exit("codeIndented");
    return ok3(code2);
  }
}
function tokenizeFurtherStart(effects, ok3, nok) {
  const self = this;
  return furtherStart2;
  function furtherStart2(code2) {
    if (self.parser.lazy[self.now().line]) {
      return nok(code2);
    }
    if (markdownLineEnding(code2)) {
      effects.enter("lineEnding");
      effects.consume(code2);
      effects.exit("lineEnding");
      return furtherStart2;
    }
    return factorySpaceMinMax(effects, ok3, onNotEnoughPrefix, "linePrefix", 4, 4)(code2);
  }
  function onNotEnoughPrefix(code2) {
    return markdownLineEnding(code2) ? furtherStart2(code2) : nok(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/code-text.js
var codeText = {
  name: "codeText",
  previous,
  resolve: resolveCodeText,
  tokenize: tokenizeCodeText
};
function resolveCodeText(events) {
  let tailExitIndex = events.length - 4;
  let headEnterIndex = 3;
  let index2;
  let enter;
  if ((events[headEnterIndex][1].type === "lineEnding" || events[headEnterIndex][1].type === "space") && (events[tailExitIndex][1].type === "lineEnding" || events[tailExitIndex][1].type === "space")) {
    index2 = headEnterIndex;
    while (++index2 < tailExitIndex) {
      if (events[index2][1].type === "codeTextData") {
        events[headEnterIndex][1].type = "codeTextPadding";
        events[tailExitIndex][1].type = "codeTextPadding";
        headEnterIndex += 2;
        tailExitIndex -= 2;
        break;
      }
    }
  }
  index2 = headEnterIndex - 1;
  tailExitIndex++;
  while (++index2 <= tailExitIndex) {
    if (enter === void 0) {
      if (index2 !== tailExitIndex && events[index2][1].type !== "lineEnding") {
        enter = index2;
      }
    } else if (index2 === tailExitIndex || events[index2][1].type === "lineEnding") {
      events[enter][1].type = "codeTextData";
      if (index2 !== enter + 2) {
        events[enter][1].end = events[index2 - 1][1].end;
        events.splice(enter + 2, index2 - enter - 2);
        tailExitIndex -= index2 - enter - 2;
        index2 = enter + 2;
      }
      enter = void 0;
    }
  }
  return events;
}
function previous(code2) {
  return code2 !== 96 || this.events[this.events.length - 1][1].type === "characterEscape";
}
function tokenizeCodeText(effects, ok3, nok) {
  const self = this;
  let sizeOpen = 0;
  let size;
  let token;
  return start;
  function start(code2) {
    effects.enter("codeText");
    effects.enter("codeTextSequence");
    return sequenceOpen(code2);
  }
  function sequenceOpen(code2) {
    if (code2 === 96) {
      effects.consume(code2);
      sizeOpen++;
      return sequenceOpen;
    }
    effects.exit("codeTextSequence");
    return between(code2);
  }
  function between(code2) {
    if (code2 === null) {
      return nok(code2);
    }
    if (code2 === 32) {
      effects.enter("space");
      effects.consume(code2);
      effects.exit("space");
      return between;
    }
    if (code2 === 96) {
      token = effects.enter("codeTextSequence");
      size = 0;
      return sequenceClose(code2);
    }
    if (markdownLineEnding(code2)) {
      effects.enter("lineEnding");
      effects.consume(code2);
      effects.exit("lineEnding");
      return between;
    }
    effects.enter("codeTextData");
    return data(code2);
  }
  function data(code2) {
    if (code2 === null || code2 === 32 || code2 === 96 || markdownLineEnding(code2)) {
      effects.exit("codeTextData");
      return between(code2);
    }
    effects.consume(code2);
    return data;
  }
  function sequenceClose(code2) {
    if (code2 === 96) {
      effects.consume(code2);
      size++;
      return sequenceClose;
    }
    if (size === sizeOpen) {
      effects.exit("codeTextSequence");
      effects.exit("codeText");
      return ok3(code2);
    }
    token.type = "codeTextData";
    return data(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-util-subtokenize@2.1.0/node_modules/micromark-util-subtokenize/lib/splice-buffer.js
var SpliceBuffer = class {
  /**
   * @param {ReadonlyArray<T> | null | undefined} [initial]
   *   Initial items (optional).
   * @returns
   *   Splice buffer.
   */
  constructor(initial) {
    this.left = initial ? [...initial] : [];
    this.right = [];
  }
  /**
   * Array access;
   * does not move the cursor.
   *
   * @param {number} index
   *   Index.
   * @return {T}
   *   Item.
   */
  get(index2) {
    if (index2 < 0 || index2 >= this.left.length + this.right.length) {
      throw new RangeError("Cannot access index `" + index2 + "` in a splice buffer of size `" + (this.left.length + this.right.length) + "`");
    }
    if (index2 < this.left.length) return this.left[index2];
    return this.right[this.right.length - index2 + this.left.length - 1];
  }
  /**
   * The length of the splice buffer, one greater than the largest index in the
   * array.
   */
  get length() {
    return this.left.length + this.right.length;
  }
  /**
   * Remove and return `list[0]`;
   * moves the cursor to `0`.
   *
   * @returns {T | undefined}
   *   Item, optional.
   */
  shift() {
    this.setCursor(0);
    return this.right.pop();
  }
  /**
   * Slice the buffer to get an array;
   * does not move the cursor.
   *
   * @param {number} start
   *   Start.
   * @param {number | null | undefined} [end]
   *   End (optional).
   * @returns {Array<T>}
   *   Array of items.
   */
  slice(start, end) {
    const stop = end === null || end === void 0 ? Number.POSITIVE_INFINITY : end;
    if (stop < this.left.length) {
      return this.left.slice(start, stop);
    }
    if (start > this.left.length) {
      return this.right.slice(this.right.length - stop + this.left.length, this.right.length - start + this.left.length).reverse();
    }
    return this.left.slice(start).concat(this.right.slice(this.right.length - stop + this.left.length).reverse());
  }
  /**
   * Mimics the behavior of Array.prototype.splice() except for the change of
   * interface necessary to avoid segfaults when patching in very large arrays.
   *
   * This operation moves cursor is moved to `start` and results in the cursor
   * placed after any inserted items.
   *
   * @param {number} start
   *   Start;
   *   zero-based index at which to start changing the array;
   *   negative numbers count backwards from the end of the array and values
   *   that are out-of bounds are clamped to the appropriate end of the array.
   * @param {number | null | undefined} [deleteCount=0]
   *   Delete count (default: `0`);
   *   maximum number of elements to delete, starting from start.
   * @param {Array<T> | null | undefined} [items=[]]
   *   Items to include in place of the deleted items (default: `[]`).
   * @return {Array<T>}
   *   Any removed items.
   */
  splice(start, deleteCount, items) {
    const count = deleteCount || 0;
    this.setCursor(Math.trunc(start));
    const removed = this.right.splice(this.right.length - count, Number.POSITIVE_INFINITY);
    if (items) chunkedPush(this.left, items);
    return removed.reverse();
  }
  /**
   * Remove and return the highest-numbered item in the array, so
   * `list[list.length - 1]`;
   * Moves the cursor to `length`.
   *
   * @returns {T | undefined}
   *   Item, optional.
   */
  pop() {
    this.setCursor(Number.POSITIVE_INFINITY);
    return this.left.pop();
  }
  /**
   * Inserts a single item to the high-numbered side of the array;
   * moves the cursor to `length`.
   *
   * @param {T} item
   *   Item.
   * @returns {undefined}
   *   Nothing.
   */
  push(item) {
    this.setCursor(Number.POSITIVE_INFINITY);
    this.left.push(item);
  }
  /**
   * Inserts many items to the high-numbered side of the array.
   * Moves the cursor to `length`.
   *
   * @param {Array<T>} items
   *   Items.
   * @returns {undefined}
   *   Nothing.
   */
  pushMany(items) {
    this.setCursor(Number.POSITIVE_INFINITY);
    chunkedPush(this.left, items);
  }
  /**
   * Inserts a single item to the low-numbered side of the array;
   * Moves the cursor to `0`.
   *
   * @param {T} item
   *   Item.
   * @returns {undefined}
   *   Nothing.
   */
  unshift(item) {
    this.setCursor(0);
    this.right.push(item);
  }
  /**
   * Inserts many items to the low-numbered side of the array;
   * moves the cursor to `0`.
   *
   * @param {Array<T>} items
   *   Items.
   * @returns {undefined}
   *   Nothing.
   */
  unshiftMany(items) {
    this.setCursor(0);
    chunkedPush(this.right, items.reverse());
  }
  /**
   * Move the cursor to a specific position in the array. Requires
   * time proportional to the distance moved.
   *
   * If `n < 0`, the cursor will end up at the beginning.
   * If `n > length`, the cursor will end up at the end.
   *
   * @param {number} n
   *   Position.
   * @return {undefined}
   *   Nothing.
   */
  setCursor(n) {
    if (n === this.left.length || n > this.left.length && this.right.length === 0 || n < 0 && this.left.length === 0) return;
    if (n < this.left.length) {
      const removed = this.left.splice(n, Number.POSITIVE_INFINITY);
      chunkedPush(this.right, removed.reverse());
    } else {
      const removed = this.right.splice(this.left.length + this.right.length - n, Number.POSITIVE_INFINITY);
      chunkedPush(this.left, removed.reverse());
    }
  }
};
function chunkedPush(list2, right) {
  let chunkStart = 0;
  if (right.length < 1e4) {
    list2.push(...right);
  } else {
    while (chunkStart < right.length) {
      list2.push(...right.slice(chunkStart, chunkStart + 1e4));
      chunkStart += 1e4;
    }
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-util-subtokenize@2.1.0/node_modules/micromark-util-subtokenize/index.js
function subtokenize(eventsArray) {
  const jumps = {};
  let index2 = -1;
  let event;
  let lineIndex;
  let otherIndex;
  let otherEvent;
  let parameters;
  let subevents;
  let more;
  const events = new SpliceBuffer(eventsArray);
  while (++index2 < events.length) {
    while (index2 in jumps) {
      index2 = jumps[index2];
    }
    event = events.get(index2);
    if (index2 && event[1].type === "chunkFlow" && events.get(index2 - 1)[1].type === "listItemPrefix") {
      subevents = event[1]._tokenizer.events;
      otherIndex = 0;
      if (otherIndex < subevents.length && subevents[otherIndex][1].type === "lineEndingBlank") {
        otherIndex += 2;
      }
      if (otherIndex < subevents.length && subevents[otherIndex][1].type === "content") {
        while (++otherIndex < subevents.length) {
          if (subevents[otherIndex][1].type === "content") {
            break;
          }
          if (subevents[otherIndex][1].type === "chunkText") {
            subevents[otherIndex][1]._isInFirstContentOfListItem = true;
            otherIndex++;
          }
        }
      }
    }
    if (event[0] === "enter") {
      if (event[1].contentType) {
        Object.assign(jumps, subcontent(events, index2));
        index2 = jumps[index2];
        more = true;
      }
    } else if (event[1]._container) {
      otherIndex = index2;
      lineIndex = void 0;
      while (otherIndex--) {
        otherEvent = events.get(otherIndex);
        if (otherEvent[1].type === "lineEnding" || otherEvent[1].type === "lineEndingBlank") {
          if (otherEvent[0] === "enter") {
            if (lineIndex) {
              events.get(lineIndex)[1].type = "lineEndingBlank";
            }
            otherEvent[1].type = "lineEnding";
            lineIndex = otherIndex;
          }
        } else if (otherEvent[1].type === "linePrefix" || otherEvent[1].type === "listItemIndent") {
        } else {
          break;
        }
      }
      if (lineIndex) {
        event[1].end = {
          ...events.get(lineIndex)[1].start
        };
        parameters = events.slice(lineIndex, index2);
        parameters.unshift(event);
        events.splice(lineIndex, index2 - lineIndex + 1, parameters);
      }
    }
  }
  splice(eventsArray, 0, Number.POSITIVE_INFINITY, events.slice(0));
  return !more;
}
function subcontent(events, eventIndex) {
  const token = events.get(eventIndex)[1];
  const context = events.get(eventIndex)[2];
  let startPosition = eventIndex - 1;
  const startPositions = [];
  let tokenizer = token._tokenizer;
  if (!tokenizer) {
    tokenizer = context.parser[token.contentType](token.start);
    if (token._contentTypeTextTrailing) {
      tokenizer._contentTypeTextTrailing = true;
    }
  }
  const childEvents = tokenizer.events;
  const jumps = [];
  const gaps = {};
  let stream;
  let previous3;
  let index2 = -1;
  let current = token;
  let adjust = 0;
  let start = 0;
  const breaks = [start];
  while (current) {
    while (events.get(++startPosition)[1] !== current) {
    }
    startPositions.push(startPosition);
    if (!current._tokenizer) {
      stream = context.sliceStream(current);
      if (!current.next) {
        stream.push(null);
      }
      if (previous3) {
        tokenizer.defineSkip(current.start);
      }
      if (current._isInFirstContentOfListItem) {
        tokenizer._gfmTasklistFirstContentOfListItem = true;
      }
      tokenizer.write(stream);
      if (current._isInFirstContentOfListItem) {
        tokenizer._gfmTasklistFirstContentOfListItem = void 0;
      }
    }
    previous3 = current;
    current = current.next;
  }
  current = token;
  while (++index2 < childEvents.length) {
    if (
      // Find a void token that includes a break.
      childEvents[index2][0] === "exit" && childEvents[index2 - 1][0] === "enter" && childEvents[index2][1].type === childEvents[index2 - 1][1].type && childEvents[index2][1].start.line !== childEvents[index2][1].end.line
    ) {
      start = index2 + 1;
      breaks.push(start);
      current._tokenizer = void 0;
      current.previous = void 0;
      current = current.next;
    }
  }
  tokenizer.events = [];
  if (current) {
    current._tokenizer = void 0;
    current.previous = void 0;
  } else {
    breaks.pop();
  }
  index2 = breaks.length;
  while (index2--) {
    const slice = childEvents.slice(breaks[index2], breaks[index2 + 1]);
    const start2 = startPositions.pop();
    jumps.push([start2, start2 + slice.length - 1]);
    events.splice(start2, 2, slice);
  }
  jumps.reverse();
  index2 = -1;
  while (++index2 < jumps.length) {
    gaps[adjust + jumps[index2][0]] = adjust + jumps[index2][1];
    adjust += jumps[index2][1] - jumps[index2][0] - 1;
  }
  return gaps;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/content.js
var content2 = {
  resolve: resolveContent,
  tokenize: tokenizeContent
};
var continuationConstruct = {
  partial: true,
  tokenize: tokenizeContinuation
};
function resolveContent(events) {
  subtokenize(events);
  return events;
}
function tokenizeContent(effects, ok3) {
  let previous3;
  return chunkStart;
  function chunkStart(code2) {
    effects.enter("content");
    previous3 = effects.enter("chunkContent", {
      contentType: "content"
    });
    return chunkInside(code2);
  }
  function chunkInside(code2) {
    if (code2 === null) {
      return contentEnd(code2);
    }
    if (markdownLineEnding(code2)) {
      return effects.check(continuationConstruct, contentContinue, contentEnd)(code2);
    }
    effects.consume(code2);
    return chunkInside;
  }
  function contentEnd(code2) {
    effects.exit("chunkContent");
    effects.exit("content");
    return ok3(code2);
  }
  function contentContinue(code2) {
    effects.consume(code2);
    effects.exit("chunkContent");
    previous3.next = effects.enter("chunkContent", {
      contentType: "content",
      previous: previous3
    });
    previous3 = previous3.next;
    return chunkInside;
  }
}
function tokenizeContinuation(effects, ok3, nok) {
  const self = this;
  return startLookahead;
  function startLookahead(code2) {
    effects.exit("chunkContent");
    effects.enter("lineEnding");
    effects.consume(code2);
    effects.exit("lineEnding");
    return factorySpace(effects, prefixed, "linePrefix");
  }
  function prefixed(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      return nok(code2);
    }
    const tail = self.events[self.events.length - 1];
    if (!self.parser.constructs.disable.null.includes("codeIndented") && tail && tail[1].type === "linePrefix" && tail[2].sliceSerialize(tail[1], true).length >= 4) {
      return ok3(code2);
    }
    return effects.interrupt(self.parser.constructs.flow, nok, ok3)(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-factory-destination@2.0.1/node_modules/micromark-factory-destination/index.js
function factoryDestination(effects, ok3, nok, type, literalType, literalMarkerType, rawType, stringType, max) {
  const limit = max || Number.POSITIVE_INFINITY;
  let balance = 0;
  return start;
  function start(code2) {
    if (code2 === 60) {
      effects.enter(type);
      effects.enter(literalType);
      effects.enter(literalMarkerType);
      effects.consume(code2);
      effects.exit(literalMarkerType);
      return enclosedBefore;
    }
    if (code2 === null || code2 === 32 || code2 === 41 || asciiControl(code2)) {
      return nok(code2);
    }
    effects.enter(type);
    effects.enter(rawType);
    effects.enter(stringType);
    effects.enter("chunkString", {
      contentType: "string"
    });
    return raw(code2);
  }
  function enclosedBefore(code2) {
    if (code2 === 62) {
      effects.enter(literalMarkerType);
      effects.consume(code2);
      effects.exit(literalMarkerType);
      effects.exit(literalType);
      effects.exit(type);
      return ok3;
    }
    effects.enter(stringType);
    effects.enter("chunkString", {
      contentType: "string"
    });
    return enclosed(code2);
  }
  function enclosed(code2) {
    if (code2 === 62) {
      effects.exit("chunkString");
      effects.exit(stringType);
      return enclosedBefore(code2);
    }
    if (code2 === null || code2 === 60 || markdownLineEnding(code2)) {
      return nok(code2);
    }
    effects.consume(code2);
    return code2 === 92 ? enclosedEscape : enclosed;
  }
  function enclosedEscape(code2) {
    if (code2 === 60 || code2 === 62 || code2 === 92) {
      effects.consume(code2);
      return enclosed;
    }
    return enclosed(code2);
  }
  function raw(code2) {
    if (!balance && (code2 === null || code2 === 41 || markdownLineEndingOrSpace(code2))) {
      effects.exit("chunkString");
      effects.exit(stringType);
      effects.exit(rawType);
      effects.exit(type);
      return ok3(code2);
    }
    if (balance < limit && code2 === 40) {
      effects.consume(code2);
      balance++;
      return raw;
    }
    if (code2 === 41) {
      effects.consume(code2);
      balance--;
      return raw;
    }
    if (code2 === null || code2 === 32 || code2 === 40 || asciiControl(code2)) {
      return nok(code2);
    }
    effects.consume(code2);
    return code2 === 92 ? rawEscape : raw;
  }
  function rawEscape(code2) {
    if (code2 === 40 || code2 === 41 || code2 === 92) {
      effects.consume(code2);
      return raw;
    }
    return raw(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-factory-label@2.0.1/node_modules/micromark-factory-label/index.js
function factoryLabel(effects, ok3, nok, type, markerType, stringType) {
  const self = this;
  let size = 0;
  let seen;
  return start;
  function start(code2) {
    effects.enter(type);
    effects.enter(markerType);
    effects.consume(code2);
    effects.exit(markerType);
    effects.enter(stringType);
    return atBreak;
  }
  function atBreak(code2) {
    if (size > 999 || code2 === null || code2 === 91 || code2 === 93 && !seen || // To do: remove in the future once we’ve switched from
    // `micromark-extension-footnote` to `micromark-extension-gfm-footnote`,
    // which doesn’t need this.
    // Hidden footnotes hook.
    /* c8 ignore next 3 */
    code2 === 94 && !size && "_hiddenFootnoteSupport" in self.parser.constructs) {
      return nok(code2);
    }
    if (code2 === 93) {
      effects.exit(stringType);
      effects.enter(markerType);
      effects.consume(code2);
      effects.exit(markerType);
      effects.exit(type);
      return ok3;
    }
    if (markdownLineEnding(code2)) {
      effects.enter("lineEnding");
      effects.consume(code2);
      effects.exit("lineEnding");
      return atBreak;
    }
    effects.enter("chunkString", {
      contentType: "string"
    });
    return labelInside(code2);
  }
  function labelInside(code2) {
    if (code2 === null || code2 === 91 || code2 === 93 || markdownLineEnding(code2) || size++ > 999) {
      effects.exit("chunkString");
      return atBreak(code2);
    }
    effects.consume(code2);
    if (!seen) seen = !markdownSpace(code2);
    return code2 === 92 ? labelEscape : labelInside;
  }
  function labelEscape(code2) {
    if (code2 === 91 || code2 === 92 || code2 === 93) {
      effects.consume(code2);
      size++;
      return labelInside;
    }
    return labelInside(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-factory-title@2.0.1/node_modules/micromark-factory-title/index.js
function factoryTitle(effects, ok3, nok, type, markerType, stringType) {
  let marker;
  return start;
  function start(code2) {
    if (code2 === 34 || code2 === 39 || code2 === 40) {
      effects.enter(type);
      effects.enter(markerType);
      effects.consume(code2);
      effects.exit(markerType);
      marker = code2 === 40 ? 41 : code2;
      return begin;
    }
    return nok(code2);
  }
  function begin(code2) {
    if (code2 === marker) {
      effects.enter(markerType);
      effects.consume(code2);
      effects.exit(markerType);
      effects.exit(type);
      return ok3;
    }
    effects.enter(stringType);
    return atBreak(code2);
  }
  function atBreak(code2) {
    if (code2 === marker) {
      effects.exit(stringType);
      return begin(marker);
    }
    if (code2 === null) {
      return nok(code2);
    }
    if (markdownLineEnding(code2)) {
      effects.enter("lineEnding");
      effects.consume(code2);
      effects.exit("lineEnding");
      return factorySpace(effects, atBreak, "linePrefix");
    }
    effects.enter("chunkString", {
      contentType: "string"
    });
    return inside(code2);
  }
  function inside(code2) {
    if (code2 === marker || code2 === null || markdownLineEnding(code2)) {
      effects.exit("chunkString");
      return atBreak(code2);
    }
    effects.consume(code2);
    return code2 === 92 ? escape : inside;
  }
  function escape(code2) {
    if (code2 === marker || code2 === 92) {
      effects.consume(code2);
      return inside;
    }
    return inside(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-factory-whitespace@2.0.1/node_modules/micromark-factory-whitespace/index.js
function factoryWhitespace(effects, ok3) {
  let seen;
  return start;
  function start(code2) {
    if (markdownLineEnding(code2)) {
      effects.enter("lineEnding");
      effects.consume(code2);
      effects.exit("lineEnding");
      seen = true;
      return start;
    }
    if (markdownSpace(code2)) {
      return factorySpace(effects, start, seen ? "linePrefix" : "lineSuffix")(code2);
    }
    return ok3(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/definition.js
var definition = {
  name: "definition",
  tokenize: tokenizeDefinition
};
var titleBefore = {
  partial: true,
  tokenize: tokenizeTitleBefore
};
function tokenizeDefinition(effects, ok3, nok) {
  const self = this;
  let identifier;
  return start;
  function start(code2) {
    effects.enter("definition");
    return before(code2);
  }
  function before(code2) {
    return factoryLabel.call(
      self,
      effects,
      labelAfter,
      // Note: we don’t need to reset the way `markdown-rs` does.
      nok,
      "definitionLabel",
      "definitionLabelMarker",
      "definitionLabelString"
    )(code2);
  }
  function labelAfter(code2) {
    identifier = normalizeIdentifier(self.sliceSerialize(self.events[self.events.length - 1][1]).slice(1, -1));
    if (code2 === 58) {
      effects.enter("definitionMarker");
      effects.consume(code2);
      effects.exit("definitionMarker");
      return markerAfter;
    }
    return nok(code2);
  }
  function markerAfter(code2) {
    return markdownLineEndingOrSpace(code2) ? factoryWhitespace(effects, destinationBefore)(code2) : destinationBefore(code2);
  }
  function destinationBefore(code2) {
    return factoryDestination(
      effects,
      destinationAfter,
      // Note: we don’t need to reset the way `markdown-rs` does.
      nok,
      "definitionDestination",
      "definitionDestinationLiteral",
      "definitionDestinationLiteralMarker",
      "definitionDestinationRaw",
      "definitionDestinationString"
    )(code2);
  }
  function destinationAfter(code2) {
    return effects.attempt(titleBefore, after, after)(code2);
  }
  function after(code2) {
    return markdownSpace(code2) ? factorySpace(effects, afterWhitespace, "whitespace")(code2) : afterWhitespace(code2);
  }
  function afterWhitespace(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      effects.exit("definition");
      self.parser.defined.push(identifier);
      return ok3(code2);
    }
    return nok(code2);
  }
}
function tokenizeTitleBefore(effects, ok3, nok) {
  return titleBefore2;
  function titleBefore2(code2) {
    return markdownLineEndingOrSpace(code2) ? factoryWhitespace(effects, beforeMarker)(code2) : nok(code2);
  }
  function beforeMarker(code2) {
    return factoryTitle(effects, titleAfter, nok, "definitionTitle", "definitionTitleMarker", "definitionTitleString")(code2);
  }
  function titleAfter(code2) {
    return markdownSpace(code2) ? factorySpace(effects, titleAfterOptionalWhitespace, "whitespace")(code2) : titleAfterOptionalWhitespace(code2);
  }
  function titleAfterOptionalWhitespace(code2) {
    return code2 === null || markdownLineEnding(code2) ? ok3(code2) : nok(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/hard-break-escape.js
var hardBreakEscape = {
  name: "hardBreakEscape",
  tokenize: tokenizeHardBreakEscape
};
function tokenizeHardBreakEscape(effects, ok3, nok) {
  return start;
  function start(code2) {
    effects.enter("hardBreakEscape");
    effects.consume(code2);
    return after;
  }
  function after(code2) {
    if (markdownLineEnding(code2)) {
      effects.exit("hardBreakEscape");
      return ok3(code2);
    }
    return nok(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/heading-atx.js
var headingAtx = {
  name: "headingAtx",
  resolve: resolveHeadingAtx,
  tokenize: tokenizeHeadingAtx
};
function resolveHeadingAtx(events, context) {
  let contentEnd = events.length - 2;
  let contentStart = 3;
  if (events[contentStart][1].type === "whitespace") {
    contentStart += 2;
  }
  if (contentEnd - 2 > contentStart && events[contentEnd][1].type === "whitespace") {
    contentEnd -= 2;
  }
  if (events[contentEnd][1].type === "atxHeadingSequence" && (contentStart === contentEnd - 1 || contentEnd - 4 > contentStart && events[contentEnd - 2][1].type === "whitespace")) {
    contentEnd -= contentStart + 1 === contentEnd ? 2 : 4;
  }
  if (contentEnd > contentStart) {
    const content3 = {
      type: "atxHeadingText",
      start: events[contentStart][1].start,
      end: events[contentEnd][1].end
    };
    const text4 = {
      type: "chunkText",
      start: events[contentStart][1].start,
      end: events[contentEnd][1].end,
      contentType: "text"
    };
    splice(events, contentStart, contentEnd - contentStart + 1, [["enter", content3, context], ["enter", text4, context], ["exit", text4, context], ["exit", content3, context]]);
  }
  return events;
}
function tokenizeHeadingAtx(effects, ok3, nok) {
  let size = 0;
  return start;
  function start(code2) {
    effects.enter("atxHeading");
    return before(code2);
  }
  function before(code2) {
    effects.enter("atxHeadingSequence");
    return sequenceOpen(code2);
  }
  function sequenceOpen(code2) {
    if (code2 === 35 && size++ < 6) {
      effects.consume(code2);
      return sequenceOpen;
    }
    if (code2 === null || markdownLineEndingOrSpace(code2)) {
      effects.exit("atxHeadingSequence");
      return atBreak(code2);
    }
    return nok(code2);
  }
  function atBreak(code2) {
    if (code2 === 35) {
      effects.enter("atxHeadingSequence");
      return sequenceFurther(code2);
    }
    if (code2 === null || markdownLineEnding(code2)) {
      effects.exit("atxHeading");
      return ok3(code2);
    }
    if (markdownSpace(code2)) {
      return factorySpace(effects, atBreak, "whitespace")(code2);
    }
    effects.enter("atxHeadingText");
    return data(code2);
  }
  function sequenceFurther(code2) {
    if (code2 === 35) {
      effects.consume(code2);
      return sequenceFurther;
    }
    effects.exit("atxHeadingSequence");
    return atBreak(code2);
  }
  function data(code2) {
    if (code2 === null || code2 === 35 || markdownLineEndingOrSpace(code2)) {
      effects.exit("atxHeadingText");
      return atBreak(code2);
    }
    effects.consume(code2);
    return data;
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-util-html-tag-name@2.0.1/node_modules/micromark-util-html-tag-name/index.js
var htmlBlockNames = [
  "address",
  "article",
  "aside",
  "base",
  "basefont",
  "blockquote",
  "body",
  "caption",
  "center",
  "col",
  "colgroup",
  "dd",
  "details",
  "dialog",
  "dir",
  "div",
  "dl",
  "dt",
  "fieldset",
  "figcaption",
  "figure",
  "footer",
  "form",
  "frame",
  "frameset",
  "h1",
  "h2",
  "h3",
  "h4",
  "h5",
  "h6",
  "head",
  "header",
  "hr",
  "html",
  "iframe",
  "legend",
  "li",
  "link",
  "main",
  "menu",
  "menuitem",
  "nav",
  "noframes",
  "ol",
  "optgroup",
  "option",
  "p",
  "param",
  "search",
  "section",
  "summary",
  "table",
  "tbody",
  "td",
  "tfoot",
  "th",
  "thead",
  "title",
  "tr",
  "track",
  "ul"
];
var htmlRawNames = ["pre", "script", "style", "textarea"];

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/html-flow.js
var htmlFlow = {
  concrete: true,
  name: "htmlFlow",
  resolveTo: resolveToHtmlFlow,
  tokenize: tokenizeHtmlFlow
};
var blankLineBefore = {
  partial: true,
  tokenize: tokenizeBlankLineBefore
};
function resolveToHtmlFlow(events) {
  let index2 = events.length;
  while (index2--) {
    if (events[index2][0] === "enter" && events[index2][1].type === "htmlFlow") {
      break;
    }
  }
  if (index2 > 1 && events[index2 - 2][1].type === "linePrefix") {
    events[index2][1].start = events[index2 - 2][1].start;
    events[index2 + 1][1].start = events[index2 - 2][1].start;
    events.splice(index2 - 2, 2);
  }
  return events;
}
function tokenizeHtmlFlow(effects, ok3, nok) {
  const self = this;
  let marker;
  let closingTag;
  let buffer;
  let index2;
  let markerB;
  return start;
  function start(code2) {
    return before(code2);
  }
  function before(code2) {
    effects.enter("htmlFlow");
    effects.enter("htmlFlowData");
    effects.consume(code2);
    return open;
  }
  function open(code2) {
    if (code2 === 33) {
      effects.consume(code2);
      return declarationOpen;
    }
    if (code2 === 47) {
      effects.consume(code2);
      closingTag = true;
      return tagCloseStart;
    }
    if (code2 === 63) {
      effects.consume(code2);
      marker = 3;
      return self.interrupt ? ok3 : continuationDeclarationInside;
    }
    if (asciiAlpha(code2)) {
      effects.consume(code2);
      buffer = String.fromCharCode(code2);
      return tagName;
    }
    return nok(code2);
  }
  function declarationOpen(code2) {
    if (code2 === 45) {
      effects.consume(code2);
      marker = 2;
      return commentOpenInside;
    }
    if (code2 === 91) {
      effects.consume(code2);
      marker = 5;
      index2 = 0;
      return cdataOpenInside;
    }
    if (asciiAlpha(code2)) {
      effects.consume(code2);
      marker = 4;
      return self.interrupt ? ok3 : continuationDeclarationInside;
    }
    return nok(code2);
  }
  function commentOpenInside(code2) {
    if (code2 === 45) {
      effects.consume(code2);
      return self.interrupt ? ok3 : continuationDeclarationInside;
    }
    return nok(code2);
  }
  function cdataOpenInside(code2) {
    const value = "CDATA[";
    if (code2 === value.charCodeAt(index2++)) {
      effects.consume(code2);
      if (index2 === value.length) {
        return self.interrupt ? ok3 : continuation;
      }
      return cdataOpenInside;
    }
    return nok(code2);
  }
  function tagCloseStart(code2) {
    if (asciiAlpha(code2)) {
      effects.consume(code2);
      buffer = String.fromCharCode(code2);
      return tagName;
    }
    return nok(code2);
  }
  function tagName(code2) {
    if (code2 === null || code2 === 47 || code2 === 62 || markdownLineEndingOrSpace(code2)) {
      const slash = code2 === 47;
      const name2 = buffer.toLowerCase();
      if (!slash && !closingTag && htmlRawNames.includes(name2)) {
        marker = 1;
        return self.interrupt ? ok3(code2) : continuation(code2);
      }
      if (htmlBlockNames.includes(buffer.toLowerCase())) {
        marker = 6;
        if (slash) {
          effects.consume(code2);
          return basicSelfClosing;
        }
        return self.interrupt ? ok3(code2) : continuation(code2);
      }
      marker = 7;
      return self.interrupt && !self.parser.lazy[self.now().line] ? nok(code2) : closingTag ? completeClosingTagAfter(code2) : completeAttributeNameBefore(code2);
    }
    if (code2 === 45 || asciiAlphanumeric(code2)) {
      effects.consume(code2);
      buffer += String.fromCharCode(code2);
      return tagName;
    }
    return nok(code2);
  }
  function basicSelfClosing(code2) {
    if (code2 === 62) {
      effects.consume(code2);
      return self.interrupt ? ok3 : continuation;
    }
    return nok(code2);
  }
  function completeClosingTagAfter(code2) {
    if (markdownSpace(code2)) {
      effects.consume(code2);
      return completeClosingTagAfter;
    }
    return completeEnd(code2);
  }
  function completeAttributeNameBefore(code2) {
    if (code2 === 47) {
      effects.consume(code2);
      return completeEnd;
    }
    if (code2 === 58 || code2 === 95 || asciiAlpha(code2)) {
      effects.consume(code2);
      return completeAttributeName;
    }
    if (markdownSpace(code2)) {
      effects.consume(code2);
      return completeAttributeNameBefore;
    }
    return completeEnd(code2);
  }
  function completeAttributeName(code2) {
    if (code2 === 45 || code2 === 46 || code2 === 58 || code2 === 95 || asciiAlphanumeric(code2)) {
      effects.consume(code2);
      return completeAttributeName;
    }
    return completeAttributeNameAfter(code2);
  }
  function completeAttributeNameAfter(code2) {
    if (code2 === 61) {
      effects.consume(code2);
      return completeAttributeValueBefore;
    }
    if (markdownSpace(code2)) {
      effects.consume(code2);
      return completeAttributeNameAfter;
    }
    return completeAttributeNameBefore(code2);
  }
  function completeAttributeValueBefore(code2) {
    if (code2 === null || code2 === 60 || code2 === 61 || code2 === 62 || code2 === 96) {
      return nok(code2);
    }
    if (code2 === 34 || code2 === 39) {
      effects.consume(code2);
      markerB = code2;
      return completeAttributeValueQuoted;
    }
    if (markdownSpace(code2)) {
      effects.consume(code2);
      return completeAttributeValueBefore;
    }
    return completeAttributeValueUnquoted(code2);
  }
  function completeAttributeValueQuoted(code2) {
    if (code2 === markerB) {
      effects.consume(code2);
      markerB = null;
      return completeAttributeValueQuotedAfter;
    }
    if (code2 === null || markdownLineEnding(code2)) {
      return nok(code2);
    }
    effects.consume(code2);
    return completeAttributeValueQuoted;
  }
  function completeAttributeValueUnquoted(code2) {
    if (code2 === null || code2 === 34 || code2 === 39 || code2 === 47 || code2 === 60 || code2 === 61 || code2 === 62 || code2 === 96 || markdownLineEndingOrSpace(code2)) {
      return completeAttributeNameAfter(code2);
    }
    effects.consume(code2);
    return completeAttributeValueUnquoted;
  }
  function completeAttributeValueQuotedAfter(code2) {
    if (code2 === 47 || code2 === 62 || markdownSpace(code2)) {
      return completeAttributeNameBefore(code2);
    }
    return nok(code2);
  }
  function completeEnd(code2) {
    if (code2 === 62) {
      effects.consume(code2);
      return completeAfter;
    }
    return nok(code2);
  }
  function completeAfter(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      return continuation(code2);
    }
    if (markdownSpace(code2)) {
      effects.consume(code2);
      return completeAfter;
    }
    return nok(code2);
  }
  function continuation(code2) {
    if (code2 === 45 && marker === 2) {
      effects.consume(code2);
      return continuationCommentInside;
    }
    if (code2 === 60 && marker === 1) {
      effects.consume(code2);
      return continuationRawTagOpen;
    }
    if (code2 === 62 && marker === 4) {
      effects.consume(code2);
      return continuationClose;
    }
    if (code2 === 63 && marker === 3) {
      effects.consume(code2);
      return continuationDeclarationInside;
    }
    if (code2 === 93 && marker === 5) {
      effects.consume(code2);
      return continuationCdataInside;
    }
    if (markdownLineEnding(code2) && (marker === 6 || marker === 7)) {
      effects.exit("htmlFlowData");
      return effects.check(blankLineBefore, continuationAfter, continuationStart)(code2);
    }
    if (code2 === null || markdownLineEnding(code2)) {
      effects.exit("htmlFlowData");
      return continuationStart(code2);
    }
    effects.consume(code2);
    return continuation;
  }
  function continuationStart(code2) {
    return effects.check(nonLazyContinuation, continuationStartNonLazy, continuationAfter)(code2);
  }
  function continuationStartNonLazy(code2) {
    effects.enter("lineEnding");
    effects.consume(code2);
    effects.exit("lineEnding");
    return continuationBefore;
  }
  function continuationBefore(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      return continuationStart(code2);
    }
    effects.enter("htmlFlowData");
    return continuation(code2);
  }
  function continuationCommentInside(code2) {
    if (code2 === 45) {
      effects.consume(code2);
      return continuationDeclarationInside;
    }
    return continuation(code2);
  }
  function continuationRawTagOpen(code2) {
    if (code2 === 47) {
      effects.consume(code2);
      buffer = "";
      return continuationRawEndTag;
    }
    return continuation(code2);
  }
  function continuationRawEndTag(code2) {
    if (code2 === 62) {
      const name2 = buffer.toLowerCase();
      if (htmlRawNames.includes(name2)) {
        effects.consume(code2);
        return continuationClose;
      }
      return continuation(code2);
    }
    if (asciiAlpha(code2) && buffer.length < 8) {
      effects.consume(code2);
      buffer += String.fromCharCode(code2);
      return continuationRawEndTag;
    }
    return continuation(code2);
  }
  function continuationCdataInside(code2) {
    if (code2 === 93) {
      effects.consume(code2);
      return continuationDeclarationInside;
    }
    return continuation(code2);
  }
  function continuationDeclarationInside(code2) {
    if (code2 === 62) {
      effects.consume(code2);
      return continuationClose;
    }
    if (code2 === 45 && marker === 2) {
      effects.consume(code2);
      return continuationDeclarationInside;
    }
    return continuation(code2);
  }
  function continuationClose(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      effects.exit("htmlFlowData");
      return continuationAfter(code2);
    }
    effects.consume(code2);
    return continuationClose;
  }
  function continuationAfter(code2) {
    effects.exit("htmlFlow");
    return ok3(code2);
  }
}
function tokenizeBlankLineBefore(effects, ok3, nok) {
  return start;
  function start(code2) {
    effects.enter("lineEnding");
    effects.consume(code2);
    effects.exit("lineEnding");
    return effects.attempt(blankLine, ok3, nok);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/html-text.js
var htmlText = {
  name: "htmlText",
  tokenize: tokenizeHtmlText
};
function tokenizeHtmlText(effects, ok3, nok) {
  const self = this;
  let marker;
  let index2;
  let returnState;
  return start;
  function start(code2) {
    effects.enter("htmlText");
    effects.enter("htmlTextData");
    effects.consume(code2);
    return open;
  }
  function open(code2) {
    if (code2 === 33) {
      effects.consume(code2);
      return declarationOpen;
    }
    if (code2 === 47) {
      effects.consume(code2);
      return tagCloseStart;
    }
    if (code2 === 63) {
      effects.consume(code2);
      return instruction;
    }
    if (asciiAlpha(code2)) {
      effects.consume(code2);
      return tagOpen;
    }
    return nok(code2);
  }
  function declarationOpen(code2) {
    if (code2 === 45) {
      effects.consume(code2);
      return commentOpenInside;
    }
    if (code2 === 91) {
      effects.consume(code2);
      index2 = 0;
      return cdataOpenInside;
    }
    if (asciiAlpha(code2)) {
      effects.consume(code2);
      return declaration;
    }
    return nok(code2);
  }
  function commentOpenInside(code2) {
    if (code2 === 45) {
      effects.consume(code2);
      return commentEnd;
    }
    return nok(code2);
  }
  function comment(code2) {
    if (code2 === null) {
      return nok(code2);
    }
    if (code2 === 45) {
      effects.consume(code2);
      return commentClose;
    }
    if (markdownLineEnding(code2)) {
      returnState = comment;
      return lineEndingBefore(code2);
    }
    effects.consume(code2);
    return comment;
  }
  function commentClose(code2) {
    if (code2 === 45) {
      effects.consume(code2);
      return commentEnd;
    }
    return comment(code2);
  }
  function commentEnd(code2) {
    return code2 === 62 ? end(code2) : code2 === 45 ? commentClose(code2) : comment(code2);
  }
  function cdataOpenInside(code2) {
    const value = "CDATA[";
    if (code2 === value.charCodeAt(index2++)) {
      effects.consume(code2);
      return index2 === value.length ? cdata : cdataOpenInside;
    }
    return nok(code2);
  }
  function cdata(code2) {
    if (code2 === null) {
      return nok(code2);
    }
    if (code2 === 93) {
      effects.consume(code2);
      return cdataClose;
    }
    if (markdownLineEnding(code2)) {
      returnState = cdata;
      return lineEndingBefore(code2);
    }
    effects.consume(code2);
    return cdata;
  }
  function cdataClose(code2) {
    if (code2 === 93) {
      effects.consume(code2);
      return cdataEnd;
    }
    return cdata(code2);
  }
  function cdataEnd(code2) {
    if (code2 === 62) {
      return end(code2);
    }
    if (code2 === 93) {
      effects.consume(code2);
      return cdataEnd;
    }
    return cdata(code2);
  }
  function declaration(code2) {
    if (code2 === null || code2 === 62) {
      return end(code2);
    }
    if (markdownLineEnding(code2)) {
      returnState = declaration;
      return lineEndingBefore(code2);
    }
    effects.consume(code2);
    return declaration;
  }
  function instruction(code2) {
    if (code2 === null) {
      return nok(code2);
    }
    if (code2 === 63) {
      effects.consume(code2);
      return instructionClose;
    }
    if (markdownLineEnding(code2)) {
      returnState = instruction;
      return lineEndingBefore(code2);
    }
    effects.consume(code2);
    return instruction;
  }
  function instructionClose(code2) {
    return code2 === 62 ? end(code2) : instruction(code2);
  }
  function tagCloseStart(code2) {
    if (asciiAlpha(code2)) {
      effects.consume(code2);
      return tagClose;
    }
    return nok(code2);
  }
  function tagClose(code2) {
    if (code2 === 45 || asciiAlphanumeric(code2)) {
      effects.consume(code2);
      return tagClose;
    }
    return tagCloseBetween(code2);
  }
  function tagCloseBetween(code2) {
    if (markdownLineEnding(code2)) {
      returnState = tagCloseBetween;
      return lineEndingBefore(code2);
    }
    if (markdownSpace(code2)) {
      effects.consume(code2);
      return tagCloseBetween;
    }
    return end(code2);
  }
  function tagOpen(code2) {
    if (code2 === 45 || asciiAlphanumeric(code2)) {
      effects.consume(code2);
      return tagOpen;
    }
    if (code2 === 47 || code2 === 62 || markdownLineEndingOrSpace(code2)) {
      return tagOpenBetween(code2);
    }
    return nok(code2);
  }
  function tagOpenBetween(code2) {
    if (code2 === 47) {
      effects.consume(code2);
      return end;
    }
    if (code2 === 58 || code2 === 95 || asciiAlpha(code2)) {
      effects.consume(code2);
      return tagOpenAttributeName;
    }
    if (markdownLineEnding(code2)) {
      returnState = tagOpenBetween;
      return lineEndingBefore(code2);
    }
    if (markdownSpace(code2)) {
      effects.consume(code2);
      return tagOpenBetween;
    }
    return end(code2);
  }
  function tagOpenAttributeName(code2) {
    if (code2 === 45 || code2 === 46 || code2 === 58 || code2 === 95 || asciiAlphanumeric(code2)) {
      effects.consume(code2);
      return tagOpenAttributeName;
    }
    return tagOpenAttributeNameAfter(code2);
  }
  function tagOpenAttributeNameAfter(code2) {
    if (code2 === 61) {
      effects.consume(code2);
      return tagOpenAttributeValueBefore;
    }
    if (markdownLineEnding(code2)) {
      returnState = tagOpenAttributeNameAfter;
      return lineEndingBefore(code2);
    }
    if (markdownSpace(code2)) {
      effects.consume(code2);
      return tagOpenAttributeNameAfter;
    }
    return tagOpenBetween(code2);
  }
  function tagOpenAttributeValueBefore(code2) {
    if (code2 === null || code2 === 60 || code2 === 61 || code2 === 62 || code2 === 96) {
      return nok(code2);
    }
    if (code2 === 34 || code2 === 39) {
      effects.consume(code2);
      marker = code2;
      return tagOpenAttributeValueQuoted;
    }
    if (markdownLineEnding(code2)) {
      returnState = tagOpenAttributeValueBefore;
      return lineEndingBefore(code2);
    }
    if (markdownSpace(code2)) {
      effects.consume(code2);
      return tagOpenAttributeValueBefore;
    }
    effects.consume(code2);
    return tagOpenAttributeValueUnquoted;
  }
  function tagOpenAttributeValueQuoted(code2) {
    if (code2 === marker) {
      effects.consume(code2);
      marker = void 0;
      return tagOpenAttributeValueQuotedAfter;
    }
    if (code2 === null) {
      return nok(code2);
    }
    if (markdownLineEnding(code2)) {
      returnState = tagOpenAttributeValueQuoted;
      return lineEndingBefore(code2);
    }
    effects.consume(code2);
    return tagOpenAttributeValueQuoted;
  }
  function tagOpenAttributeValueUnquoted(code2) {
    if (code2 === null || code2 === 34 || code2 === 39 || code2 === 60 || code2 === 61 || code2 === 96) {
      return nok(code2);
    }
    if (code2 === 47 || code2 === 62 || markdownLineEndingOrSpace(code2)) {
      return tagOpenBetween(code2);
    }
    effects.consume(code2);
    return tagOpenAttributeValueUnquoted;
  }
  function tagOpenAttributeValueQuotedAfter(code2) {
    if (code2 === 47 || code2 === 62 || markdownLineEndingOrSpace(code2)) {
      return tagOpenBetween(code2);
    }
    return nok(code2);
  }
  function end(code2) {
    if (code2 === 62) {
      effects.consume(code2);
      effects.exit("htmlTextData");
      effects.exit("htmlText");
      return ok3;
    }
    return nok(code2);
  }
  function lineEndingBefore(code2) {
    effects.exit("htmlTextData");
    effects.enter("lineEnding");
    effects.consume(code2);
    effects.exit("lineEnding");
    return lineEndingAfter;
  }
  function lineEndingAfter(code2) {
    return markdownSpace(code2) ? factorySpace(effects, lineEndingAfterPrefix, "linePrefix", self.parser.constructs.disable.null.includes("codeIndented") ? void 0 : 4)(code2) : lineEndingAfterPrefix(code2);
  }
  function lineEndingAfterPrefix(code2) {
    effects.enter("htmlTextData");
    return returnState(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/label-end.js
var labelEnd = {
  name: "labelEnd",
  resolveAll: resolveAllLabelEnd,
  resolveTo: resolveToLabelEnd,
  tokenize: tokenizeLabelEnd
};
var resourceConstruct = {
  tokenize: tokenizeResource
};
var referenceFullConstruct = {
  tokenize: tokenizeReferenceFull
};
var referenceCollapsedConstruct = {
  tokenize: tokenizeReferenceCollapsed
};
function resolveAllLabelEnd(events) {
  let index2 = -1;
  const newEvents = [];
  while (++index2 < events.length) {
    const token = events[index2][1];
    newEvents.push(events[index2]);
    if (token.type === "labelImage" || token.type === "labelLink" || token.type === "labelEnd") {
      const offset = token.type === "labelImage" ? 4 : 2;
      token.type = "data";
      index2 += offset;
    }
  }
  if (events.length !== newEvents.length) {
    splice(events, 0, events.length, newEvents);
  }
  return events;
}
function resolveToLabelEnd(events, context) {
  let index2 = events.length;
  let offset = 0;
  let open;
  let close;
  let media;
  while (index2--) {
    const token = events[index2][1];
    if (open) {
      if (token.type === "link" || token.type === "labelLink" && token._inactive) {
        break;
      }
      if (events[index2][0] === "enter" && token.type === "labelLink") {
        token._inactive = true;
      }
    } else if (close) {
      if (events[index2][0] === "enter" && (token.type === "labelImage" || token.type === "labelLink") && !token._balanced) {
        open = index2;
        if (token.type !== "labelLink") {
          offset = 2;
          break;
        }
      }
    } else if (token.type === "labelEnd") {
      close = index2;
    }
  }
  const group = {
    type: events[open][1].type === "labelLink" ? "link" : "image",
    start: {
      ...events[open][1].start
    },
    end: {
      ...events[events.length - 1][1].end
    }
  };
  const label = {
    type: "label",
    start: {
      ...events[open][1].start
    },
    end: {
      ...events[close][1].end
    }
  };
  const text4 = {
    type: "labelText",
    start: {
      ...events[open + offset + 2][1].end
    },
    end: {
      ...events[close - 2][1].start
    }
  };
  media = [["enter", group, context], ["enter", label, context]];
  media = push(media, events.slice(open + 1, open + offset + 3));
  media = push(media, [["enter", text4, context]]);
  media = push(media, resolveAll(context.parser.constructs.insideSpan.null, events.slice(open + offset + 4, close - 3), context));
  media = push(media, [["exit", text4, context], events[close - 2], events[close - 1], ["exit", label, context]]);
  media = push(media, events.slice(close + 1));
  media = push(media, [["exit", group, context]]);
  splice(events, open, events.length, media);
  return events;
}
function tokenizeLabelEnd(effects, ok3, nok) {
  const self = this;
  const labelStarts = self._labelStarts;
  let labelStart;
  let defined;
  if (labelStarts) {
    while (labelStarts.length > 0 && labelStarts[labelStarts.length - 1]._balanced) {
      labelStarts.pop();
    }
    labelStart = labelStarts[labelStarts.length - 1];
  }
  return start;
  function start(code2) {
    if (!labelStart) {
      return nok(code2);
    }
    if (labelStart._inactive) {
      return labelEndNok(code2);
    }
    defined = self.parser.defined.includes(normalizeIdentifier(self.sliceSerialize({
      start: labelStart.end,
      end: self.now()
    })));
    effects.enter("labelEnd");
    effects.enter("labelMarker");
    effects.consume(code2);
    effects.exit("labelMarker");
    effects.exit("labelEnd");
    return after;
  }
  function after(code2) {
    if (code2 === 40) {
      return effects.attempt(resourceConstruct, labelEndOk, defined ? labelEndOk : labelEndNok)(code2);
    }
    if (code2 === 91) {
      return effects.attempt(referenceFullConstruct, labelEndOk, defined ? referenceNotFull : labelEndNok)(code2);
    }
    return defined ? labelEndOk(code2) : labelEndNok(code2);
  }
  function referenceNotFull(code2) {
    return effects.attempt(referenceCollapsedConstruct, labelEndOk, labelEndNok)(code2);
  }
  function labelEndOk(code2) {
    labelStarts.pop();
    return ok3(code2);
  }
  function labelEndNok(code2) {
    labelStart._balanced = true;
    return nok(code2);
  }
}
function tokenizeResource(effects, ok3, nok) {
  return resourceStart;
  function resourceStart(code2) {
    effects.enter("resource");
    effects.enter("resourceMarker");
    effects.consume(code2);
    effects.exit("resourceMarker");
    return resourceBefore;
  }
  function resourceBefore(code2) {
    return markdownLineEndingOrSpace(code2) ? factoryWhitespace(effects, resourceOpen)(code2) : resourceOpen(code2);
  }
  function resourceOpen(code2) {
    if (code2 === 41) {
      return resourceEnd(code2);
    }
    return factoryDestination(effects, resourceDestinationAfter, resourceDestinationMissing, "resourceDestination", "resourceDestinationLiteral", "resourceDestinationLiteralMarker", "resourceDestinationRaw", "resourceDestinationString", 32)(code2);
  }
  function resourceDestinationAfter(code2) {
    return markdownLineEndingOrSpace(code2) ? factoryWhitespace(effects, resourceBetween)(code2) : resourceEnd(code2);
  }
  function resourceDestinationMissing(code2) {
    return nok(code2);
  }
  function resourceBetween(code2) {
    if (code2 === 34 || code2 === 39 || code2 === 40) {
      return factoryTitle(effects, resourceTitleAfter, nok, "resourceTitle", "resourceTitleMarker", "resourceTitleString")(code2);
    }
    return resourceEnd(code2);
  }
  function resourceTitleAfter(code2) {
    return markdownLineEndingOrSpace(code2) ? factoryWhitespace(effects, resourceEnd)(code2) : resourceEnd(code2);
  }
  function resourceEnd(code2) {
    if (code2 === 41) {
      effects.enter("resourceMarker");
      effects.consume(code2);
      effects.exit("resourceMarker");
      effects.exit("resource");
      return ok3;
    }
    return nok(code2);
  }
}
function tokenizeReferenceFull(effects, ok3, nok) {
  const self = this;
  return referenceFull;
  function referenceFull(code2) {
    return factoryLabel.call(self, effects, referenceFullAfter, referenceFullMissing, "reference", "referenceMarker", "referenceString")(code2);
  }
  function referenceFullAfter(code2) {
    return self.parser.defined.includes(normalizeIdentifier(self.sliceSerialize(self.events[self.events.length - 1][1]).slice(1, -1))) ? ok3(code2) : nok(code2);
  }
  function referenceFullMissing(code2) {
    return nok(code2);
  }
}
function tokenizeReferenceCollapsed(effects, ok3, nok) {
  return referenceCollapsedStart;
  function referenceCollapsedStart(code2) {
    effects.enter("reference");
    effects.enter("referenceMarker");
    effects.consume(code2);
    effects.exit("referenceMarker");
    return referenceCollapsedOpen;
  }
  function referenceCollapsedOpen(code2) {
    if (code2 === 93) {
      effects.enter("referenceMarker");
      effects.consume(code2);
      effects.exit("referenceMarker");
      effects.exit("reference");
      return ok3;
    }
    return nok(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/label-start-image.js
var labelStartImage = {
  name: "labelStartImage",
  resolveAll: labelEnd.resolveAll,
  tokenize: tokenizeLabelStartImage
};
function tokenizeLabelStartImage(effects, ok3, nok) {
  const self = this;
  let labelImage;
  return start;
  function start(code2) {
    effects.enter("labelImage");
    effects.enter("labelImageMarker");
    effects.consume(code2);
    effects.exit("labelImageMarker");
    return open;
  }
  function open(code2) {
    if (code2 === 91) {
      effects.enter("labelMarker");
      effects.consume(code2);
      effects.exit("labelMarker");
      labelImage = effects.exit("labelImage");
      return after;
    }
    return nok(code2);
  }
  function after(code2) {
    if (code2 === 94 && "_hiddenFootnoteSupport" in self.parser.constructs) {
      return nok(code2);
    }
    self._labelStarts = self._labelStarts || [];
    self._labelStarts.push(labelImage);
    return ok3(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/label-start-link.js
var labelStartLink = {
  name: "labelStartLink",
  resolveAll: labelEnd.resolveAll,
  tokenize: tokenizeLabelStartLink
};
function tokenizeLabelStartLink(effects, ok3, nok) {
  const self = this;
  let labelLink;
  return start;
  function start(code2) {
    effects.enter("labelLink");
    effects.enter("labelMarker");
    effects.consume(code2);
    effects.exit("labelMarker");
    labelLink = effects.exit("labelLink");
    return after;
  }
  function after(code2) {
    if (code2 === 94 && "_hiddenFootnoteSupport" in self.parser.constructs) {
      return nok(code2);
    }
    self._labelStarts = self._labelStarts || [];
    self._labelStarts.push(labelLink);
    return ok3(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/line-ending.js
var lineEnding = {
  name: "lineEnding",
  tokenize: tokenizeLineEnding
};
function tokenizeLineEnding(effects, ok3) {
  return start;
  function start(code2) {
    effects.enter("lineEnding");
    effects.consume(code2);
    effects.exit("lineEnding");
    return factorySpace(effects, ok3, "linePrefix");
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/thematic-break.js
var thematicBreak = {
  name: "thematicBreak",
  tokenize: tokenizeThematicBreak
};
function tokenizeThematicBreak(effects, ok3, nok) {
  let size = 0;
  let marker;
  return start;
  function start(code2) {
    effects.enter("thematicBreak");
    return before(code2);
  }
  function before(code2) {
    marker = code2;
    return atBreak(code2);
  }
  function atBreak(code2) {
    if (code2 === marker) {
      effects.enter("thematicBreakSequence");
      return sequence(code2);
    }
    if (size >= 3 && (code2 === null || markdownLineEnding(code2))) {
      effects.exit("thematicBreak");
      return ok3(code2);
    }
    return nok(code2);
  }
  function sequence(code2) {
    if (code2 === marker) {
      effects.consume(code2);
      size++;
      return sequence;
    }
    effects.exit("thematicBreakSequence");
    return markdownSpace(code2) ? factorySpace(effects, atBreak, "whitespace")(code2) : atBreak(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/list.js
var list = {
  continuation: {
    tokenize: tokenizeListContinuation
  },
  exit: tokenizeListEnd,
  name: "list",
  tokenize: tokenizeListStart
};
var listItemPrefixWhitespaceConstruct = {
  partial: true,
  tokenize: tokenizeListItemPrefixWhitespace
};
var indentConstruct = {
  partial: true,
  tokenize: tokenizeIndent
};
function tokenizeListStart(effects, ok3, nok) {
  const self = this;
  const tail = self.events[self.events.length - 1];
  let initialSize = tail && tail[1].type === "linePrefix" ? tail[2].sliceSerialize(tail[1], true).length : 0;
  let size = 0;
  return start;
  function start(code2) {
    const kind = self.containerState.type || (code2 === 42 || code2 === 43 || code2 === 45 ? "listUnordered" : "listOrdered");
    if (kind === "listUnordered" ? !self.containerState.marker || code2 === self.containerState.marker : asciiDigit(code2)) {
      if (!self.containerState.type) {
        self.containerState.type = kind;
        effects.enter(kind, {
          _container: true
        });
      }
      if (kind === "listUnordered") {
        effects.enter("listItemPrefix");
        return code2 === 42 || code2 === 45 ? effects.check(thematicBreak, nok, atMarker)(code2) : atMarker(code2);
      }
      if (!self.interrupt || code2 === 49) {
        effects.enter("listItemPrefix");
        effects.enter("listItemValue");
        return inside(code2);
      }
    }
    return nok(code2);
  }
  function inside(code2) {
    if (asciiDigit(code2) && ++size < 10) {
      effects.consume(code2);
      return inside;
    }
    if ((!self.interrupt || size < 2) && (self.containerState.marker ? code2 === self.containerState.marker : code2 === 41 || code2 === 46)) {
      effects.exit("listItemValue");
      return atMarker(code2);
    }
    return nok(code2);
  }
  function atMarker(code2) {
    effects.enter("listItemMarker");
    effects.consume(code2);
    effects.exit("listItemMarker");
    self.containerState.marker = self.containerState.marker || code2;
    return effects.check(
      blankLine,
      // Can’t be empty when interrupting.
      self.interrupt ? nok : onBlank,
      effects.attempt(listItemPrefixWhitespaceConstruct, endOfPrefix, otherPrefix)
    );
  }
  function onBlank(code2) {
    self.containerState.initialBlankLine = true;
    initialSize++;
    return endOfPrefix(code2);
  }
  function otherPrefix(code2) {
    if (markdownSpace(code2)) {
      effects.enter("listItemPrefixWhitespace");
      effects.consume(code2);
      effects.exit("listItemPrefixWhitespace");
      return endOfPrefix;
    }
    return nok(code2);
  }
  function endOfPrefix(code2) {
    self.containerState.size = initialSize + self.sliceSerialize(effects.exit("listItemPrefix"), true).length;
    return ok3(code2);
  }
}
function tokenizeListContinuation(effects, ok3, nok) {
  const self = this;
  self.containerState._closeFlow = void 0;
  return effects.check(blankLine, onBlank, notBlank);
  function onBlank(code2) {
    self.containerState.furtherBlankLines = self.containerState.furtherBlankLines || self.containerState.initialBlankLine;
    return factorySpace(effects, ok3, "listItemIndent", self.containerState.size + 1)(code2);
  }
  function notBlank(code2) {
    if (self.containerState.furtherBlankLines || !markdownSpace(code2)) {
      self.containerState.furtherBlankLines = void 0;
      self.containerState.initialBlankLine = void 0;
      return notInCurrentItem(code2);
    }
    self.containerState.furtherBlankLines = void 0;
    self.containerState.initialBlankLine = void 0;
    return effects.attempt(indentConstruct, ok3, notInCurrentItem)(code2);
  }
  function notInCurrentItem(code2) {
    self.containerState._closeFlow = true;
    self.interrupt = void 0;
    return factorySpace(effects, effects.attempt(list, ok3, nok), "linePrefix", self.parser.constructs.disable.null.includes("codeIndented") ? void 0 : 4)(code2);
  }
}
function tokenizeIndent(effects, ok3, nok) {
  const self = this;
  return factorySpace(effects, afterPrefix, "listItemIndent", self.containerState.size + 1);
  function afterPrefix(code2) {
    const tail = self.events[self.events.length - 1];
    return tail && tail[1].type === "listItemIndent" && tail[2].sliceSerialize(tail[1], true).length === self.containerState.size ? ok3(code2) : nok(code2);
  }
}
function tokenizeListEnd(effects) {
  effects.exit(this.containerState.type);
}
function tokenizeListItemPrefixWhitespace(effects, ok3, nok) {
  const self = this;
  return factorySpace(effects, afterPrefix, "listItemPrefixWhitespace", self.parser.constructs.disable.null.includes("codeIndented") ? void 0 : 4 + 1);
  function afterPrefix(code2) {
    const tail = self.events[self.events.length - 1];
    return !markdownSpace(code2) && tail && tail[1].type === "listItemPrefixWhitespace" ? ok3(code2) : nok(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-core-commonmark@2.0.4/node_modules/micromark-core-commonmark/lib/setext-underline.js
var setextUnderline = {
  name: "setextUnderline",
  resolveTo: resolveToSetextUnderline,
  tokenize: tokenizeSetextUnderline
};
function resolveToSetextUnderline(events, context) {
  const editMap = new EditMap();
  let index2 = events.length;
  let content3;
  let text4;
  let definition2;
  while (index2--) {
    if (events[index2][0] === "enter") {
      if (events[index2][1].type === "content") {
        content3 = index2;
        break;
      }
      if (events[index2][1].type === "paragraph") {
        text4 = index2;
      }
    } else {
      if (events[index2][1].type === "content") {
        editMap.add(index2, 1, []);
      }
      if (!definition2 && events[index2][1].type === "definition") {
        definition2 = index2;
      }
    }
  }
  const heading = {
    type: "setextHeading",
    start: {
      ...events[content3][1].start
    },
    end: {
      ...events[events.length - 1][1].end
    }
  };
  events[text4][1].type = "setextHeadingText";
  if (definition2) {
    editMap.add(text4, 0, [["enter", heading, context]]);
    editMap.add(definition2 + 1, 0, [["exit", events[content3][1], context]]);
    events[content3][1].end = {
      ...events[definition2][1].end
    };
  } else {
    events[content3][1] = heading;
  }
  editMap.add(events.length, 0, [["exit", heading, context]]);
  editMap.consume(events);
  return events;
}
function tokenizeSetextUnderline(effects, ok3, nok) {
  const self = this;
  let marker;
  return start;
  function start(code2) {
    let index2 = self.events.length;
    let paragraph;
    while (index2--) {
      if (self.events[index2][1].type !== "lineEnding" && self.events[index2][1].type !== "linePrefix" && self.events[index2][1].type !== "content") {
        paragraph = self.events[index2][1].type === "paragraph";
        break;
      }
    }
    if (!self.parser.lazy[self.now().line] && (self.interrupt || paragraph)) {
      effects.enter("setextHeadingLine");
      marker = code2;
      return before(code2);
    }
    return nok(code2);
  }
  function before(code2) {
    effects.enter("setextHeadingLineSequence");
    return inside(code2);
  }
  function inside(code2) {
    if (code2 === marker) {
      effects.consume(code2);
      return inside;
    }
    effects.exit("setextHeadingLineSequence");
    return markdownSpace(code2) ? factorySpace(effects, after, "lineSuffix")(code2) : after(code2);
  }
  function after(code2) {
    if (code2 === null || markdownLineEnding(code2)) {
      effects.exit("setextHeadingLine");
      return ok3(code2);
    }
    return nok(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark@4.0.3/node_modules/micromark/lib/initialize/flow.js
var flow = {
  tokenize: initializeFlow
};
function initializeFlow(effects) {
  const self = this;
  const initial = effects.attempt(
    // Try to parse a blank line.
    blankLine,
    atBlankEnding,
    // Try to parse initial flow (essentially, only code).
    effects.attempt(this.parser.constructs.flowInitial, afterConstruct, factorySpace(effects, effects.attempt(this.parser.constructs.flow, afterConstruct, effects.attempt(content2, afterConstruct)), "linePrefix"))
  );
  return initial;
  function atBlankEnding(code2) {
    if (code2 === null) {
      effects.consume(code2);
      return;
    }
    effects.enter("lineEndingBlank");
    effects.consume(code2);
    effects.exit("lineEndingBlank");
    self.currentConstruct = void 0;
    return initial;
  }
  function afterConstruct(code2) {
    if (code2 === null) {
      effects.consume(code2);
      return;
    }
    effects.enter("lineEnding");
    effects.consume(code2);
    effects.exit("lineEnding");
    self.currentConstruct = void 0;
    return initial;
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark@4.0.3/node_modules/micromark/lib/initialize/text.js
var resolver = {
  resolveAll: createResolver()
};
var string = initializeFactory("string");
var text = initializeFactory("text");
function initializeFactory(field) {
  return {
    resolveAll: createResolver(field === "text" ? resolveAllLineSuffixes : void 0),
    tokenize: initializeText
  };
  function initializeText(effects) {
    const self = this;
    const constructs2 = this.parser.constructs[field];
    const text4 = effects.attempt(constructs2, start, notText);
    return start;
    function start(code2) {
      return atBreak(code2) ? text4(code2) : notText(code2);
    }
    function notText(code2) {
      if (code2 === null) {
        effects.consume(code2);
        return;
      }
      effects.enter("data");
      effects.consume(code2);
      return data;
    }
    function data(code2) {
      if (atBreak(code2)) {
        effects.exit("data");
        return text4(code2);
      }
      effects.consume(code2);
      return data;
    }
    function atBreak(code2) {
      if (code2 === null) {
        return true;
      }
      const list2 = constructs2[code2];
      let index2 = -1;
      if (list2) {
        while (++index2 < list2.length) {
          const item = list2[index2];
          if (!item.previous || item.previous.call(self, self.previous)) {
            return true;
          }
        }
      }
      return false;
    }
  }
}
function createResolver(extraResolver) {
  return resolveAllText;
  function resolveAllText(events, context) {
    let index2 = -1;
    let enter;
    while (++index2 <= events.length) {
      if (enter === void 0) {
        if (events[index2] && events[index2][1].type === "data") {
          enter = index2;
          index2++;
        }
      } else if (!events[index2] || events[index2][1].type !== "data") {
        if (index2 !== enter + 2) {
          events[enter][1].end = events[index2 - 1][1].end;
          events.splice(enter + 2, index2 - enter - 2);
          index2 = enter + 2;
        }
        enter = void 0;
      }
    }
    return extraResolver ? extraResolver(events, context) : events;
  }
}
function resolveAllLineSuffixes(events, context) {
  const editMap = new EditMap();
  let eventIndex = 0;
  while (++eventIndex <= events.length) {
    if ((eventIndex === events.length || events[eventIndex][1].type === "lineEnding") && events[eventIndex - 1][1].type === "data") {
      const data = events[eventIndex - 1][1];
      const chunks = context.sliceStream(data);
      let index2 = chunks.length;
      let bufferIndex = -1;
      let size = 0;
      let tabs;
      while (index2--) {
        const chunk = chunks[index2];
        if (typeof chunk === "string") {
          bufferIndex = chunk.length;
          while (chunk.charCodeAt(bufferIndex - 1) === 32) {
            size++;
            bufferIndex--;
          }
          if (bufferIndex) {
            break;
          }
          bufferIndex = -1;
        } else if (chunk === -2) {
          tabs = true;
          size++;
        } else if (chunk === -1) {
        } else {
          index2++;
          break;
        }
      }
      if (context._contentTypeTextTrailing && eventIndex === events.length) {
        size = 0;
      }
      if (size) {
        const token = {
          type: eventIndex === events.length || tabs || size < 2 ? "lineSuffix" : "hardBreakTrailing",
          start: {
            _bufferIndex: index2 ? bufferIndex : data.start._bufferIndex + bufferIndex,
            _index: data.start._index + index2,
            line: data.end.line,
            column: data.end.column - size,
            offset: data.end.offset - size
          },
          end: {
            ...data.end
          }
        };
        data.end = {
          ...token.start
        };
        if (data.start.offset === data.end.offset) {
          Object.assign(data, token);
        } else {
          editMap.add(eventIndex, 0, [["enter", token, context], ["exit", token, context]]);
        }
      }
      eventIndex++;
    }
  }
  editMap.consume(events);
  return events;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark@4.0.3/node_modules/micromark/lib/constructs.js
var constructs_exports = {};
__export(constructs_exports, {
  attentionMarkers: () => attentionMarkers,
  contentInitial: () => contentInitial,
  disable: () => disable,
  document: () => document3,
  flow: () => flow2,
  flowInitial: () => flowInitial,
  insideSpan: () => insideSpan,
  string: () => string2,
  text: () => text2
});
var document3 = {
  [42]: list,
  [43]: list,
  [45]: list,
  [48]: list,
  [49]: list,
  [50]: list,
  [51]: list,
  [52]: list,
  [53]: list,
  [54]: list,
  [55]: list,
  [56]: list,
  [57]: list,
  [62]: blockQuote
};
var contentInitial = {
  [91]: definition
};
var flowInitial = {
  [-2]: codeIndented,
  [-1]: codeIndented,
  [32]: codeIndented
};
var flow2 = {
  [35]: headingAtx,
  [42]: thematicBreak,
  [45]: [setextUnderline, thematicBreak],
  [60]: htmlFlow,
  [61]: setextUnderline,
  [95]: thematicBreak,
  [96]: codeFenced,
  [126]: codeFenced
};
var string2 = {
  [38]: characterReference,
  [92]: characterEscape
};
var text2 = {
  [-5]: lineEnding,
  [-4]: lineEnding,
  [-3]: lineEnding,
  [33]: labelStartImage,
  [38]: characterReference,
  [42]: attention,
  [60]: [autolink, htmlText],
  [91]: labelStartLink,
  [92]: [hardBreakEscape, characterEscape],
  [93]: labelEnd,
  [95]: attention,
  [96]: codeText
};
var insideSpan = {
  null: [attention, resolver]
};
var attentionMarkers = {
  null: [42, 95]
};
var disable = {
  null: []
};

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark@4.0.3/node_modules/micromark/lib/create-tokenizer.js
function createTokenizer(parser, initialize, from) {
  let point3 = {
    _bufferIndex: -1,
    _index: 0,
    line: from && from.line || 1,
    column: from && from.column || 1,
    offset: from && from.offset || 0
  };
  const columnStart = {};
  const resolveAllConstructs = [];
  let chunks = [];
  let stack = [];
  let consumed = true;
  const effects = {
    attempt: constructFactory(onsuccessfulconstruct),
    check: constructFactory(onsuccessfulcheck),
    consume,
    enter,
    exit: exit3,
    interrupt: constructFactory(onsuccessfulcheck, {
      interrupt: true
    })
  };
  const context = {
    code: null,
    containerState: {},
    defineSkip,
    events: [],
    now,
    parser,
    previous: null,
    sliceSerialize,
    sliceStream,
    write
  };
  let state = initialize.tokenize.call(context, effects);
  let expectedCode;
  if (initialize.resolveAll) {
    resolveAllConstructs.push(initialize);
  }
  return context;
  function write(slice) {
    chunks = push(chunks, slice);
    main();
    if (chunks[chunks.length - 1] !== null) {
      return [];
    }
    addResult(initialize, 0);
    context.events = resolveAll(resolveAllConstructs, context.events, context);
    return context.events;
  }
  function sliceSerialize(token, expandTabs) {
    return serializeChunks(sliceStream(token), expandTabs);
  }
  function sliceStream(token) {
    return sliceChunks(chunks, token);
  }
  function now() {
    const {
      _bufferIndex,
      _index,
      line,
      column,
      offset
    } = point3;
    return {
      _bufferIndex,
      _index,
      line,
      column,
      offset
    };
  }
  function defineSkip(value) {
    columnStart[value.line] = value.column;
    accountForPotentialSkip();
  }
  function main() {
    while (point3._index < chunks.length) {
      const chunk = chunks[point3._index];
      if (typeof chunk === "string") {
        const chunkIndex = point3._index;
        if (point3._bufferIndex < 0) {
          point3._bufferIndex = 0;
        }
        while (point3._index === chunkIndex && point3._bufferIndex < chunk.length) {
          go(chunk.charCodeAt(point3._bufferIndex));
        }
      } else {
        go(chunk);
      }
    }
  }
  function go(code2) {
    consumed = void 0;
    expectedCode = code2;
    state = state(code2);
  }
  function consume(code2) {
    if (markdownLineEnding(code2)) {
      point3.line++;
      point3.column = 1;
      point3.offset += code2 === -3 ? 2 : 1;
      accountForPotentialSkip();
    } else if (code2 !== -1) {
      point3.column++;
      point3.offset++;
    }
    if (point3._bufferIndex < 0) {
      point3._index++;
    } else {
      point3._bufferIndex++;
      if (point3._bufferIndex === // Points w/ non-negative `_bufferIndex` reference
      // strings.
      /** @type {string} */
      chunks[point3._index].length) {
        point3._bufferIndex = -1;
        point3._index++;
      }
    }
    context.previous = code2;
    consumed = true;
  }
  function enter(type, fields) {
    const token = fields || {};
    token.type = type;
    token.start = now();
    context.events.push(["enter", token, context]);
    stack.push(token);
    return token;
  }
  function exit3(type) {
    const token = stack.pop();
    token.end = now();
    context.events.push(["exit", token, context]);
    return token;
  }
  function onsuccessfulconstruct(construct, info) {
    addResult(construct, info.from);
  }
  function onsuccessfulcheck(_, info) {
    info.restore();
  }
  function constructFactory(onreturn, fields) {
    return hook;
    function hook(constructs2, returnState, bogusState) {
      let listOfConstructs;
      let constructIndex;
      let currentConstruct;
      let info;
      return Array.isArray(constructs2) ? (
        /* c8 ignore next 1 */
        handleListOfConstructs(constructs2)
      ) : "tokenize" in constructs2 ? (
        // Looks like a construct.
        handleListOfConstructs([
          /** @type {Construct} */
          constructs2
        ])
      ) : handleMapOfConstructs(constructs2);
      function handleMapOfConstructs(map) {
        return start;
        function start(code2) {
          const left = code2 !== null && map[code2];
          const all2 = code2 !== null && map.null;
          const list2 = [
            // To do: add more extension tests.
            /* c8 ignore next 2 */
            ...Array.isArray(left) ? left : left ? [left] : [],
            ...Array.isArray(all2) ? all2 : all2 ? [all2] : []
          ];
          return handleListOfConstructs(list2)(code2);
        }
      }
      function handleListOfConstructs(list2) {
        listOfConstructs = list2;
        constructIndex = 0;
        if (list2.length === 0) {
          return bogusState;
        }
        return handleConstruct(list2[constructIndex]);
      }
      function handleConstruct(construct) {
        return start;
        function start(code2) {
          info = store();
          currentConstruct = construct;
          if (!construct.partial) {
            context.currentConstruct = construct;
          }
          if (construct.name && context.parser.constructs.disable.null.includes(construct.name)) {
            return nok(code2);
          }
          return construct.tokenize.call(
            // If we do have fields, create an object w/ `context` as its
            // prototype.
            // This allows a “live binding”, which is needed for `interrupt`.
            fields ? Object.assign(Object.create(context), fields) : context,
            effects,
            ok3,
            nok
          )(code2);
        }
      }
      function ok3(code2) {
        consumed = true;
        onreturn(currentConstruct, info);
        return returnState;
      }
      function nok(code2) {
        consumed = true;
        info.restore();
        if (++constructIndex < listOfConstructs.length) {
          return handleConstruct(listOfConstructs[constructIndex]);
        }
        return bogusState;
      }
    }
  }
  function addResult(construct, from2) {
    if (construct.resolveAll && !resolveAllConstructs.includes(construct)) {
      resolveAllConstructs.push(construct);
    }
    if (construct.resolve) {
      splice(context.events, from2, context.events.length - from2, construct.resolve(context.events.slice(from2), context));
    }
    if (construct.resolveTo) {
      context.events = construct.resolveTo(context.events, context);
    }
  }
  function store() {
    const startPoint = now();
    const startPrevious = context.previous;
    const startCurrentConstruct = context.currentConstruct;
    const startEventsIndex = context.events.length;
    const startStack = Array.from(stack);
    return {
      from: startEventsIndex,
      restore
    };
    function restore() {
      point3 = startPoint;
      context.previous = startPrevious;
      context.currentConstruct = startCurrentConstruct;
      context.events.length = startEventsIndex;
      stack = startStack;
      accountForPotentialSkip();
    }
  }
  function accountForPotentialSkip() {
    if (point3.line in columnStart && point3.column < 2) {
      point3.column = columnStart[point3.line];
      point3.offset += columnStart[point3.line] - 1;
    }
  }
}
function sliceChunks(chunks, token) {
  const startIndex = token.start._index;
  const startBufferIndex = token.start._bufferIndex;
  const endIndex = token.end._index;
  const endBufferIndex = token.end._bufferIndex;
  let view;
  if (startIndex === endIndex) {
    view = [chunks[startIndex].slice(startBufferIndex, endBufferIndex)];
  } else {
    view = chunks.slice(startIndex, endIndex);
    if (startBufferIndex > -1) {
      const head = view[0];
      if (typeof head === "string") {
        view[0] = head.slice(startBufferIndex);
      } else {
        view.shift();
      }
    }
    if (endBufferIndex > 0) {
      view.push(chunks[endIndex].slice(0, endBufferIndex));
    }
  }
  return view;
}
function serializeChunks(chunks, expandTabs) {
  let index2 = -1;
  const result = [];
  let atTab;
  while (++index2 < chunks.length) {
    const chunk = chunks[index2];
    let value;
    if (typeof chunk === "string") {
      value = chunk;
    } else {
      switch (chunk) {
        case -5: {
          value = "\r";
          break;
        }
        case -4: {
          value = "\n";
          break;
        }
        case -3: {
          value = "\r\n";
          break;
        }
        case -2: {
          value = expandTabs ? " " : "	";
          break;
        }
        case -1: {
          if (!expandTabs && atTab) {
            continue;
          }
          value = " ";
          break;
        }
        default: {
          value = String.fromCharCode(chunk);
        }
      }
    }
    atTab = chunk === -2;
    result.push(value);
  }
  return result.join("");
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark@4.0.3/node_modules/micromark/lib/parse.js
function parse(options) {
  const settings = options || {};
  const constructs2 = (
    /** @type {FullNormalizedExtension} */
    combineExtensions([constructs_exports, ...settings.extensions || []])
  );
  const parser = {
    constructs: constructs2,
    content: create(content),
    defined: [],
    document: create(document2),
    flow: create(flow),
    lazy: {},
    string: create(string),
    text: create(text)
  };
  return parser;
  function create(initial) {
    return creator;
    function creator(from) {
      return createTokenizer(parser, initial, from);
    }
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark@4.0.3/node_modules/micromark/lib/postprocess.js
function postprocess(events) {
  while (!subtokenize(events)) {
  }
  return events;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark@4.0.3/node_modules/micromark/lib/preprocess.js
var search = /[\0\t\n\r]/g;
function preprocess() {
  let column = 1;
  let buffer = "";
  let start = true;
  let atCarriageReturn;
  return preprocessor;
  function preprocessor(value, encoding, end) {
    value = buffer + (typeof value === "string" ? value.toString() : new TextDecoder(encoding || void 0).decode(value));
    const chunks = [];
    let startPosition = 0;
    buffer = "";
    if (start) {
      if (value.charCodeAt(0) === 65279) {
        startPosition++;
      }
      start = void 0;
    }
    while (startPosition < value.length) {
      search.lastIndex = startPosition;
      const match = search.exec(value);
      const endPosition = match && match.index !== void 0 ? match.index : value.length;
      const code2 = value.charCodeAt(endPosition);
      if (!match) {
        buffer = value.slice(startPosition);
        break;
      }
      if (code2 === 10 && startPosition === endPosition && atCarriageReturn) {
        chunks.push(-3);
        atCarriageReturn = void 0;
      } else {
        if (atCarriageReturn) {
          chunks.push(-5);
          atCarriageReturn = void 0;
        }
        if (startPosition < endPosition) {
          chunks.push(value.slice(startPosition, endPosition));
          column += endPosition - startPosition;
        }
        switch (code2) {
          case 0: {
            chunks.push(65533);
            column++;
            break;
          }
          case 9: {
            const next = Math.ceil(column / 4) * 4;
            chunks.push(-2);
            while (column++ < next) {
              chunks.push(-1);
            }
            break;
          }
          case 10: {
            chunks.push(-4);
            column = 1;
            break;
          }
          default: {
            atCarriageReturn = true;
            column = 1;
          }
        }
      }
      startPosition = endPosition + 1;
    }
    if (end) {
      if (atCarriageReturn) {
        chunks.push(-5);
      }
      if (buffer) {
        chunks.push(buffer);
      }
      chunks.push(null);
    }
    return chunks;
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-util-decode-string@2.0.1/node_modules/micromark-util-decode-string/index.js
var characterEscapeOrReference = /\\([!-/:-@[-`{-~])|&(#(?:\d{1,7}|x[\da-f]{1,6})|[\da-z]{1,31});/gi;
function decodeString(value) {
  return value.replace(characterEscapeOrReference, decode);
}
function decode($0, $1, $2) {
  if ($1) {
    return $1;
  }
  const head = $2.charCodeAt(0);
  if (head === 35) {
    const head2 = $2.charCodeAt(1);
    const hex = head2 === 120 || head2 === 88;
    return decodeNumericCharacterReference($2.slice(hex ? 2 : 1), hex ? 16 : 10);
  }
  return decodeNamedCharacterReference($2) || $0;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/unist-util-stringify-position@4.0.0/node_modules/unist-util-stringify-position/lib/index.js
function stringifyPosition(value) {
  if (!value || typeof value !== "object") {
    return "";
  }
  if ("position" in value || "type" in value) {
    return position(value.position);
  }
  if ("start" in value || "end" in value) {
    return position(value);
  }
  if ("line" in value || "column" in value) {
    return point(value);
  }
  return "";
}
function point(point3) {
  return index(point3 && point3.line) + ":" + index(point3 && point3.column);
}
function position(pos) {
  return point(pos && pos.start) + "-" + point(pos && pos.end);
}
function index(value) {
  return value && typeof value === "number" ? value : 1;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/mdast-util-from-markdown@2.1.0/node_modules/mdast-util-from-markdown/lib/index.js
var own = {}.hasOwnProperty;
function fromMarkdown(value, encoding, options) {
  if (encoding && typeof encoding === "object") {
    options = encoding;
    encoding = void 0;
  }
  return compiler(options)(postprocess(parse(options).document().write(preprocess()(value, encoding, true))));
}
function compiler(options) {
  const config = {
    afterExit: [],
    beforeEnter: [],
    transforms: [],
    canContainEols: ["emphasis", "fragment", "heading", "paragraph", "strong"],
    enter: {
      autolink: opener(link),
      autolinkProtocol: onenterdata,
      autolinkEmail: onenterdata,
      atxHeading: opener(heading),
      blockQuote: opener(blockQuote2),
      characterEscape: onenterdata,
      characterReference: onenterdata,
      codeFenced: opener(codeFlow),
      codeFencedFenceInfo: buffer,
      codeFencedFenceMeta: buffer,
      codeIndented: opener(codeFlow, buffer),
      codeText: opener(codeText2, buffer),
      codeTextData: onenterdata,
      data: onenterdata,
      codeFlowValue: onenterdata,
      definition: opener(definition2),
      definitionDestinationString: buffer,
      definitionLabelString: buffer,
      definitionTitleString: buffer,
      emphasis: opener(emphasis),
      hardBreakEscape: opener(hardBreak),
      hardBreakTrailing: opener(hardBreak),
      htmlFlow: opener(html, buffer),
      htmlFlowData: onenterdata,
      htmlText: opener(html, buffer),
      htmlTextData: onenterdata,
      image: opener(image),
      label: buffer,
      link: opener(link),
      listItem: opener(listItem),
      listItemValue: onenterlistitemvalue,
      listOrdered: opener(list2, onenterlistordered),
      listUnordered: opener(list2),
      paragraph: opener(paragraph),
      reference: onenterreference,
      referenceString: buffer,
      resourceDestinationString: buffer,
      resourceTitleString: buffer,
      setextHeading: opener(heading),
      strong: opener(strong),
      thematicBreak: opener(thematicBreak2)
    },
    exit: {
      atxHeading: closer(),
      atxHeadingSequence: onexitatxheadingsequence,
      autolink: closer(),
      autolinkEmail: onexitautolinkemail,
      autolinkProtocol: onexitautolinkprotocol,
      blockQuote: closer(),
      characterEscapeValue: onexitdata,
      characterReferenceMarkerHexadecimal: onexitcharacterreferencemarker,
      characterReferenceMarkerNumeric: onexitcharacterreferencemarker,
      characterReferenceValue: onexitcharacterreferencevalue,
      characterReference: onexitcharacterreference,
      codeFenced: closer(onexitcodefenced),
      codeFencedFence: onexitcodefencedfence,
      codeFencedFenceInfo: onexitcodefencedfenceinfo,
      codeFencedFenceMeta: onexitcodefencedfencemeta,
      codeFlowValue: onexitdata,
      codeIndented: closer(onexitcodeindented),
      codeText: closer(onexitcodetext),
      codeTextData: onexitdata,
      data: onexitdata,
      definition: closer(),
      definitionDestinationString: onexitdefinitiondestinationstring,
      definitionLabelString: onexitdefinitionlabelstring,
      definitionTitleString: onexitdefinitiontitlestring,
      emphasis: closer(),
      hardBreakEscape: closer(onexithardbreak),
      hardBreakTrailing: closer(onexithardbreak),
      htmlFlow: closer(onexithtmlflow),
      htmlFlowData: onexitdata,
      htmlText: closer(onexithtmltext),
      htmlTextData: onexitdata,
      image: closer(onexitimage),
      label: onexitlabel,
      labelText: onexitlabeltext,
      lineEnding: onexitlineending,
      link: closer(onexitlink),
      listItem: closer(),
      listOrdered: closer(),
      listUnordered: closer(),
      paragraph: closer(),
      referenceString: onexitreferencestring,
      resourceDestinationString: onexitresourcedestinationstring,
      resourceTitleString: onexitresourcetitlestring,
      resource: onexitresource,
      setextHeading: closer(onexitsetextheading),
      setextHeadingLineSequence: onexitsetextheadinglinesequence,
      setextHeadingText: onexitsetextheadingtext,
      strong: closer(),
      thematicBreak: closer()
    }
  };
  configure(config, (options || {}).mdastExtensions || []);
  const data = {};
  return compile;
  function compile(events) {
    let tree = {
      type: "root",
      children: [],
      position: void 0
    };
    const context = {
      stack: [tree],
      tokenStack: [],
      config,
      enter,
      exit: exit3,
      buffer,
      resume,
      data
    };
    const listStack = [];
    const prepared = [];
    let index2 = -1;
    while (++index2 < events.length) {
      prepared.push(events[index2]);
      if (events[index2][1].type === "listOrdered" || events[index2][1].type === "listUnordered") {
        if (events[index2][0] === "enter") {
          listStack.push(prepared.length - 1);
        } else {
          const tail = listStack.pop();
          prepareList(prepared, tail);
        }
      }
    }
    events = prepared;
    index2 = -1;
    while (++index2 < events.length) {
      const handler = config[events[index2][0]];
      if (events[index2][0] === "enter" && config.beforeEnter.length > 0) {
        callListeners(config.beforeEnter, {
          ...context,
          sliceSerialize: events[index2][2].sliceSerialize
        }, events[index2][1]);
      }
      if (own.call(handler, events[index2][1].type)) {
        handler[events[index2][1].type].call({
          ...context,
          sliceSerialize: events[index2][2].sliceSerialize
        }, events[index2][1]);
      }
      if (events[index2][0] === "exit" && config.afterExit.length > 0) {
        callListeners(config.afterExit, {
          ...context,
          sliceSerialize: events[index2][2].sliceSerialize
        }, events[index2][1]);
      }
    }
    if (context.tokenStack.length > 0) {
      const tail = context.tokenStack[context.tokenStack.length - 1];
      const handler = tail[1] || defaultOnError;
      handler.call(context, void 0, tail[0]);
    }
    tree.position = {
      start: point2(events.length > 0 ? events[0][1].start : {
        line: 1,
        column: 1,
        offset: 0
      }),
      end: point2(events.length > 0 ? events[events.length - 2][1].end : {
        line: 1,
        column: 1,
        offset: 0
      })
    };
    index2 = -1;
    while (++index2 < config.transforms.length) {
      tree = config.transforms[index2](tree) || tree;
    }
    return tree;
  }
  function callListeners(listeners, context, token) {
    let index2 = -1;
    while (++index2 < listeners.length) {
      listeners[index2].call(context, token);
    }
  }
  function prepareList(events, start) {
    const end = events.length - 1;
    let index2 = start - 1;
    let containerBalance = -1;
    let listSpread = false;
    let listItem2;
    let lineIndex;
    let firstBlankLineIndex;
    let atMarker;
    const insertions = [];
    while (++index2 <= end) {
      const event = events[index2];
      switch (event[1].type) {
        case "listUnordered":
        case "listOrdered":
        case "blockQuote": {
          if (event[0] === "enter") {
            containerBalance++;
          } else {
            containerBalance--;
          }
          atMarker = void 0;
          break;
        }
        case "lineEndingBlank": {
          if (event[0] === "enter") {
            if (listItem2 && !atMarker && !containerBalance && !firstBlankLineIndex) {
              firstBlankLineIndex = index2;
            }
            atMarker = void 0;
          }
          break;
        }
        case "linePrefix":
        case "listItemValue":
        case "listItemMarker":
        case "listItemPrefix":
        case "listItemPrefixWhitespace": {
          break;
        }
        default: {
          atMarker = void 0;
        }
      }
      if (!containerBalance && event[0] === "enter" && event[1].type === "listItemPrefix" || containerBalance === -1 && event[0] === "exit" && (event[1].type === "listUnordered" || event[1].type === "listOrdered")) {
        if (listItem2) {
          let tailIndex = index2;
          lineIndex = void 0;
          while (tailIndex--) {
            const tailEvent = events[tailIndex];
            if (tailEvent[1].type === "lineEnding" || tailEvent[1].type === "lineEndingBlank") {
              if (tailEvent[0] === "exit") continue;
              if (lineIndex) {
                events[lineIndex][1].type = "lineEndingBlank";
                listSpread = true;
              }
              tailEvent[1].type = "lineEnding";
              lineIndex = tailIndex;
            } else if (tailEvent[1].type === "linePrefix" || tailEvent[1].type === "blockQuotePrefix" || tailEvent[1].type === "blockQuotePrefixWhitespace" || tailEvent[1].type === "blockQuoteMarker" || tailEvent[1].type === "listItemIndent") {
            } else {
              break;
            }
          }
          if (firstBlankLineIndex && (!lineIndex || firstBlankLineIndex < lineIndex)) {
            listItem2._spread = true;
          }
          listItem2.end = Object.assign({}, lineIndex ? events[lineIndex][1].start : event[1].end);
          insertions.push({
            at: lineIndex || index2,
            event: ["exit", listItem2, event[2]]
          });
        }
        if (event[1].type === "listItemPrefix") {
          const item = {
            type: "listItem",
            _spread: false,
            start: Object.assign({}, event[1].start),
            // @ts-expect-error: we’ll add `end` in a second.
            end: void 0
          };
          listItem2 = item;
          insertions.push({
            at: index2,
            event: ["enter", item, event[2]]
          });
          firstBlankLineIndex = void 0;
          atMarker = true;
        }
      }
    }
    const listEvents = events.splice(start);
    let insertion = 0;
    index2 = -1;
    while (++index2 < listEvents.length) {
      while (insertion < insertions.length && insertions[insertion].at === start + index2) {
        events.push(insertions[insertion++].event);
      }
      events.push(listEvents[index2]);
    }
    events[start][1]._spread = listSpread;
  }
  function opener(create, and) {
    return open;
    function open(token) {
      enter.call(this, create(token), token);
      if (and) and.call(this, token);
    }
  }
  function buffer() {
    this.stack.push({
      type: "fragment",
      children: []
    });
  }
  function enter(node2, token, errorHandler) {
    const parent = this.stack[this.stack.length - 1];
    const siblings = parent.children;
    siblings.push(node2);
    this.stack.push(node2);
    this.tokenStack.push([token, errorHandler || void 0]);
    node2.position = {
      start: point2(token.start),
      // @ts-expect-error: `end` will be patched later.
      end: void 0
    };
  }
  function closer(and) {
    return close;
    function close(token) {
      if (and) and.call(this, token);
      exit3.call(this, token);
    }
  }
  function exit3(token, onExitError) {
    const node2 = this.stack.pop();
    const open = this.tokenStack.pop();
    if (!open) {
      throw new Error("Cannot close `" + token.type + "` (" + stringifyPosition({
        start: token.start,
        end: token.end
      }) + "): it\u2019s not open");
    }
    if (open[0].type !== token.type) {
      if (onExitError) {
        onExitError.call(this, token, open[0]);
      } else {
        const handler = open[1] || defaultOnError;
        handler.call(this, token, open[0]);
      }
    }
    node2.position.end = point2(token.end);
  }
  function resume() {
    return toString(this.stack.pop());
  }
  function onenterlistordered() {
    this.data.expectingFirstListItemValue = true;
  }
  function onenterlistitemvalue(token) {
    if (this.data.expectingFirstListItemValue) {
      const ancestor = this.stack[this.stack.length - 2];
      ancestor.start = Number.parseInt(this.sliceSerialize(token), 10);
      this.data.expectingFirstListItemValue = void 0;
    }
  }
  function onexitcodefencedfenceinfo() {
    const data2 = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.lang = data2;
  }
  function onexitcodefencedfencemeta() {
    const data2 = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.meta = data2;
  }
  function onexitcodefencedfence() {
    if (this.data.flowCodeInside) return;
    this.buffer();
    this.data.flowCodeInside = true;
  }
  function onexitcodefenced() {
    const data2 = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.value = data2.replace(/^(\r?\n|\r)|(\r?\n|\r)$/g, "");
    this.data.flowCodeInside = void 0;
  }
  function onexitcodeindented() {
    const data2 = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.value = data2.replace(/(\r?\n|\r)$/g, "");
  }
  function onexitdefinitionlabelstring(token) {
    const label = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.label = label;
    node2.identifier = normalizeIdentifier(this.sliceSerialize(token)).toLowerCase();
  }
  function onexitdefinitiontitlestring() {
    const data2 = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.title = data2;
  }
  function onexitdefinitiondestinationstring() {
    const data2 = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.url = data2;
  }
  function onexitatxheadingsequence(token) {
    const node2 = this.stack[this.stack.length - 1];
    if (!node2.depth) {
      const depth = this.sliceSerialize(token).length;
      node2.depth = depth;
    }
  }
  function onexitsetextheadingtext() {
    this.data.setextHeadingSlurpLineEnding = true;
  }
  function onexitsetextheadinglinesequence(token) {
    const node2 = this.stack[this.stack.length - 1];
    node2.depth = this.sliceSerialize(token).codePointAt(0) === 61 ? 1 : 2;
  }
  function onexitsetextheading() {
    this.data.setextHeadingSlurpLineEnding = void 0;
  }
  function onenterdata(token) {
    const node2 = this.stack[this.stack.length - 1];
    const siblings = node2.children;
    let tail = siblings[siblings.length - 1];
    if (!tail || tail.type !== "text") {
      tail = text4();
      tail.position = {
        start: point2(token.start),
        // @ts-expect-error: we’ll add `end` later.
        end: void 0
      };
      siblings.push(tail);
    }
    this.stack.push(tail);
  }
  function onexitdata(token) {
    const tail = this.stack.pop();
    tail.value += this.sliceSerialize(token);
    tail.position.end = point2(token.end);
  }
  function onexitlineending(token) {
    const context = this.stack[this.stack.length - 1];
    if (this.data.atHardBreak) {
      const tail = context.children[context.children.length - 1];
      tail.position.end = point2(token.end);
      this.data.atHardBreak = void 0;
      return;
    }
    if (!this.data.setextHeadingSlurpLineEnding && config.canContainEols.includes(context.type)) {
      onenterdata.call(this, token);
      onexitdata.call(this, token);
    }
  }
  function onexithardbreak() {
    this.data.atHardBreak = true;
  }
  function onexithtmlflow() {
    const data2 = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.value = data2;
  }
  function onexithtmltext() {
    const data2 = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.value = data2;
  }
  function onexitcodetext() {
    const data2 = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.value = data2;
  }
  function onexitlink() {
    const node2 = this.stack[this.stack.length - 1];
    if (this.data.inReference) {
      const referenceType = this.data.referenceType || "shortcut";
      node2.type += "Reference";
      node2.referenceType = referenceType;
      delete node2.url;
      delete node2.title;
    } else {
      delete node2.identifier;
      delete node2.label;
    }
    this.data.referenceType = void 0;
  }
  function onexitimage() {
    const node2 = this.stack[this.stack.length - 1];
    if (this.data.inReference) {
      const referenceType = this.data.referenceType || "shortcut";
      node2.type += "Reference";
      node2.referenceType = referenceType;
      delete node2.url;
      delete node2.title;
    } else {
      delete node2.identifier;
      delete node2.label;
    }
    this.data.referenceType = void 0;
  }
  function onexitlabeltext(token) {
    const string3 = this.sliceSerialize(token);
    const ancestor = this.stack[this.stack.length - 2];
    ancestor.label = decodeString(string3);
    ancestor.identifier = normalizeIdentifier(string3).toLowerCase();
  }
  function onexitlabel() {
    const fragment = this.stack[this.stack.length - 1];
    const value = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    this.data.inReference = true;
    if (node2.type === "link") {
      const children = fragment.children;
      node2.children = children;
    } else {
      node2.alt = value;
    }
  }
  function onexitresourcedestinationstring() {
    const data2 = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.url = data2;
  }
  function onexitresourcetitlestring() {
    const data2 = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.title = data2;
  }
  function onexitresource() {
    this.data.inReference = void 0;
  }
  function onenterreference() {
    this.data.referenceType = "collapsed";
  }
  function onexitreferencestring(token) {
    const label = this.resume();
    const node2 = this.stack[this.stack.length - 1];
    node2.label = label;
    node2.identifier = normalizeIdentifier(this.sliceSerialize(token)).toLowerCase();
    this.data.referenceType = "full";
  }
  function onexitcharacterreferencemarker(token) {
    this.data.characterReferenceType = token.type;
  }
  function onexitcharacterreferencevalue(token) {
    const data2 = this.sliceSerialize(token);
    const type = this.data.characterReferenceType;
    let value;
    if (type) {
      value = decodeNumericCharacterReference(data2, type === "characterReferenceMarkerNumeric" ? 10 : 16);
      this.data.characterReferenceType = void 0;
    } else {
      const result = decodeNamedCharacterReference(data2);
      value = result;
    }
    const tail = this.stack[this.stack.length - 1];
    tail.value += value;
  }
  function onexitcharacterreference(token) {
    const tail = this.stack.pop();
    tail.position.end = point2(token.end);
  }
  function onexitautolinkprotocol(token) {
    onexitdata.call(this, token);
    const node2 = this.stack[this.stack.length - 1];
    node2.url = this.sliceSerialize(token);
  }
  function onexitautolinkemail(token) {
    onexitdata.call(this, token);
    const node2 = this.stack[this.stack.length - 1];
    node2.url = "mailto:" + this.sliceSerialize(token);
  }
  function blockQuote2() {
    return {
      type: "blockquote",
      children: [],
      position: void 0
    };
  }
  function codeFlow() {
    return {
      type: "code",
      lang: null,
      meta: null,
      value: "",
      position: void 0
    };
  }
  function codeText2() {
    return {
      type: "inlineCode",
      value: "",
      position: void 0
    };
  }
  function definition2() {
    return {
      type: "definition",
      identifier: "",
      label: null,
      title: null,
      url: "",
      position: void 0
    };
  }
  function emphasis() {
    return {
      type: "emphasis",
      children: [],
      position: void 0
    };
  }
  function heading() {
    return {
      type: "heading",
      // @ts-expect-error `depth` will be set later.
      depth: 0,
      children: [],
      position: void 0
    };
  }
  function hardBreak() {
    return {
      type: "break",
      position: void 0
    };
  }
  function html() {
    return {
      type: "html",
      value: "",
      position: void 0
    };
  }
  function image() {
    return {
      type: "image",
      title: null,
      url: "",
      alt: null,
      position: void 0
    };
  }
  function link() {
    return {
      type: "link",
      title: null,
      url: "",
      children: [],
      position: void 0
    };
  }
  function list2(token) {
    return {
      type: "list",
      ordered: token.type === "listOrdered",
      start: null,
      spread: token._spread,
      children: [],
      position: void 0
    };
  }
  function listItem(token) {
    return {
      type: "listItem",
      spread: token._spread,
      checked: null,
      children: [],
      position: void 0
    };
  }
  function paragraph() {
    return {
      type: "paragraph",
      children: [],
      position: void 0
    };
  }
  function strong() {
    return {
      type: "strong",
      children: [],
      position: void 0
    };
  }
  function text4() {
    return {
      type: "text",
      value: "",
      position: void 0
    };
  }
  function thematicBreak2() {
    return {
      type: "thematicBreak",
      position: void 0
    };
  }
}
function point2(d) {
  return {
    line: d.line,
    column: d.column,
    offset: d.offset
  };
}
function configure(combined, extensions) {
  let index2 = -1;
  while (++index2 < extensions.length) {
    const value = extensions[index2];
    if (Array.isArray(value)) {
      configure(combined, value);
    } else {
      extension(combined, value);
    }
  }
}
function extension(combined, extension2) {
  let key;
  for (key in extension2) {
    if (own.call(extension2, key)) {
      switch (key) {
        case "canContainEols": {
          const right = extension2[key];
          if (right) {
            combined[key].push(...right);
          }
          break;
        }
        case "transforms": {
          const right = extension2[key];
          if (right) {
            combined[key].push(...right);
          }
          break;
        }
        case "afterExit":
        case "beforeEnter": {
          const right = extension2[key];
          if (right) {
            combined[key].push(right);
          }
          break;
        }
        case "enter":
        case "exit": {
          const right = extension2[key];
          if (right) {
            Object.assign(combined[key], right);
          }
          break;
        }
      }
    }
  }
}
function defaultOnError(left, right) {
  if (left) {
    throw new Error("Cannot close `" + left.type + "` (" + stringifyPosition({
      start: left.start,
      end: left.end
    }) + "): a different token (`" + right.type + "`, " + stringifyPosition({
      start: right.start,
      end: right.end
    }) + ") is open");
  }
  throw new Error("Cannot close document, a token (`" + right.type + "`, " + stringifyPosition({
    start: right.start,
    end: right.end
  }) + ") is still open");
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/ccount@2.0.1/node_modules/ccount/index.js
function ccount(value, character) {
  const source = String(value);
  if (typeof character !== "string") {
    throw new TypeError("Expected character");
  }
  let count = 0;
  let index2 = source.indexOf(character);
  while (index2 !== -1) {
    count++;
    index2 = source.indexOf(character, index2 + character.length);
  }
  return count;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/devlop@1.1.0/node_modules/devlop/lib/default.js
function ok() {
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/escape-string-regexp@5.0.0/node_modules/escape-string-regexp/index.js
function escapeStringRegexp(string3) {
  if (typeof string3 !== "string") {
    throw new TypeError("Expected a string");
  }
  return string3.replace(/[|\\{}()[\]^$+*?.]/g, "\\$&").replace(/-/g, "\\x2d");
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/unist-util-is@6.0.1/node_modules/unist-util-is/lib/index.js
var convert = (
  // Note: overloads in JSDoc can’t yet use different `@template`s.
  /**
   * @type {(
   *   (<Condition extends string>(test: Condition) => (node: unknown, index?: number | null | undefined, parent?: Parent | null | undefined, context?: unknown) => node is Node & {type: Condition}) &
   *   (<Condition extends Props>(test: Condition) => (node: unknown, index?: number | null | undefined, parent?: Parent | null | undefined, context?: unknown) => node is Node & Condition) &
   *   (<Condition extends TestFunction>(test: Condition) => (node: unknown, index?: number | null | undefined, parent?: Parent | null | undefined, context?: unknown) => node is Node & Predicate<Condition, Node>) &
   *   ((test?: null | undefined) => (node?: unknown, index?: number | null | undefined, parent?: Parent | null | undefined, context?: unknown) => node is Node) &
   *   ((test?: Test) => Check)
   * )}
   */
  /**
   * @param {Test} [test]
   * @returns {Check}
   */
  (function(test) {
    if (test === null || test === void 0) {
      return ok2;
    }
    if (typeof test === "function") {
      return castFactory(test);
    }
    if (typeof test === "object") {
      return Array.isArray(test) ? anyFactory(test) : (
        // Cast because `ReadonlyArray` goes into the above but `isArray`
        // narrows to `Array`.
        propertiesFactory(
          /** @type {Props} */
          test
        )
      );
    }
    if (typeof test === "string") {
      return typeFactory(test);
    }
    throw new Error("Expected function, string, or object as test");
  })
);
function anyFactory(tests) {
  const checks = [];
  let index2 = -1;
  while (++index2 < tests.length) {
    checks[index2] = convert(tests[index2]);
  }
  return castFactory(any);
  function any(...parameters) {
    let index3 = -1;
    while (++index3 < checks.length) {
      if (checks[index3].apply(this, parameters)) return true;
    }
    return false;
  }
}
function propertiesFactory(check) {
  const checkAsRecord = (
    /** @type {Record<string, unknown>} */
    check
  );
  return castFactory(all2);
  function all2(node2) {
    const nodeAsRecord = (
      /** @type {Record<string, unknown>} */
      /** @type {unknown} */
      node2
    );
    let key;
    for (key in check) {
      if (nodeAsRecord[key] !== checkAsRecord[key]) return false;
    }
    return true;
  }
}
function typeFactory(check) {
  return castFactory(type);
  function type(node2) {
    return node2 && node2.type === check;
  }
}
function castFactory(testFunction) {
  return check;
  function check(value, index2, parent) {
    return Boolean(
      looksLikeANode(value) && testFunction.call(
        this,
        value,
        typeof index2 === "number" ? index2 : void 0,
        parent || void 0
      )
    );
  }
}
function ok2() {
  return true;
}
function looksLikeANode(value) {
  return value !== null && typeof value === "object" && "type" in value;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/unist-util-visit-parents@6.1.0/node_modules/unist-util-visit-parents/lib/color.js
function color(d) {
  return d;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/unist-util-visit-parents@6.1.0/node_modules/unist-util-visit-parents/lib/index.js
var empty = [];
var CONTINUE = true;
var EXIT = false;
var SKIP = "skip";
function visitParents(tree, testOrEnterOrVisitors, enterOrVisitorsOrReverse, reverse) {
  if (!tree || typeof tree !== "object") {
    throw new Error("Unexpected value `" + tree + "` for `tree`, expected node");
  }
  let preorder = true;
  let check;
  let visitors;
  let enter;
  let exit3;
  if (typeof enterOrVisitorsOrReverse === "function" || enterOrVisitorsOrReverse && typeof enterOrVisitorsOrReverse === "object") {
    check = /** @type {Test} */
    testOrEnterOrVisitors;
    visitors = enterOrVisitorsOrReverse;
    if (reverse) preorder = false;
  } else {
    visitors = /** @type {Visitors | Visitor} */
    testOrEnterOrVisitors;
    if (enterOrVisitorsOrReverse) preorder = false;
  }
  if (typeof visitors === "function") {
    enter = visitors;
  } else if (visitors && typeof visitors === "object") {
    if (visitors.enter === null || visitors.enter === void 0) {
    } else if (typeof visitors.enter === "function") {
      enter = visitors.enter;
    } else {
      throw new Error(
        "Unexpected value `" + visitors.enter + "` for `visitors.enter`, expected optional visitor"
      );
    }
    if (typeof visitors.exit === "function") {
      exit3 = visitors.exit;
    } else {
      throw new Error(
        "Unexpected value `" + visitors.exit + "` for `visitors.exit`, expected visitor (pass a visitor directly if you only want an enter visitor)"
      );
    }
  } else {
    throw new Error(
      "Unexpected value `" + visitors + "` for `enter` or `visitors`, expected visitor or object with visitors"
    );
  }
  const is2 = convert(check);
  const step = preorder ? 1 : -1;
  factory(tree, void 0, [])();
  function factory(node2, index2, parents) {
    const value = (
      /** @type {Record<string, unknown>} */
      node2 && typeof node2 === "object" ? node2 : {}
    );
    if (typeof value.type === "string") {
      const name2 = (
        // `hast`
        typeof value.tagName === "string" ? value.tagName : (
          // `xast`
          typeof value.name === "string" ? value.name : void 0
        )
      );
      Object.defineProperty(visit, "name", {
        value: "node (" + color(node2.type + (name2 ? "<" + name2 + ">" : "")) + ")"
      });
    }
    return visit;
    function visit() {
      const matches = !check || is2(node2, index2, parents[parents.length - 1] || void 0);
      let result = empty;
      if (enter && matches) {
        result = toResult(enter(node2, parents, index2));
        if (result[0] === EXIT) {
          return result;
        }
      }
      if ("children" in node2 && node2.children) {
        const nodeAsParent = (
          /** @type {UnistParent} */
          node2
        );
        if (nodeAsParent.children && result[0] !== SKIP) {
          let offset = (preorder ? -1 : nodeAsParent.children.length) + step;
          const grandparents = [...parents, nodeAsParent];
          while (offset > -1 && offset < nodeAsParent.children.length) {
            const child = nodeAsParent.children[offset];
            const subresult = factory(child, offset, grandparents)();
            if (subresult[0] === EXIT) {
              return subresult;
            }
            offset = typeof subresult[1] === "number" ? subresult[1] : offset + step;
          }
        }
      }
      if (exit3 && matches) {
        const exitResult = toResult(exit3(node2, parents, index2));
        if (exitResult[0] === SKIP) {
          throw new Error(
            "Unexpected value `" + exitResult[0] + "` from `exit`, expected `CONTINUE`, `EXIT`, index, or nothing"
          );
        }
        if (exitResult[0] === EXIT || typeof exitResult[1] === "number") {
          return exitResult;
        }
      }
      return result;
    }
  }
}
function toResult(value) {
  if (Array.isArray(value)) {
    return value;
  }
  if (typeof value === "number") {
    return [CONTINUE, value];
  }
  return value === null || value === void 0 ? empty : [value];
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/mdast-util-find-and-replace@3.0.5/node_modules/mdast-util-find-and-replace/lib/index.js
function findAndReplace(tree, list2, options) {
  const settings = options || {};
  const ignored = convert(settings.ignore || []);
  const pairs = toPairs(list2);
  let pairIndex = -1;
  while (++pairIndex < pairs.length) {
    visitParents(tree, visitor);
  }
  function visitor(node2, parents, index2) {
    if (node2.type === "text" && typeof index2 === "number") {
      return handler(node2, parents, index2);
    }
    if (ignored(node2, index2, parents[parents.length - 1])) return SKIP;
  }
  function handler(node2, parents, index2) {
    const parent = parents[parents.length - 1];
    const find = pairs[pairIndex][0];
    const replace2 = pairs[pairIndex][1];
    let start = 0;
    let change = false;
    let nodes = [];
    find.lastIndex = 0;
    let match = find.exec(node2.value);
    while (match) {
      const position2 = match.index;
      const matchObject = {
        index: match.index,
        input: match.input,
        stack: [...parents, node2]
      };
      let value = replace2(...match, matchObject);
      if (typeof value === "string") {
        value = value.length > 0 ? { type: "text", value } : void 0;
      }
      if (value !== false) {
        if (start !== position2) {
          add({ type: "text", value: node2.value.slice(start, position2) });
        }
        if (Array.isArray(value)) {
          for (const child of value) add(child);
        } else if (value) {
          add(value);
        }
        start = position2 + match[0].length;
        change = true;
      }
      if (value === false || match[0].length === 0) {
        const code2 = node2.value.codePointAt(position2) || 0;
        find.lastIndex = position2 + (/[uv]/.test(find.flags) && code2 > 65535 ? 2 : 1);
      }
      if (!find.global) {
        break;
      }
      match = find.exec(node2.value);
    }
    if (change) {
      if (start < node2.value.length) {
        add({ type: "text", value: node2.value.slice(start) });
      }
      parent.children.splice(index2, 1, ...nodes);
    } else {
      nodes = [node2];
    }
    return index2 + nodes.length;
    function add(child) {
      const previous3 = nodes[nodes.length - 1];
      if (previous3 && previous3.type === "text" && child.type === "text") {
        previous3.value += child.value;
      } else {
        nodes.push(child);
      }
    }
  }
}
function toPairs(tupleOrList) {
  if (!Array.isArray(tupleOrList)) {
    throw new TypeError("Expected find and replace tuple or list of tuples");
  }
  const result = [];
  const list2 = !tupleOrList[0] || Array.isArray(tupleOrList[0]) ? (
    /** @type {FindAndReplaceList} */
    tupleOrList
  ) : [
    /** @type {FindAndReplaceTuple} */
    tupleOrList
  ];
  let index2 = -1;
  while (++index2 < list2.length) {
    const tuple = list2[index2];
    result.push([toExpression(tuple[0]), toFunction(tuple[1])]);
  }
  return result;
}
function toExpression(find) {
  return typeof find === "string" ? new RegExp(escapeStringRegexp(find), "g") : find;
}
function toFunction(replace2) {
  return typeof replace2 === "function" ? replace2 : function() {
    return replace2;
  };
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/mdast-util-gfm-autolink-literal@2.1.2/node_modules/mdast-util-gfm-autolink-literal/lib/index.js
function gfmAutolinkLiteralFromMarkdown() {
  return {
    transforms: [transformGfmAutolinkLiterals],
    enter: {
      literalAutolink: enterLiteralAutolink,
      literalAutolinkEmail: enterLiteralAutolinkValue,
      literalAutolinkHttp: enterLiteralAutolinkValue,
      literalAutolinkWww: enterLiteralAutolinkValue
    },
    exit: {
      literalAutolink: exitLiteralAutolink,
      literalAutolinkEmail: exitLiteralAutolinkEmail,
      literalAutolinkHttp: exitLiteralAutolinkHttp,
      literalAutolinkWww: exitLiteralAutolinkWww
    }
  };
}
function enterLiteralAutolink(token) {
  this.enter(
    { type: "link", title: null, url: "", children: [], position: void 0 },
    token
  );
}
function enterLiteralAutolinkValue(token) {
  this.config.enter.autolinkProtocol.call(this, token);
}
function exitLiteralAutolinkHttp(token) {
  this.config.exit.autolinkProtocol.call(this, token);
}
function exitLiteralAutolinkWww(token) {
  this.config.exit.data.call(this, token);
  const node2 = this.stack[this.stack.length - 1];
  ok(node2.type === "link");
  node2.url = "http://" + this.sliceSerialize(token);
}
function exitLiteralAutolinkEmail(token) {
  this.config.exit.autolinkEmail.call(this, token);
}
function exitLiteralAutolink(token) {
  this.exit(token);
}
function transformGfmAutolinkLiterals(tree) {
  findAndReplace(
    tree,
    [
      [
        /(?<![\da-z])(https?:\/\/|www(?=\.))([\w-]*\.[\w\-.]*)([^\t\n\r ]*)/gi,
        findUrl
      ],
      [
        /(?<![\w+\-.@])xmpp:([\w+\-.]+)@([\w-]+(?:\.[\w-]+)+)(\/(?:[\w\-/]|\.(?=[\dA-Za-z]))*)?/g,
        findXmpp
      ],
      [/(?<![\w+\-.@])mailto:([\w+\-.]+)@([\w-]+(?:\.[\w-]+)+)/g, findMailto],
      [
        /(?<![\w+\-.]|(?:^|[^\d@A-Za-z])(?:mailto|xmpp):)([\w+\-.]+)@([\w-]+(?:\.[\w-]+)+)/g,
        findEmail
      ]
    ],
    { ignore: ["link", "linkReference"] }
  );
}
function findUrl(_, protocol, domain2, path2, match) {
  if (!previous2(match)) {
    return false;
  }
  let prefix = "";
  if (/^w/i.test(protocol)) {
    domain2 = protocol + domain2;
    protocol = "";
    prefix = "http://";
  }
  if (unicodePunctuation(domain2.charCodeAt(0)) || !isCorrectDomain(domain2)) {
    return false;
  }
  const parts = splitUrl(domain2 + path2);
  const result = {
    type: "link",
    title: null,
    url: prefix + protocol + parts[0],
    children: [{ type: "text", value: protocol + parts[0], position: void 0 }],
    position: void 0
  };
  if (parts[1]) {
    return [result, { type: "text", value: parts[1], position: void 0 }];
  }
  return result;
}
function findEmail(_, atext, label) {
  if (/[\d\-_]$/.test(label)) {
    return false;
  }
  return {
    type: "link",
    title: null,
    url: "mailto:" + atext + "@" + label,
    children: [{ type: "text", value: atext + "@" + label, position: void 0 }],
    position: void 0
  };
}
function findMailto(_, atext, label) {
  if (/[\d\-_]$/.test(label)) {
    return false;
  }
  const value = "mailto:" + atext + "@" + label;
  return {
    type: "link",
    title: null,
    url: value,
    children: [{ type: "text", value, position: void 0 }],
    position: void 0
  };
}
function findXmpp(matchValue, atext, label, resource, match) {
  if (/[\d\-_]$/.test(label) || resource && (!/[A-Za-z]$/.test(resource) || match.input.charAt(match.index + matchValue.length) === "@")) {
    return false;
  }
  const value = "xmpp:" + atext + "@" + label + (resource || "");
  return {
    type: "link",
    title: null,
    url: value,
    children: [{ type: "text", value, position: void 0 }],
    position: void 0
  };
}
function isCorrectDomain(domain2) {
  const parts = domain2.split(".");
  if (parts.length < 2 || parts[parts.length - 1] && (/_/.test(parts[parts.length - 1]) || !/[\dA-Za-z]/.test(parts[parts.length - 1])) || parts[parts.length - 2] && (/_/.test(parts[parts.length - 2]) || !/[\dA-Za-z]/.test(parts[parts.length - 2]))) {
    return false;
  }
  return true;
}
function splitUrl(url) {
  let index2 = url.length;
  while (index2 > 0) {
    const code2 = url.charCodeAt(index2 - 1);
    if (code2 === 33 || code2 === 34 || code2 === 38 || code2 === 39 || code2 === 41 || code2 === 44 || code2 === 46 || code2 === 58 || code2 === 59 || code2 === 60 || code2 === 62 || code2 === 63 || code2 === 93 || code2 === 125) {
      index2--;
    } else {
      break;
    }
  }
  if (index2 === url.length) {
    return [url, void 0];
  }
  let trail2 = url.slice(index2);
  url = url.slice(0, index2);
  let closingParenIndex = trail2.indexOf(")");
  const openingParens = ccount(url, "(");
  let closingParens = ccount(url, ")");
  while (closingParenIndex !== -1 && openingParens > closingParens) {
    url += trail2.slice(0, closingParenIndex + 1);
    trail2 = trail2.slice(closingParenIndex + 1);
    closingParenIndex = trail2.indexOf(")");
    closingParens++;
  }
  return [url, trail2];
}
function previous2(match) {
  const code2 = match.input.charCodeAt(match.index - 1);
  return match.index === 0 || unicodeWhitespace(code2) || unicodePunctuation(code2);
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/mdast-util-gfm-footnote@2.1.0/node_modules/mdast-util-gfm-footnote/lib/index.js
footnoteReference.peek = footnoteReferencePeek;
function enterFootnoteCallString() {
  this.buffer();
}
function enterFootnoteCall(token) {
  this.enter({ type: "footnoteReference", identifier: "", label: "" }, token);
}
function enterFootnoteDefinitionLabelString() {
  this.buffer();
}
function enterFootnoteDefinition(token) {
  this.enter(
    { type: "footnoteDefinition", identifier: "", label: "", children: [] },
    token
  );
}
function exitFootnoteCallString(token) {
  const label = this.resume();
  const node2 = this.stack[this.stack.length - 1];
  ok(node2.type === "footnoteReference");
  node2.identifier = normalizeIdentifier(
    this.sliceSerialize(token)
  ).toLowerCase();
  node2.label = label;
}
function exitFootnoteCall(token) {
  this.exit(token);
}
function exitFootnoteDefinitionLabelString(token) {
  const label = this.resume();
  const node2 = this.stack[this.stack.length - 1];
  ok(node2.type === "footnoteDefinition");
  node2.identifier = normalizeIdentifier(
    this.sliceSerialize(token)
  ).toLowerCase();
  node2.label = label;
}
function exitFootnoteDefinition(token) {
  this.exit(token);
}
function footnoteReferencePeek() {
  return "[";
}
function footnoteReference(node2, _, state, info) {
  const tracker = state.createTracker(info);
  let value = tracker.move("[^");
  const exit3 = state.enter("footnoteReference");
  const subexit = state.enter("reference");
  value += tracker.move(
    state.safe(state.associationId(node2), { after: "]", before: value })
  );
  subexit();
  exit3();
  value += tracker.move("]");
  return value;
}
function gfmFootnoteFromMarkdown() {
  return {
    enter: {
      gfmFootnoteCallString: enterFootnoteCallString,
      gfmFootnoteCall: enterFootnoteCall,
      gfmFootnoteDefinitionLabelString: enterFootnoteDefinitionLabelString,
      gfmFootnoteDefinition: enterFootnoteDefinition
    },
    exit: {
      gfmFootnoteCallString: exitFootnoteCallString,
      gfmFootnoteCall: exitFootnoteCall,
      gfmFootnoteDefinitionLabelString: exitFootnoteDefinitionLabelString,
      gfmFootnoteDefinition: exitFootnoteDefinition
    }
  };
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/mdast-util-gfm-strikethrough@2.0.1/node_modules/mdast-util-gfm-strikethrough/lib/index.js
handleDelete.attention = attentionDelete;
handleDelete.peek = peekDelete;
function gfmStrikethroughFromMarkdown() {
  return {
    canContainEols: ["delete"],
    enter: { strikethrough: enterStrikethrough },
    exit: { strikethrough: exitStrikethrough }
  };
}
function enterStrikethrough(token) {
  this.enter({ type: "delete", children: [], position: void 0 }, token);
}
function exitStrikethrough(token) {
  this.exit(token);
}
function handleDelete(node2, _, state, info) {
  const tracker = state.createTracker(info);
  const sequence = state.stack.includes("strikethrough") ? "~" : "~~";
  const exit3 = state.enter("strikethrough");
  let value = tracker.move(sequence);
  value += state.containerPhrasing(node2, {
    ...tracker.current(),
    before: value,
    after: "~"
  });
  value += tracker.move(sequence);
  exit3();
  return value;
}
function attentionDelete() {
  return { construct: "strikethrough", markers: ["~"], sizes: [2, 1] };
}
function peekDelete() {
  return "~";
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/mdast-util-gfm-table@2.0.1/node_modules/mdast-util-gfm-table/lib/index.js
function gfmTableFromMarkdown() {
  return {
    enter: {
      table: enterTable,
      tableData: enterCell,
      tableHeader: enterCell,
      tableRow: enterRow
    },
    exit: {
      codeText: exitCodeText,
      table: exitTable,
      tableData: exit2,
      tableHeader: exit2,
      tableRow: exit2
    }
  };
}
function enterTable(token) {
  const align = token._align;
  ok(align, "expected `_align` on table");
  this.enter(
    {
      type: "table",
      align: align.map(function(d) {
        return d === "none" ? null : d;
      }),
      children: [],
      position: void 0
    },
    token
  );
  this.data.inTable = true;
}
function exitTable(token) {
  this.exit(token);
  this.data.inTable = void 0;
}
function enterRow(token) {
  this.enter({ type: "tableRow", children: [], position: void 0 }, token);
}
function exit2(token) {
  this.exit(token);
}
function enterCell(token) {
  this.enter({ type: "tableCell", children: [], position: void 0 }, token);
}
function exitCodeText(token) {
  let value = this.resume();
  if (this.data.inTable) {
    value = value.replace(/\\([\\|])/g, replace);
  }
  const node2 = this.stack[this.stack.length - 1];
  ok(node2.type === "inlineCode");
  node2.value = value;
  this.exit(token);
}
function replace($0, $1) {
  return $1 === "|" ? $1 : $0;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/mdast-util-gfm-task-list-item@2.0.1/node_modules/mdast-util-gfm-task-list-item/lib/index.js
function gfmTaskListItemFromMarkdown() {
  return {
    exit: {
      taskListCheckValueChecked: exitCheck,
      taskListCheckValueUnchecked: exitCheck,
      paragraph: exitParagraphWithTaskListItem
    }
  };
}
function exitCheck(token) {
  const node2 = this.stack[this.stack.length - 2];
  ok(node2.type === "listItem");
  node2.checked = token.type === "taskListCheckValueChecked";
}
function exitParagraphWithTaskListItem(token) {
  const parent = this.stack[this.stack.length - 2];
  if (parent && parent.type === "listItem" && typeof parent.checked === "boolean") {
    const node2 = this.stack[this.stack.length - 1];
    ok(node2.type === "paragraph");
    const head = node2.children[0];
    if (head && head.type === "text") {
      const siblings = parent.children;
      let index2 = -1;
      let firstParagraph;
      while (++index2 < siblings.length) {
        const sibling = siblings[index2];
        if (sibling.type === "paragraph") {
          firstParagraph = sibling;
          break;
        }
      }
      if (firstParagraph === node2) {
        head.value = head.value.slice(1);
        if (head.value.length === 0) {
          node2.children.shift();
        } else if (node2.position && head.position && typeof head.position.start.offset === "number") {
          head.position.start.column++;
          head.position.start.offset++;
          node2.position.start = { ...head.position.start };
        }
      }
    }
  }
  this.exit(token);
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/mdast-util-gfm@3.1.0/node_modules/mdast-util-gfm/lib/index.js
function gfmFromMarkdown() {
  return [
    gfmAutolinkLiteralFromMarkdown(),
    gfmFootnoteFromMarkdown(),
    gfmStrikethroughFromMarkdown(),
    gfmTableFromMarkdown(),
    gfmTaskListItemFromMarkdown()
  ];
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-extension-gfm-autolink-literal@2.1.0/node_modules/micromark-extension-gfm-autolink-literal/lib/syntax.js
var wwwPrefix = {
  tokenize: tokenizeWwwPrefix,
  partial: true
};
var domain = {
  tokenize: tokenizeDomain,
  partial: true
};
var path = {
  tokenize: tokenizePath,
  partial: true
};
var trail = {
  tokenize: tokenizeTrail,
  partial: true
};
var emailDomainDotTrail = {
  tokenize: tokenizeEmailDomainDotTrail,
  partial: true
};
var wwwAutolink = {
  name: "wwwAutolink",
  tokenize: tokenizeWwwAutolink,
  previous: previousWww
};
var protocolAutolink = {
  name: "protocolAutolink",
  tokenize: tokenizeProtocolAutolink,
  previous: previousProtocol
};
var emailAutolink = {
  name: "emailAutolink",
  tokenize: tokenizeEmailAutolink,
  previous: previousEmail
};
var text3 = {};
function gfmAutolinkLiteral() {
  return {
    text: text3
  };
}
var code = 48;
while (code < 123) {
  text3[code] = emailAutolink;
  code++;
  if (code === 58) code = 65;
  else if (code === 91) code = 97;
}
text3[43] = emailAutolink;
text3[45] = emailAutolink;
text3[46] = emailAutolink;
text3[95] = emailAutolink;
text3[72] = [emailAutolink, protocolAutolink];
text3[104] = [emailAutolink, protocolAutolink];
text3[87] = [emailAutolink, wwwAutolink];
text3[119] = [emailAutolink, wwwAutolink];
function tokenizeEmailAutolink(effects, ok3, nok) {
  const self = this;
  let dot;
  let data;
  return start;
  function start(code2) {
    if (!gfmAtext(code2) || !previousEmail.call(self, self.previous) || previousUnbalanced(self.events)) {
      return nok(code2);
    }
    effects.enter("literalAutolink");
    effects.enter("literalAutolinkEmail");
    return atext(code2);
  }
  function atext(code2) {
    if (gfmAtext(code2)) {
      effects.consume(code2);
      return atext;
    }
    if (code2 === 64) {
      effects.consume(code2);
      return emailDomain;
    }
    return nok(code2);
  }
  function emailDomain(code2) {
    if (code2 === 46) {
      return effects.check(emailDomainDotTrail, emailDomainAfter, emailDomainDot)(code2);
    }
    if (code2 === 45 || code2 === 95 || asciiAlphanumeric(code2)) {
      data = true;
      effects.consume(code2);
      return emailDomain;
    }
    return emailDomainAfter(code2);
  }
  function emailDomainDot(code2) {
    effects.consume(code2);
    dot = true;
    return emailDomain;
  }
  function emailDomainAfter(code2) {
    if (data && dot && asciiAlpha(self.previous)) {
      effects.exit("literalAutolinkEmail");
      effects.exit("literalAutolink");
      return ok3(code2);
    }
    return nok(code2);
  }
}
function tokenizeWwwAutolink(effects, ok3, nok) {
  const self = this;
  return wwwStart;
  function wwwStart(code2) {
    if (code2 !== 87 && code2 !== 119 || !previousWww.call(self, self.previous) || previousUnbalanced(self.events)) {
      return nok(code2);
    }
    effects.enter("literalAutolink");
    effects.enter("literalAutolinkWww");
    return effects.check(wwwPrefix, effects.attempt(domain, effects.attempt(path, wwwAfter), nok), nok)(code2);
  }
  function wwwAfter(code2) {
    effects.exit("literalAutolinkWww");
    effects.exit("literalAutolink");
    return ok3(code2);
  }
}
function tokenizeProtocolAutolink(effects, ok3, nok) {
  const self = this;
  let buffer = "";
  let seen = false;
  return protocolStart;
  function protocolStart(code2) {
    if ((code2 === 72 || code2 === 104) && previousProtocol.call(self, self.previous) && !previousUnbalanced(self.events)) {
      effects.enter("literalAutolink");
      effects.enter("literalAutolinkHttp");
      buffer += String.fromCodePoint(code2);
      effects.consume(code2);
      return protocolPrefixInside;
    }
    return nok(code2);
  }
  function protocolPrefixInside(code2) {
    if (asciiAlpha(code2) && buffer.length < 5) {
      buffer += String.fromCodePoint(code2);
      effects.consume(code2);
      return protocolPrefixInside;
    }
    if (code2 === 58) {
      const protocol = buffer.toLowerCase();
      if (protocol === "http" || protocol === "https") {
        effects.consume(code2);
        return protocolSlashesInside;
      }
    }
    return nok(code2);
  }
  function protocolSlashesInside(code2) {
    if (code2 === 47) {
      effects.consume(code2);
      if (seen) {
        return afterProtocol;
      }
      seen = true;
      return protocolSlashesInside;
    }
    return nok(code2);
  }
  function afterProtocol(code2) {
    return code2 === null || asciiControl(code2) || markdownLineEndingOrSpace(code2) || unicodeWhitespace(code2) || unicodePunctuation(code2) ? nok(code2) : effects.attempt(domain, effects.attempt(path, protocolAfter), nok)(code2);
  }
  function protocolAfter(code2) {
    effects.exit("literalAutolinkHttp");
    effects.exit("literalAutolink");
    return ok3(code2);
  }
}
function tokenizeWwwPrefix(effects, ok3, nok) {
  let size = 0;
  return wwwPrefixInside;
  function wwwPrefixInside(code2) {
    if ((code2 === 87 || code2 === 119) && size < 3) {
      size++;
      effects.consume(code2);
      return wwwPrefixInside;
    }
    if (code2 === 46 && size === 3) {
      effects.consume(code2);
      return wwwPrefixAfter;
    }
    return nok(code2);
  }
  function wwwPrefixAfter(code2) {
    return code2 === null ? nok(code2) : ok3(code2);
  }
}
function tokenizeDomain(effects, ok3, nok) {
  let underscoreInLastSegment;
  let underscoreInLastLastSegment;
  let seen;
  return domainInside;
  function domainInside(code2) {
    if (code2 === 46 || code2 === 95) {
      return effects.check(trail, domainAfter, domainAtPunctuation)(code2);
    }
    if (code2 === null || markdownLineEndingOrSpace(code2) || unicodeWhitespace(code2) || code2 !== 45 && unicodePunctuation(code2)) {
      return domainAfter(code2);
    }
    seen = true;
    effects.consume(code2);
    return domainInside;
  }
  function domainAtPunctuation(code2) {
    if (code2 === 95) {
      underscoreInLastSegment = true;
    } else {
      underscoreInLastLastSegment = underscoreInLastSegment;
      underscoreInLastSegment = void 0;
    }
    effects.consume(code2);
    return domainInside;
  }
  function domainAfter(code2) {
    if (underscoreInLastLastSegment || underscoreInLastSegment || !seen) {
      return nok(code2);
    }
    return ok3(code2);
  }
}
function tokenizePath(effects, ok3) {
  let sizeOpen = 0;
  let sizeClose = 0;
  return pathInside;
  function pathInside(code2) {
    if (code2 === 40) {
      sizeOpen++;
      effects.consume(code2);
      return pathInside;
    }
    if (code2 === 41 && sizeClose < sizeOpen) {
      return pathAtPunctuation(code2);
    }
    if (code2 === 33 || code2 === 34 || code2 === 38 || code2 === 39 || code2 === 41 || code2 === 42 || code2 === 44 || code2 === 46 || code2 === 58 || code2 === 59 || code2 === 60 || code2 === 63 || code2 === 93 || code2 === 95 || code2 === 126) {
      return effects.check(trail, ok3, pathAtPunctuation)(code2);
    }
    if (code2 === null || markdownLineEndingOrSpace(code2) || unicodeWhitespace(code2)) {
      return ok3(code2);
    }
    effects.consume(code2);
    return pathInside;
  }
  function pathAtPunctuation(code2) {
    if (code2 === 41) {
      sizeClose++;
    }
    effects.consume(code2);
    return pathInside;
  }
}
function tokenizeTrail(effects, ok3, nok) {
  return trail2;
  function trail2(code2) {
    if (code2 === 33 || code2 === 34 || code2 === 39 || code2 === 41 || code2 === 42 || code2 === 44 || code2 === 46 || code2 === 58 || code2 === 59 || code2 === 63 || code2 === 95 || code2 === 126) {
      effects.consume(code2);
      return trail2;
    }
    if (code2 === 38) {
      effects.consume(code2);
      return trailCharacterReferenceStart;
    }
    if (code2 === 93) {
      effects.consume(code2);
      return trailBracketAfter;
    }
    if (
      // `<` is an end.
      code2 === 60 || // So is whitespace.
      code2 === null || markdownLineEndingOrSpace(code2) || unicodeWhitespace(code2)
    ) {
      return ok3(code2);
    }
    return nok(code2);
  }
  function trailBracketAfter(code2) {
    if (code2 === null || code2 === 40 || code2 === 91 || markdownLineEndingOrSpace(code2) || unicodeWhitespace(code2)) {
      return ok3(code2);
    }
    return trail2(code2);
  }
  function trailCharacterReferenceStart(code2) {
    return asciiAlpha(code2) ? trailCharacterReferenceInside(code2) : nok(code2);
  }
  function trailCharacterReferenceInside(code2) {
    if (code2 === 59) {
      effects.consume(code2);
      return trail2;
    }
    if (asciiAlpha(code2)) {
      effects.consume(code2);
      return trailCharacterReferenceInside;
    }
    return nok(code2);
  }
}
function tokenizeEmailDomainDotTrail(effects, ok3, nok) {
  return start;
  function start(code2) {
    effects.consume(code2);
    return after;
  }
  function after(code2) {
    return asciiAlphanumeric(code2) ? nok(code2) : ok3(code2);
  }
}
function previousWww(code2) {
  return code2 === null || code2 === 40 || code2 === 42 || code2 === 95 || code2 === 91 || code2 === 93 || code2 === 126 || markdownLineEndingOrSpace(code2);
}
function previousProtocol(code2) {
  return !asciiAlpha(code2);
}
function previousEmail(code2) {
  return !(code2 === 47 || gfmAtext(code2));
}
function gfmAtext(code2) {
  return code2 === 43 || code2 === 45 || code2 === 46 || code2 === 95 || asciiAlphanumeric(code2);
}
function previousUnbalanced(events) {
  let index2 = events.length;
  let result = false;
  while (index2--) {
    const token = events[index2][1];
    if ((token.type === "labelLink" || token.type === "labelImage") && !token._balanced) {
      result = true;
      break;
    }
    if (token._gfmAutolinkLiteralWalkedInto) {
      result = false;
      break;
    }
  }
  if (events.length > 0 && !result) {
    events[events.length - 1][1]._gfmAutolinkLiteralWalkedInto = true;
  }
  return result;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-extension-gfm-footnote@2.1.0/node_modules/micromark-extension-gfm-footnote/lib/syntax.js
var indent = {
  tokenize: tokenizeIndent2,
  partial: true
};
function gfmFootnote() {
  return {
    document: {
      [91]: {
        name: "gfmFootnoteDefinition",
        tokenize: tokenizeDefinitionStart,
        continuation: {
          tokenize: tokenizeDefinitionContinuation
        },
        exit: gfmFootnoteDefinitionEnd
      }
    },
    text: {
      [91]: {
        name: "gfmFootnoteCall",
        tokenize: tokenizeGfmFootnoteCall
      },
      [93]: {
        name: "gfmPotentialFootnoteCall",
        add: "after",
        tokenize: tokenizePotentialGfmFootnoteCall,
        resolveTo: resolveToPotentialGfmFootnoteCall
      }
    }
  };
}
function tokenizePotentialGfmFootnoteCall(effects, ok3, nok) {
  const self = this;
  let index2 = self.events.length;
  const defined = self.parser.gfmFootnotes || (self.parser.gfmFootnotes = []);
  let labelStart;
  while (index2--) {
    const token = self.events[index2][1];
    if (token.type === "labelImage") {
      labelStart = token;
      break;
    }
    if (token.type === "gfmFootnoteCall" || token.type === "labelLink" || token.type === "label" || token.type === "image" || token.type === "link") {
      break;
    }
  }
  return start;
  function start(code2) {
    if (!labelStart || !labelStart._balanced) {
      return nok(code2);
    }
    const id = normalizeIdentifier(self.sliceSerialize({
      start: labelStart.end,
      end: self.now()
    }));
    if (id.codePointAt(0) !== 94 || !defined.includes(id.slice(1))) {
      return nok(code2);
    }
    effects.enter("gfmFootnoteCallLabelMarker");
    effects.consume(code2);
    effects.exit("gfmFootnoteCallLabelMarker");
    return ok3(code2);
  }
}
function resolveToPotentialGfmFootnoteCall(events, context) {
  let index2 = events.length;
  let labelStart;
  while (index2--) {
    if (events[index2][1].type === "labelImage" && events[index2][0] === "enter") {
      labelStart = events[index2][1];
      break;
    }
  }
  events[index2 + 1][1].type = "data";
  events[index2 + 3][1].type = "gfmFootnoteCallLabelMarker";
  const call = {
    type: "gfmFootnoteCall",
    start: Object.assign({}, events[index2 + 3][1].start),
    end: Object.assign({}, events[events.length - 1][1].end)
  };
  const marker = {
    type: "gfmFootnoteCallMarker",
    start: Object.assign({}, events[index2 + 3][1].end),
    end: Object.assign({}, events[index2 + 3][1].end)
  };
  marker.end.column++;
  marker.end.offset++;
  marker.end._bufferIndex++;
  const string3 = {
    type: "gfmFootnoteCallString",
    start: Object.assign({}, marker.end),
    end: Object.assign({}, events[events.length - 1][1].start)
  };
  const chunk = {
    type: "chunkString",
    contentType: "string",
    start: Object.assign({}, string3.start),
    end: Object.assign({}, string3.end)
  };
  const replacement = [
    // Take the `labelImageMarker` (now `data`, the `!`)
    events[index2 + 1],
    events[index2 + 2],
    ["enter", call, context],
    // The `[`
    events[index2 + 3],
    events[index2 + 4],
    // The `^`.
    ["enter", marker, context],
    ["exit", marker, context],
    // Everything in between.
    ["enter", string3, context],
    ["enter", chunk, context],
    ["exit", chunk, context],
    ["exit", string3, context],
    // The ending (`]`, properly parsed and labelled).
    events[events.length - 2],
    events[events.length - 1],
    ["exit", call, context]
  ];
  events.splice(index2, events.length - index2 + 1, ...replacement);
  return events;
}
function tokenizeGfmFootnoteCall(effects, ok3, nok) {
  const self = this;
  const defined = self.parser.gfmFootnotes || (self.parser.gfmFootnotes = []);
  let size = 0;
  let data;
  return start;
  function start(code2) {
    effects.enter("gfmFootnoteCall");
    effects.enter("gfmFootnoteCallLabelMarker");
    effects.consume(code2);
    effects.exit("gfmFootnoteCallLabelMarker");
    return callStart;
  }
  function callStart(code2) {
    if (code2 !== 94) return nok(code2);
    effects.enter("gfmFootnoteCallMarker");
    effects.consume(code2);
    effects.exit("gfmFootnoteCallMarker");
    effects.enter("gfmFootnoteCallString");
    effects.enter("chunkString").contentType = "string";
    return callData;
  }
  function callData(code2) {
    if (
      // Too long.
      size > 999 || // Closing brace with nothing.
      code2 === 93 && !data || // Space or tab is not supported by GFM for some reason.
      // `\n` and `[` not being supported makes sense.
      code2 === null || code2 === 91 || markdownLineEndingOrSpace(code2)
    ) {
      return nok(code2);
    }
    if (code2 === 93) {
      effects.exit("chunkString");
      const token = effects.exit("gfmFootnoteCallString");
      if (!defined.includes(normalizeIdentifier(self.sliceSerialize(token)))) {
        return nok(code2);
      }
      effects.enter("gfmFootnoteCallLabelMarker");
      effects.consume(code2);
      effects.exit("gfmFootnoteCallLabelMarker");
      effects.exit("gfmFootnoteCall");
      return ok3;
    }
    if (!markdownLineEndingOrSpace(code2)) {
      data = true;
    }
    size++;
    effects.consume(code2);
    return code2 === 92 ? callEscape : callData;
  }
  function callEscape(code2) {
    if (code2 === 91 || code2 === 92 || code2 === 93) {
      effects.consume(code2);
      size++;
      return callData;
    }
    return callData(code2);
  }
}
function tokenizeDefinitionStart(effects, ok3, nok) {
  const self = this;
  const defined = self.parser.gfmFootnotes || (self.parser.gfmFootnotes = []);
  let identifier;
  let size = 0;
  let data;
  return start;
  function start(code2) {
    effects.enter("gfmFootnoteDefinition")._container = true;
    effects.enter("gfmFootnoteDefinitionLabel");
    effects.enter("gfmFootnoteDefinitionLabelMarker");
    effects.consume(code2);
    effects.exit("gfmFootnoteDefinitionLabelMarker");
    return labelAtMarker;
  }
  function labelAtMarker(code2) {
    if (code2 === 94) {
      effects.enter("gfmFootnoteDefinitionMarker");
      effects.consume(code2);
      effects.exit("gfmFootnoteDefinitionMarker");
      effects.enter("gfmFootnoteDefinitionLabelString");
      effects.enter("chunkString").contentType = "string";
      return labelInside;
    }
    return nok(code2);
  }
  function labelInside(code2) {
    if (
      // Too long.
      size > 999 || // Closing brace with nothing.
      code2 === 93 && !data || // Space or tab is not supported by GFM for some reason.
      // `\n` and `[` not being supported makes sense.
      code2 === null || code2 === 91 || markdownLineEndingOrSpace(code2)
    ) {
      return nok(code2);
    }
    if (code2 === 93) {
      effects.exit("chunkString");
      const token = effects.exit("gfmFootnoteDefinitionLabelString");
      identifier = normalizeIdentifier(self.sliceSerialize(token));
      effects.enter("gfmFootnoteDefinitionLabelMarker");
      effects.consume(code2);
      effects.exit("gfmFootnoteDefinitionLabelMarker");
      effects.exit("gfmFootnoteDefinitionLabel");
      return labelAfter;
    }
    if (!markdownLineEndingOrSpace(code2)) {
      data = true;
    }
    size++;
    effects.consume(code2);
    return code2 === 92 ? labelEscape : labelInside;
  }
  function labelEscape(code2) {
    if (code2 === 91 || code2 === 92 || code2 === 93) {
      effects.consume(code2);
      size++;
      return labelInside;
    }
    return labelInside(code2);
  }
  function labelAfter(code2) {
    if (code2 === 58) {
      effects.enter("definitionMarker");
      effects.consume(code2);
      effects.exit("definitionMarker");
      if (!defined.includes(identifier)) {
        defined.push(identifier);
      }
      return factorySpace(effects, whitespaceAfter, "gfmFootnoteDefinitionWhitespace");
    }
    return nok(code2);
  }
  function whitespaceAfter(code2) {
    return ok3(code2);
  }
}
function tokenizeDefinitionContinuation(effects, ok3, nok) {
  return effects.check(blankLine, ok3, effects.attempt(indent, ok3, nok));
}
function gfmFootnoteDefinitionEnd(effects) {
  effects.exit("gfmFootnoteDefinition");
}
function tokenizeIndent2(effects, ok3, nok) {
  const self = this;
  return factorySpace(effects, afterPrefix, "gfmFootnoteDefinitionIndent", 4 + 1);
  function afterPrefix(code2) {
    const tail = self.events[self.events.length - 1];
    return tail && tail[1].type === "gfmFootnoteDefinitionIndent" && tail[2].sliceSerialize(tail[1], true).length === 4 ? ok3(code2) : nok(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-extension-gfm-strikethrough@2.1.0/node_modules/micromark-extension-gfm-strikethrough/lib/syntax.js
function gfmStrikethrough(options) {
  const options_ = options || {};
  let single = options_.singleTilde;
  const tokenizer = {
    name: "strikethrough",
    tokenize: tokenizeStrikethrough,
    resolveAll: resolveAllStrikethrough
  };
  if (single === null || single === void 0) {
    single = true;
  }
  return {
    text: {
      [126]: tokenizer
    },
    insideSpan: {
      null: [tokenizer]
    },
    attentionMarkers: {
      null: [126]
    }
  };
  function resolveAllStrikethrough(events, context) {
    let index2 = -1;
    while (++index2 < events.length) {
      if (events[index2][0] === "enter" && events[index2][1].type === "strikethroughSequenceTemporary" && events[index2][1]._close) {
        let open = index2;
        while (open--) {
          if (events[open][0] === "exit" && events[open][1].type === "strikethroughSequenceTemporary" && events[open][1]._open && // If the sizes are the same:
          events[index2][1].end.offset - events[index2][1].start.offset === events[open][1].end.offset - events[open][1].start.offset) {
            events[index2][1].type = "strikethroughSequence";
            events[open][1].type = "strikethroughSequence";
            const strikethrough = {
              type: "strikethrough",
              start: Object.assign({}, events[open][1].start),
              end: Object.assign({}, events[index2][1].end)
            };
            const text4 = {
              type: "strikethroughText",
              start: Object.assign({}, events[open][1].end),
              end: Object.assign({}, events[index2][1].start)
            };
            const nextEvents = [["enter", strikethrough, context], ["enter", events[open][1], context], ["exit", events[open][1], context], ["enter", text4, context]];
            const insideSpan2 = context.parser.constructs.insideSpan.null;
            if (insideSpan2) {
              splice(nextEvents, nextEvents.length, 0, resolveAll(insideSpan2, events.slice(open + 1, index2), context));
            }
            splice(nextEvents, nextEvents.length, 0, [["exit", text4, context], ["enter", events[index2][1], context], ["exit", events[index2][1], context], ["exit", strikethrough, context]]);
            splice(events, open - 1, index2 - open + 3, nextEvents);
            index2 = open + nextEvents.length - 2;
            break;
          }
        }
      }
    }
    index2 = -1;
    while (++index2 < events.length) {
      if (events[index2][1].type === "strikethroughSequenceTemporary") {
        events[index2][1].type = "data";
      }
    }
    return events;
  }
  function tokenizeStrikethrough(effects, ok3, nok) {
    const previous3 = this.previous;
    const events = this.events;
    let size = 0;
    return start;
    function start(code2) {
      if (previous3 === 126 && events[events.length - 1][1].type !== "characterEscape") {
        return nok(code2);
      }
      effects.enter("strikethroughSequenceTemporary");
      return more(code2);
    }
    function more(code2) {
      const before = classifyCharacter(previous3);
      if (code2 === 126) {
        if (size > 1) return nok(code2);
        effects.consume(code2);
        size++;
        return more;
      }
      if (size < 2 && !single) return nok(code2);
      const token = effects.exit("strikethroughSequenceTemporary");
      const after = classifyCharacter(code2);
      token._open = !after || after === 2 && Boolean(before);
      token._close = !before || before === 2 && Boolean(after);
      return ok3(code2);
    }
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-extension-gfm-table@2.1.2/node_modules/micromark-extension-gfm-table/lib/edit-map.js
var EditMap2 = class {
  /**
   * Create a new edit map.
   */
  constructor() {
    this.map = [];
    this.index = /* @__PURE__ */ new Map();
  }
  /**
   * Create an edit: a remove and/or add at a certain place.
   *
   * @param {number} index
   *   Index at which to apply the edit.
   * @param {number} remove
   *   Count of items to remove at the index.
   * @param {Array<Event>} add
   *   Items to add at the index.
   * @returns {undefined}
   *   Nothing.
   */
  add(index2, remove, add) {
    addImplementation2(this, index2, remove, add);
  }
  // To do: add this when moving to `micromark`.
  // /**
  //  * Create an edit: but insert `add` before existing additions.
  //  *
  //  * @param {number} index
  //  * @param {number} remove
  //  * @param {Array<Event>} add
  //  * @returns {undefined}
  //  */
  // addBefore(index, remove, add) {
  //   addImplementation(this, index, remove, add, true)
  // }
  /**
   * Done, change the events.
   *
   * @param {Array<Event>} events
   *   List of events to apply the edits to.
   * @returns {undefined}
   *   Nothing.
   */
  consume(events) {
    this.map.sort(function(a, b) {
      return a[0] - b[0];
    });
    if (this.map.length === 0) {
      return;
    }
    let index2 = this.map.length;
    const vecs = [];
    while (index2 > 0) {
      index2 -= 1;
      vecs.push(events.slice(this.map[index2][0] + this.map[index2][1]), this.map[index2][2]);
      events.length = this.map[index2][0];
    }
    vecs.push(events.slice());
    events.length = 0;
    let slice = vecs.pop();
    while (slice) {
      for (const element2 of slice) {
        events.push(element2);
      }
      slice = vecs.pop();
    }
    this.map.length = 0;
    this.index.clear();
  }
};
function addImplementation2(editMap, at, remove, add) {
  if (remove === 0 && add.length === 0) {
    return;
  }
  const existing = editMap.index.get(at);
  if (existing) {
    existing[1] += remove;
    existing[2].push(...add);
    return;
  }
  const change = [at, remove, add];
  editMap.map.push(change);
  editMap.index.set(at, change);
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-extension-gfm-table@2.1.2/node_modules/micromark-extension-gfm-table/lib/infer.js
function gfmTableAlign(events, index2) {
  let inDelimiterRow = false;
  const align = [];
  while (index2 < events.length) {
    const event = events[index2];
    if (inDelimiterRow) {
      if (event[0] === "enter") {
        if (event[1].type === "tableContent") {
          align.push(events[index2 + 1][1].type === "tableDelimiterMarker" ? "left" : "none");
        }
      } else if (event[1].type === "tableContent") {
        if (events[index2 - 1][1].type === "tableDelimiterMarker") {
          const alignIndex = align.length - 1;
          align[alignIndex] = align[alignIndex] === "left" ? "center" : "right";
        }
      } else if (event[1].type === "tableDelimiterRow") {
        break;
      }
    } else if (event[0] === "enter" && event[1].type === "tableDelimiterRow") {
      inDelimiterRow = true;
    }
    index2 += 1;
  }
  return align;
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-extension-gfm-table@2.1.2/node_modules/micromark-extension-gfm-table/lib/syntax.js
function gfmTable() {
  return {
    flow: {
      null: {
        name: "table",
        tokenize: tokenizeTable,
        resolveAll: resolveTable
      }
    }
  };
}
function tokenizeTable(effects, ok3, nok) {
  const self = this;
  let size = 0;
  let sizeB = 0;
  let seen;
  return start;
  function start(code2) {
    let index2 = self.events.length - 1;
    while (index2 > -1) {
      const {
        type
      } = self.events[index2][1];
      if (type === "lineEnding" || // Note: markdown-rs uses `whitespace` instead of `linePrefix`
      type === "linePrefix") {
        index2--;
      } else {
        break;
      }
    }
    const tail = index2 > -1 ? self.events[index2][1].type : null;
    const next = tail === "tableHead" || tail === "tableRow" ? bodyRowStart : headRowBefore;
    if (next === bodyRowStart && self.parser.lazy[self.now().line]) {
      return nok(code2);
    }
    return next(code2);
  }
  function headRowBefore(code2) {
    effects.enter("tableHead");
    effects.enter("tableRow");
    return headRowStart(code2);
  }
  function headRowStart(code2) {
    if (code2 === 124) {
      return headRowBreak(code2);
    }
    seen = true;
    sizeB += 1;
    return headRowBreak(code2);
  }
  function headRowBreak(code2) {
    if (code2 === null) {
      return nok(code2);
    }
    if (markdownLineEnding(code2)) {
      if (sizeB > 1) {
        sizeB = 0;
        self.interrupt = true;
        effects.exit("tableRow");
        effects.enter("lineEnding");
        effects.consume(code2);
        effects.exit("lineEnding");
        return headDelimiterStart;
      }
      return nok(code2);
    }
    if (markdownSpace(code2)) {
      return factorySpace(effects, headRowBreak, "whitespace")(code2);
    }
    sizeB += 1;
    if (seen) {
      seen = false;
      size += 1;
    }
    if (code2 === 124) {
      effects.enter("tableCellDivider");
      effects.consume(code2);
      effects.exit("tableCellDivider");
      seen = true;
      return headRowBreak;
    }
    effects.enter("data");
    return headRowData(code2);
  }
  function headRowData(code2) {
    if (code2 === null || code2 === 124 || markdownLineEndingOrSpace(code2)) {
      effects.exit("data");
      return headRowBreak(code2);
    }
    effects.consume(code2);
    return code2 === 92 ? headRowEscape : headRowData;
  }
  function headRowEscape(code2) {
    if (code2 === 92 || code2 === 124) {
      effects.consume(code2);
      return headRowData;
    }
    return headRowData(code2);
  }
  function headDelimiterStart(code2) {
    self.interrupt = false;
    if (self.parser.lazy[self.now().line]) {
      return nok(code2);
    }
    effects.enter("tableDelimiterRow");
    seen = false;
    if (markdownSpace(code2)) {
      return factorySpace(effects, headDelimiterBefore, "linePrefix", self.parser.constructs.disable.null.includes("codeIndented") ? void 0 : 4)(code2);
    }
    return headDelimiterBefore(code2);
  }
  function headDelimiterBefore(code2) {
    if (code2 === 45 || code2 === 58) {
      return headDelimiterValueBefore(code2);
    }
    if (code2 === 124) {
      seen = true;
      effects.enter("tableCellDivider");
      effects.consume(code2);
      effects.exit("tableCellDivider");
      return headDelimiterCellBefore;
    }
    return headDelimiterNok(code2);
  }
  function headDelimiterCellBefore(code2) {
    if (markdownSpace(code2)) {
      return factorySpace(effects, headDelimiterValueBefore, "whitespace")(code2);
    }
    return headDelimiterValueBefore(code2);
  }
  function headDelimiterValueBefore(code2) {
    if (code2 === 58) {
      sizeB += 1;
      seen = true;
      effects.enter("tableDelimiterMarker");
      effects.consume(code2);
      effects.exit("tableDelimiterMarker");
      return headDelimiterLeftAlignmentAfter;
    }
    if (code2 === 45) {
      sizeB += 1;
      return headDelimiterLeftAlignmentAfter(code2);
    }
    if (code2 === null || markdownLineEnding(code2)) {
      return headDelimiterCellAfter(code2);
    }
    return headDelimiterNok(code2);
  }
  function headDelimiterLeftAlignmentAfter(code2) {
    if (code2 === 45) {
      effects.enter("tableDelimiterFiller");
      return headDelimiterFiller(code2);
    }
    return headDelimiterNok(code2);
  }
  function headDelimiterFiller(code2) {
    if (code2 === 45) {
      effects.consume(code2);
      return headDelimiterFiller;
    }
    if (code2 === 58) {
      seen = true;
      effects.exit("tableDelimiterFiller");
      effects.enter("tableDelimiterMarker");
      effects.consume(code2);
      effects.exit("tableDelimiterMarker");
      return headDelimiterRightAlignmentAfter;
    }
    effects.exit("tableDelimiterFiller");
    return headDelimiterRightAlignmentAfter(code2);
  }
  function headDelimiterRightAlignmentAfter(code2) {
    if (markdownSpace(code2)) {
      return factorySpace(effects, headDelimiterCellAfter, "whitespace")(code2);
    }
    return headDelimiterCellAfter(code2);
  }
  function headDelimiterCellAfter(code2) {
    if (code2 === 124) {
      return headDelimiterBefore(code2);
    }
    if (code2 === null || markdownLineEnding(code2)) {
      if (!seen || size !== sizeB) {
        return headDelimiterNok(code2);
      }
      effects.exit("tableDelimiterRow");
      effects.exit("tableHead");
      return ok3(code2);
    }
    return headDelimiterNok(code2);
  }
  function headDelimiterNok(code2) {
    return nok(code2);
  }
  function bodyRowStart(code2) {
    effects.enter("tableRow");
    return bodyRowBreak(code2);
  }
  function bodyRowBreak(code2) {
    if (code2 === 124) {
      effects.enter("tableCellDivider");
      effects.consume(code2);
      effects.exit("tableCellDivider");
      return bodyRowBreak;
    }
    if (code2 === null || markdownLineEnding(code2)) {
      effects.exit("tableRow");
      return ok3(code2);
    }
    if (markdownSpace(code2)) {
      return factorySpace(effects, bodyRowBreak, "whitespace")(code2);
    }
    effects.enter("data");
    return bodyRowData(code2);
  }
  function bodyRowData(code2) {
    if (code2 === null || code2 === 124 || markdownLineEndingOrSpace(code2)) {
      effects.exit("data");
      return bodyRowBreak(code2);
    }
    effects.consume(code2);
    return code2 === 92 ? bodyRowEscape : bodyRowData;
  }
  function bodyRowEscape(code2) {
    if (code2 === 92 || code2 === 124) {
      effects.consume(code2);
      return bodyRowData;
    }
    return bodyRowData(code2);
  }
}
function resolveTable(events, context) {
  let index2 = -1;
  let inFirstCellAwaitingPipe = true;
  let rowKind = 0;
  let lastCell = [0, 0, 0, 0];
  let cell = [0, 0, 0, 0];
  let afterHeadAwaitingFirstBodyRow = false;
  let lastTableEnd = 0;
  let currentTable;
  let currentBody;
  let currentCell;
  const map = new EditMap2();
  while (++index2 < events.length) {
    const event = events[index2];
    const token = event[1];
    if (event[0] === "enter") {
      if (token.type === "tableHead") {
        afterHeadAwaitingFirstBodyRow = false;
        if (lastTableEnd !== 0) {
          flushTableEnd(map, context, lastTableEnd, currentTable, currentBody);
          currentBody = void 0;
          lastTableEnd = 0;
        }
        currentTable = {
          type: "table",
          start: Object.assign({}, token.start),
          // Note: correct end is set later.
          end: Object.assign({}, token.end)
        };
        map.add(index2, 0, [["enter", currentTable, context]]);
      } else if (token.type === "tableRow" || token.type === "tableDelimiterRow") {
        inFirstCellAwaitingPipe = true;
        currentCell = void 0;
        lastCell = [0, 0, 0, 0];
        cell = [0, index2 + 1, 0, 0];
        if (afterHeadAwaitingFirstBodyRow) {
          afterHeadAwaitingFirstBodyRow = false;
          currentBody = {
            type: "tableBody",
            start: Object.assign({}, token.start),
            // Note: correct end is set later.
            end: Object.assign({}, token.end)
          };
          map.add(index2, 0, [["enter", currentBody, context]]);
        }
        rowKind = token.type === "tableDelimiterRow" ? 2 : currentBody ? 3 : 1;
      } else if (rowKind && (token.type === "data" || token.type === "tableDelimiterMarker" || token.type === "tableDelimiterFiller")) {
        inFirstCellAwaitingPipe = false;
        if (cell[2] === 0) {
          if (lastCell[1] !== 0) {
            cell[0] = cell[1];
            currentCell = flushCell(map, context, lastCell, rowKind, void 0, currentCell);
            lastCell = [0, 0, 0, 0];
          }
          cell[2] = index2;
        }
      } else if (token.type === "tableCellDivider") {
        if (inFirstCellAwaitingPipe) {
          inFirstCellAwaitingPipe = false;
        } else {
          if (lastCell[1] !== 0) {
            cell[0] = cell[1];
            currentCell = flushCell(map, context, lastCell, rowKind, void 0, currentCell);
          }
          lastCell = cell;
          cell = [lastCell[1], index2, 0, 0];
        }
      }
    } else if (token.type === "tableHead") {
      afterHeadAwaitingFirstBodyRow = true;
      lastTableEnd = index2;
    } else if (token.type === "tableRow" || token.type === "tableDelimiterRow") {
      lastTableEnd = index2;
      if (lastCell[1] !== 0) {
        cell[0] = cell[1];
        currentCell = flushCell(map, context, lastCell, rowKind, index2, currentCell);
      } else if (cell[1] !== 0) {
        currentCell = flushCell(map, context, cell, rowKind, index2, currentCell);
      }
      rowKind = 0;
    } else if (rowKind && (token.type === "data" || token.type === "tableDelimiterMarker" || token.type === "tableDelimiterFiller")) {
      cell[3] = index2;
    }
  }
  if (lastTableEnd !== 0) {
    flushTableEnd(map, context, lastTableEnd, currentTable, currentBody);
  }
  map.consume(context.events);
  index2 = -1;
  while (++index2 < context.events.length) {
    const event = context.events[index2];
    if (event[0] === "enter" && event[1].type === "table") {
      event[1]._align = gfmTableAlign(context.events, index2);
    }
  }
  return events;
}
function flushCell(map, context, range, rowKind, rowEnd, previousCell) {
  const groupName = rowKind === 1 ? "tableHeader" : rowKind === 2 ? "tableDelimiter" : "tableData";
  const valueName = "tableContent";
  if (range[0] !== 0) {
    previousCell.end = Object.assign({}, getPoint(context.events, range[0]));
    map.add(range[0], 0, [["exit", previousCell, context]]);
  }
  const now = getPoint(context.events, range[1]);
  previousCell = {
    type: groupName,
    start: Object.assign({}, now),
    // Note: correct end is set later.
    end: Object.assign({}, now)
  };
  map.add(range[1], 0, [["enter", previousCell, context]]);
  if (range[2] !== 0) {
    const relatedStart = getPoint(context.events, range[2]);
    const relatedEnd = getPoint(context.events, range[3]);
    const valueToken = {
      type: valueName,
      start: Object.assign({}, relatedStart),
      end: Object.assign({}, relatedEnd)
    };
    map.add(range[2], 0, [["enter", valueToken, context]]);
    if (rowKind !== 2) {
      const start = context.events[range[2]];
      const end = context.events[range[3]];
      start[1].end = Object.assign({}, end[1].end);
      start[1].type = "chunkText";
      start[1].contentType = "text";
      if (range[3] > range[2] + 1) {
        const a = range[2] + 1;
        const b = range[3] - range[2] - 1;
        map.add(a, b, []);
      }
    }
    map.add(range[3] + 1, 0, [["exit", valueToken, context]]);
  }
  if (rowEnd !== void 0) {
    previousCell.end = Object.assign({}, getPoint(context.events, rowEnd));
    map.add(rowEnd, 0, [["exit", previousCell, context]]);
    previousCell = void 0;
  }
  return previousCell;
}
function flushTableEnd(map, context, index2, table, tableBody) {
  const exits = [];
  const related = getPoint(context.events, index2);
  if (tableBody) {
    tableBody.end = Object.assign({}, related);
    exits.push(["exit", tableBody, context]);
  }
  table.end = Object.assign({}, related);
  exits.push(["exit", table, context]);
  map.add(index2 + 1, 0, exits);
}
function getPoint(events, index2) {
  const event = events[index2];
  const side = event[0] === "enter" ? "start" : "end";
  return event[1][side];
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-extension-gfm-task-list-item@2.1.0/node_modules/micromark-extension-gfm-task-list-item/lib/syntax.js
var tasklistCheck = {
  name: "tasklistCheck",
  tokenize: tokenizeTasklistCheck
};
function gfmTaskListItem() {
  return {
    text: {
      [91]: tasklistCheck
    }
  };
}
function tokenizeTasklistCheck(effects, ok3, nok) {
  const self = this;
  return open;
  function open(code2) {
    if (
      // Exit if there’s stuff before.
      self.previous !== null || // Exit if not in the first content that is the first child of a list
      // item.
      !self._gfmTasklistFirstContentOfListItem
    ) {
      return nok(code2);
    }
    effects.enter("taskListCheck");
    effects.enter("taskListCheckMarker");
    effects.consume(code2);
    effects.exit("taskListCheckMarker");
    return inside;
  }
  function inside(code2) {
    if (markdownLineEndingOrSpace(code2)) {
      effects.enter("taskListCheckValueUnchecked");
      effects.consume(code2);
      effects.exit("taskListCheckValueUnchecked");
      return close;
    }
    if (code2 === 88 || code2 === 120) {
      effects.enter("taskListCheckValueChecked");
      effects.consume(code2);
      effects.exit("taskListCheckValueChecked");
      return close;
    }
    return nok(code2);
  }
  function close(code2) {
    if (code2 === 93) {
      effects.enter("taskListCheckMarker");
      effects.consume(code2);
      effects.exit("taskListCheckMarker");
      effects.exit("taskListCheck");
      return after;
    }
    return nok(code2);
  }
  function after(code2) {
    if (markdownLineEnding(code2)) {
      return ok3(code2);
    }
    if (markdownSpace(code2)) {
      return effects.check({
        tokenize: spaceThenNonSpace
      }, ok3, nok)(code2);
    }
    return nok(code2);
  }
}
function spaceThenNonSpace(effects, ok3, nok) {
  return factorySpace(effects, after, "whitespace");
  function after(code2) {
    return code2 === null ? nok(code2) : ok3(code2);
  }
}

// ../../../../../../../dsh-shell-kit/node_modules/.pnpm/micromark-extension-gfm@3.0.0/node_modules/micromark-extension-gfm/index.js
function gfm(options) {
  return combineExtensions([
    gfmAutolinkLiteral(),
    gfmFootnote(),
    gfmStrikethrough(options),
    gfmTable(),
    gfmTaskListItem()
  ]);
}

// src/client/markdown.tsx
var import_jsx_runtime5 = require("react/jsx-runtime");
function collectHeadings(node2, out = []) {
  if (node2.type === "heading") out.push(node2);
  if (Array.isArray(node2.children)) {
    for (const c of node2.children) collectHeadings(c, out);
  }
  return out;
}
function decodeFragment(raw) {
  try {
    return decodeURIComponent(raw);
  } catch {
    return raw;
  }
}
function isUnsafeHref(url) {
  const s = String(url || "").trim().toLowerCase();
  return /^(javascript|data|vbscript|file):/.test(s);
}
function MarkdownView(props) {
  const {
    markdown,
    anchors,
    links,
    wikilinks,
    currentPath = "",
    onOpenHref,
    onOpenWikilink,
    onScrollToAnchor,
    t
  } = props;
  const tree = (0, import_react4.useMemo)(() => {
    try {
      return fromMarkdown(markdown || "", {
        extensions: [gfm()],
        mdastExtensions: [gfmFromMarkdown()]
      });
    } catch {
      return null;
    }
  }, [markdown]);
  const terms = (0, import_react4.useMemo)(() => extractQueryTerms2(props.highlightQuery || ""), [props.highlightQuery]);
  const headingAnchorMap = (0, import_react4.useMemo)(() => {
    const map = /* @__PURE__ */ new Map();
    if (!tree) return map;
    const nodes = collectHeadings(tree);
    const extracted = extractHeadings2(markdown || "");
    nodes.forEach((node2, i) => {
      const fromProps = anchors?.[i];
      const fromExtract = extracted[i]?.anchor;
      const fallback = anchorOfText2(toString(node2)) || "section";
      map.set(node2, fromProps || fromExtract || fallback);
    });
    return map;
  }, [tree, anchors, markdown]);
  const wikiMap = (0, import_react4.useMemo)(() => {
    const map = /* @__PURE__ */ new Map();
    for (const w of wikilinks || []) {
      if (w.raw && !map.has(w.raw)) map.set(w.raw, w);
      const fallbackRaw = `[[${w.target}|${w.label}]]`;
      if (!map.has(fallbackRaw)) map.set(fallbackRaw, w);
      const simpleRaw = `[[${w.target}]]`;
      if (!map.has(simpleRaw)) map.set(simpleRaw, w);
    }
    return map;
  }, [wikilinks]);
  if (!tree) {
    return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("pre", { className: "kbx-raw", children: /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("code", { children: markdown }) });
  }
  const renderHighlighted = (text4, keyBase) => {
    const segs = highlightSegments(text4, terms);
    return segs.map((seg, i) => seg.mark ? /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("mark", { children: seg.text }, `${keyBase}-m-${i}`) : /* @__PURE__ */ (0, import_jsx_runtime5.jsx)(import_react4.default.Fragment, { children: seg.text }, `${keyBase}-t-${i}`));
  };
  const renderTextValue = (value, keyBase) => {
    if (wikiMap.size === 0 || !value.includes("[[")) {
      return renderHighlighted(value, keyBase);
    }
    const re = /(\[\[[^\[\]|]+\|?[^\[\]]*\]\])/g;
    const parts = value.split(re);
    return parts.map((part, i) => {
      if (i % 2 === 1) {
        const w = wikiMap.get(part);
        if (w) {
          return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)(
            "button",
            {
              type: "button",
              className: "kbx-wikilink",
              "data-exists": w.exists ? "true" : "false",
              title: w.target,
              onClick: (e) => {
                e.preventDefault();
                e.stopPropagation();
                onOpenWikilink(w);
              },
              children: renderHighlighted(w.label || w.target, `${keyBase}-wl-${i}`)
            },
            `${keyBase}-w-${i}`
          );
        }
      }
      return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)(import_react4.default.Fragment, { children: renderHighlighted(part, `${keyBase}-ph-${i}`) }, `${keyBase}-p-${i}`);
    });
  };
  const renderInlineList = (children, keyPrefix) => {
    if (!Array.isArray(children)) return null;
    return children.map((child, i) => renderNode(child, `${keyPrefix}-${i}`));
  };
  const findHypertextMatch = (href) => {
    if (!links || links.length === 0) return void 0;
    let decoded = href;
    try {
      decoded = decodeURIComponent(href);
    } catch {
    }
    return links.find((l) => !l.isExternal && (l.target === href || l.target === decoded));
  };
  const handleInternalClick = (e, href) => {
    e.preventDefault();
    e.stopPropagation();
    const matched = findHypertextMatch(href);
    onOpenHref(href, matched);
  };
  const renderLink = (node2, key) => {
    const url = String(node2.url || "");
    const children = renderInlineList(node2.children, `${key}-c`);
    const trimmed = url.trim();
    const lower = trimmed.toLowerCase();
    if (isUnsafeHref(url) || /^(mailto|tel):/.test(lower)) {
      return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("span", { className: "kbx-link-plain", children }, key);
    }
    if (trimmed.startsWith("#")) {
      const anchor = decodeFragment(trimmed.slice(1));
      return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)(
        "a",
        {
          href: url,
          className: "kbx-md-link",
          onClick: (e) => {
            e.preventDefault();
            e.stopPropagation();
            onScrollToAnchor(anchor);
          },
          children
        },
        key
      );
    }
    const httpUrl = lower.startsWith("//") ? safeHttpUrl("https:" + trimmed) : safeHttpUrl(trimmed);
    if (httpUrl && /^https?:/i.test(trimmed)) {
      return /* @__PURE__ */ (0, import_jsx_runtime5.jsxs)("a", { href: httpUrl, target: "_blank", rel: "noopener noreferrer", className: "kbx-md-link", children: [
        children,
        /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("span", { className: "kbx-ext-icon", "aria-hidden": "true", children: "\u2197" })
      ] }, key);
    }
    if (lower.startsWith("//")) {
      return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("span", { className: "kbx-link-plain", children }, key);
    }
    const classified = classifyHref2(currentPath, url);
    if (classified.kind === "external") {
      return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("span", { className: "kbx-link-plain", children }, key);
    }
    return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("a", { href: url, className: "kbx-md-link", onClick: (e) => handleInternalClick(e, url), children }, key);
  };
  const renderTable = (node2, key) => {
    const rows = Array.isArray(node2.children) ? node2.children : [];
    const align = node2.align || [];
    const first = rows[0];
    const rest = rows.slice(1);
    const renderRow = (row, rIdx, isHeader) => {
      const cells = Array.isArray(row.children) ? row.children : [];
      return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("tr", { children: cells.map((cell, cIdx) => {
        const a = align[cIdx];
        const style = a ? { textAlign: a } : void 0;
        const Tag = isHeader ? "th" : "td";
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)(Tag, { style, children: renderInlineList(cell.children, `${key}-r-${rIdx}-c-${cIdx}`) }, `${key}-r-${rIdx}-c-${cIdx}`);
      }) }, `${key}-r-${rIdx}`);
    };
    return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("div", { className: "kbx-table-wrap", children: /* @__PURE__ */ (0, import_jsx_runtime5.jsxs)("table", { className: "kbx-table", children: [
      first ? /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("thead", { children: renderRow(first, 0, true) }) : null,
      rest.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("tbody", { children: rest.map((row, i) => renderRow(row, i + 1, false)) }) : null
    ] }) }, key);
  };
  const renderListItem = (node2, key) => {
    const kids = Array.isArray(node2.children) ? node2.children : [];
    if (typeof node2.checked === "boolean") {
      return /* @__PURE__ */ (0, import_jsx_runtime5.jsxs)("li", { className: "kbx-li kbx-task-li", children: [
        /* @__PURE__ */ (0, import_jsx_runtime5.jsx)(
          "input",
          {
            type: "checkbox",
            className: "kbx-task-cb",
            checked: node2.checked,
            disabled: true,
            readOnly: true,
            "aria-label": t("taskItemLabel")
          }
        ),
        kids.map((c, i) => i === 0 && c.type === "paragraph" ? /* @__PURE__ */ (0, import_jsx_runtime5.jsx)(import_react4.default.Fragment, { children: renderInlineList(c.children, `${key}-p0`) }, `${key}-p0`) : renderNode(c, `${key}-c-${i}`))
      ] }, key);
    }
    return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("li", { className: "kbx-li", children: renderInlineList(kids, `${key}-li`) }, key);
  };
  function renderNode(node2, key) {
    switch (node2.type) {
      case "root":
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)(import_react4.default.Fragment, { children: renderInlineList(node2.children, `${key}-root`) }, key);
      case "paragraph":
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("p", { children: renderInlineList(node2.children, `${key}-p`) }, key);
      case "text":
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)(import_react4.default.Fragment, { children: renderTextValue(node2.value || "", key) }, key);
      case "strong":
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("strong", { children: renderInlineList(node2.children, `${key}-s`) }, key);
      case "emphasis":
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("em", { children: renderInlineList(node2.children, `${key}-em`) }, key);
      case "delete":
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("del", { children: renderInlineList(node2.children, `${key}-del`) }, key);
      case "inlineCode":
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("code", { className: "kbx-inline-code", children: node2.value || "" }, key);
      case "break":
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("br", {}, key);
      case "link":
        return renderLink(node2, key);
      case "linkReference":
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("span", { className: "kbx-link-plain", children: renderInlineList(node2.children, `${key}-lr`) }, key);
      case "heading": {
        const level = Math.min(6, Math.max(1, Number(node2.depth || 2)));
        const anchor = headingAnchorMap.get(node2) || "";
        return import_react4.default.createElement(
          `h${level}`,
          { key, "data-anchor": anchor, id: anchor },
          /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("span", { className: "kbx-heading-text", children: renderInlineList(node2.children, `${key}-hc`) }, `${key}-ht`),
          anchor ? /* @__PURE__ */ (0, import_jsx_runtime5.jsx)(
            "button",
            {
              type: "button",
              className: "kbx-heading-anchor",
              title: t("jumpToSection"),
              "aria-label": t("jumpToSection"),
              onClick: (e) => {
                e.preventDefault();
                e.stopPropagation();
                onScrollToAnchor(anchor);
              },
              children: "#"
            },
            `${key}-ha`
          ) : null
        );
      }
      case "blockquote":
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("blockquote", { className: "kbx-bq", children: renderInlineList(node2.children, `${key}-bq`) }, key);
      case "code": {
        const value = node2.value || "";
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsxs)("div", { className: "kbx-codeblock", children: [
          /* @__PURE__ */ (0, import_jsx_runtime5.jsxs)("div", { className: "kbx-codehead", children: [
            /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("span", { className: "kbx-mono", children: node2.lang || t("plainText") }),
            /* @__PURE__ */ (0, import_jsx_runtime5.jsx)(CopyButton, { text: value, label: t("copyCode"), copiedLabel: t("copied"), size: "sm", variant: "ghost" })
          ] }),
          /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("pre", { children: /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("code", { children: value }) })
        ] }, key);
      }
      case "table":
        return renderTable(node2, key);
      case "list": {
        const ordered = Boolean(node2.ordered);
        const start = typeof node2.start === "number" ? node2.start : void 0;
        const items = (node2.children || []).map((c, i) => renderNode(c, `${key}-item-${i}`));
        return ordered ? /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("ol", { start, children: items }, key) : /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("ul", { children: items }, key);
      }
      case "listItem":
        return renderListItem(node2, key);
      case "thematicBreak":
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("hr", { className: "kbx-hr" }, key);
      case "html":
      case "definition":
        return null;
      case "image": {
        const url = String(node2.url || "");
        const safe = safeHttpUrl(url);
        if (safe) {
          return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("span", { className: "kbx-img-figure", children: /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("img", { src: safe, alt: node2.alt || "", loading: "lazy", className: "kbx-img" }) }, key);
        }
        return /* @__PURE__ */ (0, import_jsx_runtime5.jsxs)("span", { className: "kbx-img-placeholder", children: [
          t("imageLabel"),
          ": ",
          node2.alt || url
        ] }, key);
      }
      default:
        if (Array.isArray(node2.children) && node2.children.length > 0) {
          return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)(import_react4.default.Fragment, { children: renderInlineList(node2.children, `${key}-unk`) }, key);
        }
        return null;
    }
  }
  return /* @__PURE__ */ (0, import_jsx_runtime5.jsx)("div", { className: "kbx-md", "data-testid": "kbx-markdown", children: renderInlineList(tree.children, "root") });
}

// src/client/ReaderView.tsx
var import_jsx_runtime6 = require("react/jsx-runtime");
function getDisplayMarkdown(doc, showFullPage) {
  if (!doc) return "";
  if (doc.kind === "page" || doc.kind === "memory") {
    if (!showFullPage && (doc.sectionContent || doc.anchor)) {
      return doc.sectionContent || doc.content || doc.fullContent || "";
    }
    return doc.fullContent || doc.content || "";
  }
  if (doc.kind === "kb") {
    return doc.fullContent || doc.content || "";
  }
  return "";
}
function truncateMiddle(s, max = 62) {
  if (s.length <= max) return s;
  const head = Math.floor(max * 0.38);
  const tail = max - head - 2;
  return `${s.slice(0, head)} \u2026 ${s.slice(s.length - tail)}`;
}
function ReaderView(props) {
  const {
    t,
    doc,
    loading,
    error,
    displayMarkdown,
    headings,
    showFullPage,
    showRaw,
    readerScrollRef,
    markdownContainerRef
  } = props;
  const prevDocKeyRef = (0, import_react5.useRef)(null);
  (0, import_react5.useEffect)(() => {
    const key = doc ? ("contentRef" in doc && doc.contentRef || "ref" in doc && doc.ref || "") + ":" + doc.kind : null;
    const changed = prevDocKeyRef.current !== key;
    prevDocKeyRef.current = key;
    if (!doc) return;
    const container = readerScrollRef.current;
    const anchor = ("anchor" in doc && doc.anchor ? doc.anchor : null) || ("requestedAnchor" in doc && doc.requestedAnchor ? doc.requestedAnchor : null);
    const hasSec = "sectionContent" in doc && Boolean(doc.sectionContent);
    const raf = requestAnimationFrame(() => {
      if (anchor && (showFullPage || !hasSec)) {
        props.onScrollToAnchor(anchor);
      } else if (changed && container) {
        container.scrollTo({ top: 0 });
      }
    });
    return () => cancelAnimationFrame(raf);
  }, [doc?.ref, doc?.contentRef, showFullPage, doc?.kind]);
  const breadcrumb = (0, import_react5.useMemo)(() => {
    if (!doc) return "";
    if (doc.kind === "page") return `${doc.base} / ${doc.path}`;
    if (doc.kind === "kb") return `${t("groupKb")} / ${doc.id}`;
    if (doc.kind === "thread") return `${t("memoryCardTitle")} / ${doc.threadId}`;
    if (doc.kind === "candidates") return `${t("search")} / ${doc.query}`;
    if (doc.kind === "memory") {
      const raw = `${doc.handle || ""} ${doc.threadRef || ""}`;
      const m = raw.match(/thread:([^\s#:]+)/);
      const tid = m ? m[1].length > 14 ? m[1].slice(0, 14) + "\u2026" : m[1] : doc.base;
      const turnSeg = doc.path.split("/").filter(Boolean).pop() || "";
      return `${t("memoryCardTitle")} / ${tid}${turnSeg ? " / " + turnSeg : ""}`;
    }
    return "";
  }, [doc, t]);
  const navRef = doc && "ref" in doc && doc.ref ? doc.ref : "";
  const citeRef = doc ? "contentRef" in doc && doc.contentRef ? doc.contentRef : navRef : "";
  return /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-reader", "data-testid": "kbx-reader", children: [
    /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-reader-toolbar", children: [
      /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-row", style: { minWidth: 0, flexWrap: "nowrap", flex: "0 1 auto" }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(IconButton, { icon: "arrow-left", label: t("back"), disabled: !props.canBack, onClick: props.onBack }),
        /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(IconButton, { icon: "arrow-right", label: t("forward"), disabled: !props.canForward, onClick: props.onForward }),
        /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(IconButton, { icon: "home", label: t("home"), onClick: props.onHome }),
        breadcrumb ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("span", { className: "kbx-breadcrumb", title: breadcrumb, children: truncateMiddle(breadcrumb) }) : null,
        props.returnView && props.onBackToReturnView ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Button, { size: "sm", variant: "ghost", onClick: props.onBackToReturnView, children: props.returnView === "search" ? t("backToResults") : t("backToGraph") }) : null
      ] }),
      /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-row", style: { marginLeft: "auto", flexWrap: "wrap" }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-seg", role: "group", "aria-label": t("viewModeLabel"), children: [
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("button", { type: "button", className: "kbx-seg-btn", "aria-pressed": !showRaw, onClick: () => props.onShowRawChange(false), children: t("rendered") }),
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("button", { type: "button", className: "kbx-seg-btn", "aria-pressed": showRaw, onClick: () => props.onShowRawChange(true), children: t("raw") })
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(
          IconButton,
          {
            icon: "list",
            label: t("linksAndOutline"),
            "aria-pressed": props.showInspector,
            onClick: props.onToggleInspector
          }
        ),
        doc && doc.kind !== "kb" && citeRef ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(CopyButton, { text: citeRef, label: t("copyCite"), copiedLabel: t("copied"), title: t("citeTooltip"), size: "sm", variant: "ghost" }) : null,
        doc && navRef ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(CopyButton, { text: navRef, label: t("copyRef"), copiedLabel: t("refCopied"), title: t("refTooltip"), size: "sm", variant: "ghost" }) : null,
        doc?.kind === "page" ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Button, { size: "sm", onClick: () => props.onOpenAsk("edit"), title: t("proposeEditTooltip"), children: t("proposeEdit") }) : null,
        doc && doc.kind !== "candidates" ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Button, { size: "sm", variant: "primary", "data-testid": "kbx-ask-agent", onClick: () => props.onOpenAsk("ask"), children: t("askAgent") }) : null
      ] })
    ] }),
    loading ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-loading-bar", role: "progressbar", "aria-label": t("loading") }) : null,
    /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-reader-scroll", ref: readerScrollRef, children: /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-reader-col", children: [
      error ? /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { children: [
        /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(ErrorBanner, { message: `${t("readerLoadError")}: ${error}`, onRetry: props.onRetry, retryLabel: t("retry"), onDismiss: props.onDismissError, dismissLabel: t("dismiss") }),
        props.errorStaleHint ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-small kbx-muted", style: { margin: "4px 0 8px" }, children: props.errorStaleHint }) : null,
        /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-row", style: { margin: "-2px 0 10px" }, children: /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Button, { size: "sm", variant: "ghost", onClick: () => props.onErrorSearchInstead(props.lastOpenTargetLabel || ""), children: t("searchInstead") }) })
      ] }) : null,
      !doc ? loading ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-empty", children: /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(EmptyState, { title: t("loading"), icon: "book" }) }) : !error ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(EmptyState, { title: t("welcomeTitle"), hint: t("selectBaseHint"), icon: "book" }) : null : /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(ReaderBody, { ...props, doc })
    ] }) })
  ] });
}
function ReaderBody(props) {
  const { t, doc, showFullPage, showRaw, headings, markdownContainerRef } = props;
  if (doc.kind === "thread") {
    const turns = sortThreadTurns(doc.turns);
    return /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { children: [
      /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-doc-head", children: [
        /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("h1", { className: "kbx-doc-title", children: doc.title || doc.threadId }),
        /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-doc-chips", children: [
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Badge, { variant: "memory", children: t("kindMemory") }),
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Badge, { variant: "neutral", children: doc.memoryBase }),
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(CopyButton, { text: doc.ref, label: t("copyRef"), copiedLabel: t("copied"), size: "sm" })
        ] })
      ] }),
      /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-banner kbx-banner-warn kbx-banner-warn-left", children: /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-banner-body", children: t("provisionalMemoryBanner") }) }),
      /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-row", style: { margin: "12px 0" }, children: /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(
        Button,
        {
          size: "sm",
          variant: "primary",
          disabled: turns.length === 0,
          onClick: () => {
            if (turns[turns.length - 1]) props.onOpenAgentRef(turns[turns.length - 1].ref);
          },
          children: t("openNewestTurn")
        }
      ) }),
      /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("h2", { className: "kbx-section-label", style: { paddingLeft: 0 }, children: [
        t("threadTurnsTitle"),
        " (",
        turns.length,
        ")"
      ] }),
      turns.map((turn, i) => {
        const n = turnNumberFromPath(turn.path, i + 1);
        return /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)(
          "button",
          {
            type: "button",
            className: "kbx-turn-row",
            onClick: () => props.onOpenAgentRef(turn.ref),
            title: turn.ref,
            children: [
              /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Badge, { variant: "memory", children: t("turnLabel", { n }) }),
              /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("span", { style: { flex: 1, minWidth: 0, fontWeight: 500 }, children: turn.title || turn.path }),
              /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("span", { className: "kbx-mono kbx-muted kbx-ellipsis", style: { fontSize: 11, maxWidth: 220 }, children: turn.path })
            ]
          },
          turn.ref || `${turn.path}-${i}`
        );
      })
    ] });
  }
  if (doc.kind === "candidates") {
    return /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { children: [
      /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("h1", { className: "kbx-doc-title", children: t("candidatesTitle", { query: doc.query }) }),
      /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("p", { className: "kbx-small kbx-muted", children: t("candidatesHint") }),
      (doc.candidates || []).map((cand) => /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)(
        "button",
        {
          type: "button",
          className: "kbx-turn-row",
          onClick: () => props.onOpenKbDoc(cand.id),
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Badge, { variant: "neutral", children: cand.kind }),
            /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("span", { style: { flex: 1, fontWeight: 500 }, children: cand.title || cand.id }),
            /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("span", { className: "kbx-mono kbx-muted kbx-small", children: cand.id })
          ]
        },
        cand.id
      ))
    ] });
  }
  const metaEntries = [];
  if (doc.kind === "memory" && doc.metadata) {
    const md = doc.metadata;
    if (md.engine) metaEntries.push(String(md.engine));
    if (md.origin) metaEntries.push(String(md.origin));
    if (md.project) metaEntries.push(String(md.project));
    if (md.model) metaEntries.push(String(md.model).split("/").pop() || String(md.model));
    if (md.startedAt) {
      const s = String(md.startedAt);
      const d = new Date(s);
      metaEntries.push(Number.isNaN(d.getTime()) ? s.slice(0, 16) : d.toLocaleString());
    }
  }
  const frontMatterEntries = doc.kind === "kb" ? Object.entries(doc.frontmatter || {}) : [];
  const bytesText = formatBytes(doc.byteLength);
  const hashValue = doc.kind === "kb" ? doc.sha256 : doc.contentAddress;
  return /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { children: [
    doc.kind === "memory" ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-banner kbx-banner-warn kbx-banner-warn-left", style: { marginTop: 0 }, children: /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-banner-body", children: t("provisionalMemoryBanner") }) }) : null,
    /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-doc-head", children: [
      /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-doc-title", children: doc.title || (doc.kind === "kb" ? doc.id : doc.path) }),
      /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-doc-chips", children: [
        "base" in doc && doc.base ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Badge, { variant: "neutral", children: doc.base }) : null,
        doc.kind === "page" ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Badge, { variant: "brand", children: t("kindLibrary") }) : null,
        doc.kind === "memory" ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Badge, { variant: "memory", children: t("kindMemory") }) : null,
        doc.kind === "kb" ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Badge, { variant: "brand", children: String(doc.kindLabel || "").toLowerCase().startsWith("source") ? t("sourceKind") : t("noteKind") }) : null,
        hashValue ? /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)(Badge, { variant: "neutral", className: "kbx-mono", title: String(hashValue), children: [
          "sha256:",
          shortHash(String(hashValue))
        ] }) : null,
        bytesText ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Badge, { variant: "neutral", children: bytesText }) : null,
        doc.kind === "memory" && doc.handle ? /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)(import_jsx_runtime6.Fragment, { children: [
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("code", { className: "kbx-inline-code kbx-mono", children: doc.handle }),
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(CopyButton, { text: doc.handle, label: t("copyRef"), copiedLabel: t("copied"), size: "sm", variant: "ghost", iconOnly: true })
        ] }) : null
      ] }),
      metaEntries.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-small kbx-muted", style: { marginTop: 7 }, children: metaEntries.join(" \xB7 ") }) : null,
      doc.kind === "memory" ? /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-row kbx-wrap", style: { marginTop: 10 }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Button, { size: "sm", disabled: !doc.previous, title: doc.previous ? doc.previous.title : t("noPreviousTurn"), onClick: () => {
          if (doc.previous) props.onOpenAgentRef(doc.previous.ref);
        }, children: t("previousTurn") }),
        /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(
          Button,
          {
            size: "sm",
            disabled: !(doc.threadUri || doc.threadRef),
            onClick: () => {
              const ref = doc.threadUri || doc.threadRef;
              if (ref) props.onOpenAgentRef(ref);
            },
            children: t("allTurns")
          }
        ),
        /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Button, { size: "sm", disabled: !doc.next, title: doc.next ? doc.next.title : t("noNextTurn"), onClick: () => {
          if (doc.next) props.onOpenAgentRef(doc.next.ref);
        }, children: t("nextTurn") })
      ] }) : null,
      (doc.kind === "page" || doc.kind === "memory") && (doc.anchor || doc.sectionContent) ? /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-section-strip", children: [
        /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("span", { children: [
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("strong", { children: t("sectionLabel", { anchor: doc.anchor || "" }) }),
          " \xB7 ",
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("span", { className: "kbx-muted", children: t("sectionPinHint") })
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-row", children: [
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Button, { size: "sm", variant: "ghost", "aria-pressed": !showFullPage, onClick: () => props.onShowFullPageChange(false), children: t("viewSection") }),
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Button, { size: "sm", variant: "ghost", "aria-pressed": showFullPage, onClick: () => props.onShowFullPageChange(true), children: t("viewFullPage") })
        ] })
      ] }) : null,
      doc.truncated ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-banner kbx-banner-warn", role: "status", children: /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { className: "kbx-banner-body", children: t("truncatedBanner", { bytes: bytesText || "\u2014" }) }) }) : null,
      doc.kind === "kb" ? /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)(import_jsx_runtime6.Fragment, { children: [
        (doc.tags || []).length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-row kbx-wrap", style: { marginTop: 8 }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("span", { className: "kbx-small kbx-muted", children: [
            t("tagsLabel"),
            ":"
          ] }),
          doc.tags.map((tag) => /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("button", { type: "button", className: "kbx-chip", onClick: () => props.onTagClick(tag), children: tag }, tag))
        ] }) : null,
        (doc.clusters || []).length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-row kbx-wrap", style: { marginTop: 8 }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("span", { className: "kbx-small kbx-muted", children: [
            t("clustersLabel"),
            ":"
          ] }),
          doc.clusters.map((c, i) => /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("button", { type: "button", className: "kbx-chip", onClick: () => props.onClusterClick(c), children: c.label || c.clusterId }, `${c.clusterId}-${i}`))
        ] }) : null,
        frontMatterEntries.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("details", { className: "kbx-details", children: [
          /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("summary", { children: [
            t("frontMatter"),
            " (",
            frontMatterEntries.length,
            ")"
          ] }),
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("table", { className: "kbx-kv", children: /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("tbody", { children: frontMatterEntries.map(([k, v]) => /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("tr", { children: [
            /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("td", { children: k }),
            /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("td", { children: Array.isArray(v) ? v.join(", ") : String(v) })
          ] }, k)) }) })
        ] }) : null,
        doc.sourcePath ? /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-row kbx-wrap", style: { marginTop: 8 }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("span", { className: "kbx-small kbx-muted", children: [
            t("sourcePathLabel"),
            ":"
          ] }),
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("code", { className: "kbx-inline-code", children: doc.sourcePath }),
          /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(CopyButton, { text: doc.sourcePath, label: t("copyRef"), copiedLabel: t("copied"), iconOnly: true, size: "sm" })
        ] }) : null
      ] }) : null
    ] }),
    props.highlightQuery ? /* @__PURE__ */ (0, import_jsx_runtime6.jsxs)("div", { className: "kbx-highlight-strip", children: [
      /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("span", { children: t("highlightingTerms") }),
      /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(Button, { size: "sm", variant: "ghost", onClick: props.onClearHighlight, children: t("clearHighlight") })
    ] }) : null,
    showRaw ? /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("pre", { className: "kbx-raw", children: /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("code", { children: props.displayMarkdown }) }) : /* @__PURE__ */ (0, import_jsx_runtime6.jsx)("div", { ref: markdownContainerRef, onMouseUp: props.onCheckSelection, onKeyUp: props.onCheckSelection, children: /* @__PURE__ */ (0, import_jsx_runtime6.jsx)(
      MarkdownView,
      {
        markdown: props.displayMarkdown,
        anchors: headings.map((h) => h.anchor),
        links: doc.kind === "page" || doc.kind === "memory" ? doc.links || [] : [],
        wikilinks: doc.kind === "kb" ? doc.wikilinks || [] : [],
        currentPath: ("path" in doc ? doc.path : "") || "",
        currentBase: ("base" in doc ? doc.base : "") || "",
        source: doc.source,
        highlightQuery: props.highlightQuery,
        onOpenHref: props.onOpenHref,
        onOpenWikilink: props.onOpenWikilink,
        onScrollToAnchor: props.onScrollToAnchor,
        t
      }
    ) })
  ] });
}

// src/client/Inspector.tsx
var import_react6 = require("react");
var import_jsx_runtime7 = require("react/jsx-runtime");
function Inspector(props) {
  const { t, doc, headings } = props;
  const [tab, setTab] = (0, import_react6.useState)("outline");
  const [linkFilter, setLinkFilter] = (0, import_react6.useState)("all");
  const outbound = (0, import_react6.useMemo)(() => getOutboundLinks(doc), [doc]);
  const backlinksList = doc && "backlinks" in doc && Array.isArray(doc.backlinks) ? doc.backlinks : [];
  const backlinksCount = backlinksList.length;
  const filteredLinks = (0, import_react6.useMemo)(() => filterLinksByKind(outbound, linkFilter), [outbound, linkFilter]);
  const minLevel = (0, import_react6.useMemo)(() => headings.length ? Math.min(...headings.map((h) => h.level)) : 1, [headings]);
  const renderLinkRow = (link) => {
    const missing = !link.isExternal && link.exists === false;
    const wikiMissing = link.isWiki && !link.kbId;
    let main;
    if (link.isExternal) {
      const safe = safeHttpUrl(link.target);
      main = safe ? /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("a", { href: safe, target: "_blank", rel: "noopener noreferrer", className: "kbx-external-a", onClick: (e) => e.stopPropagation(), children: [
        link.label || safe,
        " ",
        /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("span", { className: "kbx-ext-icon", "aria-hidden": "true", children: "\u2197" })
      ] }) : /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("span", { className: "kbx-small", children: link.label || link.target });
    } else if (wikiMissing) {
      main = /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("span", { className: "kbx-small", style: { color: "var(--dsw-alias-label-secondary)" }, children: link.label });
    } else {
      main = /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("button", { type: "button", className: "kbx-link-row", onClick: () => props.onNavigateLink(link), title: `${t("openPageAction")} \u2014 ${link.target}`, children: /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("span", { style: { flex: 1, minWidth: 0 }, children: link.label || link.target }) });
    }
    return /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("div", { className: "kbx-link-card", children: [
      /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("div", { className: "kbx-row", style: { alignItems: "flex-start", justifyContent: "space-between" }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { style: { flex: 1, minWidth: 0 }, children: main }),
        /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("div", { className: "kbx-row", style: { flexShrink: 0 }, children: [
          missing ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)(Badge, { variant: "warn", children: t("missingBadge") }) : null,
          link.isExternal ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)(Badge, { variant: "neutral", children: t("externalBadge") }) : null
        ] })
      ] }),
      link.target && link.target !== link.label && !link.isWiki ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { className: "kbx-mono kbx-muted kbx-ellipsis", style: { fontSize: 11 }, title: link.target, children: link.target }) : null,
      /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("div", { className: "kbx-row kbx-wrap", children: [
        link.line != null ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)(Badge, { variant: "neutral", children: t("lineLabel", { line: link.line }) }) : null,
        link.kind && link.kind !== "link" && link.kind !== "markdown" ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("span", { className: "kbx-tiny kbx-muted", children: link.kind }) : null
      ] }),
      link.context ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { className: "kbx-small kbx-muted kbx-clamp-2", title: link.context, children: link.context }) : null
    ] }, link.key);
  };
  const renderBacklink = (bm, i) => {
    const isKb2 = doc.kind === "kb";
    if (isKb2) {
      const item2 = bm;
      return /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)(
        "button",
        {
          type: "button",
          className: "kbx-link-card",
          style: { width: "100%", textAlign: "left", cursor: "pointer", font: "inherit", color: "inherit" },
          onClick: () => props.onOpenKbDoc(item2.src),
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { style: { fontSize: 12, fontWeight: 500, color: "var(--dsw-alias-label-primary)" }, children: item2.title || item2.src }),
            /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { className: "kbx-mono kbx-muted kbx-ellipsis", style: { fontSize: 11 }, children: item2.src }),
            item2.kind ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { className: "kbx-tiny kbx-muted", children: item2.kind }) : null
          ]
        },
        `${item2.src}-${i}`
      );
    }
    const item = bm;
    return /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)(
      "button",
      {
        type: "button",
        className: "kbx-link-card",
        style: { width: "100%", textAlign: "left", cursor: "pointer", font: "inherit", color: "inherit" },
        onClick: () => {
          const base = "base" in doc && doc.base ? doc.base : "";
          if (item.targetRef && item.source === "") {
            props.onOpenAgentRef(item.targetRef);
          } else if (base && item.source) {
            props.onOpenAgentPage(base, item.source);
          } else if (item.targetRef) {
            props.onOpenAgentRef(item.targetRef);
          }
        },
        title: item.source,
        children: [
          /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { style: { fontSize: 12, fontWeight: 500, color: "var(--dsw-alias-label-primary)" }, children: item.sourceTitle || item.label || item.source }),
          /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { className: "kbx-mono kbx-muted kbx-ellipsis", style: { fontSize: 11 }, children: item.source }),
          item.line != null ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)(Badge, { variant: "neutral", children: t("lineLabel", { line: item.line }) }) : null,
          item.context ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { className: "kbx-small kbx-muted kbx-clamp-2", title: item.context, children: item.context }) : null
        ]
      },
      `${item.source}-${i}`
    );
  };
  const wikiLinks = filteredLinks.filter((l) => l.section === "wiki");
  const mdLinks = filteredLinks.filter((l) => l.section === "links");
  const isKb = doc.kind === "kb";
  const memoryBacklinks = "memoryBacklinks" in doc && Array.isArray(doc.memoryBacklinks) ? doc.memoryBacklinks || [] : [];
  return /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("aside", { className: "kbx-inspector", "data-testid": "kbx-inspector", "aria-label": t("inspectorTitle"), children: [
    /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("div", { className: "kbx-inspector-head", children: [
      /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("div", { className: "kbx-inspector-tabs", role: "tablist", "aria-label": t("inspectorTitle"), children: [
        /* @__PURE__ */ (0, import_jsx_runtime7.jsx)(
          "button",
          {
            type: "button",
            role: "tab",
            id: "kbx-insp-tab-outline",
            "aria-controls": "kbx-insp-panel",
            className: "kbx-tab",
            "aria-selected": tab === "outline",
            onClick: () => setTab("outline"),
            children: t("outline")
          }
        ),
        /* @__PURE__ */ (0, import_jsx_runtime7.jsx)(
          "button",
          {
            type: "button",
            role: "tab",
            id: "kbx-insp-tab-links",
            "aria-controls": "kbx-insp-panel",
            className: "kbx-tab",
            "aria-selected": tab === "links",
            onClick: () => setTab("links"),
            children: t("linksTab", { count: outbound.length })
          }
        ),
        /* @__PURE__ */ (0, import_jsx_runtime7.jsx)(
          "button",
          {
            type: "button",
            role: "tab",
            id: "kbx-insp-tab-backlinks",
            "aria-controls": "kbx-insp-panel",
            className: "kbx-tab",
            "aria-selected": tab === "backlinks",
            onClick: () => setTab("backlinks"),
            children: t("backlinksTab", { count: backlinksCount + memoryBacklinks.length })
          }
        )
      ] }),
      /* @__PURE__ */ (0, import_jsx_runtime7.jsx)(IconButton, { icon: "close", label: t("close"), size: 13, onClick: props.onClose })
    ] }),
    tab === "outline" ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { className: "kbx-inspector-scroll", role: "tabpanel", id: "kbx-insp-panel", "aria-labelledby": `kbx-insp-tab-${tab}`, children: headings.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)(EmptyState, { title: t("emptyOutline"), icon: "list" }) : headings.map((h, i) => {
      const indent2 = Math.min(5, Math.max(0, h.level - minLevel));
      return /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)(
        "button",
        {
          type: "button",
          className: "kbx-outline-item",
          style: { paddingLeft: 6 + indent2 * 13 },
          title: h.text,
          onClick: () => props.onScrollToAnchor(h.anchor),
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("span", { className: "kbx-tiny kbx-muted kbx-mono", style: { flexShrink: 0, marginTop: 1 }, children: [
              "H",
              h.level
            ] }),
            /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("span", { style: { flex: 1, minWidth: 0, overflowWrap: "anywhere" }, children: h.text })
          ]
        },
        `${h.anchor}-${i}`
      );
    }) }) : null,
    tab === "links" ? /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)(import_jsx_runtime7.Fragment, { children: [
      /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { className: "kbx-inspector-filters", role: "group", "aria-label": t("linksTab", { count: outbound.length }), children: ["all", "internal", "external", "unresolved"].map((f) => /* @__PURE__ */ (0, import_jsx_runtime7.jsx)(
        "button",
        {
          type: "button",
          className: "kbx-chip",
          style: { minHeight: 24, fontSize: 11, padding: "1px 8px" },
          "aria-pressed": linkFilter === f,
          onClick: () => setLinkFilter(f),
          children: f === "all" ? t("filterAll") : f === "internal" ? t("filterInternal") : f === "external" ? t("filterExternal") : t("filterUnresolved")
        },
        f
      )) }),
      /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("div", { className: "kbx-inspector-scroll", role: "tabpanel", id: "kbx-insp-panel", "aria-labelledby": `kbx-insp-tab-${tab}`, children: [
        (linkFilter === "all" || linkFilter === "external") && outbound.some((l) => l.isExternal) ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { className: "kbx-tiny kbx-muted", style: { padding: "0 2px 8px" }, children: t("externalUncheckedNote") }) : null,
        filteredLinks.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)(EmptyState, { title: t("emptyLinks"), icon: "link" }) : isKb && linkFilter === "all" ? /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)(import_jsx_runtime7.Fragment, { children: [
          wikiLinks.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)(import_jsx_runtime7.Fragment, { children: [
            /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("div", { className: "kbx-subheading", children: [
              t("wikiLinksSection"),
              " (",
              wikiLinks.length,
              ")"
            ] }),
            wikiLinks.map(renderLinkRow)
          ] }) : null,
          mdLinks.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)(import_jsx_runtime7.Fragment, { children: [
            /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("div", { className: "kbx-subheading", children: [
              t("dbLinksSection"),
              " (",
              mdLinks.length,
              ")"
            ] }),
            mdLinks.map(renderLinkRow)
          ] }) : null
        ] }) : filteredLinks.map(renderLinkRow)
      ] })
    ] }) : null,
    tab === "backlinks" ? /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("div", { className: "kbx-inspector-scroll", role: "tabpanel", id: "kbx-insp-panel", "aria-labelledby": `kbx-insp-tab-${tab}`, children: [
      backlinksCount === 0 && memoryBacklinks.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)(EmptyState, { title: t("emptyBacklinks"), icon: "link" }) : backlinksList.map(renderBacklink),
      memoryBacklinks.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)(import_jsx_runtime7.Fragment, { children: [
        /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)("div", { className: "kbx-subheading", children: [
          t("memoryMentions"),
          " (",
          memoryBacklinks.length,
          ")"
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { className: "kbx-tiny kbx-muted", style: { padding: "0 2px 6px" }, children: t("memoryMentionHint") }),
        memoryBacklinks.map((bm, i) => /* @__PURE__ */ (0, import_jsx_runtime7.jsxs)(
          "button",
          {
            type: "button",
            className: "kbx-link-card",
            style: { width: "100%", textAlign: "left", cursor: "pointer", font: "inherit", color: "inherit" },
            onClick: () => {
              if (bm.targetRef) props.onOpenAgentRef(bm.targetRef);
              else if (bm.source) props.onSearchQuery(bm.sourceTitle || bm.source);
              else props.onSearchQuery(bm.label);
            },
            children: [
              /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { style: { fontSize: 12, fontWeight: 500, color: "var(--dsw-alias-label-primary)" }, children: bm.sourceTitle || bm.label }),
              bm.context ? /* @__PURE__ */ (0, import_jsx_runtime7.jsx)("div", { className: "kbx-small kbx-muted kbx-clamp-2", children: bm.context }) : null
            ]
          },
          `mm-${i}`
        ))
      ] }) : null
    ] }) : null
  ] });
}

// src/client/GraphView.tsx
var import_react7 = require("react");
var import_jsx_runtime8 = require("react/jsx-runtime");
var STROKE_TOKENS = [
  "var(--dsw-alias-brand-primary)",
  "var(--dsw-alias-state-success-primary)",
  "var(--dsw-alias-state-warn-primary)",
  "var(--dsw-alias-label-secondary)",
  "var(--dsw-alias-state-idle-primary)"
];
function hashString(s) {
  let h = 2166136261;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return h >>> 0;
}
function typeColor(type, allTypes) {
  const found = allTypes ? allTypes.indexOf(type) : -1;
  const idx = found >= 0 ? found % STROKE_TOKENS.length : hashString(type || "concept") % STROKE_TOKENS.length;
  return STROKE_TOKENS[idx];
}
function GraphView(props) {
  const { kbName, orient, loading = false, error, onRetry, t } = props;
  const defaultMode = orient && orient.graph.concepts.length === 0 && (orient.discovery.topConcepts.length > 0 || orient.discovery.catalog.length > 0) ? "concepts" : "links";
  const [mode, setMode] = (0, import_react7.useState)(defaultMode);
  const [typeFilter, setTypeFilter] = (0, import_react7.useState)("all");
  const [showOutOfScope, setShowOutOfScope] = (0, import_react7.useState)(false);
  const [enabledEdgeTypes, setEnabledEdgeTypes] = (0, import_react7.useState)(null);
  const [seed, setSeed] = (0, import_react7.useState)(0);
  const [hoveredId, setHoveredId] = (0, import_react7.useState)(null);
  const [selectedId, setSelectedId] = (0, import_react7.useState)(null);
  const [showNodeList, setShowNodeList] = (0, import_react7.useState)(false);
  const [view, setView] = (0, import_react7.useState)({ x: 0, y: 0, k: 1 });
  const [panning, setPanning] = (0, import_react7.useState)(false);
  const panMovedRef = (0, import_react7.useRef)(false);
  const [posOverride, setPosOverride] = (0, import_react7.useState)({});
  const svgRef = (0, import_react7.useRef)(null);
  const panRef = (0, import_react7.useRef)(null);
  const nodeDragRef = (0, import_react7.useRef)(null);
  const viewRef = (0, import_react7.useRef)(view);
  viewRef.current = view;
  const modelRef = (0, import_react7.useRef)(null);
  const handleNodeActivateRef = (0, import_react7.useRef)(() => {
  });
  (0, import_react7.useEffect)(() => {
    setMode(defaultMode);
    setTypeFilter("all");
    setEnabledEdgeTypes(null);
    setShowOutOfScope(false);
    setSelectedId(null);
    setHoveredId(null);
    setSeed(0);
    setPosOverride({});
    setView({ x: 0, y: 0, k: 1 });
  }, [kbName]);
  const allEdgeTypes = (0, import_react7.useMemo)(() => {
    const raw = orient?.graph?.edges || [];
    return [...new Set(raw.map((e) => String(e.edgeType || "link")))].sort();
  }, [orient]);
  (0, import_react7.useEffect)(() => {
    setEnabledEdgeTypes(null);
  }, [allEdgeTypes.join("|"), kbName]);
  const model = (0, import_react7.useMemo)(() => {
    if (mode === "links") {
      return buildPageLinkGraph(orient?.graph || { concepts: [], edges: [] }, {
        typeFilter,
        enabledEdgeTypes,
        showOutOfScope
      });
    }
    return buildConceptMapGraph(orient?.discovery || {}, { maxNodes: 80 });
  }, [mode, orient, typeFilter, enabledEdgeTypes, showOutOfScope, allEdgeTypes]);
  modelRef.current = model;
  const nodeKey = (0, import_react7.useMemo)(() => model.nodes.map((n) => n.id).sort().join("|"), [model.nodes]);
  const edgeKey = (0, import_react7.useMemo)(() => model.edges.map((e) => `${e.source}>${e.target}:${e.edgeType}`).sort().join("|"), [model.edges]);
  const layoutPos = (0, import_react7.useMemo)(
    () => computeForceLayout(model.nodes, model.edges, seed),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [nodeKey, edgeKey, seed]
  );
  (0, import_react7.useEffect)(() => {
    setPosOverride({});
  }, [layoutPos]);
  const positions = (0, import_react7.useMemo)(() => {
    const merged = { ...layoutPos };
    for (const [k, v] of Object.entries(posOverride)) merged[k] = v;
    return merged;
  }, [layoutPos, posOverride]);
  const degrees = (0, import_react7.useMemo)(() => {
    const m = /* @__PURE__ */ new Map();
    for (const e of model.edges) {
      m.set(e.source, (m.get(e.source) || 0) + 1);
      m.set(e.target, (m.get(e.target) || 0) + 1);
    }
    return m;
  }, [model.edges]);
  const adjacency = (0, import_react7.useMemo)(() => {
    const m = /* @__PURE__ */ new Map();
    for (const e of model.edges) {
      if (!m.has(e.source)) m.set(e.source, /* @__PURE__ */ new Set());
      if (!m.has(e.target)) m.set(e.target, /* @__PURE__ */ new Set());
      m.get(e.source).add(e.target);
      m.get(e.target).add(e.source);
    }
    return m;
  }, [model.edges]);
  const fitToView = (0, import_react7.useCallback)(() => {
    const svg = svgRef.current;
    const w = svg?.clientWidth || 800;
    const h = svg?.clientHeight || 480;
    const pts = model.nodes.map((n) => positions[n.id]).filter(Boolean);
    if (pts.length === 0) {
      setView({ x: 0, y: 0, k: 1 });
      return;
    }
    let minX = Infinity;
    let maxX = -Infinity;
    let minY = Infinity;
    let maxY = -Infinity;
    for (const p of pts) {
      if (p.x < minX) minX = p.x;
      if (p.x > maxX) maxX = p.x;
      if (p.y < minY) minY = p.y;
      if (p.y > maxY) maxY = p.y;
    }
    const bw = Math.max(280, maxX - minX + 240);
    const bh = Math.max(240, maxY - minY + 220);
    const k = Math.max(0.35, Math.min(1.35, Math.min(w / bw, h / bh)));
    const cx = (minX + maxX) / 2;
    const cy = (minY + maxY) / 2;
    setView({ x: w / 2 - cx * k, y: h / 2 - cy * k, k });
  }, [model.nodes, positions]);
  const fittedKeyRef = (0, import_react7.useRef)("");
  (0, import_react7.useEffect)(() => {
    const key = `${kbName}:${mode}:${nodeKey}:${edgeKey}:${seed}`;
    if (fittedKeyRef.current === key) return;
    fittedKeyRef.current = key;
    let cancelled = false;
    const run = () => {
      if (!cancelled) fitToView();
    };
    const raf = requestAnimationFrame(run);
    const timer = setTimeout(run, 90);
    return () => {
      cancelled = true;
      cancelAnimationFrame(raf);
      clearTimeout(timer);
    };
  }, [layoutPos, kbName, mode, seed]);
  const zoomBy = (0, import_react7.useCallback)((factor, sx, sy) => {
    setView((prev) => {
      const svg = svgRef.current;
      const cx = sx !== void 0 ? sx : (svg?.clientWidth || 800) / 2;
      const cy = sy !== void 0 ? sy : (svg?.clientHeight || 480) / 2;
      const k2 = Math.max(0.2, Math.min(5, prev.k * factor));
      const lx = (cx - prev.x) / prev.k;
      const ly = (cy - prev.y) / prev.k;
      return { x: cx - lx * k2, y: cy - ly * k2, k: k2 };
    });
  }, []);
  (0, import_react7.useEffect)(() => {
    const svg = svgRef.current;
    if (!svg) return;
    const onWheel = (e) => {
      e.preventDefault();
      const rect = svg.getBoundingClientRect();
      const sx = e.clientX - rect.left;
      const sy = e.clientY - rect.top;
      const factor = Math.exp(-Math.max(-120, Math.min(120, e.deltaY)) * 18e-4);
      zoomBy(factor, sx, sy);
    };
    svg.addEventListener("wheel", onWheel, { passive: false });
    return () => svg.removeEventListener("wheel", onWheel);
  }, [zoomBy, model.nodes.length]);
  (0, import_react7.useEffect)(() => {
    const onMove = (e) => {
      const drag = nodeDragRef.current;
      if (drag && e.pointerId === drag.pointerId) {
        const sdx = e.clientX - drag.startX;
        const sdy = e.clientY - drag.startY;
        if (!drag.moved && Math.hypot(sdx, sdy) > 4) drag.moved = true;
        if (drag.moved) {
          const k = viewRef.current.k || 1;
          setPosOverride((prev) => ({
            ...prev,
            [drag.nodeId]: { x: drag.origX + sdx / k, y: drag.origY + sdy / k }
          }));
        }
        return;
      }
      const pan = panRef.current;
      if (pan && e.pointerId === pan.pointerId) {
        if (Math.hypot(e.clientX - pan.startX, e.clientY - pan.startY) > 4) panMovedRef.current = true;
        setView((prev) => ({
          ...prev,
          x: pan.origX + (e.clientX - pan.startX),
          y: pan.origY + (e.clientY - pan.startY)
        }));
      }
    };
    const onUp = (e) => {
      const drag = nodeDragRef.current;
      if (drag && e.pointerId === drag.pointerId) {
        nodeDragRef.current = null;
        if (!drag.moved) handleNodeActivateRef.current(drag.node);
      }
      const pan = panRef.current;
      if (pan && e.pointerId === pan.pointerId) {
        panRef.current = null;
        setPanning(false);
      }
    };
    window.addEventListener("pointermove", onMove);
    window.addEventListener("pointerup", onUp);
    window.addEventListener("pointercancel", onUp);
    return () => {
      window.removeEventListener("pointermove", onMove);
      window.removeEventListener("pointerup", onUp);
      window.removeEventListener("pointercancel", onUp);
    };
  }, []);
  const handleNodeActivate = (node2) => {
    if (node2.ghost) {
      setSelectedId(node2.id);
      return;
    }
    if (node2.conceptKey) {
      setSelectedId(node2.id);
      return;
    }
    if (node2.ref) {
      props.onOpenRef(node2.ref);
    } else if (node2.path) {
      props.onOpenPath(node2.path);
    }
  };
  handleNodeActivateRef.current = handleNodeActivate;
  const toggleEdgeType = (et) => {
    setEnabledEdgeTypes((prev) => {
      const set = new Set(prev === null ? allEdgeTypes : prev);
      if (set.has(et)) set.delete(et);
      else set.add(et);
      return Array.from(set);
    });
  };
  const selectedNode = selectedId ? model.nodes.find((n) => n.id === selectedId) || null : null;
  const labelScale = Math.min(2.2, Math.max(1, 0.92 / Math.max(0.15, view.k)));
  const footerHint = mode === "links" ? t("graphHintLinks") : t("graphHintConcepts");
  return /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-graph-wrap", "data-testid": "kbx-graph", children: [
    /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-graph-toolbar", children: [
      /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(IconButton, { icon: "arrow-left", label: t("back"), onClick: props.onBack }),
      /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { className: "kbx-ellipsis", style: { fontWeight: 600, maxWidth: 180 }, title: kbName, children: kbName }),
      /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Button, { size: "sm", "aria-pressed": mode === "links", onClick: () => {
        setMode("links");
        setSelectedId(null);
      }, children: t("graphPageLinks") }),
      /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Button, { size: "sm", "aria-pressed": mode === "concepts", onClick: () => {
        setMode("concepts");
        setSelectedId(null);
      }, children: t("graphConceptMap") }),
      mode === "links" && model.types.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)(
        "select",
        {
          className: "kbx-select",
          value: typeFilter,
          onChange: (e) => setTypeFilter(e.target.value),
          "aria-label": t("allTypes"),
          title: t("allTypes"),
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("option", { value: "all", children: t("allTypes") }),
            model.types.map((tp) => /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("option", { value: tp, children: tp }, tp))
          ]
        }
      ) : null,
      mode === "links" ? /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("label", { className: "kbx-row kbx-small", style: { cursor: "pointer", minHeight: 26 }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(
          "input",
          {
            type: "checkbox",
            checked: showOutOfScope,
            onChange: (e) => setShowOutOfScope(e.target.checked),
            style: { accentColor: "var(--dsw-alias-brand-primary)", margin: 0 }
          }
        ),
        /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { children: t("showOutOfScope") })
      ] }) : null,
      /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-row", style: { marginLeft: "auto", flexWrap: "nowrap" }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("button", { type: "button", className: "kbx-icon-btn", onClick: () => zoomBy(1.25), "aria-label": t("zoomIn"), title: t("zoomIn"), style: { fontWeight: 600 }, children: "+" }),
        /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("button", { type: "button", className: "kbx-icon-btn", onClick: () => zoomBy(0.8), "aria-label": t("zoomOut"), title: t("zoomOut"), style: { fontWeight: 600 }, children: "\u2212" }),
        /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Button, { size: "sm", onClick: fitToView, children: t("zoomReset") }),
        /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Button, { size: "sm", onClick: () => setSeed((s) => s + 1), children: t("rerunLayout") })
      ] })
    ] }),
    /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-graph-chips", children: [
      /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { className: "kbx-small kbx-muted", children: mode === "links" ? [
        t("graphInternalStats", { shown: model.stats.shownLinks, nodes: model.nodes.length }),
        ...(model.stats.hiddenExternalLinks || 0) > 0 ? [t("graphExternalHidden", { count: model.stats.hiddenExternalLinks || 0 })] : [],
        ...model.stats.outOfScopeTargetsHidden > 0 ? [t("graphOutOfScopeHidden", { count: model.stats.outOfScopeTargetsHidden })] : []
      ].join(" \xB7 ") : t("graphConceptStats", { nodes: model.nodes.length, edges: model.edges.length }) }),
      mode === "links" && model.edgeTypes.length > 1 ? /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)(import_jsx_runtime8.Fragment, { children: [
        /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { className: "kbx-small kbx-muted", style: { margin: "0 2px" }, children: "\xB7" }),
        /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("span", { className: "kbx-small kbx-muted", children: [
          t("edgeTypesLabel"),
          ":"
        ] }),
        (model.edgeTypes || []).map((et) => /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(
          "button",
          {
            type: "button",
            className: "kbx-chip",
            style: { minHeight: 22, padding: "0 8px", fontSize: 11 },
            "aria-pressed": enabledEdgeTypes === null || enabledEdgeTypes.includes(et),
            onClick: () => toggleEdgeType(et),
            children: et
          },
          et
        ))
      ] }) : null
    ] }),
    mode === "concepts" && orient?.discovery?.error ? /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("div", { style: { padding: "0 12px" }, children: /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("div", { className: "kbx-banner kbx-banner-warn", style: { margin: "8px 0 0" }, children: /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("div", { className: "kbx-banner-body", children: orient.discovery.error }) }) }) : null,
    /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("div", { className: "kbx-graph-canvas-wrap", children: loading && !orient ? /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-empty", style: { height: "100%" }, children: [
      /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Spinner, { label: t("loading"), size: 24 }),
      /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("div", { className: "kbx-small kbx-muted", children: t("loading") })
    ] }) : error ? /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("div", { className: "kbx-page-pad", children: /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(ErrorBanner, { message: error, onRetry, retryLabel: t("retry") }) }) : model.nodes.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(
      EmptyState,
      {
        title: t("graphEmptyTitle"),
        hint: t("graphEmptyHint"),
        icon: "graph",
        actions: /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)(import_jsx_runtime8.Fragment, { children: [
          /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Button, { size: "sm", onClick: props.onBrowseFiles, children: t("browseFiles") }),
          /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Button, { size: "sm", onClick: props.onEntryPoints, children: t("startEntryPointsAction") }),
          mode === "links" && (orient?.discovery?.topConcepts?.length || orient?.discovery?.catalog?.length) ? /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Button, { size: "sm", variant: "primary", onClick: () => setMode("concepts"), children: t("graphConceptMap") }) : null
        ] })
      }
    ) : /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)(import_jsx_runtime8.Fragment, { children: [
      mode === "links" && model.types.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-graph-legend", children: [
        model.types.slice(0, 8).map((tp) => /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("span", { className: "kbx-legend-item", children: [
          /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { className: "kbx-legend-swatch", style: { background: typeColor(tp, model.types) } }),
          /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { children: tp })
        ] }, tp)),
        model.stats.ghostNodeCount > 0 ? /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("span", { className: "kbx-legend-item", children: [
          /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { className: "kbx-legend-swatch", style: { border: "1px dashed var(--dsw-alias-label-secondary)", background: "transparent" } }),
          /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { children: t("graphLegendExternal") })
        ] }) : null
      ] }) : null,
      /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)(
        "svg",
        {
          ref: svgRef,
          className: `kbx-graph-svg${panning ? " kbx-graph-panning" : ""}`,
          onPointerDown: (e) => {
            if (e.button !== 0) return;
            panMovedRef.current = false;
            panRef.current = {
              pointerId: e.pointerId,
              startX: e.clientX,
              startY: e.clientY,
              origX: view.x,
              origY: view.y
            };
            setPanning(true);
          },
          onClick: (e) => {
            if (e.target === e.currentTarget) setSelectedId(null);
          },
          role: "region",
          "aria-label": t("graphTitle"),
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("rect", { x: 0, y: 0, width: "100%", height: "100%", fill: "transparent", onClick: () => {
              if (!panMovedRef.current) setSelectedId(null);
            } }),
            /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("g", { transform: `translate(${view.x} ${view.y}) scale(${view.k})`, children: [
              model.edges.map((edge) => {
                const s = positions[edge.source];
                const tt = positions[edge.target];
                if (!s || !tt) return null;
                const isHover = hoveredId !== null && (edge.source === hoveredId || edge.target === hoveredId);
                const opacity = hoveredId !== null ? isHover ? 1 : 0.2 : mode === "concepts" ? 0.42 : 0.42;
                const strokeWidth = mode === "concepts" ? Math.min(4.5, 1.2 + edge.weight * 0.45) * (isHover ? 1.3 : 1) : isHover ? 2.4 : 1.4;
                const stroke = isHover ? "var(--dsw-alias-brand-primary)" : "var(--dsw-alias-label-primary)";
                if (edge.source === edge.target) return null;
                return /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(
                  "line",
                  {
                    x1: s.x,
                    y1: s.y,
                    x2: tt.x,
                    y2: tt.y,
                    stroke,
                    strokeWidth,
                    strokeOpacity: opacity,
                    children: /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("title", { children: edge.label ? `${edge.edgeType} \xB7 ${edge.label}` : edge.edgeType })
                  },
                  edge.id
                );
              }),
              model.nodes.map((node2) => {
                const p = positions[node2.id];
                if (!p) return null;
                const isHovered = hoveredId === node2.id;
                const isSelected = selectedId === node2.id;
                const connectedToHover = hoveredId !== null && (adjacency.get(hoveredId)?.has(node2.id) || false);
                const dimmed = hoveredId !== null && !isHovered && !connectedToHover;
                const r = mode === "concepts" ? 11 + Math.min(8, Math.sqrt(Math.max(1, node2.pageCount || 1)) * 1.3) : 11 + Math.min(7, (degrees.get(node2.id) || 0) * 0.5);
                const stroke = node2.ghost ? "var(--dsw-alias-border-l2)" : typeColor(node2.type, model.types);
                const label = node2.label.length > 22 ? node2.label.slice(0, 21) + "\u2026" : node2.label;
                const tip = [
                  node2.label,
                  node2.type,
                  node2.description,
                  node2.path || node2.targetPath || node2.conceptKey || ""
                ].filter(Boolean).join("\n");
                return /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)(
                  "g",
                  {
                    className: "kbx-graph-node",
                    transform: `translate(${p.x} ${p.y})`,
                    opacity: dimmed ? 0.25 : node2.ghost ? 0.78 : 1,
                    onPointerEnter: () => setHoveredId(node2.id),
                    onPointerLeave: () => setHoveredId((prev) => prev === node2.id ? null : prev),
                    onPointerDown: (e) => {
                      if (e.button !== 0) return;
                      e.stopPropagation();
                      nodeDragRef.current = {
                        pointerId: e.pointerId,
                        nodeId: node2.id,
                        startX: e.clientX,
                        startY: e.clientY,
                        origX: p.x,
                        origY: p.y,
                        moved: false,
                        node: node2
                      };
                    },
                    onClick: (e) => e.stopPropagation(),
                    onKeyDown: (e) => {
                      if (e.key === "Enter" || e.key === " ") {
                        e.preventDefault();
                        e.stopPropagation();
                        handleNodeActivate(node2);
                      }
                    },
                    tabIndex: 0,
                    role: "button",
                    "aria-label": node2.label,
                    children: [
                      /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("title", { children: tip }),
                      /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(
                        "circle",
                        {
                          r,
                          fill: node2.ghost ? "var(--dsw-alias-bg-layer-1)" : "var(--dsw-alias-bg-layer-2)",
                          stroke: isHovered || isSelected ? "var(--dsw-alias-brand-primary)" : stroke,
                          strokeWidth: isHovered || isSelected ? 3.4 : 2.5,
                          strokeDasharray: node2.ghost ? "4 3" : void 0
                        }
                      ),
                      isSelected ? /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("circle", { r: r + 4, fill: "none", stroke: "var(--dsw-alias-brand-primary)", strokeWidth: 1.2, strokeOpacity: 0.5 }) : null,
                      /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("g", { transform: `translate(0 ${r + 2}) scale(${labelScale})`, children: [
                        /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(
                          "text",
                          {
                            y: 11,
                            textAnchor: "middle",
                            fill: "var(--dsw-alias-label-primary)",
                            stroke: "var(--dsw-alias-bg-base)",
                            strokeWidth: 3,
                            strokeLinejoin: "round",
                            style: { paintOrder: "stroke" },
                            fontSize: 12,
                            fontWeight: isHovered || isSelected ? 600 : 400,
                            children: label
                          }
                        ),
                        mode === "links" && model.types.length > 1 && !node2.ghost ? /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(
                          "text",
                          {
                            y: 23,
                            textAnchor: "middle",
                            fill: "var(--dsw-alias-label-secondary)",
                            stroke: "var(--dsw-alias-bg-base)",
                            strokeWidth: 3,
                            strokeLinejoin: "round",
                            style: { paintOrder: "stroke" },
                            fontSize: 10,
                            children: node2.type
                          }
                        ) : null
                      ] })
                    ]
                  },
                  node2.id
                );
              })
            ] })
          ]
        }
      ),
      selectedNode && mode === "concepts" ? /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-graph-detail", role: "region", "aria-label": selectedNode.label, children: [
        /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-row", style: { justifyContent: "space-between" }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("strong", { style: { fontSize: 13 }, children: selectedNode.label }),
          /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(IconButton, { icon: "close", label: t("close"), size: 13, onClick: () => setSelectedId(null) })
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-row kbx-small kbx-muted", style: { flexWrap: "wrap" }, children: [
          selectedNode.score !== void 0 ? /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { children: t("scoreLabel", { score: selectedNode.score.toFixed(2) }) }) : null,
          selectedNode.pageCount !== void 0 ? /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("span", { children: [
            "\xB7 ",
            t("pagesShort", { count: selectedNode.pageCount })
          ] }) : null
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("div", { style: { display: "flex", flexDirection: "column", gap: 2, maxHeight: 120, overflow: "auto" }, children: (selectedNode.pagePaths || []).slice(0, 8).map((pp) => /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(
          "button",
          {
            type: "button",
            className: "kbx-path-chip kbx-mono",
            title: t("openPageFromConcept", { path: pp }),
            onClick: () => props.onOpenPath(pp),
            children: /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { className: "kbx-ellipsis", children: pp })
          },
          pp
        )) }),
        /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-row kbx-wrap", children: [
          /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Button, { size: "sm", "aria-label": t("searchConcept"), onClick: () => props.onSearchConcept(selectedNode.conceptKey || selectedNode.label), children: t("searchThisConcept") }),
          selectedNode.pagePaths && selectedNode.pagePaths[0] ? /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Button, { size: "sm", variant: "primary", onClick: () => props.onOpenPath(selectedNode.pagePaths[0]), children: t("openFirstPage") }) : null
        ] })
      ] }) : null,
      selectedNode && selectedNode.ghost && mode !== "concepts" ? /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-graph-detail", role: "region", "aria-label": selectedNode.label, children: [
        /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-row", style: { justifyContent: "space-between" }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("strong", { style: { fontSize: 13 }, className: "kbx-ellipsis", children: selectedNode.label }),
          /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(IconButton, { icon: "close", label: t("close"), size: 13, onClick: () => setSelectedId(null) })
        ] }),
        /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("div", { className: "kbx-row kbx-small kbx-muted", children: /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Badge, { variant: "neutral", children: t("graphLegendExternal") }) }),
        selectedNode.description || selectedNode.targetPath ? /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("div", { className: "kbx-small kbx-mono", style: { wordBreak: "break-all" }, children: selectedNode.description || selectedNode.targetPath }) : null,
        /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-row kbx-wrap", children: [
          safeHttpUrl(selectedNode.externalUrl) ? /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(
            "a",
            {
              className: "kbx-btn kbx-btn-sm",
              style: { textDecoration: "none" },
              href: safeHttpUrl(selectedNode.externalUrl) || void 0,
              target: "_blank",
              rel: "noopener noreferrer",
              children: t("openExternalLink")
            }
          ) : null,
          selectedNode.targetPath ? /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Button, { size: "sm", variant: "primary", onClick: () => props.onOpenPath(selectedNode.targetPath), children: t("openPageAction") }) : null
        ] })
      ] }) : null
    ] }) }),
    /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-nodes-drawer", children: [
      /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)("div", { className: "kbx-row", style: { padding: "4px 10px", justifyContent: "space-between" }, children: [
        /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)(
          "button",
          {
            type: "button",
            className: "kbx-row",
            "aria-expanded": showNodeList,
            onClick: () => setShowNodeList((v) => !v),
            style: { background: "transparent", border: 0, color: "var(--dsw-alias-label-primary)", fontSize: 12, fontWeight: 600, cursor: "pointer", minHeight: 26, padding: 0 },
            children: [
              /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { style: { display: "inline-flex", transform: showNodeList ? "rotate(90deg)" : void 0, transition: "transform 120ms" }, children: /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(IconChevron, {}) }),
              /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { children: t("nodesList", { count: model.nodes.length }) })
            ]
          }
        ),
        /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { className: "kbx-small kbx-muted kbx-ellipsis", style: { maxWidth: "65%" }, title: footerHint, children: footerHint })
      ] }),
      showNodeList ? /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("div", { className: "kbx-nodes-list", children: model.nodes.map((node2) => /* @__PURE__ */ (0, import_jsx_runtime8.jsxs)(
        "button",
        {
          type: "button",
          className: "kbx-node-list-row",
          onClick: () => handleNodeActivate(node2),
          title: node2.path || node2.targetPath || node2.label,
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { className: "kbx-legend-swatch", style: { background: node2.ghost ? "var(--dsw-alias-border-l2)" : typeColor(node2.type, model.types) } }),
            /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("span", { className: "kbx-ellipsis", style: { flex: 1 }, children: node2.label }),
            /* @__PURE__ */ (0, import_jsx_runtime8.jsx)(Badge, { variant: node2.ghost ? "neutral" : "brand", children: node2.ghost ? t("graphLegendExternal") : node2.type })
          ]
        },
        node2.id
      )) }) : null
    ] })
  ] });
}
function IconChevron() {
  return /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("svg", { width: 12, height: 12, viewBox: "0 0 24 24", fill: "none", stroke: "currentColor", strokeWidth: 2, strokeLinecap: "round", strokeLinejoin: "round", "aria-hidden": "true", children: /* @__PURE__ */ (0, import_jsx_runtime8.jsx)("path", { d: "m9 6 6 6-6 6" }) });
}

// src/client/modals.tsx
var import_react8 = require("react");
var import_jsx_runtime9 = require("react/jsx-runtime");
function JumpModal({ open, onClose, t, onJump, onSearchInstead }) {
  const [value, setValue] = (0, import_react8.useState)("");
  const [loading, setLoading] = (0, import_react8.useState)(false);
  const [error, setError] = (0, import_react8.useState)(null);
  (0, import_react8.useEffect)(() => {
    if (open) {
      setValue("");
      setLoading(false);
      setError(null);
    }
  }, [open]);
  const trimmed = value.trim();
  const kindHandle = trimmed ? looksLikeKindHandle(trimmed) : false;
  const submit = async () => {
    if (!trimmed || loading) return;
    setLoading(true);
    setError(null);
    try {
      const body = trimmed.startsWith("kb://") ? { source: "kb", ref: trimmed } : { source: "agentkb", ref: trimmed };
      const res = await onJump(body);
      if (res.ok) {
        onClose();
      } else if (res.error) {
        setError(res.error);
      }
    } catch (err) {
      if (err?.name !== "AbortError") {
        setError(err instanceof Error ? err.message : String(err));
      }
    } finally {
      setLoading(false);
    }
  };
  return /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)(
    Modal,
    {
      open,
      title: t("jumpModalTitle"),
      onClose,
      closeLabel: t("close"),
      footer: /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)(import_jsx_runtime9.Fragment, { children: [
        trimmed ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(Button, { variant: "ghost", size: "md", onClick: () => {
          onClose();
          onSearchInstead(trimmed);
        }, children: t("searchForInput", { query: trimmed.length > 40 ? trimmed.slice(0, 40) + "\u2026" : trimmed }) }) : null,
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-spacer" }),
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(Button, { variant: "ghost", size: "md", onClick: onClose, children: t("cancel") }),
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(Button, { variant: "primary", size: "md", onClick: () => void submit(), loading, loadingLabel: t("loading"), disabled: !trimmed, children: t("go") })
      ] }),
      children: [
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-small kbx-muted", children: t("jumpHint") }),
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(
          "input",
          {
            type: "text",
            className: "kbx-input kbx-mono",
            "data-autofocus": true,
            value,
            placeholder: t("jumpPlaceholder"),
            "aria-label": t("jumpModalTitle"),
            onChange: (e) => {
              setValue(e.target.value);
              if (error) setError(null);
            },
            onKeyDown: (e) => {
              if (e.key === "Enter") {
                e.preventDefault();
                void submit();
              }
            }
          }
        ),
        kindHandle ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-banner kbx-banner-warn", style: { margin: 0 }, children: /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-banner-body", children: t("kindHandleHint") }) }) : null,
        error ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(ErrorBanner, { message: error }) : null
      ]
    }
  );
}
function StatusModal({ open, onClose, t, overview, statusData, loading, error, onRefresh }) {
  const jobs = statusData?.jobs;
  const counts = jobs?.counts ? Object.entries(jobs.counts) : [];
  const items = jobs?.items || [];
  return /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)(
    Modal,
    {
      open,
      title: t("statusModalTitle"),
      onClose,
      closeLabel: t("close"),
      wide: true,
      footer: /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)(import_jsx_runtime9.Fragment, { children: [
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(Button, { variant: "default", size: "md", onClick: onRefresh, loading, loadingLabel: t("loading"), leftIcon: "refresh", children: t("refreshStatus") }),
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-spacer" }),
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(Button, { variant: "default", size: "md", onClick: onClose, children: t("close") })
      ] }),
      children: [
        overview ? /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { className: "kbx-card", style: { padding: 12, gap: 8 }, children: [
          /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { className: "kbx-row kbx-wrap", style: { justifyContent: "space-between" }, children: [
            /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { className: "kbx-row", children: [
              /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("span", { className: `kbx-dot ${overview.service.reachable ? "kbx-dot-success" : "kbx-dot-error"}` }),
              /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("strong", { style: { fontSize: 13 }, children: overview.service.reachable ? t("connected") : t("offline") })
            ] }),
            /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("span", { className: "kbx-small kbx-muted", children: [
              t("serviceUrlLabel"),
              ": ",
              /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("code", { className: "kbx-mono", children: overview.service.serviceUrl })
            ] })
          ] }),
          overview.service.databaseState != null ? /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { className: "kbx-small kbx-muted", children: [
            t("databaseStateLabel"),
            ": ",
            /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("code", { className: "kbx-mono", children: String(overview.service.databaseState) })
          ] }) : null,
          overview.service.error ? /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { className: "kbx-small", style: { color: "var(--dsw-alias-state-error-primary)" }, children: [
            t("serviceErrorLabel"),
            ": ",
            overview.service.error
          ] }) : null,
          /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { className: "kbx-row kbx-wrap", style: { gap: 8 }, children: [
            /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("span", { className: "kbx-small kbx-muted", children: [
              t("tokensLabel"),
              ":"
            ] }),
            /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)(Badge, { variant: overview.tokens?.library ? "success" : "warn", children: [
              t("tokenLibrary"),
              ": ",
              overview.tokens?.library ? t("tokenPresent") : t("tokenMissing")
            ] }),
            /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)(Badge, { variant: overview.tokens?.memory ? "success" : "warn", children: [
              t("tokenMemory"),
              ": ",
              overview.tokens?.memory ? t("tokenPresent") : t("tokenMissing")
            ] })
          ] })
        ] }) : null,
        error ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(ErrorBanner, { message: error, onRetry: onRefresh, retryLabel: t("retry") }) : null,
        statusData?.error?.message ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(ErrorBanner, { message: statusData.error.message, onRetry: onRefresh, retryLabel: t("retry") }) : null,
        /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { children: [
          /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { className: "kbx-row kbx-wrap", style: { justifyContent: "space-between", marginBottom: 6 }, children: [
            /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("strong", { style: { fontSize: 13 }, children: t("jobsTitle") }),
            /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-row kbx-wrap", children: counts.map(([k, v]) => /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)(Badge, { variant: k === "failed" ? "error" : k === "done" || k === "succeeded" ? "success" : "neutral", children: [
              k,
              ": ",
              v
            ] }, k)) })
          ] }),
          items.length === 0 ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-small kbx-muted", children: t("noJobs") }) : items.slice(0, 30).map((job) => /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { className: "kbx-link-card", children: [
            /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { className: "kbx-row kbx-wrap", children: [
              /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(Badge, { variant: "neutral", children: job.kind }),
              /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(Badge, { variant: job.status === "failed" ? "error" : job.status === "done" || job.status === "succeeded" ? "success" : job.status === "running" ? "brand" : "neutral", children: job.status }),
              job.baseId ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("code", { className: "kbx-mono kbx-small kbx-muted", children: job.baseId }) : null,
              typeof job.createdAt === "number" && Number.isFinite(job.createdAt) && job.createdAt > 0 ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("span", { className: "kbx-small kbx-muted", children: formatDateTime(new Date(job.createdAt < 1e12 ? job.createdAt * 1e3 : job.createdAt).toISOString()) }) : null,
              job.attempts > 1 ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("span", { className: "kbx-small kbx-muted", children: t("attemptsLabel", { attempts: job.attempts, max: job.maxAttempts }) }) : null
            ] }),
            job.errorSummary ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-small kbx-clamp-2", style: { color: "var(--dsw-alias-state-error-primary)" }, children: job.errorSummary }) : null,
            job.resultSummary ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-small kbx-muted kbx-clamp-2", children: job.resultSummary }) : null
          ] }, job.id))
        ] }),
        overview && overview.projects && overview.projects.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { children: [
          /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("strong", { style: { fontSize: 13 }, children: [
            t("projectsTitle"),
            " (",
            overview.projects.length,
            ")"
          ] }),
          /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-row kbx-wrap", style: { marginTop: 6 }, children: overview.projects.slice(0, 20).map((p) => /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(Badge, { variant: "neutral", title: p.root, children: p.slug }, p.slug)) })
        ] }) : null,
        statusData ? /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("details", { className: "kbx-details", children: [
          /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("summary", { children: t("rawStatusDetails") }),
          /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("pre", { className: "kbx-code-block", children: JSON.stringify(statusData.status ?? {}, null, 2).slice(0, 2e4) })
        ] }) : null,
        loading && !statusData ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(Spinner, { label: t("loading"), size: 18 }) : null
      ]
    }
  );
}
function AskModal({ open, onClose, t, mode, context, onSubmitPrompt, onToast }) {
  const [question, setQuestion] = (0, import_react8.useState)("");
  const [submitting, setSubmitting] = (0, import_react8.useState)(false);
  (0, import_react8.useEffect)(() => {
    if (open) setQuestion("");
  }, [open, mode, context?.citeRef]);
  const fullPrompt = (0, import_react8.useMemo)(() => {
    return buildAskPrompt(t, mode, context, question);
  }, [mode, context, question, t]);
  const title = mode === "selection" ? t("askSelectionTitle") : mode === "edit" ? t("askEditTitle") : mode === "item" ? t("askItemTitle") : t("askModalTitle");
  const handleSubmit = async () => {
    if (submitting || !fullPrompt) return;
    setSubmitting(true);
    try {
      const ok3 = await onSubmitPrompt(fullPrompt);
      if (ok3) onClose();
    } finally {
      setSubmitting(false);
    }
  };
  return /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)(
    Modal,
    {
      open,
      title,
      onClose,
      closeLabel: t("close"),
      wide: true,
      footer: /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)(import_jsx_runtime9.Fragment, { children: [
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-spacer" }),
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(Button, { variant: "ghost", size: "md", onClick: onClose, children: t("cancel") }),
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(CopyButton, { text: fullPrompt, label: t("copyPrompt"), copiedLabel: t("copied"), size: "md", variant: "default", onCopied: (ok3) => {
          if (ok3) onToast?.(t("promptCopiedToast"));
        } }),
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(Button, { variant: "primary", size: "md", onClick: () => void handleSubmit(), loading: submitting, loadingLabel: t("loading"), disabled: !fullPrompt, children: t("openSessionDraft") })
      ] }),
      children: [
        context ? /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { children: [
          /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-small kbx-muted", style: { marginBottom: 4 }, children: context.isHostKb ? t("askContextLabelKb") : t("askContextLabel") }),
          /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { className: "kbx-card", style: { padding: 10, gap: 4 }, children: [
            /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { className: "kbx-row kbx-wrap", children: [
              /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { style: { fontSize: 13, fontWeight: 600, flex: 1, minWidth: 0 }, children: context.title }),
              /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(CopyButton, { text: context.citeRef, label: t("copyCitation"), copiedLabel: t("copied"), size: "sm", variant: "ghost", iconOnly: true })
            ] }),
            /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-row", style: { flexWrap: "nowrap", alignItems: "flex-start" }, children: /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("code", { className: "kbx-mono kbx-small kbx-muted", style: { overflowWrap: "anywhere" }, children: context.citeRef }) }),
            context.isHostKb && context.sha256 ? /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { className: "kbx-mono kbx-tiny kbx-muted", style: { overflowWrap: "anywhere" }, children: [
              "sha256:",
              context.sha256
            ] }) : null
          ] })
        ] }) : null,
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-small kbx-muted", children: context?.isHostKb ? t("askAgentHintKb") : t("askAgentHint") }),
        mode === "edit" ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-banner kbx-banner-info", style: { margin: 0 }, children: /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-banner-body", children: t("proposeEditHint") }) }) : null,
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("label", { className: "kbx-field-label", htmlFor: "kbx-ask-question", children: t("askQuestionLabel") }),
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(
          "textarea",
          {
            id: "kbx-ask-question",
            className: "kbx-textarea",
            "data-autofocus": true,
            rows: 3,
            value: question,
            onChange: (e) => setQuestion(e.target.value),
            placeholder: mode === "edit" ? t("askEditPlaceholder") : t("askQuestionPlaceholder")
          }
        ),
        /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)("div", { children: [
          /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-small kbx-muted", style: { marginBottom: 4 }, children: t("askDraftPreviewLabel") }),
          /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("pre", { className: "kbx-code-block", style: { maxHeight: 190 }, children: fullPrompt })
        ] })
      ]
    }
  );
}
function SyncResultModal({ open, onClose, t, baseName, result }) {
  const text4 = (0, import_react8.useMemo)(() => {
    if (!result) return "";
    try {
      return JSON.stringify(result, null, 2).slice(0, 3e4);
    } catch {
      return String(result);
    }
  }, [result]);
  return /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)(
    Modal,
    {
      open,
      onClose,
      closeLabel: t("close"),
      title: t("syncDoneTitle", { base: baseName }),
      footer: /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(Button, { variant: "primary", size: "md", onClick: onClose, children: t("close") }),
      children: [
        result && typeof result === "object" ? /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("div", { className: "kbx-row kbx-wrap", style: { marginBottom: 8 }, children: Object.entries(result).filter(([, v]) => typeof v === "number" || typeof v === "boolean" || typeof v === "string" && v.length < 80).slice(0, 8).map(([k, v]) => /* @__PURE__ */ (0, import_jsx_runtime9.jsxs)(Badge, { variant: "neutral", children: [
          k,
          ": ",
          String(v)
        ] }, k)) }) : null,
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)(CopyButton, { text: text4, label: t("copyResult"), copiedLabel: t("copied"), size: "sm", variant: "default" }),
        /* @__PURE__ */ (0, import_jsx_runtime9.jsx)("pre", { className: "kbx-code-block", style: { maxHeight: "50vh", marginTop: 8 }, children: text4 })
      ]
    }
  );
}

// src/client/KnowledgePanel.tsx
var import_jsx_runtime10 = require("react/jsx-runtime");
var STORAGE_KEY = "dsh.knowledge-explorer.ui.v1";
function readSavedUi() {
  try {
    if (typeof localStorage === "undefined") return null;
    const raw = localStorage.getItem(STORAGE_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === "object" ? parsed : null;
  } catch {
    return null;
  }
}
function isDirPageEntry(e) {
  const t = String(e.type || "").toLowerCase();
  return t === "dir" || t === "directory" || t === "folder";
}
function labelFromArgs(args) {
  if (args.ref) return String(args.ref);
  if (args.path) return String(args.path);
  if (args.id) return String(args.id);
  return "";
}
function refKeyFromArgs(args) {
  if (args.ref) return `ref:${String(args.ref)}`;
  if (args.kbName && args.path) return `page:${String(args.kbName)}:${String(args.path)}${args.anchor ? "#" + String(args.anchor) : ""}`;
  if (args.id) return `kb:${String(args.id)}`;
  return JSON.stringify(args);
}
function isEditableElement(el) {
  if (!el || !(el instanceof HTMLElement)) return false;
  const tag = el.tagName;
  if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") return true;
  return Boolean(el.isContentEditable);
}
var sessionCache = {};
function KnowledgePanel(props) {
  const fallbackT = (0, import_react9.useMemo)(() => createFallbackT(), []);
  const t = props.t || fallbackT;
  const savedRef = (0, import_react9.useRef)(void 0);
  if (savedRef.current === void 0) savedRef.current = readSavedUi();
  const saved = savedRef.current;
  const rootRef = (0, import_react9.useRef)(null);
  const searchInputRef = (0, import_react9.useRef)(null);
  const readerScrollRef = (0, import_react9.useRef)(null);
  const markdownContainerRef = (0, import_react9.useRef)(null);
  const [overview, setOverview] = (0, import_react9.useState)(null);
  const [overviewLoading, setOverviewLoading] = (0, import_react9.useState)(false);
  const [overviewError, setOverviewError] = (0, import_react9.useState)(null);
  const [kbCatalog, setKbCatalog] = (0, import_react9.useState)(null);
  const [kbCatalogLoading, setKbCatalogLoading] = (0, import_react9.useState)(false);
  const [kbCatalogError, setKbCatalogError] = (0, import_react9.useState)(null);
  const [sourceTab, setSourceTab] = (0, import_react9.useState)(
    saved?.sourceTab && (saved.sourceTab === "libraries" || saved.sourceTab === "memory" || saved.sourceTab === "kb") ? saved.sourceTab : "libraries"
  );
  const [selectedBase, setSelectedBase] = (0, import_react9.useState)(saved?.selectedBase || null);
  const [libSubView, setLibSubView] = (0, import_react9.useState)("files");
  const [leftCollapsed, setLeftCollapsed] = (0, import_react9.useState)(false);
  const [treeRefreshToken, setTreeRefreshToken] = (0, import_react9.useState)(0);
  const [view, setView] = (0, import_react9.useState)("home");
  const [doc, setDoc] = (0, import_react9.useState)(null);
  const [readerLoading, setReaderLoading] = (0, import_react9.useState)(false);
  const [readerError, setReaderError] = (0, import_react9.useState)(null);
  const [lastOpenTargetLabel, setLastOpenTargetLabel] = (0, import_react9.useState)("");
  const [showRaw, setShowRaw] = (0, import_react9.useState)(false);
  const [showFullPage, setShowFullPage] = (0, import_react9.useState)(true);
  const [highlightQuery, setHighlightQuery] = (0, import_react9.useState)("");
  const [showInspector, setShowInspector] = (0, import_react9.useState)(() => {
    if (typeof saved?.showInspector === "boolean") return saved.showInspector;
    return typeof window !== "undefined" ? window.innerWidth >= 1100 : true;
  });
  const [hist, setHist] = (0, import_react9.useState)(() => sessionCache.hist || { items: [], index: -1 });
  const [returnView, setReturnView] = (0, import_react9.useState)(null);
  const failedOpenRef = (0, import_react9.useRef)(null);
  const pendingReturnViewRef = (0, import_react9.useRef)(null);
  const initialCachedHistCountRef = (0, import_react9.useRef)(sessionCache.hist?.items.length || 0);
  const [savedLastOpen, setSavedLastOpen] = (0, import_react9.useState)(saved?.lastOpen || null);
  const [restoreWarning, setRestoreWarning] = (0, import_react9.useState)(false);
  const [selectionBar, setSelectionBar] = (0, import_react9.useState)(null);
  const readAbortRef = (0, import_react9.useRef)(null);
  const lastOpenArgsRef = (0, import_react9.useRef)(saved?.lastOpen?.openArgs || null);
  const [searchInput, setSearchInput] = (0, import_react9.useState)(() => sessionCache.searchInput || "");
  const [scopeOption, setScopeOption] = (0, import_react9.useState)(() => sessionCache.scopeOption || "all-sources");
  const scopeTouchedRef = (0, import_react9.useRef)(false);
  const [kbSearchMode, setKbSearchMode] = (0, import_react9.useState)("bm25");
  const [memoryBaseName, setMemoryBaseName] = (0, import_react9.useState)(null);
  const [submittedQuery, setSubmittedQuery] = (0, import_react9.useState)(() => sessionCache.submittedQuery || "");
  const [submittedScopeLabel, setSubmittedScopeLabel] = (0, import_react9.useState)(() => sessionCache.submittedScopeLabel || "");
  const [searchResults, setSearchResults] = (0, import_react9.useState)(() => sessionCache.searchResults || null);
  const [searchLoading, setSearchLoading] = (0, import_react9.useState)(false);
  const [searchError, setSearchError] = (0, import_react9.useState)(null);
  const [lastSearchReq, setLastSearchReq] = (0, import_react9.useState)(null);
  const searchAbortRef = (0, import_react9.useRef)(null);
  const [memProject, setMemProject] = (0, import_react9.useState)("");
  const [memEngine, setMemEngine] = (0, import_react9.useState)("");
  const [wakeData, setWakeData] = (0, import_react9.useState)(null);
  const [wakeLoading, setWakeLoading] = (0, import_react9.useState)(false);
  const [wakeError, setWakeError] = (0, import_react9.useState)(null);
  const wakeAbortRef = (0, import_react9.useRef)(null);
  const [orientCache, setOrientCache] = (0, import_react9.useState)({});
  const orientCacheRef = (0, import_react9.useRef)(orientCache);
  orientCacheRef.current = orientCache;
  const orientInflightRef = (0, import_react9.useRef)({});
  const [graphBase, setGraphBase] = (0, import_react9.useState)(saved?.selectedBase || null);
  const [graphVisited, setGraphVisited] = (0, import_react9.useState)(view === "graph");
  const [kbTagFilter, setKbTagFilter] = (0, import_react9.useState)(null);
  const [kbClusterFilter, setKbClusterFilter] = (0, import_react9.useState)(null);
  const [jumpOpen, setJumpOpen] = (0, import_react9.useState)(false);
  const [statusState, setStatusState] = (0, import_react9.useState)({
    open: false,
    data: null,
    loading: false,
    error: null
  });
  const [askState, setAskState] = (0, import_react9.useState)({
    open: false,
    mode: "ask",
    context: null
  });
  const [syncModal, setSyncModal] = (0, import_react9.useState)({
    open: false,
    baseName: "",
    result: null
  });
  const [syncError, setSyncError] = (0, import_react9.useState)(null);
  const [toasts, setToasts] = (0, import_react9.useState)([]);
  const toastSeqRef = (0, import_react9.useRef)(0);
  const toastTimersRef = (0, import_react9.useRef)(/* @__PURE__ */ new Set());
  const flashTimerRef = (0, import_react9.useRef)(null);
  const pushToast = (0, import_react9.useCallback)((text4) => {
    const id = ++toastSeqRef.current;
    setToasts((prev) => [...prev.slice(-3), { id, text: text4 }]);
    const timer = setTimeout(() => {
      setToasts((prev) => prev.filter((x) => x.id !== id));
      toastTimersRef.current.delete(timer);
    }, 4200);
    toastTimersRef.current.add(timer);
  }, []);
  const dismissToast = (0, import_react9.useCallback)((id) => {
    setToasts((prev) => prev.filter((x) => x.id !== id));
  }, []);
  (0, import_react9.useEffect)(() => {
    return () => {
      readAbortRef.current?.abort();
      searchAbortRef.current?.abort();
      wakeAbortRef.current?.abort();
      for (const timer of toastTimersRef.current) clearTimeout(timer);
      toastTimersRef.current.clear();
      if (flashTimerRef.current) clearTimeout(flashTimerRef.current);
    };
  }, []);
  (0, import_react9.useEffect)(() => {
    const timer = setTimeout(() => {
      try {
        if (typeof localStorage === "undefined") return;
        const payload = {
          sourceTab,
          selectedBase,
          lastOpen: savedLastOpen,
          showInspector
        };
        localStorage.setItem(STORAGE_KEY, JSON.stringify(payload));
      } catch {
      }
    }, 300);
    return () => clearTimeout(timer);
  }, [sourceTab, selectedBase, savedLastOpen, showInspector]);
  (0, import_react9.useEffect)(() => {
    sessionCache = { hist, searchResults, submittedQuery, submittedScopeLabel, searchInput, scopeOption };
  }, [hist, searchResults, submittedQuery, submittedScopeLabel, searchInput, scopeOption]);
  const loadOverview = (0, import_react9.useCallback)(async (signal) => {
    setOverviewLoading(true);
    setOverviewError(null);
    try {
      const value = await api.overview(signal);
      if (signal?.aborted) return null;
      setOverview(value);
      setOverviewLoading(false);
      return value;
    } catch (err) {
      if (isAbortError(err) || signal?.aborted) return null;
      setOverviewError(err instanceof Error ? err.message : String(err));
      setOverviewLoading(false);
      return null;
    }
  }, []);
  const loadKbCatalog = (0, import_react9.useCallback)(async (signal) => {
    setKbCatalogLoading(true);
    setKbCatalogError(null);
    try {
      const value = await api.kbCatalog(signal);
      if (signal?.aborted) return;
      setKbCatalog(value);
      setKbCatalogLoading(false);
    } catch (err) {
      if (isAbortError(err) || signal?.aborted) return;
      setKbCatalogError(err instanceof Error ? err.message : String(err));
      setKbCatalogLoading(false);
    }
  }, []);
  const loadWake = (0, import_react9.useCallback)(async (project) => {
    wakeAbortRef.current?.abort();
    const ctrl = new AbortController();
    wakeAbortRef.current = ctrl;
    setWakeLoading(true);
    setWakeError(null);
    try {
      const value = await api.wake({
        ...project ? { project } : {},
        maxLines: 24,
        maxBytes: 12e3,
        verbatimLines: 6
      }, ctrl.signal);
      if (ctrl.signal.aborted) return;
      setWakeData(value);
      setWakeLoading(false);
    } catch (err) {
      if (isAbortError(err) || ctrl.signal.aborted) return;
      setWakeError(err instanceof Error ? err.message : String(err));
      setWakeLoading(false);
    }
  }, []);
  const ensureOrient = (0, import_react9.useCallback)((kbName, force = false) => {
    if (!kbName) return Promise.resolve(null);
    if (!force && orientInflightRef.current[kbName]) return orientInflightRef.current[kbName];
    if (!force && orientCacheRef.current[kbName]?.data) return Promise.resolve(orientCacheRef.current[kbName].data);
    setOrientCache((prev) => ({
      ...prev,
      [kbName]: { data: prev[kbName]?.data, loading: true, error: void 0 }
    }));
    const p = api.orient(kbName).then((data) => {
      setOrientCache((prev) => ({ ...prev, [kbName]: { data, loading: false } }));
      return data;
    }).catch((err) => {
      if (!isAbortError(err)) {
        setOrientCache((prev) => ({
          ...prev,
          [kbName]: { data: prev[kbName]?.data, loading: false, error: err instanceof Error ? err.message : String(err) }
        }));
      }
      return null;
    }).finally(() => {
      delete orientInflightRef.current[kbName];
    });
    orientInflightRef.current[kbName] = p;
    return p;
  }, []);
  const didMountRef = (0, import_react9.useRef)(false);
  (0, import_react9.useEffect)(() => {
    if (didMountRef.current) return;
    didMountRef.current = true;
    const ctrl = new AbortController();
    const initialLoad = async () => {
      const ov = await loadOverview(ctrl.signal);
      if (ctrl.signal.aborted) return;
      if (ov) {
        const libs = ov.bases.filter((b) => b.cls !== "memory");
        setSelectedBase((prev) => {
          if (prev && libs.some((b) => b.name === prev)) return prev;
          return libs[0]?.name || null;
        });
        setGraphBase((prev) => prev || libs[0]?.name || null);
      }
      const savedOpen = savedRef.current?.lastOpen?.openArgs;
      if (savedOpen && typeof savedOpen === "object") {
        const hadCachedHist = initialCachedHistCountRef.current > 0;
        const res = await openDocRef.current?.(savedOpen, { pushHistory: !hadCachedHist, label: savedRef.current?.lastOpen?.label });
        if (res && !res.ok && !res.aborted) {
          setRestoreWarning(true);
          setView("home");
        }
      }
    };
    void initialLoad();
    void loadKbCatalog(ctrl.signal);
    void loadWake("");
    return () => {
      ctrl.abort();
      didMountRef.current = false;
    };
  }, []);
  const firstProjectEffectRef = (0, import_react9.useRef)(true);
  (0, import_react9.useEffect)(() => {
    if (firstProjectEffectRef.current) {
      firstProjectEffectRef.current = false;
      return;
    }
    void loadWake(memProject);
  }, [memProject, loadWake]);
  (0, import_react9.useEffect)(() => {
    if (view === "graph") setGraphVisited(true);
  }, [view]);
  (0, import_react9.useEffect)(() => {
    if (selectedBase) setGraphBase(selectedBase);
  }, [selectedBase]);
  (0, import_react9.useEffect)(() => {
    if (view === "graph") {
      const kb = graphBase || selectedBase;
      if (kb) void ensureOrient(kb);
    }
  }, [view, graphBase, selectedBase, ensureOrient]);
  const scrollToAnchor = (0, import_react9.useCallback)((anchor) => {
    const targetAnchor = String(anchor || "").replace(/^#/, "");
    const container = readerScrollRef.current;
    if (!targetAnchor || !container) return;
    const attempt = (retryLeft) => {
      const nodes = Array.from(container.querySelectorAll("[data-anchor]"));
      const el = nodes.find((n) => n.getAttribute("data-anchor") === targetAnchor);
      if (el) {
        const top = el.getBoundingClientRect().top - container.getBoundingClientRect().top + container.scrollTop - 12;
        const reduceMotion = typeof window !== "undefined" && typeof window.matchMedia === "function" && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
        container.scrollTo({ top: Math.max(0, top), behavior: reduceMotion ? "auto" : "smooth" });
        el.classList.remove("kbx-flash-anchor");
        void el.offsetWidth;
        el.classList.add("kbx-flash-anchor");
        if (flashTimerRef.current) clearTimeout(flashTimerRef.current);
        flashTimerRef.current = setTimeout(() => {
          el.classList.remove("kbx-flash-anchor");
        }, 1700);
      } else if (retryLeft > 0) {
        setTimeout(() => attempt(retryLeft - 1), 55);
      }
    };
    attempt(2);
  }, []);
  const openDoc = (0, import_react9.useCallback)(async (openArgs, opts) => {
    readAbortRef.current?.abort();
    const ctrl = new AbortController();
    readAbortRef.current = ctrl;
    const commitNow = !opts?.commitOnSuccess;
    const fallbackLabel = opts?.label || labelFromArgs(openArgs);
    const rv = opts?.returnView !== void 0 ? opts.returnView : pendingReturnViewRef.current;
    pendingReturnViewRef.current = null;
    if (commitNow) {
      setView("reader");
      setReaderLoading(true);
      setReaderError(null);
      setSelectionBar(null);
      setReturnView(rv || null);
    }
    try {
      const value = await api.read(openArgs, ctrl.signal);
      if (ctrl.signal.aborted) return { ok: false, aborted: true };
      setDoc(value);
      setView("reader");
      const hasSection = "sectionContent" in value && Boolean(value.sectionContent);
      setShowFullPage(!hasSection);
      setHighlightQuery(opts?.highlightQuery || "");
      const label = opts?.label || ("title" in value ? value.title || "" : "") || fallbackLabel;
      setLastOpenTargetLabel(label);
      lastOpenArgsRef.current = openArgs;
      failedOpenRef.current = null;
      setReaderError(null);
      setReturnView(rv || null);
      setSelectionBar(null);
      setSavedLastOpen({ openArgs: { ...openArgs }, label });
      if (value.kind === "kb") {
        setSourceTab("kb");
      } else if (value.kind === "memory" || value.kind === "thread") {
        setSourceTab("memory");
      } else if (value.kind === "page" && value.cls !== "memory") {
        setSourceTab("libraries");
        if (value.base) setSelectedBase(value.base);
      }
      if (opts?.pushHistory !== false) {
        const entry = {
          refKey: refKeyFromArgs(openArgs),
          openArgs: { ...openArgs },
          label: label || ("title" in value ? value.title || "" : ""),
          highlightQuery: opts?.highlightQuery || void 0
        };
        setHist((prev) => {
          const items = prev.items.slice(0, prev.index + 1);
          if (items.length > 0 && items[items.length - 1].refKey === entry.refKey) {
            items[items.length - 1] = entry;
          } else {
            items.push(entry);
            if (items.length > 200) items.shift();
          }
          return { items, index: items.length - 1 };
        });
      }
      setReaderLoading(false);
      return { ok: true };
    } catch (err) {
      if (isAbortError(err) || ctrl.signal.aborted) return { ok: false, aborted: true };
      const msg = err instanceof Error ? err.message : String(err);
      failedOpenRef.current = { openArgs: { ...openArgs }, label: fallbackLabel };
      if (commitNow) {
        setReaderError(msg);
        setLastOpenTargetLabel((prev) => prev || fallbackLabel);
        setReaderLoading(false);
        setView("reader");
      }
      return { ok: false, error: msg };
    }
  }, []);
  const openDocRef = (0, import_react9.useRef)(openDoc);
  openDocRef.current = openDoc;
  const openAgentKbRef = (0, import_react9.useCallback)((ref, opts) => {
    const r = String(ref || "").trim();
    if (!r) return;
    if (r.startsWith("kb://")) {
      void openDoc({ source: "kb", ref: r }, { label: r.slice(5), highlightQuery: opts?.highlightQuery });
      return;
    }
    void openDoc({ source: "agentkb", ref: r }, { label: r, highlightQuery: opts?.highlightQuery });
  }, [openDoc]);
  const openAgentPage = (0, import_react9.useCallback)((kbName, path2, anchor) => {
    const cleanPath = String(path2 || "").replace(/\/+$/, "") || String(path2 || "");
    if (!cleanPath || !kbName) return;
    void openDoc({
      source: "agentkb",
      kbName,
      path: cleanPath,
      ...anchor ? { anchor } : {}
    }, { label: cleanPath });
  }, [openDoc]);
  const openKbDoc = (0, import_react9.useCallback)((idOrRef, anchor, fromId) => {
    const raw = String(idOrRef || "").trim();
    if (!raw) return;
    const cleanRef = raw.startsWith("kb://") ? raw.split("#")[0] : raw;
    if (cleanRef.startsWith("kb://")) {
      void openDoc({
        source: "kb",
        ref: cleanRef,
        ...anchor ? { anchor } : {}
      }, { label: cleanRef.slice(5) });
      return;
    }
    void openDoc({
      source: "kb",
      id: raw,
      ...anchor ? { anchor } : {},
      ...fromId ? { fromId } : {}
    }, { label: raw });
  }, [openDoc]);
  const canBack = hist.index > 0;
  const canForward = hist.index >= 0 && hist.index < hist.items.length - 1;
  const goBack = (0, import_react9.useCallback)(() => {
    if (hist.index <= 0) return;
    const nextIndex = hist.index - 1;
    const entry = hist.items[nextIndex];
    if (!entry) return;
    setHist((prev) => ({ ...prev, index: nextIndex }));
    void openDoc(entry.openArgs, { pushHistory: false, label: entry.label, highlightQuery: entry.highlightQuery });
  }, [hist, openDoc]);
  const goForward = (0, import_react9.useCallback)(() => {
    if (hist.index < 0 || hist.index >= hist.items.length - 1) return;
    const nextIndex = hist.index + 1;
    const entry = hist.items[nextIndex];
    if (!entry) return;
    setHist((prev) => ({ ...prev, index: nextIndex }));
    void openDoc(entry.openArgs, { pushHistory: false, label: entry.label, highlightQuery: entry.highlightQuery });
  }, [hist, openDoc]);
  const goHome = (0, import_react9.useCallback)(() => {
    setView("home");
    setSelectionBar(null);
  }, []);
  const selectPanelSafe = (0, import_react9.useCallback)((panelId) => {
    if (props.onSelectPanel) {
      try {
        props.onSelectPanel(panelId);
      } catch {
      }
    }
  }, [props.onSelectPanel]);
  const executeSearchBody = (0, import_react9.useCallback)(async (body, label, queryText) => {
    const q = queryText.trim();
    if (!q) return;
    searchAbortRef.current?.abort();
    const ctrl = new AbortController();
    searchAbortRef.current = ctrl;
    setSearchInput(queryText);
    setSubmittedQuery(q);
    setSubmittedScopeLabel(label);
    setLastSearchReq({ body, label, query: q });
    setSearchError(null);
    setSearchLoading(true);
    setView("search");
    setSelectionBar(null);
    try {
      const value = await api.search(body, ctrl.signal);
      if (ctrl.signal.aborted) return;
      setSearchResults(value);
      setSearchLoading(false);
    } catch (err) {
      if (isAbortError(err) || ctrl.signal.aborted) return;
      setSearchError(err instanceof Error ? err.message : String(err));
      setSearchLoading(false);
    }
  }, []);
  const effectiveScope = scopeOption === "current-base" && !selectedBase ? "libraries" : scopeOption;
  const scopeLabelFor = (0, import_react9.useCallback)((sc) => {
    switch (sc) {
      case "current-base":
        return t("scopeCurrentBase", { name: selectedBase || "" });
      case "memory-base":
        return t("scopeCurrentBase", { name: memoryBaseName || "" });
      case "libraries+memory":
        return t("scopeLibrariesMemory");
      case "memory":
        return t("scopeMemory");
      case "kb":
        return t("scopeKb");
      case "all-sources":
        return t("scopeAllSources");
      default:
        return t("scopeLibraries");
    }
  }, [t, selectedBase, memoryBaseName]);
  const executeSearch = (0, import_react9.useCallback)(() => {
    const q = searchInput.trim();
    if (!q) {
      searchInputRef.current?.focus();
      return;
    }
    const sc = effectiveScope;
    let body;
    switch (sc) {
      case "current-base":
        body = { source: "agentkb", query: q, scope: "base", kbName: selectedBase || void 0, limit: 20, perKbLimit: 8 };
        break;
      case "memory-base":
        body = { source: "agentkb", query: q, scope: "base", kbName: memoryBaseName || void 0, includeMemory: true, limit: 20, perKbLimit: 8 };
        break;
      case "libraries+memory":
        body = { source: "agentkb", query: q, scope: "all", includeMemory: true, limit: 20, perKbLimit: 8 };
        break;
      case "memory":
        body = {
          source: "agentkb",
          query: q,
          scope: "memory",
          includeMemory: true,
          limit: 20,
          perKbLimit: 8,
          ...memProject ? { project: memProject } : {},
          ...memEngine ? { engine: memEngine } : {}
        };
        break;
      case "kb":
        body = { source: "kb", query: q, mode: kbSearchMode, limit: 20 };
        break;
      case "all-sources":
        body = { source: "all", query: q, scope: "all", includeMemory: true, limit: 20, perKbLimit: 8 };
        break;
      default:
        body = { source: "agentkb", query: q, scope: "all", includeMemory: false, limit: 20, perKbLimit: 8 };
        break;
    }
    void executeSearchBody(body, scopeLabelFor(sc), q);
  }, [searchInput, effectiveScope, selectedBase, memoryBaseName, memProject, memEngine, kbSearchMode, executeSearchBody, scopeLabelFor]);
  const focusSearchWithScope = (0, import_react9.useCallback)((sc, opts) => {
    scopeTouchedRef.current = true;
    setScopeOption(sc);
    if (opts?.memBase !== void 0) setMemoryBaseName(opts.memBase);
    else if (sc !== "memory-base") setMemoryBaseName(null);
    setTimeout(() => {
      searchInputRef.current?.focus();
    }, 30);
  }, []);
  const displayMarkdown = (0, import_react9.useMemo)(() => getDisplayMarkdown(doc, showFullPage), [doc, showFullPage]);
  const outlineHeadings = (0, import_react9.useMemo)(() => extractHeadings2(displayMarkdown), [displayMarkdown]);
  const handleOpenHref = (0, import_react9.useCallback)((href, matchedLink) => {
    const currentBase = doc && "base" in doc ? doc.base : "";
    const currentPath = doc && "path" in doc ? doc.path : "";
    const currentKbId = doc && doc.kind === "kb" ? doc.id : "";
    if (matchedLink && !matchedLink.isExternal) {
      const m = matchedLink;
      const mAnchor = m.anchor || anchorFromUri(m.targetRef || "") || null;
      const samePage = m.kind === "same_page_anchor" || mAnchor && m.targetPath && m.targetPath === currentPath && (!m.targetKnowledgeBase || m.targetKnowledgeBase === currentBase) || m.kind === "same_page_anchor";
      if (samePage) {
        scrollToAnchor(mAnchor || href.replace(/^#/, ""));
        return;
      }
      if (m.targetRef && m.targetRef.startsWith("kb://")) {
        openKbDoc(m.targetRef, m.anchor || void 0);
        return;
      }
      if (m.targetPath && currentKbId === "") {
        openAgentPage(m.targetKnowledgeBase || currentBase, m.targetPath, m.anchor || void 0);
        return;
      }
      if (m.targetRef) {
        openAgentKbRef(m.targetRef);
        return;
      }
    }
    if (href.startsWith("#")) {
      scrollToAnchor(href.slice(1));
      return;
    }
    if (href.startsWith("kb://")) {
      openKbDoc(href);
      return;
    }
    const classified = classifyHref2(currentPath, href);
    if (classified.kind === "anchor") {
      scrollToAnchor(classified.anchor || "");
      return;
    }
    if (classified.kind === "ref" && classified.ref) {
      if (classified.ref.startsWith("kb://")) openKbDoc(classified.ref);
      else openAgentKbRef(classified.ref);
      return;
    }
    if (classified.kind === "page") {
      if (doc?.kind === "kb") {
        openKbDoc(href, classified.anchor, doc.id);
        return;
      }
      if (currentBase) {
        openAgentPage(currentBase, classified.path || href, classified.anchor);
        return;
      }
    }
    openAgentKbRef(href);
  }, [doc, scrollToAnchor, openKbDoc, openAgentPage, openAgentKbRef]);
  const handleOpenWikilink = (0, import_react9.useCallback)((w) => {
    if (w.exists && w.resolvedId) {
      openKbDoc(w.resolvedId, w.anchor || void 0);
    } else {
      openKbDoc(w.target);
    }
  }, [openKbDoc]);
  const handleNavigateInspectorLink = (0, import_react9.useCallback)((link) => {
    if (link.isExternal) return;
    if (doc?.kind === "kb") {
      if (link.kbId) openKbDoc(link.kbId, link.anchor || void 0);
      else if (link.targetRef && link.targetRef.startsWith("kb://")) openKbDoc(link.targetRef, link.anchor || void 0);
      else openKbDoc(link.target);
      return;
    }
    const base = doc && "base" in doc ? doc.base : "";
    const curPath = doc && "path" in doc ? doc.path : "";
    if (link.kind === "same_page_anchor") {
      scrollToAnchor(link.anchor || anchorFromUri(link.targetRef || "") || link.target.replace(/^#/, ""));
      return;
    }
    if (link.anchor && link.targetPath && link.targetPath === curPath && (!link.targetKnowledgeBase || link.targetKnowledgeBase === base)) {
      scrollToAnchor(link.anchor);
      return;
    }
    if (link.targetPath && base) {
      openAgentPage(link.targetKnowledgeBase || base, link.targetPath, link.anchor || void 0);
      return;
    }
    if (link.targetRef) {
      openAgentKbRef(link.targetRef);
      return;
    }
    handleOpenHref(link.target);
  }, [doc, openKbDoc, openAgentPage, openAgentKbRef, handleOpenHref, scrollToAnchor]);
  const handleOpenSearchItem = (0, import_react9.useCallback)((item) => {
    pendingReturnViewRef.current = "search";
    if (item.source === "kb" || item.kind === "kb") {
      const idOrRef = item.kbId || item.ref;
      openKbDoc(idOrRef);
      return;
    }
    openAgentKbRef(item.ref, { highlightQuery: submittedQuery });
  }, [openKbDoc, openAgentKbRef, submittedQuery]);
  const handleSearchInstead = (0, import_react9.useCallback)((query) => {
    const q = query.trim();
    if (!q) {
      setView("search");
      focusSearchWithScope(effectiveScope);
      return;
    }
    setSearchInput(q);
    void executeSearchBody(
      { source: "all", query: q, scope: "all", includeMemory: true, limit: 20, perKbLimit: 8 },
      t("scopeAllSources"),
      q
    );
  }, [effectiveScope, executeSearchBody, focusSearchWithScope, t]);
  const handleErrorSearchInstead = (0, import_react9.useCallback)((text4) => {
    const q = (text4 || "").trim() || searchInput.trim() || lastOpenTargetLabel;
    if (q) handleSearchInstead(q);
    else focusSearchWithScope(effectiveScope);
  }, [handleSearchInstead, searchInput, lastOpenTargetLabel, effectiveScope, focusSearchWithScope]);
  const checkSelection = (0, import_react9.useCallback)(() => {
    try {
      const sel = window.getSelection();
      const container = markdownContainerRef.current;
      if (!sel || sel.isCollapsed || !container) {
        setSelectionBar(null);
        return;
      }
      if (!sel.anchorNode || !container.contains(sel.anchorNode)) {
        setSelectionBar(null);
        return;
      }
      const text4 = sel.toString().trim();
      if (text4.length >= 2) setSelectionBar(text4);
      else setSelectionBar(null);
    } catch {
      setSelectionBar(null);
    }
  }, []);
  (0, import_react9.useEffect)(() => {
    const onKeyDown = (e) => {
      const modalOpen = jumpOpen || statusState.open || askState.open || syncModal.open;
      if (e.key === "/" && !e.ctrlKey && !e.metaKey && !e.altKey) {
        if (modalOpen || isEditableElement(e.target)) return;
        e.preventDefault();
        searchInputRef.current?.focus();
        searchInputRef.current?.select();
        return;
      }
      if (e.altKey && !e.ctrlKey && !e.metaKey && e.key === "ArrowLeft") {
        if (modalOpen || !canBack) return;
        e.preventDefault();
        goBack();
        return;
      }
      if (e.altKey && !e.ctrlKey && !e.metaKey && e.key === "ArrowRight") {
        if (modalOpen || !canForward) return;
        e.preventDefault();
        goForward();
        return;
      }
      if (e.key === "Escape" && !modalOpen) {
        setSelectionBar(null);
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [jumpOpen, statusState.open, askState.open, syncModal.open, canBack, canForward, goBack, goForward]);
  const openAskForDoc = (0, import_react9.useCallback)((mode) => {
    if (!doc || doc.kind === "candidates") return;
    const isHostKb = doc.kind === "kb";
    const citeRef = isHostKb ? doc.ref : "contentRef" in doc ? doc.contentRef || doc.ref : doc.ref;
    const base = "base" in doc ? doc.base : void 0;
    const path2 = "path" in doc ? doc.path : void 0;
    setAskState({
      open: true,
      mode,
      context: {
        title: doc.title || (isHostKb ? doc.id : ""),
        citeRef,
        navRef: isHostKb ? void 0 : doc.ref,
        base,
        path: path2,
        isHostKb,
        sha256: isHostKb ? doc.sha256 : void 0,
        sourcePath: isHostKb ? doc.sourcePath : void 0,
        isMemory: doc.kind === "memory" || doc.kind === "thread",
        selectionText: mode === "selection" ? selectionBar || "" : void 0
      }
    });
    setSelectionBar(null);
  }, [doc, selectionBar]);
  const openAskForItem = (0, import_react9.useCallback)((item) => {
    const isHostKb = item.kind === "kb" || item.source === "kb";
    setAskState({
      open: true,
      mode: "item",
      context: {
        title: item.title,
        citeRef: isHostKb ? item.ref : item.contentRef || item.ref,
        navRef: isHostKb ? void 0 : item.ref,
        base: item.base,
        path: item.path,
        isHostKb,
        isMemory: item.kind === "memory"
      }
    });
  }, []);
  const handleSubmitPrompt = (0, import_react9.useCallback)(async (prompt) => {
    if (props.startSessionDraft) {
      try {
        const ok3 = props.startSessionDraft(prompt);
        if (ok3) {
          pushToast(t("draftOpenedToast"));
          return true;
        }
      } catch {
      }
    }
    const copied = await copyTextToClipboard(prompt, rootRef.current);
    if (copied) {
      pushToast(t("draftFallbackToast"));
      return true;
    }
    pushToast(t("actionUnavailable"));
    return false;
  }, [props.startSessionDraft, pushToast, t]);
  const handleCopySelectionQuote = async () => {
    if (!selectionBar || !doc || doc.kind === "candidates") return;
    const raw = selectionBar.length > 1500 ? selectionBar.slice(0, 1500) + "\u2026" : selectionBar;
    const quoted = raw.split("\n").map((l) => `> ${l}`).join("\n");
    const cite = "contentRef" in doc ? doc.contentRef || doc.ref : doc.ref;
    const ok3 = await copyTextToClipboard(`${quoted}

\u2014 ${cite}`, rootRef.current);
    pushToast(ok3 ? t("copied") : t("actionUnavailable"));
  };
  const handleSyncBase = (0, import_react9.useCallback)(async (kbName) => {
    setSyncError(null);
    try {
      const result = await api.sync(kbName);
      pushToast(t("syncDone", { base: kbName }));
      setSyncModal({ open: true, baseName: kbName, result });
      setTreeRefreshToken((n) => n + 1);
      void ensureOrient(kbName, true);
      void loadOverview();
      if (doc && doc.kind === "page" && doc.base === kbName) {
        void openDoc({ source: "agentkb", kbName, path: doc.path }, { pushHistory: false, label: lastOpenTargetLabel });
      }
    } catch (err) {
      if (isAbortError(err)) return;
      setSyncError({ message: err instanceof Error ? err.message : String(err), baseName: kbName });
    }
  }, [ensureOrient, loadOverview, pushToast, t, doc, openDoc, lastOpenTargetLabel]);
  const openStatusModal = (0, import_react9.useCallback)(() => {
    setStatusState((prev) => ({ ...prev, open: true, loading: true, error: null }));
    api.status().then((data) => setStatusState((prev) => ({ ...prev, data, loading: false }))).catch((err) => setStatusState((prev) => ({ ...prev, loading: false, error: err instanceof Error ? err.message : String(err) })));
  }, []);
  const handleBrowseBase = (0, import_react9.useCallback)(async (kbName) => {
    setSourceTab("libraries");
    setLibSubView("files");
    setSelectedBase(kbName);
    pushToast(t("openingBase", { base: kbName }));
    try {
      const res = await api.pagesDir(kbName, "", 0, 300);
      const entries = res.entries || [];
      const readme = entries.find((e) => !isDirPageEntry(e) && e.name.toLowerCase() === "readme.md");
      const firstFile = entries.find((e) => !isDirPageEntry(e));
      const chosen = readme || firstFile;
      if (chosen) {
        openAgentPage(kbName, chosen.path);
      } else {
        pushToast(t("baseEmptyToast"));
      }
    } catch (err) {
      if (isAbortError(err)) return;
      pushToast(err instanceof Error ? err.message : String(err));
    }
  }, [openAgentPage, pushToast, t]);
  const handleOpenBaseStart = (0, import_react9.useCallback)(async (kbName) => {
    setSourceTab("libraries");
    setLibSubView("start");
    setSelectedBase(kbName);
    const data = await ensureOrient(kbName);
    if (data && data.entrypoints && data.entrypoints[0]) {
      openAgentKbRef(data.entrypoints[0].ref);
    }
  }, [ensureOrient, openAgentKbRef]);
  const handleSearchConceptInBase = (0, import_react9.useCallback)((kbName, concept) => {
    void executeSearchBody(
      { source: "agentkb", query: concept, scope: "base", kbName, limit: 20, perKbLimit: 8 },
      t("scopeCurrentBase", { name: kbName }),
      concept
    );
  }, [executeSearchBody, t]);
  const handleKbTagClick = (0, import_react9.useCallback)((tag) => {
    setSourceTab("kb");
    setKbTagFilter(tag);
    setKbClusterFilter(null);
    if (!kbCatalog && !kbCatalogLoading) void loadKbCatalog();
  }, [kbCatalog, kbCatalogLoading, loadKbCatalog]);
  const handleKbClusterClick = (0, import_react9.useCallback)((cluster) => {
    setSourceTab("kb");
    setKbTagFilter(null);
    const matched = kbCatalog?.clusters.find((c) => c.clusterId === cluster.clusterId && (!cluster.method || c.method === cluster.method)) || kbCatalog?.clusters.find((c) => c.clusterId === cluster.clusterId);
    setKbClusterFilter(matched ? matched.key : cluster.clusterId);
    if (!kbCatalog && !kbCatalogLoading) void loadKbCatalog();
  }, [kbCatalog, kbCatalogLoading, loadKbCatalog]);
  const openReaderIfDoc = (0, import_react9.useCallback)(() => {
    if (doc) setView("reader");
  }, [doc]);
  const breadcrumbOrPlaceholder = searchInput === "" && effectiveScope === "memory-base" && memoryBaseName ? t("typeQueryForBase", { base: memoryBaseName }) : t("searchPlaceholder");
  const statusDotClass = overview ? overview.service.reachable ? "kbx-dot-success" : "kbx-dot-error" : overviewError ? "kbx-dot-error" : "kbx-dot-idle";
  const statusText = overview ? overview.service.reachable ? t("connected") : t("offline") : overviewLoading ? t("connecting") : overviewError ? t("offline") : t("connecting");
  const effectiveGraphBase = graphBase || selectedBase || "";
  const graphOrientEntry = effectiveGraphBase ? orientCache[effectiveGraphBase] : void 0;
  return /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)("div", { className: "kbx-root", "data-testid": "kbx-panel", ref: rootRef, children: [
    /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("style", { children: CSS_TEXT }),
    /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)("header", { className: "kbx-header", children: [
      /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
        IconButton,
        {
          icon: "panel-left",
          label: leftCollapsed ? t("expandNav") : t("collapseNav"),
          "aria-pressed": !leftCollapsed,
          onClick: () => setLeftCollapsed((v) => !v)
        }
      ),
      /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)("button", { type: "button", className: "kbx-brand", onClick: goHome, title: t("home"), children: [
        /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("span", { className: "kbx-brand-icon", children: /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(Icon, { name: "book", size: 20 }) }),
        /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("span", { children: t("title") })
      ] }),
      /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)(
        "button",
        {
          type: "button",
          className: "kbx-status-pill",
          onClick: openStatusModal,
          title: overview?.service?.serviceUrl || t("serviceStatusTitle"),
          "data-testid": "kbx-service-status",
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("span", { className: `kbx-dot ${statusDotClass}` }),
            /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("span", { children: statusText })
          ]
        }
      ),
      /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)(
        "form",
        {
          className: "kbx-search-form",
          role: "search",
          onSubmit: (e) => {
            e.preventDefault();
            executeSearch();
          },
          children: [
            /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)(
              "select",
              {
                className: "kbx-select",
                value: effectiveScope,
                onChange: (e) => {
                  scopeTouchedRef.current = true;
                  setScopeOption(e.target.value);
                  if (e.target.value !== "memory-base") setMemoryBaseName(null);
                },
                "aria-label": t("searchScopeLabel"),
                children: [
                  selectedBase ? /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("option", { value: "current-base", children: t("scopeCurrentBase", { name: selectedBase }) }) : null,
                  memoryBaseName && effectiveScope === "memory-base" ? /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("option", { value: "memory-base", children: t("scopeCurrentBase", { name: memoryBaseName }) }) : null,
                  /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("option", { value: "libraries", children: t("scopeLibraries") }),
                  /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("option", { value: "libraries+memory", children: t("scopeLibrariesMemory") }),
                  /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("option", { value: "memory", children: t("scopeMemory") }),
                  /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("option", { value: "kb", children: t("scopeKb") }),
                  /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("option", { value: "all-sources", children: t("scopeAllSources") })
                ]
              }
            ),
            effectiveScope === "kb" ? /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)(
              "select",
              {
                className: "kbx-select",
                value: kbSearchMode,
                onChange: (e) => setKbSearchMode(e.target.value === "keyword" ? "keyword" : "bm25"),
                "aria-label": t("kbSearchModeLabel"),
                title: t("kbSearchModeLabel"),
                children: [
                  /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("option", { value: "bm25", children: t("kbModeBm25") }),
                  /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("option", { value: "keyword", children: t("kbModeExact") })
                ]
              }
            ) : null,
            /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)("div", { className: "kbx-search-input-wrap", children: [
              /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(Icon, { name: "search", size: 14 }),
              /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
                "input",
                {
                  ref: searchInputRef,
                  type: "search",
                  className: "kbx-search-input",
                  "data-testid": "kbx-search-input",
                  value: searchInput,
                  onChange: (e) => setSearchInput(e.target.value),
                  placeholder: breadcrumbOrPlaceholder,
                  "aria-label": t("searchPlaceholder")
                }
              ),
              searchInput ? /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
                "button",
                {
                  type: "button",
                  className: "kbx-icon-btn",
                  style: { width: 22, minWidth: 22, height: 22 },
                  "aria-label": t("clearSearch"),
                  title: t("clearSearch"),
                  onClick: () => {
                    setSearchInput("");
                    searchInputRef.current?.focus();
                  },
                  children: /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(Icon, { name: "close", size: 12 })
                }
              ) : null
            ] }),
            /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(Button, { type: "submit", size: "sm", loadingLabel: t("loading"), children: t("search") })
          ]
        }
      ),
      /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)("div", { className: "kbx-header-actions", children: [
        /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(Button, { size: "sm", variant: "ghost", leftIcon: "link", "data-testid": "kbx-jump-open", onClick: () => setJumpOpen(true), title: t("jumpToRef"), "aria-label": t("jumpToRef"), children: /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("span", { className: "kbx-header-btn-text", children: t("jumpToRef") }) }),
        /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(Button, { size: "sm", variant: "ghost", leftIcon: "info", onClick: openStatusModal, title: t("statusModalTitle"), "aria-label": t("status"), children: /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("span", { className: "kbx-header-btn-text", children: t("status") }) }),
        /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(Button, { size: "sm", variant: "ghost", leftIcon: "arrow-left", onClick: () => selectPanelSafe(null), title: t("backToChat"), "aria-label": t("backToChat"), children: /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("span", { className: "kbx-header-btn-text", children: t("backToChat") }) })
      ] })
    ] }),
    restoreWarning || syncError || overviewError ? /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)("div", { style: { padding: "0 12px", flexShrink: 0 }, children: [
      overviewError ? /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(ErrorBanner, { message: overviewError, onRetry: () => void loadOverview(), retryLabel: t("retry") }) : null,
      syncError ? /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
        ErrorBanner,
        {
          message: syncError.message,
          onRetry: () => void handleSyncBase(syncError.baseName),
          retryLabel: t("retry"),
          onDismiss: () => setSyncError(null),
          dismissLabel: t("dismiss")
        }
      ) : null,
      restoreWarning ? /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(ErrorBanner, { tone: "warn", message: t("restoreFailedWarning"), onDismiss: () => setRestoreWarning(false), dismissLabel: t("dismiss") }) : null
    ] }) : null,
    /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)("div", { className: "kbx-body", children: [
      leftCollapsed ? /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("div", { className: "kbx-left-rail", children: /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(IconButton, { icon: "panel-left", label: t("expandNav"), onClick: () => setLeftCollapsed(false) }) }) : /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
        LeftNav,
        {
          t,
          overviewBases: overview?.bases || [],
          projects: overview?.projects || [],
          sourceTab,
          onSourceTabChange: setSourceTab,
          selectedBase,
          onSelectBase: (base) => {
            setSelectedBase(base);
            setGraphBase(base);
          },
          libSubView,
          onLibSubViewChange: setLibSubView,
          activePagePath: doc && (doc.kind === "page" || doc.kind === "memory") ? doc.path : null,
          activeBase: doc && "base" in doc ? doc.base : null,
          activeKbId: doc?.kind === "kb" ? doc.id : null,
          orientCache,
          onEnsureOrient: (kb, force) => {
            void ensureOrient(kb, force);
          },
          onOpenGraph: (kb) => {
            setSelectedBase(kb);
            setGraphBase(kb);
            void ensureOrient(kb);
            setView("graph");
          },
          onOpenPage: (kb, path2) => openAgentPage(kb, path2),
          onOpenRef: (ref) => openAgentKbRef(ref),
          onOpenKbDoc: (id) => openKbDoc(id),
          onSyncBase: handleSyncBase,
          onSearchConceptInBase: handleSearchConceptInBase,
          onScopeSearchMemory: () => {
            focusSearchWithScope("memory");
          },
          onScopeSearchInMemoryBase: (baseName) => {
            focusSearchWithScope("memory-base", { memBase: baseName });
          },
          memProject,
          onMemProjectChange: setMemProject,
          memEngine,
          onMemEngineChange: setMemEngine,
          wakeData,
          wakeLoading,
          wakeError,
          onRefreshWake: () => void loadWake(memProject),
          kbCatalog,
          kbCatalogLoading,
          kbCatalogError,
          onRetryKbCatalog: () => void loadKbCatalog(),
          kbTagFilter,
          onKbTagFilterChange: setKbTagFilter,
          kbClusterFilter,
          onKbClusterFilterChange: setKbClusterFilter,
          sharedKbDocCount: overview?.sharedKb?.docCount,
          sharedKbIndexedAt: overview?.sharedKb?.indexedAt,
          onCollapse: () => setLeftCollapsed(true),
          treeRefreshToken
        }
      ),
      /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)("main", { className: "kbx-center", children: [
        view === "home" ? /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
          HomeView,
          {
            t,
            overview,
            overviewLoading,
            overviewError,
            onRetryOverview: () => void loadOverview(),
            onBrowseBase: (kb) => void handleBrowseBase(kb),
            onOpenBaseStart: (kb) => void handleOpenBaseStart(kb),
            onOpenMemoryTab: () => {
              setSourceTab("memory");
              void loadWake(memProject);
            },
            onSearchMemory: () => {
              setSourceTab("memory");
              focusSearchWithScope("memory");
            },
            onBrowseKb: () => {
              setSourceTab("kb");
              if (!kbCatalog && !kbCatalogLoading) void loadKbCatalog();
            },
            onSearchKb: () => {
              setSourceTab("kb");
              focusSearchWithScope("kb");
            }
          }
        ) : null,
        /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("div", { style: { display: view === "search" ? "flex" : "none", flex: 1, minHeight: 0, flexDirection: "column", overflow: "hidden" }, children: /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
          SearchView,
          {
            t,
            query: submittedQuery,
            scopeLabel: submittedScopeLabel,
            results: searchResults,
            loading: searchLoading,
            error: searchError,
            hasOpenDoc: Boolean(doc),
            onBackToReader: openReaderIfDoc,
            onClose: () => setView(doc ? "reader" : "home"),
            onRetry: () => {
              if (lastSearchReq) void executeSearchBody(lastSearchReq.body, lastSearchReq.label, lastSearchReq.query);
            },
            onOpenItem: handleOpenSearchItem,
            onAskItem: openAskForItem
          }
        ) }),
        (graphVisited || view === "graph") && effectiveGraphBase ? /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("div", { style: { display: view === "graph" ? "flex" : "none", flex: 1, minHeight: 0, flexDirection: "column", overflow: "hidden" }, children: /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
          GraphView,
          {
            kbName: effectiveGraphBase,
            orient: graphOrientEntry?.data || null,
            loading: Boolean(graphOrientEntry?.loading),
            error: graphOrientEntry?.error || null,
            onRetry: () => void ensureOrient(effectiveGraphBase, true),
            t,
            onOpenRef: (ref) => {
              pendingReturnViewRef.current = "graph";
              openAgentKbRef(ref);
            },
            onOpenPath: (path2) => {
              pendingReturnViewRef.current = "graph";
              openAgentPage(effectiveGraphBase, path2);
            },
            onSearchConcept: (q) => handleSearchConceptInBase(effectiveGraphBase, q),
            onBrowseFiles: () => {
              setSourceTab("libraries");
              setLibSubView("files");
              setSelectedBase(effectiveGraphBase);
            },
            onEntryPoints: () => {
              setSourceTab("libraries");
              setLibSubView("start");
              setSelectedBase(effectiveGraphBase);
            },
            onBack: () => setView(doc ? "reader" : "home")
          }
        ) }) : null,
        /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("div", { style: { display: view === "reader" ? "flex" : "none", flex: 1, minHeight: 0, overflow: "hidden" }, children: /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
          ReaderView,
          {
            t,
            doc,
            loading: readerLoading,
            error: readerError,
            onRetry: () => {
              const failed = failedOpenRef.current;
              if (failed) void openDoc(failed.openArgs, { label: failed.label });
              else if (lastOpenArgsRef.current) void openDoc(lastOpenArgsRef.current, { label: lastOpenTargetLabel });
            },
            onDismissError: () => {
              setReaderError(null);
              failedOpenRef.current = null;
            },
            errorStaleHint: readerError && failedOpenRef.current ? t("staleDocUnderError") : null,
            returnView: returnView === "search" || returnView === "graph" ? returnView : null,
            onBackToReturnView: () => {
              if (returnView === "search" || returnView === "graph") setView(returnView);
            },
            canBack,
            canForward,
            onBack: goBack,
            onForward: goForward,
            onHome: goHome,
            showRaw,
            onShowRawChange: setShowRaw,
            showInspector,
            onToggleInspector: () => setShowInspector((v) => !v),
            showFullPage,
            onShowFullPageChange: setShowFullPage,
            displayMarkdown,
            headings: outlineHeadings,
            onOpenAsk: openAskForDoc,
            onOpenAgentRef: (ref) => openAgentKbRef(ref),
            onTagClick: handleKbTagClick,
            onClusterClick: handleKbClusterClick,
            highlightQuery,
            onClearHighlight: () => setHighlightQuery(""),
            onOpenHref: handleOpenHref,
            onOpenWikilink: handleOpenWikilink,
            onOpenKbDoc: openKbDoc,
            onScrollToAnchor: scrollToAnchor,
            readerScrollRef,
            markdownContainerRef,
            onCheckSelection: checkSelection,
            onErrorSearchInstead: handleErrorSearchInstead,
            lastOpenTargetLabel
          }
        ) }),
        view === "reader" && selectionBar && doc ? /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)("div", { className: "kbx-selection-bar", role: "toolbar", "aria-label": t("askAboutSelection"), children: [
          /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(Button, { size: "sm", variant: "primary", onClick: () => openAskForDoc("selection"), children: t("askAboutSelection") }),
          /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(Button, { size: "sm", onClick: () => void handleCopySelectionQuote(), children: t("copyQuote") })
        ] }) : null
      ] }),
      view === "reader" && showInspector && doc && (doc.kind === "page" || doc.kind === "memory" || doc.kind === "kb") ? /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
        Inspector,
        {
          t,
          doc,
          headings: outlineHeadings,
          onScrollToAnchor: scrollToAnchor,
          onNavigateLink: handleNavigateInspectorLink,
          onOpenAgentPage: openAgentPage,
          onOpenAgentRef: (ref) => openAgentKbRef(ref),
          onOpenKbDoc: (id, anchor) => openKbDoc(id, anchor),
          onSearchQuery: (q) => handleSearchInstead(q),
          onClose: () => setShowInspector(false)
        }
      ) : null
    ] }),
    /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
      JumpModal,
      {
        open: jumpOpen,
        onClose: () => setJumpOpen(false),
        t,
        onJump: async (body) => {
          const res = await openDoc(body, { label: labelFromArgs(body), commitOnSuccess: true });
          return { ok: res.ok, error: res.error };
        },
        onSearchInstead: (q) => {
          setJumpOpen(false);
          handleSearchInstead(q);
        }
      }
    ),
    /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
      StatusModal,
      {
        open: statusState.open,
        onClose: () => setStatusState((prev) => ({ ...prev, open: false })),
        t,
        overview,
        statusData: statusState.data,
        loading: statusState.loading,
        error: statusState.error,
        onRefresh: openStatusModal
      }
    ),
    /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
      AskModal,
      {
        open: askState.open,
        onClose: () => setAskState((prev) => ({ ...prev, open: false })),
        t,
        mode: askState.mode,
        context: askState.context,
        onSubmitPrompt: handleSubmitPrompt,
        onToast: pushToast
      }
    ),
    /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(
      SyncResultModal,
      {
        open: syncModal.open,
        onClose: () => setSyncModal((prev) => ({ ...prev, open: false })),
        t,
        baseName: syncModal.baseName,
        result: syncModal.result
      }
    ),
    toasts.length > 0 ? /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("div", { className: "kbx-toast-stack", "aria-live": "polite", children: toasts.map((toast) => /* @__PURE__ */ (0, import_jsx_runtime10.jsxs)("div", { className: "kbx-toast", role: "status", children: [
      /* @__PURE__ */ (0, import_jsx_runtime10.jsx)("span", { className: "kbx-toast-text", children: toast.text }),
      /* @__PURE__ */ (0, import_jsx_runtime10.jsx)(IconButton, { icon: "close", label: t("dismiss"), size: 13, onClick: () => dismissToast(toast.id) })
    ] }, toast.id)) }) : null
  ] });
}

// src/client/entry.tsx
var import_jsx_runtime11 = require("react/jsx-runtime");
var PANEL_ID = "knowledge-explorer";
var name = "@local/dsh-knowledge-explorer";
var inject = ["slots", "locale", "layout"];
function KnowledgeIcon({ size, active }) {
  void active;
  return /* @__PURE__ */ (0, import_jsx_runtime11.jsxs)(
    "svg",
    {
      width: size ?? 20,
      height: size ?? 20,
      viewBox: "0 0 24 24",
      fill: "none",
      stroke: "currentColor",
      strokeWidth: 1.7,
      strokeLinecap: "round",
      strokeLinejoin: "round",
      "aria-hidden": "true",
      style: { color: "currentColor" },
      children: [
        /* @__PURE__ */ (0, import_jsx_runtime11.jsx)("path", { d: "M3.5 7.2c2.1-.8 4.3-.7 6 0.2v10.8c-1.7-.9-3.9-1-6-.2V7.2z" }),
        /* @__PURE__ */ (0, import_jsx_runtime11.jsx)("path", { d: "M11 7.4c1.7-.9 3.9-1 6-.2v7.3" }),
        /* @__PURE__ */ (0, import_jsx_runtime11.jsx)("path", { d: "M9.5 7.2v10.8" }),
        /* @__PURE__ */ (0, import_jsx_runtime11.jsx)("circle", { cx: "18.5", cy: "4.2", r: "2" }),
        /* @__PURE__ */ (0, import_jsx_runtime11.jsx)("circle", { cx: "20.5", cy: "10.2", r: "1.6" }),
        /* @__PURE__ */ (0, import_jsx_runtime11.jsx)("circle", { cx: "16", cy: "19.5", r: "2" }),
        /* @__PURE__ */ (0, import_jsx_runtime11.jsx)("path", { d: "M19.6 5.6l1.2 3.2M17.5 17.6l2.2-6" })
      ]
    }
  );
}
function apply(ctx) {
  ctx.effect(() => ctx.locale.register(NS, { en, zh }), "knowledge-explorer: dictionaries");
  const t = ctx.locale.bind(NS);
  const selectPanelSafe = (panelId) => {
    try {
      ctx.layout.selectPanel(panelId);
    } catch (err) {
      try {
        console.warn("[knowledge-explorer] selectPanel failed:", err);
      } catch {
      }
    }
  };
  const startSessionDraft = (prompt) => {
    try {
      let ws = null;
      try {
        if (typeof ctx.get === "function") ws = ctx.get("uiWorkspace");
      } catch {
        ws = null;
      }
      if (!ws) {
        try {
          ws = ctx.uiWorkspace;
        } catch {
          ws = null;
        }
      }
      if (!ws || typeof ws.startSession !== "function") return false;
      ws.startSession(void 0, { prompt, whenDraftExists: "append" });
      return true;
    } catch {
      return false;
    }
  };
  ctx.effect(() => {
    const d1 = ctx.slots.inject("main", () => ctx.slots.register({
      name: "main",
      key: PANEL_ID,
      locale: NS,
      inject: () => ({ onSelectPanel: selectPanelSafe, startSessionDraft })
    }, KnowledgePanel));
    const d2 = ctx.slots.inject("sidebar.panellist", () => ctx.slots.register({
      name: "sidebar.panellist",
      id: PANEL_ID,
      order: 10,
      label: () => t("navLabel"),
      locale: NS
    }, KnowledgeIcon));
    return () => {
      try {
        d1();
      } catch {
      }
      try {
        d2();
      } catch {
      }
    };
  }, "knowledge-explorer: main panel + sidebar entry");
  try {
    ctx.inject(["commandUi"], (c) => {
      c.effect(() => {
        try {
          return c.commandUi.register({
            name: "kb",
            label: () => t("commandLabel"),
            description: () => t("commandDesc"),
            available: () => true,
            ui: { kind: "action", run: () => {
              selectPanelSafe(PANEL_ID);
            } }
          });
        } catch {
          return () => {
          };
        }
      }, "knowledge-explorer: /kb command");
    });
  } catch {
  }
}

    return module.exports;
  },
});
