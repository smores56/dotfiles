#!/usr/bin/env bats
# The root-only account setup is a live one-shot; the suite holds its plan to
# the account, home, repo and binary steps and checks that it refuses to run
# without root. The root run itself is the task's human verification.
load helpers

setup() {
    script=$dotfiles_root/scripts/install-agent-account.sh
}

@test "the account setup names the agent, owner group, home, repo, and binaries" {
    run grep -qF 'useradd --system --gid "$group"' "$script"
    assert_success
    run grep -qF 'install -d -m 0700 "$agent_home"' "$script"
    assert_success
    run grep -qF 'chmod 0750 "$owner_home"' "$script"
    assert_success
    run grep -qF 'chmod -R g+rwX "$owner_home/Repos"' "$script"
    assert_success
    run grep -qF -- '-type d -exec chmod g+s {} +' "$script"
    assert_success
    run grep -qF '"$agent_bin/opencode"' "$script"
    assert_success
    run grep -qF '"$agent_local/mise"' "$script"
    assert_success
}

@test "the account setup refuses wheel and sudoers and keeps the agent unprivileged" {
    run grep -qF 'grep -qx wheel' "$script"
    assert_success
    run grep -qF 'cat /etc/sudoers /etc/sudoers.d/*' "$script"
    assert_success
    run grep -qF 'restorecon -RF "$agent_home"' "$script"
    assert_success
}

@test "the account setup owns the agent's home and state parents" {
    run grep -qF 'run chown -R agent:"$group" "$agent_home"' "$script"
    assert_success
}

@test "the account setup installs the agent unit and coding-server service" {
    run grep -qF 'systemctl --user --machine="agent@.host" start opencode.service' "$script"
    assert_success
    run grep -qF 'systemctl --user --machine="agent@.host" daemon-reload' "$script"
    assert_success
    run grep -qF '/etc/systemd/user/default.target.wants/opencode.service' "$script"
    assert_success
    run grep -qF 'loginctl enable-linger agent' "$script"
    assert_success
    run grep -qF 'agent_service=$agent_config/service.json' "$script"
    assert_success
    run grep -qF 'install -m 0644 -o root -g root "$unit_source" /etc/systemd/user/opencode.service' "$script"
    assert_success
}

@test "the account setup refuses to run without root" {
    [ "$(id -u)" -ne 0 ] || skip "the test would run the root setup"
    run sh "$script"
    assert_failure
    assert_output --partial 'run as root'
}

@test "the account setup prints the plan with --dry-run" {
    [ "$(id -u)" -ne 0 ] || skip "the test would run the root setup"
    unit=$BATS_TEST_TMPDIR/opencode.service
    printf 'ConditionUser=agent\n' >"$unit"
    run env AGENT_HOST=smorespro AGENT_OWNER="$(id -un)" sh "$script" --dry-run --unit "$unit"
    assert_success
    assert_output --partial 'would: chmod 0750'
    assert_output --partial 'would: chmod -R g+rwX'
}
