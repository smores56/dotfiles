# sdlc launcher

The CLI, `flow`, the tests and the agent skills live in
[`smores56/ai-sdlc`](https://github.com/smores56/ai-sdlc); the GitHub issues it
still reads are in `smores56/sdlc`. This directory only holds the
`~/.local/bin/sdlc` launcher.

The launcher runs `$SDLC_CHECKOUT/sdlc_issues.py`; `SDLC_CHECKOUT` defaults to
`/srv/git/github.com/smores56/ai-sdlc` on personal Linux and is set to the work
clone in `work/.config/shell/env.d/30-work.sh`. `scripts/link-sdlc-skills.sh`
links `~/.agents/skills` and `~/.claude/skills` to the same checkout's
`skills/` directory during bootstrap; without the checkout it leaves them alone
and the launcher says where to clone it.

The `sdlc` mise task uses the same checkout for the file-registry drift check.
