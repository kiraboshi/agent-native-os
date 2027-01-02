# Session X11 live view

A view-only live X11 view of running agentosd broker sessions inside DSH Web.

- The **X11 live** sidebar entry opens a panel that lists running broker
  sessions and shows the selected session's display.
- Frames are sampled through the broker's `session.exec` path with
  `ffmpeg -f x11grab`, so the capture runs in the session's own sandbox and
  identity. Nothing in this plugin widens a session's isolation.
- The panel consumes a short MJPEG burst (`multipart/x-mixed-replace`) at about
  10 fps; each burst is one broker `session.exec` capture, and the client
  requests the next burst immediately. Pause stops requests until Resume.
- The stream is view-only and is not a full-speed video feed: each burst pays
  the broker/ffmpeg startup cost, so frames arrive in short smooth runs rather
  than as a zero-latency screen mirror.
- View only: there is no click, keyboard, or pointer forwarding.
- Requires the host broker socket (`/run/agent-native-os/broker.sock`) and the
  profile token at `~/.config/agent-native-os/token` (or `AGENTOS_TOKEN_FILE`).
