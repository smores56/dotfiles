#!/bin/sh
# Print this machine's mise environment set: macOS is the work laptop, Linux
# with a graphical session or Flatpak is a desktop, other Linux is a server.
# DOTFILES_ENVS overrides the inference. --save records the set in
# miserc.local.toml instead, which mise reads before any config so shells and
# shims, which never see -E, load the same mise.<env>.toml files. --save exits 3
# when it writes, so the caller can ask for the rerun that applies the set.
set -eu

case ${1-} in
    '') save= ;;
    --save) save=1 ;;
    *)
        printf 'usage: %s [--save]\n' "$0" >&2
        exit 2
        ;;
esac

# A configured display manager, a live display, or Flatpak marks a desktop.
# The default target does not: headless cloud images ship graphical.target.
graphical() {
    command -v flatpak >/dev/null 2>&1 && return 0
    [ -n "${DISPLAY-}${WAYLAND_DISPLAY-}" ] && return 0
    command -v systemctl >/dev/null 2>&1 \
        && systemctl is-enabled --quiet display-manager.service 2>/dev/null
}

if [ -n "${DOTFILES_ENVS-}" ]; then
    envs=$DOTFILES_ENVS
else
    case $(uname -s) in
        Darwin)
            envs='desktop,work'
            ;;
        Linux)
            if graphical; then
                envs='desktop,identity'
            else
                envs='identity'
            fi
            ;;
        *)
            printf 'detect-envs: unsupported system %s\n' "$(uname -s)" >&2
            exit 1
            ;;
    esac
fi

if [ -z "$save" ]; then
    printf '%s\n' "$envs"
    exit 0
fi

# The selection is a top-level `env` key. A table of the same name holds
# environment variables, and TOML forbids both, so a file that has one needs the
# other moved out before a selection can be recorded.
has_selection() {
    awk '
        /^[[:space:]]*\[/ { table = 1 }
        !table && /^[[:space:]]*env[[:space:]]*=/ { found = 1 }
        END { exit !found }
    ' "$1"
}

has_env_table() {
    awk '
        /^[[:space:]]*\[\[?[[:space:]]*env([[:space:].]|\])/ { found = 1 }
        END { exit !found }
    ' "$1"
}

# `mise bootstrap --save-env` writes this file; the final hook reaches a
# bootstrap that skipped it (an --adopt or a hand run), because a machine with no
# selection leaves every env-specific tool as a shim that fails at exec.
config=${MISE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/mise}
file=$config/miserc.local.toml
if [ -f "$file" ]; then
    has_selection "$file" && exit 0
    if has_env_table "$file"; then
        printf 'detect-envs: %s has an [env] table; move it to config.local.toml so the selection can be recorded\n' "$file" >&2
        exit 1
    fi
fi

list=
old_ifs=$IFS
IFS=,
# Intentional splitting: the set is a comma-separated list.
for env in $envs; do
    [ -n "$env" ] || continue
    list=${list:+$list, }"\"$env\""
done
IFS=$old_ifs
if [ -z "$list" ]; then
    printf 'detect-envs: the environment set is empty\n' >&2
    exit 1
fi

mkdir -p "$config" || exit 1
tmp=$(mktemp "$file.XXXXXX") || exit 1
trap 'rm -f "$tmp"' 0 1 2 15
# Top-level keys are valid above the file's own tables, and mise keeps them.
{
    printf 'env = [%s]\n' "$list"
    if [ -f "$file" ]; then
        cat "$file"
    fi
} >"$tmp" || exit 1
mv -f "$tmp" "$file" || exit 1
trap - 0 1 2 15
exit 3
