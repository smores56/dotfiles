#!/usr/bin/env bats
# The one orchestrator chord: ensure the session, show the agents tab, launch
# only when no orchestrator is live, and stack the tab's other sessions beneath
# it. A second run in the settled state only reads.
load helpers

helper=$dotfiles_root/common/.local/bin/agents-focus-orchestrator

# fake_rpc: a stand-in for agents-zellij-rpc that keeps the tab and pane tables
# in $FAKE_STATE, applies the small subset of zellij semantics the helper
# depends on, and logs every op as one line.
fake_rpc() {
    cat >"$fake/agents-zellij-rpc" <<'PY'
#!/usr/bin/env python3
import json, os, sys

args = sys.argv[1:]
req = json.load(open(args[args.index("--request") + 1]))
state_path = os.environ["FAKE_STATE"]
try:
    state = json.load(open(state_path))
except Exception:
    state = {"tabs": [], "panes": [], "stacks": {}, "clients": 0, "next_tab": 3, "next_pane": 30}

def pid(pane):
    return ("plugin_" if pane.get("is_plugin") else "terminal_") + str(pane["id"])

op = req.get("op")
line = op + " session=" + str(req.get("session"))
for key in ("tab", "name", "command", "pane"):
    if key in req and req[key] is not None:
        line += " %s=%s" % (key, req[key])
if "panes" in req:
    line += " panes=" + " ".join(req["panes"])
with open(os.environ["FAKE_LOG"], "a") as log:
    log.write(line + "\n")

def find_tab(tab_id):
    return next((t for t in state["tabs"] if t["tab_id"] == tab_id), None)

def tab_of(pane_id):
    return next((p["tab_id"] for p in state["panes"] if pid(p) == pane_id), None)

def stack_geometry(state, tab_id, ids):
    for pane in state["panes"]:
        if pane.get("tab_id") != tab_id or pane.get("is_plugin"):
            continue
        if pid(pane) not in ids:
            continue
        pane["pane_x"], pane["pane_y"] = 0, 1
        pane["pane_rows"], pane["pane_columns"] = 40, 100
        pane["is_focused"] = pid(pane) == ids[-1]
        pane["is_suppressed"] = pid(pane) != ids[-1]

if op == "list_tabs":
    out = json.dumps(state["tabs"])
elif op == "list_panes":
    out = json.dumps(state["panes"])
elif op == "list_clients":
    out = "CLIENT_ID  ZELLIJ_PANE_ID RUNNING_COMMAND\n" + "".join(
        "1          terminal_0     N/A\n" for _ in range(state.get("clients", 0)))
elif op == "dump_layout":
    # Only the stack block matters to the caller: its pane order, top first.
    titles = {pid(pane): pane.get("title") for pane in state["panes"]}
    stack = next(iter(state.get("stacks", {}).values()), [])
    rows = "".join('            pane name="%s" {\n            }\n' % titles.get(name, name)
                   for name in stack)
    out = 'layout {\n    tab name="agents" {\n        pane stacked=true {\n' + rows + \
          '        }\n    }\n}\n'
elif op == "new_tab":
    tab_id = state["next_tab"]
    state["next_tab"] += 1
    state["tabs"].append({"tab_id": tab_id, "name": req.get("name"), "active": True})
    for tab in state["tabs"]:
        tab["active"] = tab["tab_id"] == tab_id
    if req.get("command"):
        state["panes"].append({
            "id": state["next_pane"], "is_plugin": False, "tab_id": tab_id,
            "exited": False, "is_held": False, "is_focused": True,
            "is_suppressed": False, "title": "🪄 orchestrator",
            "terminal_command": req["command"],
            "pane_x": 0, "pane_y": 1, "pane_rows": 40, "pane_columns": 100,
        })
        state["next_pane"] += 1
    out = str(tab_id)
elif op == "new_pane":
    # A renderer the chord launched can fail to report two ways: its pane is
    # never listed, or it is listed already dead. FAKE_STATUS_MODE stages each
    # without changing the other panes.
    mode = os.environ.get("FAKE_STATUS_MODE", "")
    is_status = req.get("name") == "📊 agents-status"
    tab_id = req["tab"]
    for pane in state["panes"]:
        if pane.get("tab_id") == tab_id:
            pane["is_focused"] = False
    pane_id = state["next_pane"]
    used = {pane["id"] for pane in state["panes"]}
    while pane_id in used:
        pane_id += 1
    state["next_pane"] = pane_id + 1
    if not (is_status and mode == "vanish"):
        # A tiled split halves the space instead of sharing one geometry, which
        # is what tells a fresh split apart from a stack.
        siblings = [pane for pane in state["panes"]
                    if pane.get("tab_id") == tab_id and not pane.get("is_plugin")]
        columns = siblings[0]["pane_columns"] // 2 if siblings else 100
        for pane in siblings:
            pane["pane_columns"] = columns
        state["panes"].append({
            "id": pane_id, "is_plugin": False, "tab_id": tab_id,
            "exited": is_status and mode == "exit",
            "is_held": False, "is_focused": True,
            "is_suppressed": False, "title": req.get("name") or "🪄 orchestrator",
            "terminal_command": req["command"],
            "pane_x": columns, "pane_y": 1, "pane_rows": 40, "pane_columns": columns,
        })
    out = "terminal_" + str(pane_id)
elif op == "rename_pane":
    want = req["pane"]
    for pane in state["panes"]:
        if pid(pane) == want:
            pane["title"] = req["name"]
    out = ""
elif op == "go_to_tab":
    for tab in state["tabs"]:
        tab["active"] = tab["tab_id"] == req["tab"]
    out = ""
elif op == "focus_pane":
    tab_id = tab_of(req["pane"])
    for pane in state["panes"]:
        if pane.get("tab_id") == tab_id and not pane.get("is_plugin"):
            pane["is_focused"] = pid(pane) == req["pane"]
            # Focusing a stacked pane expands it and collapses its siblings.
            pane["is_suppressed"] = pid(pane) != req["pane"]
    out = ""
elif op == "stack_panes":
    ids = req["panes"]
    tab_id = tab_of(ids[0])
    # zellij keeps the given order as the stack list and focuses the last id.
    # Every member then reports the one geometry, and only the expanded pane is
    # unsuppressed, so the stack is read back as a shared geometry, not as rows
    # stacked down the screen.
    state.setdefault("stacks", {})[str(tab_id)] = ids
    stack_geometry(state, tab_id, ids)
    out = ""
else:
    print(json.dumps({"ok": False, "error": "unknown op " + str(op)}))
    sys.exit(2)

json.dump(state, open(state_path, "w"))
print(json.dumps({"ok": True, "result": {"session": req.get("session"), "output": out}}))
PY
    chmod +x "$fake/agents-zellij-rpc"
    cat >"$fake/zellij-terminal" <<'SH'
#!/bin/sh
printf 'zellij-terminal %s\n' "$*" >>"$FAKE_LOG"
python3 - "$FAKE_STATE" <<'PY'
import json, sys
path = sys.argv[1]
state = json.load(open(path))
state["clients"] = 1
json.dump(state, open(path, "w"))
PY
SH
    chmod +x "$fake/zellij-terminal"
}

