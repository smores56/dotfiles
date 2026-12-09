#!/usr/bin/env bats
# The one owner of the pane/tab lookups: id spelling, liveness, focused and
# empty tab state, JSON parsing, and the CLI listings every wrapper shares.

load helpers

bin=$dotfiles_root/common/.local/bin

@test "agents_zellij exposes the T2 surface" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

for name in ("pane_ref", "pane_id", "is_live", "find_pane", "find_by_title",
             "active_tab", "focused_pane", "tab_is_empty", "parse_list",
             "cli_panes", "cli_tabs"):
    assert callable(getattr(agents_zellij, name)), name
PY
    assert_success
}

@test "pane_ref accepts both spellings and pane_id round-trips" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

assert agents_zellij.pane_ref("terminal_7") == ("terminal", "7")
assert agents_zellij.pane_ref(7) == ("terminal", "7")
assert agents_zellij.pane_ref("7") == ("terminal", "7")
assert agents_zellij.pane_ref("plugin_2") == ("plugin", "2")

pane = {"id": 7, "is_plugin": False}
assert agents_zellij.pane_id(pane) == "terminal_7"
assert agents_zellij.pane_ref(agents_zellij.pane_id(pane)) == ("terminal", "7")

plugin = {"id": 2, "is_plugin": True}
assert agents_zellij.pane_id(plugin) == "plugin_2"
assert agents_zellij.pane_ref(agents_zellij.pane_id(plugin)) == ("plugin", "2")
PY
    assert_success
}

@test "is_live rejects plugins, exits, and held corpses" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

live = {"id": 1, "is_plugin": False, "exited": False, "is_held": False}
assert agents_zellij.is_live(live)
assert not agents_zellij.is_live({**live, "is_plugin": True})
assert not agents_zellij.is_live({**live, "exited": True})
assert not agents_zellij.is_live({**live, "is_held": True})
PY
    assert_success
}

@test "find_pane selects the kind and number, never another kind's same number" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

panes = [
    {"id": 7, "is_plugin": False},
    {"id": 7, "is_plugin": True},
    {"id": 8, "is_plugin": False},
]
assert agents_zellij.find_pane(panes, "terminal_7") is panes[0]
assert agents_zellij.find_pane(panes, 7) is panes[0]
assert agents_zellij.find_pane(panes, "plugin_7") is panes[1]
assert agents_zellij.find_pane(panes, "9") is None
PY
    assert_success
}

@test "find_by_title honours the tab filter and skips plugin panes" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

panes = [
    {"id": 1, "tab_id": 0, "title": "worker", "is_plugin": False},
    {"id": 2, "tab_id": 1, "title": "worker", "is_plugin": False},
    {"id": 3, "tab_id": 0, "title": "worker", "is_plugin": True},
]
assert agents_zellij.find_by_title(panes, "worker") is panes[0]
assert agents_zellij.find_by_title(panes, "worker", 1) is panes[1]
assert agents_zellij.find_by_title(panes, "missing") is None

tabs = [{"tab_id": 2, "name": "docs"}]
assert agents_zellij.find_by_title(tabs, "docs") is tabs[0]
PY
    assert_success
}

@test "active_tab and focused_pane report only a complete answer" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

tabs = [{"tab_id": 0, "active": False}, {"tab_id": 1, "active": True}]
assert agents_zellij.active_tab(tabs) == 1
assert agents_zellij.active_tab([{"tab_id": 0, "active": False}]) is None
assert agents_zellij.active_tab([{"active": True}]) is None

panes = [
    {"id": 3, "tab_id": 0, "is_focused": True},
    {"id": 4, "tab_id": 1, "is_focused": True},
    {"id": 5, "tab_id": 1, "is_focused": False},
]
assert agents_zellij.focused_pane(panes, 1) == "terminal_4"
assert agents_zellij.focused_pane(panes, 2) is None
assert agents_zellij.focused_pane([{"id": None, "tab_id": 1, "is_focused": True}], 1) is None
PY
    assert_success
}

