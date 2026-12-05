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

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
