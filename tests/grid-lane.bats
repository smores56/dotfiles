#!/usr/bin/env bats
# grid-lane runs one sandboxed headless Grid lane in its own worktree, commits
# its work itself without running git hooks, refuses past the pause marker, the
# lane cap and unsafe branches, and fails a lane that used a non-Grid model,
# timed out, or did not report done in this run.
load helpers

setup() {
    lane=$dotfiles_root/work/.local/bin/grid-lane
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    export HOME=$BATS_TEST_TMPDIR/home
    export XDG_CONFIG_HOME=$HOME/.config XDG_STATE_HOME=$HOME/.local/state
    mkdir -p "$HOME/.claude" "$XDG_CONFIG_HOME/claude-grid"
    : > "$HOME/.claude/grid-lane-prompt.md"
    cp "$dotfiles_root/work/.config/claude-grid/lane-policy.json" "$XDG_CONFIG_HOME/claude-grid/"
    cat > "$XDG_CONFIG_HOME/claude-grid/settings.json" <<'JSON'
{"apiKeyHelper": "helper", "env": {"ANTHROPIC_BASE_URL": "https://grid.baseten.co"},
 "availableModels": ["deepseek-ai/deepseek-v4-1-flash-1017--baseten[1m]", "zai-org/glm-5-4--baseten[1m]"]}
JSON
    LANE_DIR=$XDG_STATE_HOME/claude-lanes/repo--feat-widget
    LOG=$BATS_TEST_TMPDIR/log
    : > "$LOG"
    # The launcher passes the lane only an allowlisted environment, so the fake
    # takes its knobs from a file under HOME.
    fake_set LOG "$LOG"
    fake_set REPORT "$LANE_DIR/out/report.md"
    fake_set REPORT_TEXT $'lane: widget\nstatus: done\ncommit: feat(widget): add the widget\n'
    fake_set USAGE '{"deepseek-ai/deepseek-v4-1-flash-1017--baseten[1m]": {}}'
    fake_set EDIT 1

    cat > "$fake/claude" <<'FAKE'
#!/bin/bash
. "$HOME/fake.env"
printf 'claude %s\n' "$*" | tr '\n' ' ' >> "$LOG"
printf '| cwd=%s anthropic=%s gh=%s secret=%s\n' "$PWD" "${ANTHROPIC_API_KEY:-unset}" \
    "${GH_TOKEN:-unset}" "${SOME_SECRET:-unset}" >> "$LOG"
[ -z "$EDIT" ] || printf 'widget\n' > "$PWD/widget.txt"
[ -z "$MOVE_REF" ] || git update-ref refs/heads/planted HEAD
[ -z "$NESTED" ] || git init -q "$PWD/sub"
[ -z "$TAMPER" ] || printf 'gitdir: /nonexistent\n' > "$PWD/.git"
[ -z "$REPORT_TEXT" ] || printf '%s' "$REPORT_TEXT" > "$REPORT"
[ -z "$FIFO" ] || mkfifo "$REPORT"
if [ -n "$LANE_SLEEP" ]; then
    sleep "$LANE_SLEEP" &
    printf '%s\n' "$!" > "$HOME/grandchild"
    wait
fi
printf '{"is_error": false, "session_id": "s1", "result": "ok", "modelUsage": %s}\n' "$USAGE"
FAKE
    chmod +x "$fake/claude"
    export PATH=$fake:$PATH

    origin=$BATS_TEST_TMPDIR/origin.git
    repo=$BATS_TEST_TMPDIR/repo
    git init -q --bare -b main "$origin"
    git init -q -b main "$repo"
    git -C "$repo" config user.name t
    git -C "$repo" config user.email t@t
    git -C "$repo" commit -q --allow-empty -m init
    git -C "$repo" remote add origin "$origin"
    git -C "$repo" push -q origin main
}

fake_set() {
    printf '%s=%q\n' "$1" "$2" >> "$HOME/fake.env"
}

settings_field() {
    python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$LANE_DIR/settings.json" "$1"
}

@test "runs a bare restricted headless lane on Grid in its own worktree" {
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_success
    assert_output --partial "lane widget done models=deepseek-ai/deepseek-v4-1-flash-1017--baseten[1m] session=s1"
    run grep -F -- "claude -p --bare --restricted --strict-mcp-config --tools Bash,Read,Edit,Write,Glob,Grep" "$LOG"
    assert_success
    assert_output --partial "cwd=$(cd "$repo" && pwd -P)/.worktrees/widget"
    assert_output --partial "--add-dir $LANE_DIR/out --max-budget-usd 10 "
    assert [ ! -e "$LANE_DIR/pid" ]
}