@test "tab_is_empty ignores plugins and the pane being closed" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

panes = [
    {"id": 1, "tab_id": 0, "is_plugin": False},
    {"id": 2, "tab_id": 0, "is_plugin": True},
    {"id": 3, "tab_id": 1, "is_plugin": False},
]
assert not agents_zellij.tab_is_empty(panes, 0)
assert agents_zellij.tab_is_empty(panes, 0, closing="terminal_1")
assert agents_zellij.tab_is_empty(panes, 0, closing={"id": 1})
assert not agents_zellij.tab_is_empty(panes, 0, closing="terminal_3")
assert agents_zellij.tab_is_empty(panes, 2)
assert not agents_zellij.tab_is_empty(panes, None)
PY
    assert_success
}

@test "parse_list returns None for an unreadable listing" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

assert agents_zellij.parse_list('[{"id": 1}]') == [{"id": 1}]
assert agents_zellij.parse_list("") == []
assert agents_zellij.parse_list("not json") is None
assert agents_zellij.parse_list('{"id": 1}') is None
PY
    assert_success
}

@test "cli_panes and cli_tabs run the session action and parse JSON" {
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    cat > "$fake/zellij" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"$LOG"
case $4 in
    list-panes) printf '[{"id": 7, "is_plugin": false, "exited": false, "is_held": false}]\n' ;;
    list-tabs) printf '[{"tab_id": 3, "name": "docs", "active": true}]\n' ;;
esac
FAKE
    chmod +x "$fake/zellij"
    export LOG=$BATS_TEST_TMPDIR/log
    : > "$LOG"
    run env LOG="$LOG" ZELLIJ_BIN="$fake/zellij" PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

assert agents_zellij.cli_panes("host") == [
    {"id": 7, "is_plugin": False, "exited": False, "is_held": False}
]
assert agents_zellij.cli_tabs("host") == [{"tab_id": 3, "name": "docs", "active": True}]
PY
    assert_success
    run grep -qF -- '--session host action list-panes -j -a' "$LOG"
    assert_success
    run grep -qF -- '--session host action list-tabs -j' "$LOG"
    assert_success
}

@test "cli listings return None when zellij cannot answer" {
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    cat > "$fake/zellij" <<'FAKE'
#!/bin/sh
printf 'not json\n'
exit "${FAKE_STATUS:-0}"
FAKE
    chmod +x "$fake/zellij"
    run env FAKE_STATUS=1 ZELLIJ_BIN="$fake/zellij" PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

assert agents_zellij.cli_panes("host") is None
assert agents_zellij.cli_tabs("host") is None
PY
    assert_success
    run env FAKE_STATUS=0 ZELLIJ_BIN="$fake/zellij" PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

assert agents_zellij.cli_panes("host") is None
assert agents_zellij.cli_tabs("host") is None
PY
    assert_success
    run env ZELLIJ_BIN="$BATS_TEST_TMPDIR/missing" PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

assert agents_zellij.cli_panes("host") is None
assert agents_zellij.cli_tabs("host") is None
PY
    assert_success
}

@test "no wrapper redefines the lookup helpers" {
    for wrapper in agents-mcp agents-collect agents-session agents-tab agents-run agents-dispatch; do
        run grep -Eq '^def (terminal_pane|pane_id|pane_ref|is_live)\(' "$bin/$wrapper"
        assert_failure
        run grep -q '^import agents_zellij' "$bin/$wrapper"
        assert_success
    done
    run grep -Eq '^def (pane_kind|find_pane)\(' "$bin/agents-mcp"
    assert_failure
    run grep -q 'agents_zellij.find_pane' "$bin/agents-mcp"
    assert_success
    run grep -q 'agents_zellij.find_by_title' "$bin/agents-mcp"
    assert_success
    run grep -q 'agents_zellij.cli_panes' "$bin/agents-collect"
    assert_success
    run grep -q 'agents_zellij.is_live' "$bin/agents-collect"
    assert_success
}
