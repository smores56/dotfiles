#!/bin/sh
# Points each Firefox profile's user.js at the dotfiles prefs, so an edit is one
# `d` away. Firefox only reads user.js and never writes it, so a symlink holds.
# Profiles appear on first launch; the post-dotfiles hook reruns this.
set -eu

prefs=$HOME/.config/firefox/user.js
ff=$HOME/Library/Application\ Support/Firefox
[ -f "$prefs" ] || exit 0
[ -f "$ff/profiles.ini" ] || exit 0

sed -n 's/^Path=//p' "$ff/profiles.ini" | while IFS= read -r profile; do
    case $profile in
        '') continue ;;
        /*) dir=$profile ;;
        *) dir=$ff/$profile ;;
    esac
    [ -d "$dir" ] || continue
    link=$dir/user.js
    if [ -L "$link" ] || [ ! -e "$link" ]; then
        ln -sfn "$prefs" "$link"
    else
        printf 'firefox: leaving %s alone; it is not a dotfiles symlink\n' "$link" >&2
    fi
done
