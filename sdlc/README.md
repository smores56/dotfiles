# sdlc

The sdlc CLI and the phase skills every agent loads. The registry
(`$SDLC_REPO`, default `smores56/sdlc`) holds one issue per feature: Design and
Plan in the body, tasks as sub-issues, approval as a label plus a design-hash
comment. The CLI keeps no local state.

`sdlc_issues.py` is stdlib-only Python 3.11+. The dotfiles base environment
links it to `~/.local/bin/sdlc`; re-apply the dotfiles after changing it.
Elsewhere, `uv tool install .` (or `pipx install .`) builds the same console
script from `pyproject.toml`.

```text
sdlc list [--all] [--repo OWNER/REPO] [--format human|path|json]
sdlc show FEATURE                   # body + comment thread
sdlc status FEATURE                 # design hash, approval, task counts
sdlc next [FEATURE]                 # next ready task, or the blocker
sdlc approve FEATURE [--yes]        # human gate: label + hash comment
sdlc new SLUG --repo OWNER/REPO     # create the feature issue
sdlc task add FEATURE TITLE [--needs T1,T2|10,12]
sdlc task edit ISSUE [--needs T1,T2|10,12] [--title TITLE]
sdlc task start|done|cancel ISSUE
sdlc complete|cancel FEATURE
sdlc tui                            # persistent fzf dashboard over open features
sdlc review FEATURE [--dry-run]     # revdiff review -> issue comment
sdlc comment FEATURE                # comment in $EDITOR
```

## Interactive dashboard (`sdlc tui`)

`sdlc tui` opens one fzf session over a single GraphQL snapshot. Features sit at
the bottom with the detail preview above: approval state and hashes, every
task's state, and ready/blocked counts. `enter` opens a feature's tasks, `esc`
returns, and `ctrl-r` re-reads the registry. The session keeps no state after
it exits, and agents keep using the non-interactive commands.

| Key | Action |
| --- | --- |
| `enter` / `esc` | open a feature's tasks / back (or quit) |
| `ctrl-r` | re-snapshot and reload |
| `alt-s` | `sdlc show` (paged body; task detail in the task view) |
| `alt-n` | `sdlc next` (next ready task) |
| `alt-a` | `sdlc approve` (live-hash prompt, TTY only) |
| `alt-c` | `sdlc complete` (confirms; refuses open tasks) |
| `alt-x` | `sdlc cancel` (confirms) |
| `alt-v` | `sdlc review` (revdiff → comment) |
| `alt-t` | `sdlc task start` |
| `alt-e` | `sdlc task done` (confirms; closes it) |
| `alt-g` | `sdlc task cancel` (confirms) |
| `alt-o` | open the issue in a browser |

Feature-scope keys are refused in the task view and task-scope keys in the
feature view. The dashboard needs a recent fzf (0.75 verified) for `--id-nth`,
`--track`, `transform`, and `transform-header`. On macOS Terminal.app, enable
*Use Option as Meta* (Settings → Profiles → Keyboard) so the `alt-` keys reach
fzf.

The snapshot caps at 100 open features, 100 sub-issues per feature, 20 blockers
per task, and the last 100 comments. A task with more than 20 blockers can read
`ready` here and `blocked` in `sdlc status`; `ctrl-r` is the recovery for a
label write that has not reached the search index yet.

## Tests

```sh
python3 -m unittest discover -s tests
```
