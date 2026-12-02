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

@test "a headless image defaulting to graphical.target is identity" {
    run infer Linux
    assert_success
    assert_output identity
}

@test "a display manager marks a Linux desktop" {
    run infer Linux '' FAKE_DM=1
    assert_success
    assert_output desktop,identity
}

@test "a display marks a Linux desktop" {
    run infer Linux '' DISPLAY=:0
    assert_success
    assert_output desktop,identity
}

@test "macOS is the work laptop" {
    run infer Darwin
    assert_success
    assert_output desktop,work
}

@test "DOTFILES_ENVS overrides the inference" {
    run infer Linux desktop,work
    assert_success
    assert_output desktop,work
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
    assert_output desktop,identity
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
    assert_output 'env = ["desktop", "identity"]'
}

@test "--save honors DOTFILES_ENVS" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home"
    run save_envs "$home" Linux desktop,work
    assert_equal "$status" 3
    run cat "$home/.config/mise/miserc.local.toml"
    assert_output 'env = ["desktop", "work"]'
}

@test "--save leaves a machine that already has a selection alone" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    printf 'env = ["desktop", "work"]\n' >"$home/.config/mise/miserc.local.toml"
    run save_envs "$home" Linux '' FAKE_DM=1
    assert_success
    assert_output ''
    run cat "$home/.config/mise/miserc.local.toml"
    assert_output 'env = ["desktop", "work"]'
}

# A top-level key is valid wherever it sits, and mise keeps the rest of the file.
@test "--save adds the key above the file's own keys" {
    local home=$BATS_TEST_TMPDIR/save-home
    mkdir -p "$home/.config/mise"
    printf '[settings]\nfoo = 1\n' >"$home/.config/mise/miserc.local.toml"
    run save_envs "$home" Linux '' FAKE_DM=1
    assert_equal "$status" 3
    run head -n 1 "$home/.config/mise/miserc.local.toml"
    assert_output 'env = ["desktop", "identity"]'
    run grep -qx 'foo = 1' "$home/.config/mise/miserc.local.toml"
    assert_success
}

@test "--save writes to MISE_CONFIG_DIR when it is set" {
    local home=$BATS_TEST_TMPDIR/save-home config=$BATS_TEST_TMPDIR/save-config
    mkdir -p "$home"
    run save_envs "$home" Linux '' MISE_CONFIG_DIR="$config" FAKE_DM=1
    assert_equal "$status" 3
    run cat "$config/miserc.local.toml"
    assert_output 'env = ["desktop", "identity"]'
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
