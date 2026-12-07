# sdlc launcher

The CLI, `flow`, the tests and the agent skills live in
[`smores56/ai-sdlc`](https://github.com/smores56/ai-sdlc); the issue ledger is
the state tree, [`smores56/ai-sdlc-state`](https://github.com/smores56/ai-sdlc-state),
named by `SDLC_REPO`. This directory only holds the `~/.local/bin/sdlc` launcher.

The launcher runs `$SDLC_CHECKOUT/sdlc_issues.py`; `SDLC_CHECKOUT` defaults to
the personal `ai-sdlc` clone at `/srv/git/github.com/smores56/ai-sdlc` and the
work clone is `$HOME/Blitzy/ai-sdlc`, set in
`work/.config/shell/env.d/30-work.sh`. `scripts/link-sdlc-skills.sh` links
`~/.agents/skills` and `~/.claude/skills` to the same checkout's `skills/`
directory during bootstrap; without the checkout it leaves them alone and the
launcher says where to clone it.
