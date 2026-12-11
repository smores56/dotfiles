#!/usr/bin/env bats
# The Flatpak profile migration: dry-run by default, native wins, and --restore
# removes exactly what --apply created. The source sandbox directories are read
# only.
load helpers

setup() {
    home=$BATS_TEST_TMPDIR/home
    app_root=$home/.var/app
    vault=$home/Sync/notes
    mkdir -p "$vault/.obsidian"
    printf '{}\n' >"$vault/.obsidian/app.json"

    obsidian=$app_root/md.obsidian.Obsidian/config/obsidian
    mkdir -p "$obsidian"
    printf '{"vaults":{"x":{"path":"/run/user/1000/doc/TOKEN/notes"}}}\n' \
        >"$obsidian/obsidian.json"
    printf 'flatpak preference\n' >"$obsidian/Preferences"

    discord=$app_root/com.discordapp.Discord/config/discord
    mkdir -p "$discord/Cache"
    printf 'flatpak setting\n' >"$discord/settings.json"
    printf 'cache\n' >"$discord/Cache/data"
    mkdir -p "$home/.config/discord"
    printf 'native setting\n' >"$home/.config/discord/settings.json"

    # The Flatpak's theme and user-dir placeholders are not app data.
    mkdir -p "$app_root/md.obsidian.Obsidian/config/gtk-3.0"
    : >"$app_root/md.obsidian.Obsidian/config/user-dirs.dirs"
}

run_migrate() {
    run env HOME="$home" XDG_STATE_HOME="$home/.local/state" \
        FLATPAK_DATA_ROOT="$app_root" \
        sh "$dotfiles_root/scripts/migrate-flatpak-data.sh" "$@"
}

@test "the default run only shows what would move" {
    run_migrate
    assert_success
    assert_output --partial 'copy '
    [ ! -e "$home/.config/obsidian" ]
    [ "$(cat "$home/.config/discord/settings.json")" = 'native setting' ]
}

@test "apply copies the missing profile and leaves native files alone" {
    run_migrate --apply
    assert_success
    [ -f "$home/.config/obsidian/Preferences" ]
    [ "$(cat "$home/.config/obsidian/Preferences")" = 'flatpak preference' ]
    # The native Discord settings file wins over the sandbox copy.
    [ "$(cat "$home/.config/discord/settings.json")" = 'native setting' ]
    # Electron caches are regenerated, not migrated.
    [ ! -e "$home/.config/discord/Cache" ]
    # Theme placeholders belong to the desktop.
    [ ! -e "$home/.config/gtk-3.0" ]
    [ ! -e "$home/.config/user-dirs.dirs" ]
    # The source profile is untouched.
    run grep -q '/run/user/1000/doc/TOKEN/notes' \
        "$app_root/md.obsidian.Obsidian/config/obsidian/obsidian.json"
    assert_success
}

@test "apply rewrites Obsidian's portal vault path to the native directory" {
    run_migrate --apply
    assert_success
    run grep -q "\"$vault\"" "$home/.config/obsidian/obsidian.json"
    assert_success
    run grep -q '/run/user/1000/doc/TOKEN' "$home/.config/obsidian/obsidian.json"
    assert_failure
    # The real vault still holds its own settings.
    [ -f "$vault/.obsidian/app.json" ]
}

@test "apply records the files it copies and restore removes them" {
    run_migrate --apply
    assert_success
    manifest=$(cat "$home/.local/state/dotfiles/flatpak-migration/latest")
    run grep -q 'Preferences' \
        "$home/.local/state/dotfiles/flatpak-migration/$manifest"
    assert_success

    run_migrate --restore
    assert_success
    [ ! -e "$home/.config/obsidian" ]
    [ "$(cat "$home/.config/discord/settings.json")" = 'native setting' ]
    [ -f "$vault/.obsidian/app.json" ]
    [ -f "$app_root/md.obsidian.Obsidian/config/obsidian/Preferences" ]
    [ ! -e "$home/.local/state/dotfiles/flatpak-migration/latest" ]
}

@test "restore refuses when no apply has run" {
    run_migrate --restore
    assert_failure
    assert_output --partial 'no --apply record'
}

@test "the migration is not wired into a bootstrap" {
    run grep -q 'migrate-flatpak-data' "$dotfiles_root/global/mise.desktop-linux.toml"
    assert_failure
}
