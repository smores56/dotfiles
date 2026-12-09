#!/usr/bin/env bats
# The machine-set inference, with fake uname, systemctl, and flatpak.
load helpers

setup() {
    bin=$BATS_TEST_TMPDIR/bin
    mkdir -p "$bin"
    printf '#!/bin/sh\nprintf "%%s\\n" "${FAKE_OS:-Linux}"\n' >"$bin/uname"
    # A headless cloud image reports graphical.target, so that alone must not
    # decide.
    cat >"$bin/systemctl" <<'EOF'
#!/bin/sh
case ${1-} in
    get-default) printf 'graphical.target\n' ;;
    is-enabled) [ "${FAKE_DM:-0}" = 1 ] ;;
    *) exit 1 ;;
esac
EOF
    chmod +x "$bin/uname" "$bin/systemctl"
}

# PATH holds only the fakes, so a host with flatpak installed cannot decide the
# headless case; sh is therefore invoked by path.
# infer <os> [DOTFILES_ENVS] [extra env...]
infer() {
    local os=$1 envs=${2:-} sh_bin
    shift 1
    shift $(($# > 0))
    sh_bin=$(command -v sh)
    env -i PATH="$bin" FAKE_OS="$os" DOTFILES_ENVS="$envs" "$@" \
        "$sh_bin" "$dotfiles_root/scripts/detect-envs.sh"
}

# --save records the set in the file mise reads before any config, because a
# shell or a shim never sees -E and would otherwise load no mise.<env>.toml.
# save_envs <home> <os> [DOTFILES_ENVS] [extra env...]
save_envs() {
    local home=$1 os=$2 envs=${3:-} sh_bin
    shift 3
    sh_bin=$(command -v sh)
    env -i HOME="$home" PATH="$bin:/usr/bin:/bin" FAKE_OS="$os" DOTFILES_ENVS="$envs" "$@" \
        "$sh_bin" "$dotfiles_root/scripts/detect-envs.sh" --save
}

@test "a headless image defaulting to graphical.target is personal only" {
    run infer Linux
    assert_success
    assert_output personal
}

@test "a display manager marks a Linux desktop" {
    run infer Linux '' FAKE_DM=1
    assert_success
    assert_output linux,personal
}

@test "a display marks a Linux desktop" {
    run infer Linux '' DISPLAY=:0
    assert_success
    assert_output linux,personal
}

@test "macOS is the work laptop with the macos desktop" {
    run infer Darwin
    assert_success
    assert_output macos,work
}

@test "DOTFILES_ENVS overrides the inference" {
    run infer Linux macos,work
    assert_success
    assert_output macos,work
}

@test "an unsupported system fails" {
    run infer FreeBSD
    assert_failure
}

@test "Flatpak marks a Linux desktop" {
    printf '#!/bin/sh\n' >"$bin/flatpak"
    chmod +x "$bin/flatpak"
    run infer Linux
    assert_success
    assert_output linux,personal
}

# 3 is the contract the bootstrap hook reads: it wrote now, so the run that
# loaded no selection must be repeated.
@test "--save writes the inferred set where mise reads it" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home"
    run save_envs "$home" Linux '' FAKE_DM=1
    assert_equal "$status" 3
    assert_output ''
    run cat "$home/.config/mise/miserc.local.toml"
    assert_output 'env = ["linux", "personal"]'
}

@test "--save honors DOTFILES_ENVS" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home"
    run save_envs "$home" Linux macos,work
    assert_equal "$status" 3
    run cat "$home/.config/mise/miserc.local.toml"
    assert_output 'env = ["macos", "work"]'
}

@test "--save leaves a machine that already has a selection alone" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    printf 'env = ["macos", "work"]\n' >"$home/.config/mise/miserc.local.toml"
    printf '[bootstrap]\ndotfile_groups = ["common", "macos", "work"]\n\n[vars]\nrepos_root = "/srv/git"\n' >"$home/.config/mise/config.local.toml"
    run save_envs "$home" Linux '' FAKE_DM=1
    assert_success
    assert_output ''
    run cat "$home/.config/mise/miserc.local.toml"
    assert_output 'env = ["macos", "work"]'
}

# A top-level key is valid wherever it sits, and mise keeps the rest of the file.
@test "--save adds the key above the file's own keys" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    printf '[settings]\nfoo = 1\n' >"$home/.config/mise/miserc.local.toml"
    run save_envs "$home" Linux '' FAKE_DM=1
    assert_equal "$status" 3
    run head -n 1 "$home/.config/mise/miserc.local.toml"
    assert_output 'env = ["linux", "personal"]'
    run grep -qx 'foo = 1' "$home/.config/mise/miserc.local.toml"
    assert_success
}

@test "--save writes to MISE_CONFIG_DIR when it is set" {
    local home=$BATS_TEST_TMPDIR/save-home config=$BATS_TEST_TMPDIR/save-config
    mkdir -p "$home"
    run save_envs "$home" Linux '' MISE_CONFIG_DIR="$config" FAKE_DM=1
    assert_equal "$status" 3
    run cat "$config/miserc.local.toml"
    assert_output 'env = ["linux", "personal"]'
}

# A top-level `env` key and an `[env]` table cannot coexist (TOML duplicate key),
# and mise fails to parse the file for every command, so refuse instead of
# bricking the machine.
@test "--save refuses a file that already has an [env] table" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    printf '[env]\nFOO = "1"\n' >"$home/.config/mise/miserc.local.toml"
    run save_envs "$home" Linux '' FAKE_DM=1
    assert_failure
    assert_output --partial '[env] table'
    run cat "$home/.config/mise/miserc.local.toml"
    assert_output '[env]
