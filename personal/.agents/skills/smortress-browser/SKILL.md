---
name: smortress-browser
description: Drive the headless Chromium on smortress — navigate, click, type, screenshot, extract text. Use when a task needs a rendered page, JS, logins, or a screenshot; webfetch alone is not enough.
---

# browser

A headless Chromium runs as a user service on smortress and exposes CDP on
`127.0.0.1:9222`. Drive it with **`agent-browser`** (a 22 MB static Rust CLI).
`agent-browser` never launches its own browser here — it attaches to the service,
so screenshots, cookies and logins are shared between calls.

## The service

```bash
systemctl --user status chromium-cdp     # active = CDP on 127.0.0.1:9222
systemctl --user restart chromium-cdp    # after changing its unit
```

`~/.config/systemd/user/chromium-cdp.service` runs
`~/.local/share/chromium-cdp/chrome-linux64/chrome` with
`LD_LIBRARY_PATH=~/.local/share/webdriver/lib` (this immutable OS lacks the
X/GTK/audio libs Chromium links against). `linger` is on, so it starts at boot.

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
- Chromium: copy a newer `~/.cache/ms-playwright/chromium-*/chrome-linux64` to
  `~/.local/share/chromium-cdp/`, update the unit's path, restart the service.
- Missing libs after an OS update: `browser doctor`, then re-download the RPMs
  (see the comment in the service file).

## Known blocks from this host

- Google `/search` → `google.com/sorry` captcha; homepage and doodles are fine.
- DuckDuckGo lite/html endpoints error out. Brave Search and Bing work.
- For finding pages prefer the `websearch` tool, then open the URL here.
