---
name: browser
description: Drive the headless Chromium on smortress — navigate, click, type, screenshot, extract text. Use when a task needs a rendered page, JS, logins, or a screenshot; webfetch alone is not enough.
---

# browser

A headless Chromium runs as a **system Podman Quadlet** on smortress and exposes
CDP on `127.0.0.1:9222`. Drive it with **`agent-browser`** (a 22 MB static Rust
CLI). `agent-browser` never launches its own browser here — it attaches to the
container, so screenshots, cookies and logins are shared between calls.

## The service

```bash
systemctl status browser     # active = CDP on 127.0.0.1:9222 (needs sudo)
podman logs browser          # Chromium's stderr
curl -s 127.0.0.1:9222/json/version
```

The unit is `hosts/server/units/quadlet/browser.container` in the `homelab` repo
and reaches `/usr/share/containers/systemd/browser.container` as part of the
runtime sysext, so a change ships by merging, publishing the sysext, then
`sudo systemctl start sysext-update.service` and `sudo systemctl daemon-reload` on
the host. The image is `ghcr.io/smores56/homelab/browser:latest` (upstream
`docker.io/chromedp/headless-shell`, `AutoUpdate=registry`).

Two things the unit carries for CJK, and why: the image ships DejaVu and no
fontconfig default, so the fonts directory is bind-mounted read-only
(`Volume=/usr/share/fonts/google-noto-sans-cjk-vf-fonts:...`). The font itself
arrives via the same sysext (`google-noto-sans-cjk-vf-fonts` in
`hosts/server/sysext/packages.txt`). **Never bind a single file** under
`/usr/share`: Podman refuses the mount when the path is absent, and the container
crash-loops. A missing directory mounts empty instead.

The profile is container-local and there is no state dataset, so a container
restart forgets cookies and logins.

## Usage

Set the endpoint once per shell, or pass `--cdp http://127.0.0.1:9222`:

```bash
export AGENT_BROWSER_CDP=http://127.0.0.1:9222

agent-browser open https://example.com
agent-browser snapshot -i            # accessibility tree with refs, e.g. [ref=e1]
agent-browser click e1               # refs, not CSS
agent-browser fill e2 "query"        # also: type, press, select, check, hover, scroll
agent-browser screenshot out.png     # --full for the whole page
agent-browser set viewport 412 900 2 # phone-sized shots
agent-browser pdf out.pdf
agent-browser console                # also: errors, network, vitals, trace start/stop
agent-browser close                  # closes the tab session, not the service
```

Each call exits quickly; state (current page, refs) lives in a small daemon per
session. Refs expire after navigation — re-run `snapshot -i`.

## In OpenCode

`opencode.json` registers `agent-browser mcp` as a local MCP server named
`browser` (33 tools, `AGENT_BROWSER_CDP` set, `protocol: legacy`). Those tools
execute server-side, so they work from any client, including the phone.
Registry changes need an OpenCode server restart to appear.

## Fallback: Playwright

`browser` on PATH is a thin Playwright CLI, useful for Python-level scripting or
when a task needs multi-context/tracing features:

```bash
browser shot https://example.com out.png --width 1280 --height 900
browser run <<'PY'
page.goto("https://example.com")
print(page.title())
PY
```

To use the shared browser instead of launching its own, attach in Python:
`p.chromium.connect_over_cdp("http://127.0.0.1:9222")`.

## Upgrading

- agent-browser: replace `~/.local/bin/agent-browser` with a new pinned release
  (`github.com/vercel-labs/agent-browser/releases`). It is pre-1.0 — pin, and
  smoke-test `open` + `snapshot -i` + `screenshot` after any bump.
- Chromium: bump the pinned tag in `scripts/quadlet-images.sh` (the mirror job
  pushes `ghcr.io/smores56/homelab/browser:latest`), then let
  `AutoUpdate=registry` pull it or `sudo systemctl restart browser`.
- Missing libs in the fallback: `browser doctor`, then re-download the RPMs into
  `~/.local/share/webdriver/lib`.

## Known blocks from this host

- Google `/search` → `google.com/sorry` captcha; homepage and doodles are fine.
- DuckDuckGo `html.duckduckgo.com` renders an interstitial from here; Bing works.
- For finding pages prefer the `websearch` tool, then open the URL here.
- The container runs software WebGL only (no GPU); WebGL-heavy pages log a
  deprecation warning but still render.