FOO = "1"'
}

# The group list is what makes a machine deploy only its own trees: with none
# selected, mise applies every declared group.
@test "--save selects the common group and the group of each environment" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home"
    run save_envs "$home" Linux '' FAKE_DM=1
    assert_equal "$status" 3
    run cat "$home/.config/mise/config.local.toml"
    assert_output '[bootstrap]
dotfile_groups = ["common", "linux", "personal"]'
}

@test "--save leaves out an environment that has no group" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home"
    run save_envs "$home" Linux linux,build,work
    assert_equal "$status" 3
    run cat "$home/.config/mise/config.local.toml"
    assert_output '[bootstrap]
dotfile_groups = ["common", "linux", "work"]'
}

@test "--save keeps the other keys of config.local.toml and replaces a stale list" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    printf '[settings]\nfoo = 1\n\n[bootstrap]\ndotfile_groups = ["common", "work"]\nother = 2\n' \
        >"$home/.config/mise/config.local.toml"
    run save_envs "$home" Linux personal
    assert_equal "$status" 3
    run cat "$home/.config/mise/config.local.toml"
    assert_output '[settings]
foo = 1

[bootstrap]
dotfile_groups = ["common", "personal"]
other = 2'
}

@test "--save is idempotent once both files match" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home"
    run save_envs "$home" Linux personal
    assert_equal "$status" 3
    cp "$home/.config/mise/config.local.toml" "$BATS_TEST_TMPDIR/first"
    run save_envs "$home" Linux personal
    assert_success
    run cmp "$home/.config/mise/config.local.toml" "$BATS_TEST_TMPDIR/first"
    assert_success
}

# A machine that saved its set before groups existed has the selection and no
# list; the next save must still write it, from the saved set.
@test "--save writes the group list for a machine that already has a selection" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    printf 'env = ["macos", "work"]\n' >"$home/.config/mise/miserc.local.toml"
    run save_envs "$home" Linux '' FAKE_DM=1
    assert_equal "$status" 3
    run cat "$home/.config/mise/config.local.toml"
    assert_output '[bootstrap]
dotfile_groups = ["common", "macos", "work"]'
}

# check_groups <home> <envs>: what the pre-dotfiles hook runs, fail-closed.
check_groups() {
    local home=$1 envs=$2 sh_bin
    sh_bin=$(command -v sh)
    env -i HOME="$home" PATH="$bin:/usr/bin:/bin" "$sh_bin" "$dotfiles_root/scripts/detect-envs.sh" --check "$envs"
}

@test "--check passes when the list matches the environments" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    printf '[bootstrap]\ndotfile_groups = ["common", "linux", "personal"]\n' >"$home/.config/mise/config.local.toml"
    run check_groups "$home" linux,personal
    assert_success
}

@test "--check ignores the order of the environments and the saved list" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    printf '[bootstrap]\ndotfile_groups = ["common", "linux", "personal"]\n' >"$home/.config/mise/config.local.toml"
    run check_groups "$home" personal,linux
    assert_success
}

@test "--check fails when no list was saved" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    run check_groups "$home" linux,personal
    assert_failure
    assert_output --partial 'no dotfile_groups'
    assert_output --partial 'detect-envs.sh --save'
}


@test "--check fails when the list is stale" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    printf '[bootstrap]\ndotfile_groups = ["common", "personal"]\n' >"$home/.config/mise/config.local.toml"
    run check_groups "$home" linux,personal
    assert_failure
    assert_output --partial 'selects [common, personal]'
    assert_output --partial 'need [common, linux, personal]'
}

# A machine with no environments still deploys the groups every machine has, and
# the empty set must not read as "no check requested".
@test "--check with no environments expects only the shared groups" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    run check_groups "$home" ''
    assert_failure
    printf '[bootstrap]\ndotfile_groups = ["common"]\n' >"$home/.config/mise/config.local.toml"
    run check_groups "$home" ''
    assert_success
}

# smortress and the laptop saved their sets before home, identity and desktop
# became common, personal and linux; a stale name must stop the apply rather
# than leave a selection that deploys only the shared group.
@test "--check names a stale environment and how to re-save" {
    local home=$BATS_TEST_TMPDIR/check-home
    mkdir -p "$home/.config/mise"
    printf '[bootstrap]\ndotfile_groups = ["home", "desktop", "identity"]\n' >"$home/.config/mise/config.local.toml"
    run check_groups "$home" desktop,identity
    assert_failure
    assert_output --partial 'unknown environment desktop'
    assert_output --partial 'miserc.local.toml'
}

@test "--save refuses a saved selection that names a stale environment" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    printf 'env = ["identity"]\n' >"$home/.config/mise/miserc.local.toml"
    run save_envs "$home" Linux ''
    assert_failure
    assert_output --partial 'unknown environment identity'
    run test -e "$home/.config/mise/config.local.toml"
    assert_failure
}

@test "--save refuses an unknown environment in DOTFILES_ENVS" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home"
    run save_envs "$home" Linux desktop,personal
    assert_failure
    assert_output --partial 'unknown environment desktop'
    run test -e "$home/.config/mise/miserc.local.toml"
    assert_failure
}
