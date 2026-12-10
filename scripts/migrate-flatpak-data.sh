#!/bin/sh
# Move Flatpak user profiles to the paths the native apps read, before the
# Flatpaks are removed. The native file always wins: an existing destination is
# never overwritten, and the migration only fills in what is missing. --apply
# records every file and directory it creates, so --restore can undo it.
#
#   scripts/migrate-flatpak-data.sh             # show what would be copied
#   scripts/migrate-flatpak-data.sh --apply     # copy missing files
#   scripts/migrate-flatpak-data.sh --restore   # remove the last apply
#
# Obsidian vaults opened through the Flatpak document portal live under
# /run/user/<uid>/doc/<token>/; the real path is found by matching the vault
# directory name and rewriting obsidian.json on the copy.
set -eu

usage() {
    printf 'usage: %s [--apply|--restore]\n' "$0" >&2
}

mode=plan
case ${1:-} in
    '') ;;
    --apply) mode=apply ;;
    --restore) mode=restore ;;
    -h | --help) usage; exit 0 ;;
    *)
        usage
        exit 2
        ;;
esac

app_root=${FLATPAK_DATA_ROOT:-$HOME/.var/app}
state=${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/flatpak-migration

# The user Flatpaks this desktop is leaving. Each app's XDG config, data and
# state directories map to the same place a native app reads them.
apps='
md.obsidian.Obsidian
com.discordapp.Discord
org.gimp.GIMP
org.kde.krita
org.videolan.VLC
com.transmissionbt.Transmission
org.kde.dolphin
org.mozilla.thunderbird_esr
com.valvesoftware.Steam
'

manifest=
copied=0
kept=0

record_file() {
    if [ "$mode" = apply ]; then
        mkdir -p "${1%/*}"
        cp -a "$2" "$1"
        printf 'f\t%s\n' "$1" >>"$manifest"
    else
        printf 'copy %s\n' "$1"
    fi
    copied=$((copied + 1))
}

record_dir() {
    if [ "$mode" = apply ]; then
        mkdir -p "$1"
        printf 'd\t%s\n' "$1" >>"$manifest"
    fi
}

# A Flatpak's config directory also carries placeholders for the host's GTK
# theme and user dirs. Those belong to the desktop, not the app, so they do not
# migrate; neither does an app's cache, crash reports or logs.
skip_rel() {
    case $1 in
        gtk-2.0 | gtk-2.0/* | gtk-3.0 | gtk-3.0/* | gtk-4.0 | gtk-4.0/*)
            return 0 ;;
        glib-2.0 | glib-2.0/* | user-dirs.dirs | kdeglobals)
            return 0 ;;
        cache | cache/* | *.lock)
            return 0 ;;
        */Cache | */Cache/* | */Code\ Cache | */Code\ Cache/*)
            return 0 ;;
        */GPUCache | */GPUCache/* | */GPUPersistentCache | */GPUPersistentCache/*)
            return 0 ;;
        */Dawn*Cache | */Dawn*Cache/* | */blob_storage | */blob_storage/*)
            return 0 ;;
        */Crashpad | */Crashpad/* | */Crash\ Reports | */Crash\ Reports/*)
            return 0 ;;
        */logs | */logs/*)
            return 0 ;;
    esac
    return 1
}

copy_missing() {
    src=$1
    dst=$2
    [ -d "$src" ] || return 0
    list=$(mktemp)
    find "$src" -mindepth 1 >"$list"
    while IFS= read -r path; do
        rel=${path#"$src"/}
        skip_rel "$rel" && continue
        target=$dst/$rel
        if [ -L "$path" ]; then
            if [ -e "$target" ] || [ -L "$target" ]; then
                kept=$((kept + 1))
                continue
            fi
            record_file "$target" "$path"
        elif [ -d "$path" ]; then
            [ -d "$target" ] && continue
            record_dir "$target"
        else
            if [ -e "$target" ]; then
                kept=$((kept + 1))
                continue
            fi
            record_file "$target" "$path"
        fi
    done <"$list"
    rm -f "$list"
}

rewrite_obsidian() {
    json=$HOME/.config/obsidian/obsidian.json
    [ -f "$json" ] || return 0
    if [ "$mode" = plan ]; then
        grep -q '"/run/user/\|"/var/srv/files/' "$json" 2>/dev/null \
            && printf 'rewrite %s (portal vault paths)\n' "$json"
        return 0
    fi
    /usr/bin/python3 - "$json" "$HOME" <<'PY'
import json
import os
import sys

path, home = sys.argv[1], sys.argv[2]
try:
    with open(path, encoding="utf-8") as source:
        document = json.load(source)
except (OSError, ValueError) as error:
    print(f"obsidian: leaving {path} alone: {error}", file=sys.stderr)
    sys.exit(0)

prune = {".var", ".cache", ".local", ".git", "node_modules", ".thunderbird"}
changed = []
for vault in document.get("vaults", {}).values():
    old = vault.get("path", "")
    if not (old.startswith("/run/user/") or old.startswith("/var/srv/files/")):
        continue
    name = os.path.basename(old.rstrip("/"))
    found = []
    for root, dirs, _ in os.walk(home):
        depth = root[len(home):].count(os.sep)
        dirs[:] = [entry for entry in dirs if entry not in prune]
        if depth >= 5:
            dirs[:] = []
        if ".obsidian" in dirs and os.path.basename(root) == name:
            found.append(root)
    if len(found) == 1:
        vault["path"] = found[0]
        changed.append((old, found[0]))
    elif found:
        print(
            f"obsidian: {old} matches {len(found)} directories; leaving it alone",
            file=sys.stderr,
        )
    else:
        print(f"obsidian: no native directory for {old}", file=sys.stderr)

if changed:
    temporary = path + ".tmp"
    with open(temporary, "w", encoding="utf-8") as target:
        json.dump(document, target, separators=(",", ":"))
        target.write("\n")
    os.replace(temporary, path)
    for old, new in changed:
        print(f"rewrote {old} -> {new}")
PY
}

restore() {
    [ -n "$(cat "$state/latest" 2>/dev/null)" ] || {
        printf 'migrate-flatpak-data: no --apply record in %s\n' "$state" >&2
        exit 1
    }
    latest=$state/$(cat "$state/latest")
    [ -f "$latest" ] || {
        printf 'migrate-flatpak-data: %s is missing\n' "$latest" >&2
        exit 1
    }
    reversed=$(mktemp)
    tac "$latest" >"$reversed"
    removed=0
    while IFS="$(printf '\t')" read -r kind path; do
        case $kind in
            f)
                if rm -f "$path"; then
                    removed=$((removed + 1))
                fi
                ;;
            d)
                rmdir "$path" 2>/dev/null || true
                ;;
        esac
    done <"$reversed"
    rm -f "$reversed" "$latest" "$state/latest"
    printf 'removed %s migrated file(s)\n' "$removed"
}

if [ "$mode" = restore ]; then
    restore
    exit 0
fi

if [ "$mode" = apply ]; then
    mkdir -p "$state"
    stamp=$(date +%Y%m%dT%H%M%S)
    manifest=$state/created-$stamp.txt
    : >"$manifest"
fi

for app in $apps; do
    base=$app_root/$app
    [ -d "$base" ] || continue
    copy_missing "$base/config" "$HOME/.config"
    copy_missing "$base/data" "$HOME/.local/share"
    copy_missing "$base/.local/state" "$HOME/.local/state"
    # Thunderbird's profile is a dot-directory, not an XDG one.
    copy_missing "$base/.thunderbird" "$HOME/.thunderbird"
done

rewrite_obsidian

if [ "$mode" = plan ]; then
    printf '%s file(s) would be copied; %s native file(s) stay in place\n' \
        "$copied" "$kept"
else
    if [ "$copied" -eq 0 ]; then
        rm -f "$manifest"
        printf 'nothing to migrate; %s native file(s) stay in place\n' "$kept"
    else
        printf '%s\n' "${manifest##*/}" >"$state/latest"
        printf 'copied %s file(s); %s native file(s) stay in place\n' \
            "$copied" "$kept"
        printf 'run %s --restore to undo\n' "$0"
    fi
fi
