# Session X11 live view

A view-only live X11 view of running agentosd broker sessions inside DSH Web.

- The **X11 live** sidebar entry opens a panel that lists running broker
  sessions and shows the selected session's display.
- Frames are sampled through the broker's `session.exec` path with
  `ffmpeg -f x11grab`, so the capture runs in the session's own sandbox and
  identity. Nothing in this plugin widens a session's isolation.
- The panel polls one frame at a time (about every 1.5 s); it is not a
  continuous video stream. Pause stops frame requests until Resume.
- View only: there is no click, keyboard, or pointer forwarding.
- Requires the host broker socket (`/run/agent-native-os/broker.sock`) and the
  profile token at `~/.config/agent-native-os/token` (or `AGENTOS_TOKEN_FILE`).