# pane <id> <tab> <command> [focused] [suppressed] [x] [y] [rows] [cols]: one row.
pane() {
    python3 - "$FAKE_STATE" "$@" <<'PY'
import json, sys
path, pane_id, tab, command = sys.argv[1:5]
extra = sys.argv[5:]
focused = extra[0] == "1" if len(extra) > 0 else False
suppressed = extra[1] == "1" if len(extra) > 1 else False
x = int(extra[2]) if len(extra) > 2 else 0
y = int(extra[3]) if len(extra) > 3 else 1
rows = int(extra[4]) if len(extra) > 4 else 20
cols = int(extra[5]) if len(extra) > 5 else 100
state = json.load(open(path))
state["panes"].append({
    "id": int(pane_id), "is_plugin": False, "tab_id": int(tab),
    "exited": False, "is_held": False, "is_focused": focused,
    "is_suppressed": suppressed, "title": "pane",
    "terminal_command": command,
    "pane_x": x, "pane_y": y, "pane_rows": rows, "pane_columns": cols,
})
json.dump(state, open(path, "w"))
PY
}

# seed_status <id> <tab> <y> <rows>: a live status pane already in the tab.
seed_status() {
    python3 - "$FAKE_STATE" "$@" <<'PY'
import json, sys
path, pane_id, tab, y, rows = sys.argv[1:6]
state = json.load(open(path))
state["panes"].append({
    "id": int(pane_id), "is_plugin": False, "tab_id": int(tab),
    "exited": False, "is_held": False, "is_focused": False,
    "is_suppressed": False, "title": "agents-status",
    "terminal_command": "agents-status",
    "pane_x": 0, "pane_y": int(y), "pane_rows": int(rows), "pane_columns": 100,
})
json.dump(state, open(path, "w"))
PY
}

