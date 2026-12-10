## Browse

- When you open a browse tab, pass `keepVisible: true` so the agent's current page is the active browser tab; the Umbriel tab title and content then follow it.

## Tool output

- Keep results small: `head`/`tail`, `rg -l`, `jq` filters, `sed -n`; never dump a whole file or log.
- In `execute`, return only the needed summary or slice, not raw tool output.
- For web research, fetch and extract in `execute`; avoid whole-page `webfetch` unless needed.
- If a result is truncated, read only the section you need.

## Questions
- Use the `question` tool, never `<question>` markup.
