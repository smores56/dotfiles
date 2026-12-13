---
name: browser
description: Drive the headless Chromium on smortress with agent-browser — rendered pages, JS, logins, screenshots. Use when webfetch is not enough.
---

`AGENT_BROWSER_CDP` points at the running browser container; do not launch another browser.

    agent-browser open <url>
    agent-browser snapshot -i        # refs like [ref=e1]
    agent-browser click @e1          # also fill @e2 "text", press, select
    agent-browser get url            # verify, then re-snapshot
    agent-browser close

`agent-browser --help` or `agent-browser <command> --help` has the rest.
Google `/search` and `html.duckduckgo.com` captcha from this host; prefer `websearch`, then open the URL.
