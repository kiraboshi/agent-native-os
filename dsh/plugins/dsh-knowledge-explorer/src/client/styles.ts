/**
 * Token-only stylesheet for the Knowledge Explorer workbench.
 * Every class is prefixed `kbx-`; colors use only allowed `--dsw-alias-*` /
 * `--dsw-specific-sidebar-fill` tokens (and `color-mix` tints of them).
 * Font sizes use `--dsh-content-font-size` / `--dsh-code-font-size` with fallbacks.
 */
export const CSS_TEXT = `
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
`