seed_tab() {
    python3 - "$FAKE_STATE" "$@" <<'PY'
import json, sys
path, tab_id, name, active = sys.argv[1:5]
state = json.load(open(path))
state["tabs"].append({"tab_id": int(tab_id), "name": name, "active": active == "1"})
json.dump(state, open(path, "w"))
PY
}

seed_stack() {
    python3 - "$FAKE_STATE" "$@" <<'PY'
import json, sys
path, tab, *ids = sys.argv[1:]
state = json.load(open(path))
state.setdefault("stacks", {})[tab] = ids
for pane in state["panes"]:
    if pane.get("tab_id") != int(tab) or pane.get("is_plugin"):
        continue
    name = ("plugin_" if pane.get("is_plugin") else "terminal_") + str(pane["id"])
    if name not in ids:
        continue
    pane["pane_x"], pane["pane_y"] = 0, 1
    pane["pane_rows"], pane["pane_columns"] = 40, 100
    pane["is_focused"] = name == ids[0]
    pane["is_suppressed"] = name != ids[0]
json.dump(state, open(path, "w"))
PY
}

seed_plugin() {
    python3 - "$FAKE_STATE" "$@" <<'PY'
import json, sys
path, pane_id, tab = sys.argv[1:4]
state = json.load(open(path))
state["panes"].append({"id": int(pane_id), "is_plugin": True, "tab_id": int(tab),
                       "exited": False, "is_held": False, "is_focused": False,
                       "is_suppressed": True, "title": "zellij:bars",
                       "terminal_command": None})
json.dump(state, open(path, "w"))
PY
}

setup() {
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    export PATH="$fake:$PATH"
    export FAKE_LOG=$BATS_TEST_TMPDIR/log
    export FAKE_STATE=$BATS_TEST_TMPDIR/state.json
    export XDG_STATE_HOME=$BATS_TEST_TMPDIR/state
    export AGENTS_SESSION=testhost
    unset ZELLIJ_SESSION_NAME ZELLIJ_PANE_ID ZELLIJ
    : >"$FAKE_LOG"
    printf '{"tabs":[],"panes":[],"clients":0,"next_tab":3,"next_pane":30}\n' >"$FAKE_STATE"
    fake_rpc
    cat >"$fake/agents-status" <<'SH'
#!/bin/sh
exit 0
SH
    chmod +x "$fake/agents-status"
}

run_helper() {
    run "$helper"
}

@test "the helper parses" {
    run python3 -c 'import py_compile,sys; py_compile.compile(sys.argv[1], doraise=True)' "$helper"
    assert_success
}

