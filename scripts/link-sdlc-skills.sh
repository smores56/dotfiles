#!/bin/sh
# Link the agent skill directories to the ai-sdlc checkout. The CLI and the
# skills live in smores56/ai-sdlc; the dotfiles only carry the launcher and this
# link step.
#
# `~/.agents/skills` is every machine's; `~/.claude/skills` is the work profile's
# alone (Claude Code runs only there), so the script follows MISE_ENV.
#
# The checkout is optional on a fresh machine: without it the script says where
# to clone it and exits 0, so a bootstrap does not fail on a repository the user
# has not needed yet.
set -eu

if [ -z "${SDLC_CHECKOUT:-}" ] && [ -r "$HOME/.config/shell/env.sh" ]; then
    # The shell env owns the per-machine path (the work Mac overrides it).
    # shellcheck source=/dev/null
    . "$HOME/.config/shell/env.sh"
fi
checkout=${SDLC_CHECKOUT:-$HOME/Repos/github.com/smores56/ai-sdlc}

if [ ! -d "$checkout/skills" ]; then
    printf 'link-sdlc-skills: %s/skills is missing; run gc smores56/ai-sdlc\n' "$checkout" >&2
    exit 0
fi

claude=false
case ",${MISE_ENV-}," in
    *,work,*) claude=true ;;
esac

# The old group linked the skills one by one; --prune removes those links, but a
# leftover empty directory would stop `ln -s` from replacing it with the one
# link that now points at the checkout.
checkdirs="$HOME/.agents/skills"
$claude && checkdirs="$checkdirs $HOME/.claude/skills"
for dest in $checkdirs; do
    if [ -d "$dest" ] && [ ! -L "$dest" ]; then
        rmdir "$dest" 2>/dev/null || {
            printf 'link-sdlc-skills: %s is a non-empty directory; remove it and re-run bootstrap\n' "$dest" >&2
            exit 1
        }
    fi
done

install -d "$HOME/.agents"
ln -sfn "$checkout/skills" "$HOME/.agents/skills"
if $claude; then
    install -d "$HOME/.claude"
    ln -sfn "$checkout/skills" "$HOME/.claude/skills"
fi
