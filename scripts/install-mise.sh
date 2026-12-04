#!/bin/sh
# Install or upgrade mise and bootstrap the dotfiles checkout at the latest main:
# under /srv/git on the Linux machines, ~/.local/state/dotfiles on the work Mac.
# mise links ~/.config/mise to its global/, so later commands run from anywhere.
# The login shell is skipped (so extra args cannot use `--only`) because chsh
# prompts; run `mise bootstrap --only user` afterwards.
#
# usage: [DOTFILES_ENVS=...] install-mise.sh [extra bootstrap args...]
set -eu

REPO_URL=https://github.com/smores56/dotfiles.git
case $(uname -s) in
    Darwin) CHECKOUT=${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles ;;
    *) CHECKOUT=/srv/git/github.com/smores56/dotfiles ;;
esac

die() { printf 'install-mise: %s\n' "$*" >&2; exit 1; }

envs=$(sh "$(dirname "$0")/detect-envs.sh") || die "could not infer the machine set"
[ -n "$envs" ] || die "the inferred machine set is empty; set DOTFILES_ENVS"

mise=$HOME/.local/bin/mise
# An empty MISE_VERSION resolves the latest stable release with a checksum; 0s
# removes the 24-hour release-age delay.
curl -fsSL --proto '=https' --tlsv1.2 https://mise.run \
    | MISE_VERSION='' MISE_MINIMUM_RELEASE_AGE=0s MISE_INSTALL_HELP=0 sh \
    || die "the official mise installer failed"
[ -x "$mise" ] || die "the official installer did not write $mise"
printf 'install-mise: %s for %s\n' "$("$mise" --version)" "$envs"

# The `bootstrap` task's dependencies call `mise` by name (the cbonsai build),
# and a fresh account has not sourced the shell env that puts ~/.local/bin on
# PATH yet, so the task runner's shell would not find it.
PATH=$HOME/.local/bin:$PATH
export PATH

# The first run only clones the checkout and links ~/.config/mise to its global/:
# the environments and dotfile groups are saved there before anything deploys,
# because the pre-dotfiles hook refuses to deploy without them.
"$mise" bootstrap \
    --from "$REPO_URL" --from-dir "$CHECKOUT" --config-dir global \
    --only files --update --yes
status=0
DOTFILES_ENVS=$envs sh "$(dirname "$0")/detect-envs.sh" --save || status=$?
# 3 is "wrote the selection", which is what a fresh machine needs.
[ "$status" -eq 0 ] || [ "$status" -eq 3 ] \
    || die "could not save the machine set (detect-envs.sh exited $status)"
"$mise" bootstrap -E "$envs" --skip user --yes "$@"
