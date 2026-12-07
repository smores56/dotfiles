#!/usr/bin/env bats
# grid-lane runs one restricted headless Grid lane in its own worktree, refuses
# past the pause marker, the lane cap and unsafe branches, and fails a lane that
# used a non-Grid model or did not report done in this run.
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
{"apiKeyHelper": "helper", "env": {"ANTHROPIC_BASE_URL": "https://grid.example"},
 "availableModels": ["deepseek-ai/deepseek-v4-1-flash-1017--baseten[1m]", "zai-org/glm-5-4--baseten[1m]"]}
JSON
    export LOG=$BATS_TEST_TMPDIR/log USAGE='{"deepseek-ai/deepseek-v4-1-flash-1017--baseten[1m]": {}}'
    export LANE_DIR=$XDG_STATE_HOME/claude-lanes/repo--feat-widget
    export REPORT=$LANE_DIR/out/report.md REPORT_STATUS=done
    : > "$LOG"

    cat > "$fake/claude" <<'FAKE'
#!/bin/sh
printf 'claude %s\n' "$*" | tr '\n' ' ' >> "$LOG"
printf '| cwd=%s anthropic=%s claude=%s gh=%s gcloud=%s\n' "$PWD" "${ANTHROPIC_API_KEY:-unset}" \
    "${CLAUDECODE:-unset}" "${GH_TOKEN:-unset}" "${CLOUDSDK_CONFIG:-unset}" >> "$LOG"
[ -n "$REPORT_STATUS" ] && printf 'lane: widget   status: %s\n' "$REPORT_STATUS" > "$REPORT"
printf '{"is_error": false, "session_id": "s1", "result": "ok", "modelUsage": %s}\n' "$USAGE"
FAKE
    chmod +x "$fake/claude"
    export PATH=$fake:$PATH

    origin=$BATS_TEST_TMPDIR/origin.git
    repo=$BATS_TEST_TMPDIR/repo
    git init -q --bare -b main "$origin"
    git init -q -b main "$repo"
    git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
    git -C "$repo" remote add origin "$origin"
    git -C "$repo" push -q origin main
}

settings_field() {
    python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$LANE_DIR/settings.json" "$1"
}

@test "runs a restricted headless lane on Grid in its own worktree" {
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_success
    assert_output --partial "lane widget done models=deepseek-ai/deepseek-v4-1-flash-1017--baseten[1m] session=s1"
    run grep -F -- "claude -p --restricted --strict-mcp-config --tools Bash,Read,Edit,Write,Glob,Grep" "$LOG"
    assert_success
    assert_output --partial "cwd=$(cd "$repo" && pwd -P)/.worktrees/widget"
    assert_output --partial "--add-dir $LANE_DIR/out "
    assert [ ! -e "$LANE_DIR/pid" ]
}

@test "pins every model slot to the lane model in a private settings file" {
    USAGE='{"zai-org/glm-5-4--baseten[1m]": {}}'
    run --separate-stderr "$lane" --model glm-5.4 "$repo" feat/widget "add the widget"
    assert_success
    run python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$LANE_DIR/settings.json"
    assert_output 0o600
    run settings_field 'sorted({d["model"], *(d["env"][k] for k in d["env"] if k.endswith("_MODEL"))})'
    assert_output "['zai-org/glm-5-4--baseten[1m]']"
    run settings_field 'len([k for k in d["env"] if k.endswith("_MODEL")]), d["env"]["ANTHROPIC_BASE_URL"]'
    assert_output "(7, 'https://grid.example')"
}

@test "adds --allow rules to the lane's allowlist" {
    run --separate-stderr "$lane" --allow "Bash(bats tests/)" "$repo" feat/widget "add the widget"
    assert_success
    run settings_field '"Bash(bats tests/)" in d["permissions"]["allow"], "Bash(gh:*)" in d["permissions"]["deny"]'
    assert_output "(True, True)"
}

@test "strips Anthropic and cloud credentials from the lane's environment" {
    ANTHROPIC_API_KEY=leaked CLAUDECODE=1 GH_TOKEN=leaked CLOUDSDK_CONFIG=leaked \
        run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_success
    run grep -F "anthropic=unset claude=unset gh=unset gcloud=unset" "$LOG"
    assert_success
}

@test "fails a lane that used a non-Grid model" {
    USAGE='{"deepseek-ai/deepseek-v4-1-flash-1017--baseten[1m]": {}, "claude-opus-5-5": {}}'
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 1
    assert_stderr --partial "non-Grid models claude-opus-5-5"
}

@test "fails a lane that reported no model usage" {
    USAGE='{}'
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 1
    assert_stderr --partial "Grid is unproven"
}

@test "takes the status from this run's report, never an earlier one" {
    REPORT_STATUS=blocked run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_failure 1
    assert_output --partial "lane widget blocked"
    run --separate-stderr "$lane" "$repo" feat/widget "add the widget"
    assert_success
    REPORT_STATUS='' run --separate-stderr "$lane" "$repo" feat/widget "follow up"
    assert_failure 1
    assert_output --partial "lane widget failed"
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

@test "refuses protected and malformed branches" {
    for branch in main qa prod feat/main "x/.." "feat/" "bad branch"; do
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
