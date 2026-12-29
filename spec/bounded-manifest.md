# Bounded Cua Driver capability manifest — findings

The controller writes a v3 bounded manifest to
`runtime/sessions/<id>/capability-manifest.json` for review. It is **not**
consumed by the running daemon (see "Why standard mode" below).

## Schema (discovered by probing `cua-driver serve`)

```json
{
  "version": 3,
  "expires_after": "4h",
  "idle_timeout": "15m",
  "resources": {
    "desktop": {"applications": [], "windows": [], "display": true},
    "browser": {
      "profiles": [{"kind": "existing_profile"}],
      "origins": ["http://127.0.0.1:18765"]
    }
  },
  "allow": {"tools": ["browser_prepare", "get_browser_state", "browser_cdp"]}
}
```

- v1/v2 require `mode: "bounded"`; v3 must **not** declare `mode`.
- `resources.desktop`: `applications` and `windows` are sequences of i64 (pids /
  xids), `display` is a boolean.
- `resources.browser.profiles`: list of `{kind: ...}` where kind is `isolated`
  or `existing_profile` (v2+). `existing_profiles` is a list of
  `{pid, window_id}`.
- `resources.browser.origins`: concrete origins (URLs), not wildcards.
- An origin-scoped browser manifest **refuses** `Runtime.evaluate`,
  `Runtime.callFunctionOn`, and `Page.navigateToHistoryEntry`; browser work and
  desktop input must run in separate Cua runtimes with separate manifests.
- `--approve-capability-manifest` is required in bounded mode.
- `--permission-mode bounded --capability-manifest <f> --approve-capability-manifest`

## Why the prototype runs standard mode + `--grant existing-profile`

1. **Origin-scoped browser manifests refuse desktop input tools.** Starting a
   v3 manifest with browser origins and `click`/`type_text`/`get_window_state`
   fails at startup:
   `origin-scoped capability manifests cannot allow 'click' because it bypasses
   the browser origin checks`.
2. **Desktop-only manifests refuse browser tools** (`browser_prepare` etc. need
   a browser resource).
3. **Isolated driver-owned browser launch cannot find the nix-store Chromium**:
   `browser_prepare` with `profile: isolated_new` returns
   `browser_route_unavailable: no installed Chrome, Edge, Brave or Chromium was
   found` (no standard-path install; PATH and `CUA_DRIVER_BROWSER_PROFILE_ROOT`
   do not help).
4. The known-good attach path is a **standard** daemon with
   `--grant existing-profile`, attaching to the session's own Chromium (which
   the controller launches with a private `--user-data-dir` and loopback CDP).

So the prototype's isolation comes from the private display, private
XAUTHORITY, private HOME/XDG, private profile, private loopback ports and
private socket — the capability manifest is kept as a best-effort artifact and
documented here. A separate bounded daemon started with this artifact was
verified to report `permission mode: bounded`, `capability manifest:
configured=true, approved_at_startup=true, valid=true`, and to deny unlisted
tools (`health_report`, `click`, `list_windows`) with `Permission denied: tool
'...' is outside the capability manifest` (`evidence/bounded-denial.txt`).
Two bounded daemons (desktop-only + browser-only) were also probed; the browser
one still cannot launch the isolated browser. The working demo daemon itself is
**standard mode** and does not enforce this manifest.
