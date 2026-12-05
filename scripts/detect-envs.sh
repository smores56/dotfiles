#!/bin/sh
# Print this machine's mise environment set: macOS is the work laptop, Linux
# with a graphical session or Flatpak is a desktop, other Linux is a server.
# DOTFILES_ENVS overrides the inference. --save records the set in
# miserc.local.toml instead, which mise reads before any config so shells and
# shims, which never see -E, load the same mise.<env>.toml files, and the
# dotfile groups that set deploys in config.local.toml. --save exits 3 when it
# writes either, so the caller can ask for the rerun that applies the set.
# --check <envs> fails unless config.local.toml selects exactly the groups those
# environments deploy: mise applies every declared group when none is selected.
set -eu

checking=
check=
record=
case ${1-} in
    '') save= ;;
    --save) save=1 ;;
    --record-host) save=; record=1 ;;
    --check)
        [ $# -eq 2 ] || { printf 'usage: %s --check <envs>\n' "$0" >&2; exit 2; }
        save=
        checking=1
        check=$2
        ;;
    *)
        printf 'usage: %s [--save | --record-host | --check <envs>]\n' "$0" >&2
        exit 2
        ;;
esac

# Each environment with a directory of its own in the checkout is a dotfile group
# of the same name; home and sdlc are every machine's.
# The inference needs neither, so a bare run works without a HOME.
locate() {
    case $0 in */*) here=${0%/*} ;; *) here=. ;; esac
    root=$(CDPATH='' cd -- "$here/.." && pwd -P)
    config=${MISE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/mise}
    groups_file=$config/config.local.toml
}

# groups_for <comma-separated envs>: the groups, comma-separated.
groups_for() {
    out=home,sdlc
    old_ifs=$IFS
    IFS=,
    # Intentional splitting: the set is a comma-separated list.
    for env in $1; do
        [ -n "$env" ] && [ "$env" != home ] && [ -d "$root/$env" ] && out=$out,$env
    done
    IFS=$old_ifs
    printf '%s\n' "$out"
}

# as_set <comma-separated names>: the same names sorted, so lists compare as sets.
as_set() {
    printf '%s\n' "$1" | tr ',' '\n' | sort -u | paste -sd, -
}

# quoted <comma-separated names>: "a", "b" as a TOML array body.
quoted() {
    printf '%s\n' "$1" | sed 's/,/", "/g; s/^/"/; s/$/"/'
}

# The list in config.local.toml's [bootstrap] table, comma-separated; empty when
# the file or the key is missing. Only a one-line array is read.
current_groups() {
    [ -f "$groups_file" ] || return 0
    awk '
        /^[[:space:]]*\[/ { inb = ($0 ~ /^[[:space:]]*\[bootstrap\][[:space:]]*(#.*)?$/) }
        inb && /^[[:space:]]*dotfile_groups[[:space:]]*=/ { print; exit }
    ' "$groups_file" | sed 's/^[^[]*\[//; s/\].*$//; s/[" ]//g'
}

# The value under [vars] in config.local.toml, unquoted; empty when absent.
current_var() {
    [ -f "$groups_file" ] || return 0
    awk -v key="$1" '
        /^[[:space:]]*\[/ { inv = ($0 ~ /^[[:space:]]*\[[[:space:]]*"?vars"?[[:space:]]*\][[:space:]]*(#.*)?$/); next }
        !inv { next }
        $0 ~ "^[[:space:]]*" key "[[:space:]]*=" {
            sub(/^[^=]*=[[:space:]]*/, "")
            sub(/[[:space:]]*#.*$/, "")
            gsub(/^"|"[[:space:]]*$/, "")
            print; exit
        }
    ' "$groups_file"
}

# A session name is also a TOML string, so refuse anything that would need
# escaping or that a session would not take.
valid_machine_name() {
    case $1 in
    '' | *[!A-Za-z0-9._-]*) return 1 ;;
    esac
}

