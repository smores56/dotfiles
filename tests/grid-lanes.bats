#!/usr/bin/env bats
# grid-lanes reports each Grid lane's state, speaks in the digest only about
# lanes that need the orchestrator, parks live lanes at the end of the day with
# a wip commit and a brief, resumes them through grid-lane, and pushes a done
# lane's branch without git hooks unless it touches .github/.
load helpers

setup() {
    bin=$dotfiles_root/work/.local/bin
    fake=$BATS_TEST_TMPDIR/fake
    mkdir -p "$fake"
    export HOME=$BATS_TEST_TMPDIR/home
    export XDG_CONFIG_HOME=$HOME/.config XDG_STATE_HOME=$HOME/.local/state
    state=$XDG_STATE_HOME/claude-lanes
    mkdir -p "$HOME/.claude" "$XDG_CONFIG_HOME/claude-grid"
    : > "$HOME/.claude/grid-lane-prompt.md"
    cp "$dotfiles_root/work/.config/claude-grid/lane-policy.json" "$XDG_CONFIG_HOME/claude-grid/"
    cat > "$XDG_CONFIG_HOME/claude-grid/settings.json" <<'JSON'
{"apiKeyHelper": "helper", "env": {"ANTHROPIC_BASE_URL": "https://grid.baseten.co"}, "availableModels": ["deepseek-ai/deepseek-v4-1-flash-1017--baseten[1m]"]}
JSON
    # The fake lane edits its worktree, sleeps for LANE_SLEEP (read from a file,
    # since the lane gets no test environment), then reports done.
    cat > "$fake/claude" <<'FAKE'
#!/bin/sh
[ ! -e "$HOME/fake.env" ] || . "$HOME/fake.env"
mkdir -p "$(dirname "$PWD/${WORK_FILE:-work.txt}")"
printf 'work\n' > "$PWD/${WORK_FILE:-work.txt}"
sleep "${LANE_SLEEP:-0}"
report=$(printf '%s\n' "$*" | sed -n 's/.*Report file: \([^ ]*report.md\).*/\1/p' | head -1)
printf 'status: done\ncommit: feat(widget): add the widget\n' > "$report"
printf '{"is_error": false, "session_id": "s1", "total_cost_usd": 0.25, "modelUsage": {"deepseek-ai/deepseek-v4-1-flash-1017--baseten[1m]": {}}}\n'
FAKE
    printf '#!/bin/sh\necho "Total  \\$1.00"\n' > "$fake/baseten"
    chmod +x "$fake/claude" "$fake/baseten"
    export PATH=$fake:$bin:$PATH

    origin=$BATS_TEST_TMPDIR/origin.git
    repo=$BATS_TEST_TMPDIR/repo
    git init -q --bare -b main "$origin"
    git init -q -b main "$repo"
    git -C "$repo" config user.name t
    git -C "$repo" config user.email t@t
    git -C "$repo" commit -q --allow-empty -m init
    git -C "$repo" remote add origin "$origin"
    git -C "$repo" push -q origin main
    lane=$state/repo--feat-widget
}

sleepy() {
    printf 'LANE_SLEEP=%s\n' "$1" > "$HOME/fake.env"
}

# record <name> <status> [<pid>]: a lane record without running grid-lane.
record() {
    mkdir -p "$state/$1"
    python3 -c 'import json,sys,time; json.dump({"repo": "r", "branch": "b", "slug": "s", "model": "m",
"worktree": sys.argv[2], "started_at": time.time(), "status": sys.argv[1], "problem": None}, open(sys.argv[3], "w"))' \
        "$2" "$BATS_TEST_TMPDIR/wt-$1" "$state/$1/lane.json"
    [ -z "${3:-}" ] || printf '%s\n' "$3" > "$state/$1/pid"
}

@test "status lists each lane's state and model, and says when there are none" {
    run grid-lanes status
    assert_output "no lanes"
    grid-lane "$repo" feat/widget "add the widget"
    run grid-lanes status
    assert_success
    assert_output --partial "repo--feat-widget"
    assert_output --partial "done"
    assert_output --partial "deepseek-ai/deepseek-v4-1-flash-1017--baseten[1m]"
    assert_output --partial '$0.25'
}

@test "the digest names a finished lane until it is acked, then stays silent" {
    grid-lane "$repo" feat/widget "add the widget"
    run grid-lanes digest
    assert_output --partial "repo--feat-widget done, not reviewed"
    run grid-lanes ack repo--feat-widget
    assert_success
    run grid-lanes digest
    assert_output ""
}

