-- The panel is a projection over registry, panes, and attention.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/home/.config/maki/lua/?.lua;" .. package.path
local panel = require("panel")

local passed, failed = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        io.stderr:write("not ok: " .. name .. ": " .. tostring(err) .. "\n")
    end
end
local function eq(got, want)
    if got ~= want then
        error(string.format("expected %q, got %q", tostring(want), tostring(got)), 2)
    end
end

local function pane(tab, status, extra, id)
    local p = { id = id or 7, is_plugin = false, tab_name = tab, pane_cwd = "/srv/git/github.com/smores56/dotfiles/.worktrees/" .. tab,
        attention = { status = status, text = "" } }
    for k, v in pairs(extra or {}) do p[k] = v end
    return p
end

test("rows sort by attention, then tab", function()
    local rows = panel.rows({
        workers = {
            { id = "a", tab = "done-one", pane = "1" },
            { id = "b", tab = "blocked", pane = "2" },
            { id = "c", tab = "working", pane = "3" },
            { id = "d", tab = "failed", pane = "4" },
        },
        panes = {
            pane("done-one", "Done", nil, 1),
            pane("blocked", "NeedsYou", nil, 2),
            pane("working", "Working", nil, 3),
            pane("failed", "Failed", nil, 4),
        },
    })
    local order = {}
    for _, row in ipairs(rows) do order[#order + 1] = row.tab end
    eq(table.concat(order, ","), "blocked,failed,working,done-one")
end)

test("a worker with no pane is stopped, not missing", function()
    local rows = panel.rows({
        workers = { { id = "a", tab = "gone" } },
        panes = {},
    })
    eq(#rows, 1)
    eq(rows[1].state, "Stopped")
    eq(rows[1].pane, nil)
end)

test("the repo comes from pane_cwd, not the worktree name", function()
    local rows = panel.rows({
        workers = { { id = "a", tab = "fix-it", pane = "7" } },
        panes = { pane("fix-it", "Working") },
    })
    eq(rows[1].repo, "dotfiles")
end)

test("unread messages and a verdict show on the label", function()
    local rows = panel.rows({
        workers = { { id = "a", tab = "fix-it", pane = "7" } },
        panes = { pane("fix-it", "Done") },
        unread = { a = 2 },
        verdict = { a = "green" },
    })
    eq(panel.label(rows[1]), "v fix-it dotfiles [2] (green)")
end)

local function session(id, status, extra)
    local s = {
        id = id,
        title = id,
        cwd = "/srv/git/github.com/smores56/dotfiles",
        status = status,
        resumable = true,
        zellij_session = "smortress",
        pane = "terminal_7",
        updated_at = 100,
    }
    for k, v in pairs(extra or {}) do s[k] = v end
    return s
end

test("one row per session, with the presence status as the state", function()
    local rows = panel.rows({
        sessions = {
            session("a", "needs_input"),
            session("b", "working"),
            session("c", "idle"),
            session("d", nil),
            session("e", "null"),
        },
        panes = {},
    })
    eq(#rows, 5)
    local state = {}
    for _, row in ipairs(rows) do state[row.id] = row.state end
    eq(state.a, "NeedsYou")
    eq(state.b, "Working")
    eq(state.c, "Idle")
    eq(state.d, "Idle")
    eq(state.e, "Idle")
end)

test("a session joins its pane by the pane id the record kept, not the tab name", function()
    local rows = panel.rows({
        sessions = {
            session("a", "working", { pane = "terminal_3" }),
            session("b", "idle", { pane = "terminal_4" }),
        },
        panes = {
            pane("agents", "Working", nil, 3),
            pane("agents", "Idle", nil, 4),
        },
    })
    local by = {}
    for _, row in ipairs(rows) do by[row.id] = row end
    -- Both panes wear the shared "agents" tab name, so only the id can join.
    eq(by.a.tab, "agents")
    eq(by.a.pane, "3")
    eq(by.b.pane, "4")
end)

test("pane attention Failed or Done wins over the session status", function()
    local rows = panel.rows({
        sessions = {
            session("a", "working", { pane = "terminal_5" }),
            session("b", "idle", { pane = "terminal_6" }),
        },
        panes = {
            pane("agents", "Done", nil, 5),
            pane("agents", "Failed", nil, 6),
        },
    })
    local state = {}
    for _, row in ipairs(rows) do state[row.id] = row.state end
    eq(state.a, "Done")
    eq(state.b, "Failed")
end)

test("the label uses the session title, never the Zellij tab name", function()
    local rows = panel.rows({
        sessions = { session("a", "working", { title = "fix-the-thing", pane = "terminal_8" }) },
        panes = { pane("agents", "Working", nil, 8) },
    })
    eq(rows[1].tab, "agents")
    eq(rows[1].title, "fix-the-thing")
    eq(panel.label(rows[1]), "> fix-the-thing dotfiles")
end)

test("a session whose pane is gone keeps its state, cwd and resumability", function()
    local rows = panel.rows({
        sessions = { session("a", "needs_input", { pane = "terminal_9" }) },
        panes = {},
    })
    eq(#rows, 1)
    eq(rows[1].pane, nil)
    eq(rows[1].known, true)
    eq(rows[1].state, "NeedsYou")
    eq(rows[1].repo, "dotfiles")
    eq(rows[1].resumable, true)
end)

test("a dispatch mapping adds run, task, unread and verdict to a session", function()
    local rows = panel.rows({
        sessions = { session("a", "working") },
        workers = { { id = "a", run = "run-1", task = "task-1", pane = "7" } },
        panes = { pane("agents", "Working") },
        unread = { a = 1 },
        verdict = { a = "green" },
    })
    eq(#rows, 1)
    eq(rows[1].run, "run-1")
    eq(rows[1].task, "task-1")
    eq(panel.label(rows[1]), "> a dotfiles [1] (green)")
end)

test("sessions sort by state rank, then title", function()
    local rows = panel.rows({
        sessions = {
            session("z", "working", { title = "zeta" }),
            session("b", "working", { title = "beta" }),
            session("n", "needs_input", { title = "alpha" }),
        },
        panes = {},
    })
    local order = {}
    for _, row in ipairs(rows) do order[#order + 1] = row.title end
    eq(table.concat(order, ","), "alpha,beta,zeta")
end)

test("collect waits for a gone pane, a gone record and a stale write", function()
    local base = { run = "run-1", task = "task-1", live = false, present = false, updated_at = 100 }
    local function ready(extra)
        local spec = {}
        for k, v in pairs(base) do spec[k] = v end
        for k, v in pairs(extra or {}) do spec[k] = v end
        spec.now = spec.now or 131
        return panel.collect_ready(spec)
    end
    eq(ready(), true)
    eq(ready({ now = 130 }), false)
    eq(ready({ live = true }), false)
    eq(ready({ present = true }), false)
    eq(ready({ task = "" }), false)
    eq(panel.collect_ready({ run = nil, task = "task-1", now = 131 }), false)
    -- No recorded mtime is no evidence of a fresh write, which is the
    -- pre-presence behavior: collect once the pane is gone.
    eq(panel.collect_ready({ run = "run-1", task = "task-1", now = 131 }), true)
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
