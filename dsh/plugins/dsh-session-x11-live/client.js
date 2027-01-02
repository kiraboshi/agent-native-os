window.__ModuleLoader__.load({
  id: '@local/dsh-session-x11-live',
  factory(require) {
    const React = require('react');
    const h = React.createElement;
    const { useEffect, useRef, useState } = React;

    const PANEL_ID = 'session-x11-live';
    const FRAME_WIDTH = 1280;
    const FRAME_HEIGHT = 800;
    const FRAME_QUALITY = 6;
    const STREAM_FPS = 10;
    const STREAM_DURATION_SECS = 2;
    const STREAM_FRAME_DELAY_MS = 1000 / STREAM_FPS;

    const s = {
      root: {
        display: 'flex',
        flexDirection: 'column',
        height: '100%',
        minHeight: 0,
        padding: '18px 20px 20px',
        gap: 12,
        background: 'var(--dsw-alias-bg-base)',
        color: 'var(--dsw-alias-label-primary)',
        boxSizing: 'border-box',
      },
      header: {
        display: 'flex',
        alignItems: 'flex-start',
        justifyContent: 'space-between',
        gap: 12,
        flexWrap: 'wrap',
      },
      title: { fontSize: 18, fontWeight: 600, margin: 0 },
      subtitle: { fontSize: 12, color: 'var(--dsw-alias-label-secondary)', margin: '4px 0 0' },
      controls: { display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' },
      label: { fontSize: 12, color: 'var(--dsw-alias-label-secondary)' },
      select: {
        height: 30,
        minWidth: 180,
        padding: '0 8px',
        borderRadius: 6,
        border: '0.5px solid var(--dsw-alias-border-l3)',
        background: 'var(--dsw-alias-bg-layer-2)',
        color: 'var(--dsw-alias-label-primary)',
        fontSize: 13,
      },
      button: {
        height: 30,
        padding: '0 12px',
        borderRadius: 6,
        border: '0.5px solid var(--dsw-alias-border-l3)',
        background: 'var(--dsw-alias-bg-layer-2)',
        color: 'var(--dsw-alias-label-primary)',
        fontSize: 13,
        cursor: 'pointer',
      },
      stage: {
        flex: 1,
        minHeight: 240,
        display: 'flex',
        alignItems: 'center',
        justifyContent: 'center',
        overflow: 'hidden',
        borderRadius: 8,
        border: '0.5px solid var(--dsw-alias-border-l3)',
        background: 'var(--dsw-alias-bg-layer-2)',
      },
      image: {
        display: 'block',
        maxWidth: '100%',
        maxHeight: '100%',
        width: 'auto',
        height: 'auto',
        objectFit: 'contain',
      },
      empty: {
        padding: 24,
        textAlign: 'center',
        fontSize: 13,
        color: 'var(--dsw-alias-label-secondary)',
      },
      status: { fontSize: 12, color: 'var(--dsw-alias-label-secondary)' },
      error: { fontSize: 12, color: 'var(--dsw-alias-state-error-primary, var(--dsw-alias-label-primary))' },
    };

    function Icon({ size }) {
      const px = size || 20;
      return h('svg', {
        width: px, height: px, viewBox: '0 0 24 24', fill: 'none',
        stroke: 'currentColor', strokeWidth: 1.7, strokeLinecap: 'round', strokeLinejoin: 'round',
        'aria-hidden': true, style: { color: 'currentColor' },
      },
        h('rect', { x: 3, y: 4.5, width: 18, height: 13, rx: 2 }),
        h('path', { d: 'M8.5 20.5h7M12 17.5v3' }),
        h('circle', { cx: 12, cy: 11, r: 2.3 }),
      );
    }

    async function api(path, body, signal) {
      const res = await fetch(`api/session-x11/${path}`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify(body || {}),
        credentials: 'same-origin',
        signal,
      });
      if (path === 'frame') {
        if (!res.ok) {
          let message = `Frame request failed (HTTP ${res.status})`;
          try {
            const data = await res.json();
            if (data && data.error && data.error.message) message = data.error.message;
          } catch { /* keep default */ }
          throw new Error(message);
        }
        const blob = await res.blob();
        if (!blob.size) throw new Error('Empty frame');
        return URL.createObjectURL(blob);
      }
      const data = await res.json().catch(() => null);
      if (!res.ok || !data || data.ok !== true) {
        const message = data && data.error && data.error.message ? data.error.message : `Request failed (HTTP ${res.status})`;
        throw new Error(message);
      }
      return data;
    }

    function streamRequestBody(sessionId) {
      return JSON.stringify({
        session: sessionId,
        width: FRAME_WIDTH,
        height: FRAME_HEIGHT,
        quality: FRAME_QUALITY,
        fps: STREAM_FPS,
        duration: STREAM_DURATION_SECS,
        frameDelayMs: STREAM_FRAME_DELAY_MS,
      });
    }

    /**
     * Extract every complete multipart/x-mixed-replace JPEG part from `buffer`.
     * Returns the JPEG payloads and the unconsumed tail.
     */
    function takeMultipartFrames(buffer) {
      const frames = [];
      let cursor = 0;
      for (;;) {
        const boundary = buffer.indexOf('--frame\r\n', cursor);
        if (boundary === -1) break;
        const headerEnd = buffer.indexOf('\r\n\r\n', boundary);
        if (headerEnd === -1) break;
        const header = buffer.slice(boundary, headerEnd);
        const lengthMatch = /content-length:\s*(\d+)/i.exec(header);
        const bodyStart = headerEnd + 4;
        if (!lengthMatch) {
          const next = buffer.indexOf('--frame\r\n', bodyStart);
          if (next === -1) break;
          cursor = next;
          continue;
        }
        const length = Number(lengthMatch[1]);
        const bodyEnd = bodyStart + length;
        if (buffer.length < bodyEnd) break;
        const part = buffer.slice(bodyStart, bodyEnd);
        const bytes = new Uint8Array(part.length);
        for (let i = 0; i < part.length; i += 1) bytes[i] = part.charCodeAt(i) & 0xff;
        frames.push(bytes);
        cursor = bodyEnd;
        if (buffer.slice(cursor, cursor + 2) === '\r\n') cursor += 2;
      }
      return { frames, rest: buffer.slice(cursor) };
    }

    function SessionX11Panel() {
      const [sessions, setSessions] = useState([]);
      const [sessionId, setSessionId] = useState('');
      const [frameUrl, setFrameUrl] = useState(null);
      const [status, setStatus] = useState('Loading sessions…');
      const [error, setError] = useState(null);
      const [loading, setLoading] = useState(false);
      const [paused, setPaused] = useState(false);
      const urlRef = useRef(null);
      const sessionIdRef = useRef('');

      useEffect(() => { sessionIdRef.current = sessionId; }, [sessionId]);

      useEffect(() => () => {
        if (urlRef.current) URL.revokeObjectURL(urlRef.current);
      }, []);

      async function loadSessions() {
        try {
          const data = await api('list', {});
          const rows = Array.isArray(data.sessions) ? data.sessions.filter((row) => row.status === 'running' && row.display !== null) : [];
          setSessions(rows);
          setError(null);
          if (rows.length === 0) {
            setSessionId('');
            setStatus('No running broker sessions with a display.');
            return;
          }
          const current = sessionIdRef.current;
          if (!current || !rows.some((row) => row.id === current)) {
            setSessionId(rows[0].id);
            setStatus(`Selected ${rows[0].id} (display :${rows[0].display}).`);
          } else {
            setStatus(`Found ${rows.length} running session${rows.length === 1 ? '' : 's'}.`);
          }
        } catch (err) {
          setError(err && err.message ? err.message : String(err));
          setStatus('Could not list broker sessions.');
        }
      }

      useEffect(() => {
        loadSessions();
        const timer = setInterval(loadSessions, 5000);
        return () => clearInterval(timer);
      }, []);

      useEffect(() => {
        if (!sessionId || paused) return undefined;
        const controller = new AbortController();
        let cancelled = false;
        const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

        async function publishFrame(jpeg) {
          const blob = new Blob([jpeg], { type: 'image/jpeg' });
          const url = URL.createObjectURL(blob);
          if (urlRef.current) URL.revokeObjectURL(urlRef.current);
          urlRef.current = url;
          setFrameUrl(url);
        }

        async function pump() {
          while (!cancelled && !controller.signal.aborted) {
            setLoading(true);
            try {
              const res = await fetch('api/session-x11/stream', {
                method: 'POST',
                headers: { 'content-type': 'application/json' },
                body: streamRequestBody(sessionId),
                credentials: 'same-origin',
                signal: controller.signal,
              });
              if (!res.ok) {
                let message = `Stream request failed (HTTP ${res.status})`;
                try {
                  const data = await res.json();
                  if (data && data.error && data.error.message) message = data.error.message;
                } catch { /* keep default */ }
                throw new Error(message);
              }
              if (!res.body || typeof res.body.getReader !== 'function') {
                const blob = await res.blob();
                if (blob.size) await publishFrame(await blob.arrayBuffer());
              } else {
                const reader = res.body.getReader();
                const decoder = new TextDecoder();
                let pending = '';
                for (;;) {
                  const { done, value } = await reader.read();
                  if (done) break;
                  if (cancelled) break;
                  pending += decoder.decode(value, { stream: true });
                  const parsed = takeMultipartFrames(pending);
                  pending = parsed.rest;
                  for (const jpeg of parsed.frames) {
                    await publishFrame(jpeg);
                  }
                }
              }
              setError(null);
              setStatus(`Live view of ${sessionId}.`);
            } catch (err) {
              if (cancelled || controller.signal.aborted || (err && err.name === 'AbortError')) break;
              setError(err && err.message ? err.message : String(err));
              setStatus('Stream interrupted; reconnecting…');
              await sleep(500);
            } finally {
              if (!cancelled) setLoading(false);
            }
          }
        }

        pump();
        return () => {
          cancelled = true;
          controller.abort();
        };
      }, [sessionId, paused]);

      const current = sessions.find((row) => row.id === sessionId) || null;

      return h('div', { style: s.root },
        h('div', { style: s.header },
          h('div', null,
            h('h2', { style: s.title }, 'X11 live'),
            h('p', { style: s.subtitle }, 'View-only live X11 frames from running agentosd broker sessions.'),
          ),
          h('div', { style: s.controls },
            h('label', { style: s.label, htmlFor: 'session-x11-live-select' }, 'Session'),
            h('select', {
              id: 'session-x11-live-select',
              style: s.select,
              value: sessionId,
              onChange: (event) => setSessionId(event.target.value),
            },
              sessions.length === 0
                ? h('option', { value: '' }, 'No running sessions')
                : sessions.map((row) => h('option', { key: row.id, value: row.id },
                  `${row.id}${row.label ? ` · ${row.label}` : ''} (display :${row.display})`)),
            ),
            h('button', { type: 'button', style: s.button, onClick: loadSessions }, 'Refresh'),
            h('button', { type: 'button', style: s.button, onClick: () => setPaused((value) => !value) }, paused ? 'Resume' : 'Pause'),
          ),
        ),
        h('div', { style: s.stage },
          frameUrl
            ? h('img', { src: frameUrl, alt: current ? `Live X11 view of ${current.id}` : 'Live X11 view', style: s.image })
            : h('div', { style: s.empty }, status),
        ),
        h('div', { style: s.status },
          current ? `${current.id} · display :${current.display}${current.label ? ` · ${current.label}` : ''}` : status,
          loading ? ' · updating…' : '',
          paused ? ' · paused' : '',
        ),
        error ? h('div', { style: s.error }, error) : null,
      );
    }

    return {
      inject: ['slots', 'locale', 'layout'],
      apply(ctx) {
        const t = (key, fallback) => {
          try {
            const bound = ctx.locale.bind('sessionX11Live');
            const value = bound(key);
            return typeof value === 'string' && value ? value : fallback;
          } catch {
            return fallback;
          }
        };
        ctx.effect(() => () => {
          try {
            if (ctx.layout.panelInfo.getSnapshot().activePanelId === PANEL_ID) {
              ctx.layout.selectPanel(null);
            }
          } catch { /* layout may be gone during teardown */ }
        }, 'session-x11-live: leave panel');

        ctx.effect(() => {
          const d1 = ctx.slots.inject('main', () => ctx.slots.register({
            name: 'main',
            key: PANEL_ID,
          }, SessionX11Panel));
          const d2 = ctx.slots.inject('sidebar.panellist', () => ctx.slots.register({
            name: 'sidebar.panellist',
            id: PANEL_ID,
            order: 40,
            label: () => t('navLabel', 'X11 live'),
          }, Icon));
          return () => {
            try { d1(); } catch { /* ignore */ }
            try { d2(); } catch { /* ignore */ }
          };
        }, 'session-x11-live: main panel + sidebar entry');
      },
    };
  },
});