@test "a cold desktop chord creates the session, tab, orchestrator and status pane" {
    run_helper
    assert_success
    # zellij-terminal is detached, so give its fake a moment to log the call.
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        grep -qF 'zellij-terminal testhost' "$FAKE_LOG" && break
        sleep 0.05
    done
    run cat "$FAKE_LOG"
    assert_line 'zellij-terminal testhost'
    assert_line "new_tab session=testhost name=agents command=$HOME/.local/bin/agents-orchestrator"
    assert_line "new_pane session=testhost tab=3 name=📊 agents-status command=$fake/agents-status"
    assert_line 'stack_panes session=testhost panes=terminal_30 terminal_31'
    assert_line 'focus_pane session=testhost pane=terminal_30'
    run python3 - "$FAKE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1]))
tabs = state["tabs"]
panes = state["panes"]
assert len(tabs) == 1 and tabs[0]["name"] == "agents" and tabs[0]["active"], tabs
assert len(panes) == 2, panes
orch = next(p for p in panes if (p.get("terminal_command") or "").endswith("/agents-orchestrator"))
status = next(p for p in panes if p["title"] == "📊 agents-status")
assert orch["is_focused"] and not orch["is_suppressed"], orch
assert not status["is_focused"], status
assert state["stacks"]["3"] == ["terminal_30", "terminal_31"], state["stacks"]
assert orch["pane_x"] == status["pane_x"] and orch["pane_rows"] == status["pane_rows"], (orch, status)
PY
    assert_success
}

@test "an agents tab without an orchestrator launches exactly one and stacks it on top" {
    seed_tab 3 agents 1
    seed_plugin 0 3
    pane 25 3 /usr/local/bin/maki 1 0 0 1
    run_helper
    assert_success
    run cat "$FAKE_LOG"
    assert_line "new_pane session=testhost tab=3 command=$HOME/.local/bin/agents-orchestrator"
    assert_line "new_pane session=testhost tab=3 name=📊 agents-status command=$fake/agents-status"
    refute_line --partial 'new_tab'
    # zellij lists a stack top row first and focuses the last id. The new
    # orchestrator is pane 30 and the status pane 31, so they go first and
    # second; the explicit focus keeps the orchestrator expanded and visible.
    assert_line 'stack_panes session=testhost panes=terminal_30 terminal_31 terminal_25'
    assert_line 'focus_pane session=testhost pane=terminal_30'
    run python3 - "$FAKE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1]))
orch = next(p for p in state["panes"]
            if (p.get("terminal_command") or "").endswith("/agents-orchestrator"))
status = next(p for p in state["panes"] if p["title"] == "📊 agents-status")
worker = next(p for p in state["panes"] if p["id"] == 25)
assert state["stacks"]["3"] == ["terminal_30", "terminal_31", "terminal_25"], state["stacks"]
assert orch["is_focused"] and not orch["is_suppressed"], orch
assert len({(p["pane_x"], p["pane_y"], p["pane_rows"], p["pane_columns"])
            for p in (orch, status, worker)}) == 1, (orch, status, worker)
PY
    assert_success
}

@test "the stack takes the tab's live sessions in orchestrator, status then others order" {
    seed_tab 3 agents 1
    seed_tab 4 workers 0
    seed_plugin 0 3
    pane 30 3 "$HOME/.local/bin/agents-orchestrator" 1 0
    pane 25 3 /usr/local/bin/maki 0 0 0 21
    pane 41 3 /usr/local/bin/maki 0 0 0 41
    pane 50 4 /usr/local/bin/maki 1 0
    run_helper
    assert_success
    run cat "$FAKE_LOG"
    assert_line 'stack_panes session=testhost panes=terminal_30 terminal_31 terminal_25 terminal_41'
    refute_line --partial 'terminal_50'
    refute_line --partial 'plugin_0'
    run python3 - "$FAKE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1]))
assert state["stacks"]["3"] == ["terminal_30", "terminal_31", "terminal_25", "terminal_41"], state["stacks"]
PY
    assert_success
}

@test "a live orchestrator is never launched a second time" {
    seed_tab 3 agents 1
    pane 30 3 "$HOME/.local/bin/agents-orchestrator" 1 0
    run_helper
    assert_success
    run cat "$FAKE_LOG"
    refute_line "new_pane session=testhost tab=3 command=$HOME/.local/bin/agents-orchestrator"
    refute_line --partial 'new_tab'
}

