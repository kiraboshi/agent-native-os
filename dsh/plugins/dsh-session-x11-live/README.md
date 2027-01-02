# Session X11 live view for DSH Web

`@local/dsh-session-x11-live` adds a **view-only** live X11 view of running
agentosd broker sessions (for example `session-200` … `session-204`) to the DSH
Web GUI.

- **Host half** (`index.js`): three owner-only exact Fetch routes on the shared
  `/api` channel:
  - `POST /api/session-x11/list` — running broker sessions (`session.list`).
  - `POST /api/session-x11/frame` — one MJPEG frame of the selected session's
    display, captured with `ffmpeg -f x11grab` inside the session via the
    broker's `session.exec` path.
  - `POST /api/session-x11/stream` — a short MJPEG burst (`fps`, `duration`)
    returned as `multipart/x-mixed-replace`, so the browser paints several
    frames per capture instead of one frame per request.
- **Client half** (`client.js`): a left-sidebar entry **X11 live** and a main
  panel that lists running sessions, continuously consumes the MJPEG stream,
  and offers Pause / Resume / Refresh.

This is view-only: there is no pointer or keyboard forwarding. Capture uses
the same broker `session.exec` boundary as the `agentos` CLI, so no session
isolation is widened.

## Install

Install the local bundle directory through **Plugins → Add plugin** (or
`dsh plugin --profile <profile> add <path>`). The patch inserts one row:

```yaml
- insert:
    - id: session-x11-live
      name: '@local/dsh-session-x11-live'
      config: {}
```

## Configuration

Optional `config` on the `session-x11-live` row:

| key | default | meaning |
| --- | --- | --- |
| `socket` | auto-detected (`/run/agent-native-os/broker.sock`, else `~/.config/agent-native-os/broker.sock`) | broker Unix socket; `AGENTOS_BROKER_SOCKET` wins |
| `tokenFile` | `~/.config/agent-native-os/token` | profile token file; `AGENTOS_TOKEN_FILE` wins, `AGENTOS_TOKEN` overrides both |

## Tests

```sh
node --test test/*.test.js
```

The unit tests use an injected fake broker client; no live broker or DSH
instance is needed.
