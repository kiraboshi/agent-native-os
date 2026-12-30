---
type: spec
title: Bounded Cua Driver capability manifests
description: Design of the two bounded v3 Cua Driver runtimes per session and their manifests.
tags: [spec, cua, manifest, browser, desktop]
status: current
last_verified: 2026-12-30
---

# Bounded Cua Driver capability manifests — verified design

The controller runs **two bounded v3 Cua Driver runtimes per session** on separate
Unix sockets. Both manifests are written to the session directory for review:

- `runtime/sessions/<id>/capability-manifest.json` — browser runtime
  (`resources.browser` with the session's loopback origin; `allow.tools` =
  browser tools only).
- `runtime/sessions/<id>/desktop-capability-manifest.json` — desktop runtime
  (`resources.desktop` with the session's Chrome pid/window; `allow.tools` =
  desktop input tools only).

The browser runtime cannot allow `click`/`type_text`/`get_window_state` (the
driver rejects that combination at startup), and the desktop runtime cannot
allow `browser_cdp`. Splitting them is therefore the only way to keep both
origin-scoped browser work and desktop input under bounded enforcement.

## Verified v3 schema

```json
{
  "version": 3,
  "expires_after": "4h",
  "idle_timeout": "15m",
  "resources": {
    "desktop": {
      "applications": [1234],
      "windows": [{"pid": 1234, "window_id": 4194307}],
      "display": false
    },
    "browser": {
      "profiles": [{"kind": "existing_profile"}],
      "origins": ["http://127.0.0.1:18775"]
    }
  },
  "allow": {"tools": ["browser_prepare", "get_browser_state", "browser_cdp"]}
}
```

- v1/v2 require `mode: "bounded"`; v3 must **not** declare `mode`.
- `resources.desktop.applications` is a list of pids.
- `resources.desktop.windows` is a list of `{"pid": int, "window_id": int}`
  objects, **not** bare integers.
- `resources.browser.origins` contains concrete origins (URLs), not wildcards.
- An empty application/window list is not a wildcard: a call touching a resource
  outside the manifest is refused with `bounded_resource_outside_manifest`.
- An origin-scoped browser manifest refuses `Runtime.evaluate`,
  `Runtime.callFunctionOn`, `Page.navigateToHistoryEntry`, and navigation whose
  live origin is outside the allowlist.
- `--permission-mode bounded --capability-manifest <file>
  --approve-capability-manifest` is required. `--grant` is standard-mode only.

## Startup and fallback

1. The controller starts Chrome on the session's own loopback test page
   (`http://127.0.0.1:<http_port>/index.html`) so the live origin is already in
   the manifest.
2. It resolves the Chrome window id via `_NET_CLIENT_LIST` + `_NET_WM_PID`,
   writes both manifests, and starts the desktop runtime first, then the browser
   runtime.
3. If AT-SPI is unavailable, or the window cannot be resolved, or either bounded
   runtime fails to start, the controller falls back to one **standard** daemon
   with `--grant existing-profile`. The fallback is recorded in the audit as
   `cua_bounded_failed` and in `state.json` (`cua_mode: "standard"`); it is
   never silent.
4. In bounded mode, `get_window_state` returns AT-SPI element tokens; the demo
   uses token-based click/type and verifies the result from the AT-SPI tree
   rather than `Runtime.evaluate`. Screenshot output uses the CLI
   `--screenshot-out-file` flag because a `screenshot_out_file` tool argument
   would itself be a filesystem path outside the manifest.

## Live evidence

`evidence/bounded-refusals.txt` records a bounded session showing:

- `browser_cdp Runtime.evaluate` → `Permission denied: the capability manifest
  cannot restrict this method to an approved origin`.
- `browser_cdp Page.navigate` to `https://example.com/` → `Permission denied:
  the live browser origin is outside the capability manifest`.
- `click` on the browser runtime and `browser_cdp` on the desktop runtime →
  `Permission denied: tool '...' is outside the capability manifest`.
- A tool outside the controller allowlist is refused before any daemon call and
  audited as `cua_tool_refused`.

The full demo under bounded mode is verified (`ok: true`, token-based input,
AT-SPI verification, screenshots, desktop and window captures).

## Remaining limitations

- The driver-owned isolated browser launch cannot discover the Nix-store
  Chromium on this host (`browser_route_unavailable`), so the browser runtime
  attaches to the controller-launched private-profile Chromium via
  `existing_profile`.
- An origin-scoped browser runtime deliberately refuses `Runtime.evaluate`, so
  page-state verification requires AT-SPI. Without AT-SPI the controller uses
  the audited standard-mode fallback.
- The bounded manifest scopes browser origins and desktop pid/window; it is not
  a general filesystem/network/device grant store. Those broader grants remain
  product work (see SPEC §11/§12).
