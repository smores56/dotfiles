# Agent teams

- Use the Ensemble `team_*` tools for parallel work.
- Spawn teammates with `worktree: false` unless I explicitly ask for isolation; this machine uses one shared working directory.
- Keep the shared task board current. Teammates should message the lead on completion or when blocked; do not poll for status.
- When a team starts or changes shape, tell me the roster and that the live dashboard is in the Ensemble side panel (`/ensemble` or the + menu).

## Browse

- When you open a browse tab, pass `keepVisible: true` so the agent's current page is the active browser tab; the Umbriel tab title and content then follow it.

## Questions
- Use the `question` tool, never `<question>` markup.
