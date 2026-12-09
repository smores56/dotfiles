-- Presence records are pure JSON, so the shape the panel reads is testable
-- outside maki.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/common/.config/maki/lua/?.lua;" .. package.path
local presence = require("presence")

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

local function row(extra)
    local live = { title = "worker one", status = "working", attention = nil,
        focused = false, resumable = true, updated_at = 1 }
    for k, v in pairs(extra or {}) do live[k] = v end
    return live
end

test("a record lives under the state root", function()
    eq(presence.path("/state/agents", "abc"), "/state/agents/sessions/abc.json")
end)

test("a live row becomes a record", function()
    local entry = presence.entry({
        id = "abc",
        row = row({ focused = true }),
        cwd = "/srv/git/x",
        zellij_session = "sm",
        pane = "terminal_3",
        now = 42,
    })
    eq(entry.id, "abc")
    eq(entry.title, "worker one")
    eq(entry.cwd, "/srv/git/x")
    eq(entry.status, "working")
    eq(entry.attention, nil)
    eq(entry.focused, true)
    eq(entry.resumable, true)
    eq(entry.zellij_session, "sm")
    eq(entry.pane, "terminal_3")
    eq(entry.updated_at, 42)
end)

test("a missing row still yields a complete record", function()
    local entry = presence.entry({ id = "abc", cwd = "/x", zellij_session = "sm",
        pane = "terminal_1", now = 1 })
    eq(entry.focused, false)
    eq(entry.resumable, false)
    eq(presence.encode(entry),
        '{"id":"abc","title":null,"cwd":"/x","status":null,"attention":null,' ..
        '"focused":false,"resumable":false,"zellij_session":"sm","pane":"terminal_1",' ..
        '"updated_at":1}')
end)

test("encode writes one flat object with nulls kept", function()
    local entry = presence.entry({
        id = "abc",
        row = row({ status = "needs_input", attention = "Permission requested: bash" }),
        cwd = "/srv/git/x",
        zellij_session = "sm",
        pane = "terminal_3",
        now = 7,
    })
    eq(presence.encode(entry),
        '{"id":"abc","title":"worker one","cwd":"/srv/git/x",' ..
        '"status":"needs_input","attention":"Permission requested: bash",' ..
        '"focused":false,"resumable":true,"zellij_session":"sm","pane":"terminal_3",' ..
        '"updated_at":7}')
end)

test("a title with a quote or a control stays valid JSON", function()
    local entry = presence.entry({ id = "a", row = row({ title = 'q"o\nne' }),
        cwd = "/x", zellij_session = "sm", pane = "terminal_1", now = 1 })
    eq(entry.title, 'q"o\nne')
    eq(presence.encode(entry):find('"title":"q\\"o\\nne"', 1, true) ~= nil, true)
end)

test("presence needs both the zellij session and the pane", function()
    eq(presence.enabled({ zellij_session = "sm", pane = "terminal_1" }), true)
    eq(presence.enabled({ zellij_session = "sm" }), false)
    eq(presence.enabled({ pane = "terminal_1" }), false)
    eq(presence.enabled({ zellij_session = "", pane = "terminal_1" }), false)
    eq(presence.enabled(nil), false)
end)

test("a session that leaves its pane loses its record", function()
    eq(presence.removes("delete"), true)
    eq(presence.removes("reset"), true)
    eq(presence.removes("load"), true)
    eq(presence.removes("replaced"), true)
    eq(presence.removes("completed"), true)
    eq(presence.removes("reload"), false)
    eq(presence.removes("shutdown"), false)
    eq(presence.removes(nil), false)
end)

test("a record with a live pane is never stale", function()
    local entry = { pane = "terminal_3", updated_at = 0 }
    eq(presence.stale(entry, { terminal_3 = true }, 10000), false)
    eq(presence.stale(entry, { "terminal_3" }, 10000), false)
    eq(presence.stale(entry, { 3 }, 10000), false)
end)

test("a record with no pane goes stale only after 90s", function()
    local entry = { pane = "terminal_3", updated_at = 100 }
    eq(presence.stale(entry, {}, 190), false)
    eq(presence.stale(entry, { terminal_9 = true }, 191), true)
    eq(presence.stale(entry, {}, 100), false)
end)

test("a record with no pane id is never stale", function()
    eq(presence.stale({ updated_at = 0 }, {}, 10000), false)
    eq(presence.stale(nil, {}, 10000), false)
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