@test "a missing status pane is created once and not duplicated on a second run" {
    seed_tab 3 agents 1
    pane 30 3 "$HOME/.local/bin/agents-orchestrator" 1 0
    pane 25 3 /usr/local/bin/maki 0 0 0 21
    run_helper
    assert_success
    run cat "$FAKE_LOG"
    assert_line "new_pane session=testhost tab=3 name=📊 agents-status command=$fake/agents-status"
    refute_line --partial 'rename_pane'
    : >"$FAKE_LOG"
    run_helper
    assert_success
    run cat "$FAKE_LOG"
    refute_line --partial 'new_pane'
    refute_line --partial 'rename_pane'
    run python3 - "$FAKE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1]))
statuses = [p for p in state["panes"]
            if (p.get("title") or "").endswith("agents-status")]
assert len(statuses) == 1, statuses
PY
    assert_success
}

@test "settled returns 0 with no RPC when the order is already right" {
    seed_tab 3 agents 1
    pane 30 3 "$HOME/.local/bin/agents-orchestrator" 1 0 0 1 39
    seed_status 31 3 2 1
    pane 25 3 /usr/local/bin/maki 0 0 0 3 1
    seed_stack 3 terminal_30 terminal_31 terminal_25
    export ZELLIJ_SESSION_NAME=testhost ZELLIJ_PANE_ID=25
    run_helper
    assert_success
    run cat "$FAKE_LOG"
    refute_line --partial 'zellij-terminal'
    refute_line --partial 'new_tab'
    refute_line --partial 'new_pane'
    refute_line --partial 'go_to_tab'
    refute_line --partial 'focus_pane'
    refute_line --partial 'stack_panes'
    assert_line 'list_tabs session=testhost'
    assert_line 'list_panes session=testhost'
    assert_line 'dump_layout session=testhost'
}

@test "a stack whose status pane is not second is repaired" {
    seed_tab 3 agents 1
    pane 30 3 "$HOME/.local/bin/agents-orchestrator" 1 0 0 1 39
    seed_status 31 3 1 39
    pane 25 3 /usr/local/bin/maki 0 0 0 1 39
    seed_stack 3 terminal_31 terminal_30 terminal_25
    run_helper
    assert_success
    run cat "$FAKE_LOG"
    assert_line 'stack_panes session=testhost panes=terminal_30 terminal_31 terminal_25'
    assert_line 'focus_pane session=testhost pane=terminal_30'
    run python3 - "$FAKE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1]))
assert state["stacks"]["3"] == ["terminal_30", "terminal_31", "terminal_25"], state["stacks"]
PY
    assert_success
}

@test "a stack without a status pane is repaired" {
    seed_tab 3 agents 1
    pane 30 3 "$HOME/.local/bin/agents-orchestrator" 1 0 0 1 39
    pane 25 3 /usr/local/bin/maki 0 0 0 2 1
    seed_stack 3 terminal_30 terminal_25
    run_helper
    assert_success
    run cat "$FAKE_LOG"
    assert_line "new_pane session=testhost tab=3 name=📊 agents-status command=$fake/agents-status"
    assert_line 'stack_panes session=testhost panes=terminal_30 terminal_31 terminal_25'
    assert_line 'focus_pane session=testhost pane=terminal_30'
    run python3 - "$FAKE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1]))
assert state["stacks"]["3"] == ["terminal_30", "terminal_31", "terminal_25"], state["stacks"]
PY
    assert_success
}

@test "a missing agents-status binary warns and still orders without it" {
    rm "$fake/agents-status"
    # The ambient PATH carries the real renderer on an installed machine, which
    # would make the helper find one that this test removed. Keep only what the
    # helper needs to run: its interpreter and the fake RPC.
    PATH="$fake:/usr/bin:/bin"
    export PATH
    seed_tab 3 agents 1
    pane 30 3 "$HOME/.local/bin/agents-orchestrator" 1 0 0 1 39
    pane 25 3 /usr/local/bin/maki 0 0 50 1 20 50
    run_helper
    assert_success
    assert_output --partial 'agents-status is not on PATH'
    run cat "$FAKE_LOG"
    refute_line 'name=agents-status'
    assert_line 'stack_panes session=testhost panes=terminal_30 terminal_25'
    run python3 - "$FAKE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1]))
assert not [p for p in state["panes"] if p.get("title") == "agents-status"], state["panes"]
PY
    assert_success
}