# The stable per-machine name: macOS's kernel hostname follows DHCP/rDNS, so
# the Bonjour LocalHostName is the one that does not change between boots.
# scutil lives in /usr/sbin, which a minimal PATH can omit.
machine_name() {
    case $(uname -s) in
    Darwin)
        name=$(scutil --get LocalHostName 2>/dev/null) ||
            name=$(/usr/sbin/scutil --get LocalHostName 2>/dev/null) ||
            name=
        [ -n "$name" ] || name=$(hostname -s 2>/dev/null) || name=$(uname -n)
        ;;
    *) name=$(hostname -s 2>/dev/null) || name=$(uname -n) ;;
    esac
    valid_machine_name "$name" || return 1
    printf '%s\n' "$name"
}

# A `vars` declared inline (`vars = {...}`) or as a dotted key (`vars.x = ...`)
# cannot be extended by the table rewrite; refuse instead of writing a second
# [vars] table, which mise would reject for every command.
has_inline_vars() {
    [ -f "$1" ] || return 1
    awk '
        /^[[:space:]]*\[/ { table = 1 }
        !table && /^[[:space:]]*"?vars"?[[:space:]]*=/ { found = 1 }
        !table && /^[[:space:]]*"?vars"?[[:space:]]*\./ { found = 1 }
        END { exit !found }
    ' "$1"
}

# record_hostname <name>: write vars.hostname into the machine layer unless it
# is already right. Returns nonzero when the file cannot take the key; the
# caller decides whether that is fatal or just leaves the session unnamed.
record_hostname() {
    [ "$(current_var hostname)" = "$1" ] && return 0
    if has_inline_vars "$groups_file"; then
        printf 'detect-envs: %s declares vars inline or as dotted keys; use a [vars] table so the machine name can be recorded\n' \
            "$groups_file" >&2
        return 1
    fi
    line="hostname = \"$1\""
    tmp=$(mktemp "$groups_file.XXXXXX") || return 1
    {
        if [ -f "$groups_file" ]; then
            awk -v line="$line" '
                /^[[:space:]]*\[/ {
                    inv = ($0 ~ /^[[:space:]]*\[[[:space:]]*"?vars"?[[:space:]]*\][[:space:]]*(#.*)?$/)
                    print
                    if (inv && !done) { print line; done = 1 }
                    next
                }
                inv && /^[[:space:]]*hostname[[:space:]]*=/ { next }
                { print }
                END {
                    if (!done) {
                        if (NR > 0) print ""
                        print "[vars]"
                        print line
                    }
                }
            ' "$groups_file"
        else
            printf '[vars]\n%s\n' "$line"
        fi
    } >"$tmp" || { rm -f "$tmp"; tmp=; return 1; }
    mv -f "$tmp" "$groups_file" || { rm -f "$tmp"; tmp=; return 1; }
    tmp=
    hostname_written=1
}

if [ -n "$checking" ]; then
    locate
    want=$(groups_for "$check")
    have=$(current_groups)
    [ -n "$have" ] && [ "$(as_set "$have")" = "$(as_set "$want")" ] && exit 0
    if [ -z "$have" ]; then
        printf 'detect-envs: %s has no dotfile_groups, so every group would deploy; run sh %s --save\n' \
            "$groups_file" "$root/scripts/detect-envs.sh" >&2
    else
        printf 'detect-envs: %s selects [%s] but the environments need [%s]; run sh %s --save\n' \
            "$groups_file" "$(printf '%s' "$have" | sed 's/,/, /g')" \
            "$(printf '%s' "$want" | sed 's/,/, /g')" "$root/scripts/detect-envs.sh" >&2
    fi
    exit 1
fi

# The pre-dotfiles hook runs this around mise dot apply, so an existing machine
# records the hostname without a manual --save. mise re-reads the config after
# the hook, so the same apply renders the name. A machine whose config cannot
# take the key, or whose name is unusable, is left unnamed rather than failed.
if [ -n "$record" ]; then
    locate
    mkdir -p "$config" || exit 1
    name=$(machine_name) || name=
    if [ -z "$name" ]; then
        printf 'detect-envs: no usable host name; leaving vars.hostname alone\n' >&2
        exit 0
    fi
    tmp=
    trap 'rm -f "$tmp"' 0 1 2 15
    record_hostname "$name" || printf 'detect-envs: leaving vars.hostname alone\n' >&2
    exit 0
fi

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
locate

# The selection is a top-level `env` key. A table of the same name holds
# environment variables, and TOML forbids both, so a file that has one needs the
# other moved out before a selection can be recorded.
selection() {
    awk '
        /^[[:space:]]*\[/ { table = 1 }
        !table && /^[[:space:]]*env[[:space:]]*=/ { print; exit }
    ' "$1" | sed 's/^[^[]*\[//; s/\].*$//; s/[" ]//g'
}

has_env_table() {
    awk '
        /^[[:space:]]*\[\[?[[:space:]]*env([[:space:].]|\])/ { found = 1 }
        END { exit !found }
    ' "$1"
}

# `mise bootstrap --save-env` writes this file; the pre-dotfiles hook reaches a
# bootstrap that skipped it (an --adopt or a hand run), because a machine with no
# selection leaves every env-specific tool as a shim that fails at exec.
file=$config/miserc.local.toml
saved=
if [ -f "$file" ]; then
    saved=$(selection "$file")
    if [ -z "$saved" ] && has_env_table "$file"; then
        printf 'detect-envs: %s has an [env] table; move it to config.local.toml so the selection can be recorded\n' "$file" >&2
        exit 1
    fi
fi

mkdir -p "$config" || exit 1
tmp=
trap 'rm -f "$tmp"' 0 1 2 15
changed=
hostname_written=

# Validate the name before any write, so a bad one cannot leave a half-saved
# machine behind.
name=$(machine_name) || name=
if [ -z "$name" ]; then
    printf 'detect-envs: cannot determine a usable host name\n' >&2
    exit 1
fi

if [ -z "$saved" ]; then
    list=$(quoted "$envs")
    if [ -z "$envs" ]; then
        printf 'detect-envs: the environment set is empty\n' >&2
        exit 1
    fi
    tmp=$(mktemp "$file.XXXXXX") || exit 1
    # Top-level keys are valid above the file's own tables, and mise keeps them.
    {
        printf 'env = [%s]\n' "$list"
        if [ -f "$file" ]; then
            cat "$file"
        fi
    } >"$tmp" || exit 1
    mv -f "$tmp" "$file" || exit 1
    tmp=
    saved=$envs
    changed=1
fi

# The groups follow the saved set, which a machine's own file may differ from
# the inference on. A one-line key in [bootstrap] is replaced, the rest kept.
if [ "$(current_groups)" != "$(groups_for "$saved")" ]; then
    line="dotfile_groups = [$(quoted "$(groups_for "$saved")")]"
    tmp=$(mktemp "$groups_file.XXXXXX") || exit 1
    {
        if [ -f "$groups_file" ]; then
            awk -v line="$line" '
                BEGIN { hdr = 0 }
                /^[[:space:]]*\[/ {
                    inb = ($0 ~ /^[[:space:]]*\[bootstrap\][[:space:]]*(#.*)?$/)
                    print
                    if (inb) { hdr = 1; print line }
                    next
                }
                inb && /^[[:space:]]*dotfile_groups[[:space:]]*=/ { next }
                { print }
                END { if (!hdr) { if (NR > 0) print ""; print "[bootstrap]"; print line } }
            ' "$groups_file"
        else
            printf '[bootstrap]\n%s\n' "$line"
        fi
    } >"$tmp" || exit 1
    mv -f "$tmp" "$groups_file" || exit 1
    tmp=
    changed=1
fi

# The zellij template names the machine's one constant session after this var,
# so a bare `zellij` lands in the session the launcher creates. It lives in the
# machine layer because a template cannot compute it: exec() is banned there.
record_hostname "$name" || exit 1
[ -z "$hostname_written" ] || changed=1
trap - 0 1 2 15
[ -z "$changed" ] || exit 3
exit 0