@test "pins every model slot to the lane model in a private settings file" {
    fake_set USAGE '{"zai-org/glm-5-4--baseten[1m]": {}}'
    run --separate-stderr "$lane" --model glm-5.4 "$repo" feat/widget "add the widget"
    assert_success
    run python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$LANE_DIR/settings.json"
    assert_output 0o600
    run settings_field 'sorted({d["model"], *(d["env"][k] for k in d["env"] if k.endswith("_MODEL"))})'
    assert_output "['zai-org/glm-5-4--baseten[1m]']"
    run settings_field 'len([k for k in d["env"] if k.endswith("_MODEL")])'
    assert_output 7
}

@test "sandboxes the lane: full network, no home reads beyond toolchains and the repo" {
    mkdir -p "$HOME/.config/git" "$BATS_TEST_TMPDIR/dotfiles"
    : > "$BATS_TEST_TMPDIR/dotfiles/gitconfig"
    ln -s "$BATS_TEST_TMPDIR/dotfiles/gitconfig" "$HOME/.config/git/config"
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_success
    run settings_field '[d["sandbox"][k] for k in ("enabled", "failIfUnavailable", "allowUnsandboxedCommands")]'
    assert_output "[True, True, False]"
    run settings_field 'd["sandbox"]["filesystem"]["denyRead"], d["sandbox"]["network"]["allowedDomains"]'
    assert_output "(['~/'], ['*'])"
    run python3 -c 'import json,os,sys; r=json.load(open(sys.argv[1]))["sandbox"]["filesystem"]["allowRead"]; print([p in r for p in sys.argv[2:]])' \
        "$LANE_DIR/settings.json" "$(cd "$repo" && pwd -P)" "$(cd "$BATS_TEST_TMPDIR" && pwd -P)/dotfiles/gitconfig" "$LANE_DIR/cache"
    assert_output "[True, True, True]"
    run settings_field 'd["sandbox"]["filesystem"]["allowWrite"], d["env"]["XDG_CACHE_HOME"]'
    assert_output "(['$LANE_DIR/cache'], '$LANE_DIR/cache')"
}

@test "passes the lane only an allowlisted environment" {
    ANTHROPIC_API_KEY=leaked GH_TOKEN=leaked SOME_SECRET=leaked \
        run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_success
    run grep -F "anthropic=unset gh=unset secret=unset" "$LOG"
    assert_success
}

@test "commits the lane's work with its report's message, running no git hook" {
    printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$BATS_TEST_TMPDIR" > "$repo/.git/hooks/pre-commit"
    chmod +x "$repo/.git/hooks/pre-commit"
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_success
    run git -C "$repo" log -1 --format=%s feat/widget
    assert_output "feat(widget): add the widget"
    run git -C "$repo" show --name-only --format= feat/widget
    assert_output "widget.txt"
    assert [ ! -e "$BATS_TEST_TMPDIR/hook-ran" ]
}

@test "commits through the repository's own record of the worktree, not its .git file" {
    fake_set TAMPER 1
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_success
    run git -C "$repo" log -1 --format=%s feat/widget
    assert_output "feat(widget): add the widget"
}

@test "fails a lane that wrote git refs itself" {
    fake_set MOVE_REF 1
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 1
    assert_stderr --partial "changed git refs"
    run git -C "$repo" log -1 --format=%s feat/widget
    assert_output "init"
}

@test "blocks a lane that left a nested repository, committing nothing" {
    fake_set NESTED 1
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 1
    assert_output --partial "left a nested git repository"
    run git -C "$repo" log -1 --format=%s feat/widget
    assert_output "init"
}

@test "fails, without hanging, a lane whose report is a FIFO" {
    fake_set REPORT_TEXT ''
    fake_set FIFO 1
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 1
    assert_output --partial "lane widget failed"
}

@test "blocks a lane that reports done on a changed tree without a commit message" {
    fake_set REPORT_TEXT $'status: done\n'
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 1
    assert_output --partial "lane widget blocked"
    assert_output --partial "without a Conventional \`commit:\` line"
    run git -C "$repo" log -1 --format=%s feat/widget
    assert_output "init"
}