@test "a renderer that is spawned but never listed warns once and stacks without it" {
    export FAKE_STATUS_MODE=vanish
    seed_tab 3 agents 1
    pane 30 3 "$HOME/.local/bin/agents-orchestrator" 1 0 0 1 39
    pane 25 3 /usr/local/bin/maki 0 0 0 20 20
    run_helper
    assert_success
    warnings=$(printf '%s\n' "$output" | grep -cF 'did not come up in the agents tab')
    [ "$warnings" -eq 1 ]
    # The launch is attempted once and not retried in the same run.
    attempts=$(grep -cF 'new_pane session=testhost tab=3 name=📊 agents-status' "$FAKE_LOG")
    [ "$attempts" -eq 1 ]
    run cat "$FAKE_LOG"
    assert_line 'stack_panes session=testhost panes=terminal_30 terminal_25'
    assert_line 'focus_pane session=testhost pane=terminal_30'
    run python3 - "$FAKE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1]))
assert [p for p in state["panes"] if p.get("id") == 31] == [], state["panes"]
assert state["stacks"]["3"] == ["terminal_30", "terminal_25"], state["stacks"]
orch = next(p for p in state["panes"] if p["id"] == 30)
assert orch["is_focused"] and not orch["is_suppressed"], orch
PY
    assert_success
}

@test "a renderer that exits immediately warns once, is left in place and skipped" {
    export FAKE_STATUS_MODE=exit
    seed_tab 3 agents 1
    pane 30 3 "$HOME/.local/bin/agents-orchestrator" 1 0 0 1 39
    pane 25 3 /usr/local/bin/maki 0 0 0 20 20
    run_helper
    assert_success
    warnings=$(printf '%s\n' "$output" | grep -cF 'did not come up in the agents tab')
    [ "$warnings" -eq 1 ]
    attempts=$(grep -cF 'new_pane session=testhost tab=3 name=📊 agents-status' "$FAKE_LOG")
    [ "$attempts" -eq 1 ]
    run cat "$FAKE_LOG"
    assert_line 'stack_panes session=testhost panes=terminal_30 terminal_25'
    assert_line 'focus_pane session=testhost pane=terminal_30'
    refute_line --partial 'rename_pane'
    run python3 - "$FAKE_STATE" <<'PY'
import json, sys
state = json.load(open(sys.argv[1]))
dead = next(p for p in state["panes"] if p["id"] == 31)
assert dead["exited"] and dead["title"] == "📊 agents-status", dead
assert state["stacks"]["3"] == ["terminal_30", "terminal_25"], state["stacks"]
orch = next(p for p in state["panes"] if p["id"] == 30)
assert orch["is_focused"] and not orch["is_suppressed"], orch
PY
    assert_success
}

@test "inside a pane the current session is targeted without raising a window" {
    seed_tab 3 agents 1
    pane 30 3 "$HOME/.local/bin/agents-orchestrator" 1 0
    export ZELLIJ_SESSION_NAME=testhost ZELLIJ_PANE_ID=25
    run_helper
    assert_success
    run cat "$FAKE_LOG"
    refute_line --partial 'zellij-terminal'
    assert_line 'list_tabs session=testhost'
}

@test "an unreadable pane table is an error, not a blind launch" {
    seed_tab 3 agents 1
    export ZELLIJ_SESSION_NAME=testhost ZELLIJ_PANE_ID=25
    cat >"$fake/agents-zellij-rpc" <<'SH'
#!/bin/sh
printf 'not json\n'
exit 2
SH
    chmod +x "$fake/agents-zellij-rpc"
    run_helper
    assert_failure
    run grep -qF 'new_pane' "$FAKE_LOG"
    assert_failure
}
