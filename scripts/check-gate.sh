# shellcheck shell=sh
# The gate's pass stamp: one exact tree and base, written only by a clean run
# whose suites and statics all passed. `mise run check`/`check:changed` write it
# and .githooks/pre-push reads it, so commit-then-gate-then-push does not pay
# for the same suites twice. A new commit, amend, rebase, or moved base changes
# the key and misses; a dirty tree cannot stamp because it is not HEAD's tree.
#
# Source this file. GATE_BASE names the base (default origin/main).
#
# The stamp lives under `git rev-parse --git-path gate`, so it is per worktree
# and dies with it.

gate_stamp_key() {
    local tree base
    tree=$(git rev-parse --verify 'HEAD^{tree}') || return 1
    base=$(git merge-base "${GATE_BASE:-origin/main}" HEAD) || return 1
    printf '%s-%s\n' "$tree" "$base"
}

gate_stamp_path() {
    local key
    key=$(gate_stamp_key) || return 1
    printf '%s/%s.ok\n' "$(git rev-parse --git-path gate)" "$key"
}

gate_stamp_match() {
    local path
    path=$(gate_stamp_path) || return 1
    [ -f "$path" ]
}

gate_stamp_write() {
    local path
    [ -z "$(git status --porcelain)" ] || return 1
    path=$(gate_stamp_path) || return 1
    mkdir -p "${path%/*}" && : >"$path"
}