@test "the digest flags blocked, failed, lost and stalled lanes but not working ones" {
    sleep 60 &
    live=$!
    record blocked blocked
    record failed failed
    record lost running
    record working running "$live"
    record stalled running "$live"
    transcripts=$HOME/.claude/projects/$(printf '%s' "$(cd "$BATS_TEST_TMPDIR" && pwd -P)/wt-stalled" | tr '/.' '--')
    mkdir -p "$transcripts"
    : > "$transcripts/s.jsonl"
    touch -t 202001010000 "$transcripts/s.jsonl"
    run grid-lanes digest
    kill "$live"
    assert_output --partial "blocked blocked"
    assert_output --partial "failed failed"
    assert_output --partial "lost lost"
    assert_output --partial "stalled stalled"
    refute_output --partial "working"
}

@test "park stops a live lane, commits its work as wip and writes a parked brief" {
    sleepy 60; grid-lane "$repo" feat/widget "add the widget" &
    until [ -e "$lane/pid" ] && [ -e "$repo/.worktrees/widget/work.txt" ]; do sleep 0.2; done
    run grid-lanes park --wait 0
    assert_success
    assert_output --partial "repo--feat-widget parked at"
    assert_output --partial "wip commit: 1 files"
    run git -C "$repo/.worktrees/widget" log -1 --format=%s
    assert_output "wip(widget): parked at EOD"
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["committed"], d["files"], d["branch"])' "$lane/parked.json"
    assert_output "True ['work.txt'] feat/widget"
    assert [ -e "$state/paused" ]
    run grid-lanes status
    assert_output --partial "parked"
    run grid-lane "$repo" feat/other "more"
    assert_failure 3
}

@test "park leaves alone a lane that finishes within the wait" {
    sleepy 1; grid-lane "$repo" feat/widget "add the widget" &
    until [ -e "$lane/pid" ]; do sleep 0.2; done
    run grid-lanes park --wait 20
    assert_success
    assert_output --partial "finished before the park"
    assert [ ! -e "$lane/parked.json" ]
}

@test "resume lifts the pause and prints a grid-lane command that continues the lane" {
    sleepy 60; grid-lane "$repo" feat/widget "add the widget" &
    until [ -e "$lane/pid" ] && [ -e "$repo/.worktrees/widget/work.txt" ]; do sleep 0.2; done
    grid-lanes park --wait 0
    run grid-lanes resume
    assert_success
    assert [ ! -e "$state/paused" ]
    assert_output --partial "grid-lane --model 'deepseek-ai/deepseek-v4-1-flash-1017--baseten[1m]'"
    run grep -F "add the widget" "$lane/resume-brief.md"
    assert_success
    run grep -F "wip commit" "$lane/resume-brief.md"
    assert_success
    command=$(grid-lanes resume | head -1)
    run sh -c "$command"
    assert_success
    assert [ ! -e "$lane/parked.json" ]
    run grid-lanes resume
    assert_output "no parked lanes"
}

@test "push sends a done lane's branch to origin without running git hooks" {
    grid-lane "$repo" feat/widget "add the widget"
    printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$BATS_TEST_TMPDIR" > "$repo/.git/hooks/pre-push"
    chmod +x "$repo/.git/hooks/pre-push"
    run grid-lanes push repo--feat-widget
    assert_success
    assert_output --partial "repo--feat-widget pushed"
    run git -C "$origin" log -1 --format=%s feat/widget
    assert_output "feat(widget): add the widget"
    assert [ ! -e "$BATS_TEST_TMPDIR/hook-ran" ]
}

@test "push sends the reviewed commit, not whatever HEAD became, and diff shows it" {
    grid-lane "$repo" feat/widget "add the widget"
    reviewed=$(git -C "$repo" rev-parse feat/widget)
    run grid-lanes diff repo--feat-widget
    assert_success
    assert_output --partial "+work"
    git -C "$repo/.worktrees/widget" commit -q --allow-empty -m "after review"
    run grid-lanes push repo--feat-widget
    assert_success
    run git -C "$origin" rev-parse feat/widget
    assert_output "$reviewed"
}