@test "takes the status from this run's report, never an earlier one or the template" {
    fake_set REPORT_TEXT $'status: blocked\n'
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 1
    assert_output --partial "lane widget blocked"
    fake_set REPORT_TEXT $'status: done | blocked | failed\n'
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 1
    assert_output --partial "lane widget failed"
    fake_set REPORT_TEXT ''
    printf 'status: done\n' > "$LANE_DIR/out/report.md"
    run --separate-stderr "$lane" "$repo" feat/widget "follow up"
    assert_failure 1
    assert_output --partial "lane widget failed"
}

@test "stops the whole lane process group at the timeout" {
    fake_set LANE_SLEEP 60
    GRID_LANE_TIMEOUT=1 run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 1
    assert_stderr --partial "timed out after 1 seconds"
    run kill -0 "$(cat "$HOME/grandchild")"
    assert_failure
}

@test "fails a lane that used a non-Grid model" {
    fake_set USAGE '{"deepseek-ai/deepseek-v4-1-flash-1017--baseten[1m]": {}, "claude-opus-5-5": {}}'
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 1
    assert_stderr --partial "non-Grid models claude-opus-5-5"
}

@test "fails a lane that reported no model usage" {
    fake_set USAGE '{}'
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 1
    assert_stderr --partial "Grid is unproven"
}

@test "reuses the worktree for a follow-up on the same branch" {
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_success
    run --separate-stderr "$lane" "$repo" feat/widget "follow up"
    assert_success
}

@test "refuses a worktree that is on another branch" {
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_success
    run --separate-stderr "$lane" "$repo" fix/widget "another widget"
    assert_failure 3
    assert_stderr --partial "is on feat/widget, not fix/widget"
}

@test "refuses another repository whose lane name is taken" {
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_success
    other=$BATS_TEST_TMPDIR/other/repo
    mkdir -p "$(dirname "$other")"
    git clone -q "$origin" "$other"
    run --separate-stderr "$lane" "$other" feat/widget "add the widget"
    assert_failure 3
    assert_stderr --partial "lane name repo--feat-widget is taken"
}

@test "refuses protected branches in any case, and malformed ones" {
    for branch in main Main QA prod feat/MAIN "x/.." "feat/" "bad branch"; do
        run --separate-stderr "$lane" "$repo" "$branch" "add the widget"
        assert_failure 3
    done
    assert [ ! -s "$LOG" ]
}

@test "refuses an unknown model" {
    run --separate-stderr "$lane" --model sonnet "$repo" feat/widget "add the widget"
    assert_failure 3
    assert_stderr --partial "not a Grid route"
    assert [ ! -s "$LOG" ]
}

@test "refuses Grid settings that point anywhere but Grid" {
    sed -i.bak 's|https://grid.baseten.co|https://api.anthropic.com|' "$XDG_CONFIG_HOME/claude-grid/settings.json"
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 3
    assert_stderr --partial "do not point at https://grid.baseten.co"
    assert [ ! -s "$LOG" ]
}

@test "refuses when claude is not installed" {
    rm "$fake/claude"
    PATH=$fake:/usr/bin:/bin run --separate-stderr /usr/bin/python3 "$lane" "$repo" feat/widget "add the widget"
    assert_failure 3
    assert_stderr --partial "claude is not on PATH"
}

@test "refuses while lanes are paused" {
    mkdir -p "$XDG_STATE_HOME/claude-lanes"
    : > "$XDG_STATE_HOME/claude-lanes/paused"
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 3
    assert_stderr --partial "paused"
    assert [ ! -s "$LOG" ]
}

@test "refuses past the lane cap, counting only live lanes" {
    sleep 60 &
    live=$!
    for i in 1 2 3 4 5; do
        mkdir -p "$XDG_STATE_HOME/claude-lanes/l$i"
        printf '%s\n' "$live" > "$XDG_STATE_HOME/claude-lanes/l$i/pid"
    done
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    kill "$live"
    assert_failure 3
    assert_stderr --partial "5 lanes already live"
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_success
}

@test "refuses without Grid settings" {
    rm "$XDG_CONFIG_HOME/claude-grid/settings.json"
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 3
    assert_stderr --partial "mise run grid:setup"
}