@test "push holds tool config and refuses lane names that are paths" {
    printf 'WORK_FILE=mise.toml\n' > "$HOME/fake.env"
    grid-lane "$repo" feat/widget "add the widget"
    run grid-lanes push repo--feat-widget
    assert_failure 1
    assert_output --partial "held: it changes mise.toml"
    run grid-lanes push ../claude-lanes/repo--feat-widget
    assert_failure 1
    assert_output --partial "no finished lane"
}

@test "push holds a lane that changes .github/ and refuses one that is not done" {
    printf 'WORK_FILE=.github/ci.yml\n' > "$HOME/fake.env"
    grid-lane "$repo" feat/widget "add the widget"
    run grid-lanes push repo--feat-widget
    assert_failure 1
    assert_output --partial "held: it changes .github/ci.yml"
    run git -C "$origin" rev-parse -q --verify feat/widget
    assert_failure
    record blocked blocked
    python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["gitdir"]="g"; d["head"]="h"; json.dump(d, open(p, "w"))' "$state/blocked/lane.json"
    run grid-lanes push blocked
    assert_failure 1
    assert_output --partial "blocked is blocked; only a done lane is reviewed or pushed"
}

@test "usage shows Baseten's spend and each lane's cost in the window" {
    grid-lane "$repo" feat/widget "add the widget"
    run grid-lanes usage --since 1d
    assert_success
    assert_output --partial 'Total  $1.00'
    assert_output --partial 'repo--feat-widget'
    assert_output --partial 'total                                            $0.25'
    run grid-lanes usage --since soon
    assert_failure 2
}

# transcript <lane>: the transcript directory Claude Code keeps for a recorded lane.
transcript() {
    dir=$HOME/.claude/projects/$(printf '%s' "$(cd "$BATS_TEST_TMPDIR" && pwd -P)/wt-$1" | tr '/.' '--')
    mkdir -p "$dir"
    printf '%s' "$dir/s.jsonl"
}

# line <kind> <json fields...>: one transcript line, written by python for exact JSON.
transcript_lines() {
    python3 - "$1" <<'PY'
import json, sys
lines = [
    {"type": "api-request-route", "credential": "SECRET-ROUTE"},
    {"type": "assistant", "message": {"content": [{"type": "text", "text": "I will add the test first.\x1b]52;c;cGF3bmVk\x07"}]}},
    {"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "Bash", "input": {"command": "python3 -m unittest", "description": "run"}}]}},
    {"type": "user", "message": {"content": [{"type": "tool_result", "content": "\n".join("line %d" % i for i in range(1, 9))}]}},
    {"type": "user", "message": {"content": [{"type": "tool_result", "content": "PATH=" + "x" * 400}]}},
    {"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "Edit", "input": {"file_path": "/w/calc.py", "old_string": "a", "new_string": "b"}}]}},
]
with open(sys.argv[1], "a") as out:
    for line in lines:
        out.write(json.dumps(line) + "\n")
PY
}

@test "watch --here renders a finished lane's transcript readably and safely" {
    record done done
    transcript_lines "$(transcript done)"
    run grid-lanes watch --here done
    assert_success
    assert_output --partial "I will add the test first."
    assert_output --partial "\$ python3 -m unittest"
    assert_output --partial "  line 1"
    assert_output --partial "  … 3 more lines"
    assert_output --partial "Edit /w/calc.py"
    assert_output --partial "done: lane is done"
    refute_output --partial "line 8"
    refute_output --partial "$(printf 'x%.0s' $(seq 250))"
    assert_output --partial "PATH=xxx"
    refute_output --partial "SECRET-ROUTE"
    refute_output --partial $'\x1b'
    refute_output --partial $'\x07'
}

@test "watch --here follows a live lane until it stops" {
    sleep 3 &
    live=$!
    record live running "$live"
    file=$(transcript live)
    : > "$file"
    (sleep 1; transcript_lines "$file") &
    run timeout 30 grid-lanes watch --here live
    assert_success
    assert_output --partial "I will add the test first."
    assert_output --partial "live: lane is lost"
}

@test "watch opens a Zellij pane inside Zellij and refuses unknown lanes" {
    record done done
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "%s/zellij.args"\n' "$BATS_TEST_TMPDIR" > "$fake/zellij"
    chmod +x "$fake/zellij"
    ZELLIJ=0 run grid-lanes watch done
    assert_success
    run cat "$BATS_TEST_TMPDIR/zellij.args"
    assert_output "run --name done -- grid-lanes watch --here done"
    run grid-lanes watch nope
    assert_failure 1
    run grid-lanes watch ../x
    assert_failure 1
}
