-- The dispatch and presence records are plain JSON on disk, so slug, id, and
-- pane resolution is testable outside maki.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/common/.config/maki/lua/?.lua;" .. package.path

local ROOT = "/state/agents"
local files = {}

-- A fixture object, decoded the way maki.json.decode would return it. The flat
-- records and the one nested slug map are all the spec writes.
local function decode_map(raw)
    local out = {}
    for slug, id, pane, created in raw:gmatch(
        '"([^"]+)"%s*:%s*{%s*"id"%s*:%s*"([^"]+)"%s*,%s*"pane"%s*:%s*"([^"]*)"%s*,%s*"created"%s*:%s*(%d+)%s*}'
    ) do
        out[slug] = { id = id, pane = pane, created = tonumber(created) }
    end
    return out
end

local function decode(raw)
    if raw:find('"created"%s*:') then return decode_map(raw) end
    local out = {}
    for key, value in raw:gmatch('"([%w_]+)"%s*:%s*([^,}]+)') do
        value = value:gsub("^%s+", ""):gsub("%s+$", "")
        if value == "null" then
            out[key] = nil
        elseif value == "true" then
            out[key] = true
        elseif value == "false" then
            out[key] = false
        elseif value:match('^".*"$') then
            out[key] = value:sub(2, -2)
        else
            out[key] = tonumber(value)
        end
    end
    return out
end

maki = {
    uv = {
        os_getenv = function(name)
            if name == "XDG_STATE_HOME" then return "/state" end
            return nil
        end,
        os_homedir = function() return "/home/test" end,
    },
    fs = {
        read = function(path) return files[path] end,
        dirname = function(path) return path:match("^(.*)/[^/]+$") end,
        mkdir = function() return true end,
        atomic_write = function(path, body) files[path] = body; return true end,
        rm = function(path) files[path] = nil; return true end,
        dir = function(path)
            local entries = {}
            for name in pairs(files) do
                local parent, leaf = name:match("^(.*)/([^/]+)$")
                if parent == path then entries[#entries + 1] = { leaf, "file" } end
            end
            return entries
        end,
    },
    json = { decode = decode },
    log = { warn = function() end },
}

local sessions = require("sessions")
local inbox = require("inbox")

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
local function contains(haystack, needle)
    if not (type(haystack) == "string" and haystack:find(needle, 1, true)) then
        error(string.format("expected %q to contain %q", tostring(haystack), needle), 2)
    end
end
local function truthy(value, what)
    if not value then error("expected " .. (what or "a truthy value"), 2) end
end

files[ROOT .. "/workers/2GohDAjyiduY9ggfmURFd5.json"] =
    '{"run":"selinux-converge","task":"2GohDAjyiduY9ggfmURFd5","tab":3,"name":"selinux-converge","pane":"terminal_119"}'
files[ROOT .. "/workers/36ALmmRyYJYoAqMMKww4B3.json"] =
    '{"run":null,"task":null,"tab":4,"name":"re-review-dispatch","pane":"terminal_74"}'
files[ROOT .. "/workers/3ZzQdh1dzqX2Gmd4wFxE4s.json"] =
    '{"run":"duplicate","name":"duplicate","pane":"terminal_99"}'
files[ROOT .. "/workers/4b2cAVXeAV5v7fUH8fPyuq.json"] =
    '{"run":"duplicate","name":"duplicate","pane":"terminal_85"}'
-- The presence record is live and its pane wins over the dispatch's snapshot.
files[ROOT .. "/sessions/2GohDAjyiduY9ggfmURFd5.json"] =
    '{"id":"2GohDAjyiduY9ggfmURFd5","pane":"120","updated_at":5}'
-- The orchestrator is not a dispatch, so only presence knows it.
files[ROOT .. "/sessions/5r43j1xSUuNsGFoC9DfN3R.json"] =
    '{"id":"5r43j1xSUuNsGFoC9DfN3R","pane":"terminal_59","updated_at":5}'

-- A second state tree isolates the slug-id cases from the list above.
local ID_ROOT = "/state/identity"
files[ID_ROOT .. "/sessions/orchestrator.json"] =
    '{"id":"orchestrator","pane":"terminal_7","updated_at":5}'
files[ID_ROOT .. "/workers/fix-the-flaky-test.json"] =
    '{"run":"fix-the-flaky-test","task":"fix-the-flaky-test","name":"fix-the-flaky-test","pane":"terminal_71"}'
files[ID_ROOT .. "/workers/7Hh3KpQ2zV9mN4xR8tY6wB.json"] =
    '{"run":"selinux-converge","task":"7Hh3KpQ2zV9mN4xR8tY6wB","name":"selinux-converge","pane":"terminal_72"}'
files[ID_ROOT .. "/sid-map.json"] =
    '{"fix-the-flaky-test":{"id":"fix-the-flaky-test","pane":"terminal_71","created":1700000000}}'

test("the list exposes dispatch slugs, the name fallback, and presence-only ids", function()
    local got = sessions.list()
    eq(#got, 5, "entries")
    eq(got[1].id, "5r43j1xSUuNsGFoC9DfN3R")
    eq(got[1].slug, nil)
    eq(got[1].dispatched, nil)
    eq(got[4].id, "36ALmmRyYJYoAqMMKww4B3")
    eq(got[4].slug, "re-review-dispatch")
    eq(got[4].dispatched, true)
    eq(got[5].id, "2GohDAjyiduY9ggfmURFd5")
    eq(got[5].slug, "selinux-converge")
    eq(got[5].pane, "120")
    eq(got[5].dispatched, true)
end)

test("a slug resolves to the session id and its pane", function()
    local entry = sessions.resolve("selinux-converge")
    eq(entry.id, "2GohDAjyiduY9ggfmURFd5")
    eq(entry.slug, "selinux-converge")
    eq(entry.pane, "120")
end)

test("an id resolves back to the slug", function()
    eq(sessions.resolve("36ALmmRyYJYoAqMMKww4B3").slug, "re-review-dispatch")
end)

test("a presence-only id resolves with no slug", function()
    local entry = sessions.resolve("5r43j1xSUuNsGFoC9DfN3R")
    eq(entry.id, "5r43j1xSUuNsGFoC9DfN3R")
    eq(entry.slug, nil)
    eq(entry.pane, "59")
end)

-- The orchestrator id is the literal word, which is neither base58 nor hex. A
-- live presence record must resolve it by exact id before the shape check.
local CUSTOM = "/state/custom"
files[CUSTOM .. "/sessions/orchestrator.json"] =
    '{"id":"orchestrator","pane":"terminal_7","updated_at":5}'

test("a live id without an id shape resolves as an id", function()
    local entry = sessions.resolve("orchestrator", { root = CUSTOM })
    eq(entry.id, "orchestrator")
    eq(entry.slug, nil)
    eq(entry.pane, "7")
end)

test("an unknown slug fails and names the candidates", function()
    local entry, err = sessions.resolve("does-not-exist")
    eq(entry, nil)
    contains(err, 'unknown session "does-not-exist"')
    contains(err, "selinux-converge (2GohDAjyiduY9ggfmURFd5)")
end)

test("an ambiguous slug fails and names both sessions", function()
    local entry, err = sessions.resolve("duplicate")
    eq(entry, nil)
    contains(err, 'ambiguous slug "duplicate"')
    contains(err, "3ZzQdh1dzqX2Gmd4wFxE4s")
    contains(err, "4b2cAVXeAV5v7fUH8fPyuq")
end)

test("an unrecorded id of id shape is still a target", function()
    local entry = sessions.resolve("Cgj3NpVKnw9jD4jWsYvsV")
    eq(entry.id, "Cgj3NpVKnw9jD4jWsYvsV")
    eq(entry.slug, nil)
end)

test("a live non-base58 id resolves as an id", function()
    local entry = sessions.resolve("orchestrator", { root = ID_ROOT })
    eq(entry.id, "orchestrator")
    eq(entry.slug, nil)
end)

test("a dispatch record whose id is its slug resolves as an id", function()
    local entry = sessions.resolve("fix-the-flaky-test", { root = ID_ROOT })
    eq(entry.id, "fix-the-flaky-test")
    eq(entry.slug, "fix-the-flaky-test")
    eq(entry.dispatched, true)
end)

test("a target matching no live id still resolves by dispatch slug", function()
    local entry = sessions.resolve("selinux-converge", { root = ID_ROOT })
    eq(entry.id, "7Hh3KpQ2zV9mN4xR8tY6wB")
    eq(entry.slug, "selinux-converge")
end)

test("the slug map names a dispatch for its session id", function()
    eq(sessions.sender("fix-the-flaky-test", { root = ID_ROOT }), "fix-the-flaky-test")
end)

test("an id with no dispatch record is its own sender", function()
    eq(sessions.sender("orchestrator", { root = ID_ROOT }), "orchestrator")
end)

test("a missing session has no sender", function()
    eq(sessions.sender(nil), nil)
    eq(sessions.sender(""), nil)
end)

test("a deliberate close is recorded once and consumed by the watch", function()
    local id = "2GohDAjyiduY9ggfmURFd5"
    local path = ROOT .. "/workers/" .. id .. "/closed"
    files[path] = nil
    eq(sessions.take_closed(ROOT, id), false)
    eq(sessions.mark_closed(id, { root = ROOT, now = 77 }), path)
    eq(files[path], "77")
    eq(sessions.take_closed(ROOT, id), true)
    eq(files[path], nil)
end)

test("a dispatched worker's delivery writes a timestamp, never the body", function()
    local path = ROOT .. "/workers/2GohDAjyiduY9ggfmURFd5/reported"
    files[path] = nil
    local wrote = sessions.delivered(
        { op = "prompt", text = "the secret report body", from = "selinux-converge" },
        { root = ROOT, now = 1234 }
    )
    eq(wrote, path)
    eq(files[path], "1234")
    eq(files[path]:find("secret", 1, true), nil)
end)

test("a delivery from a non-dispatched session writes no report", function()
    local path = ROOT .. "/workers/5r43j1xSUuNsGFoC9DfN3R/reported"
    files[path] = nil
    eq(sessions.delivered(
        { op = "prompt", text = "hello", from = "5r43j1xSUuNsGFoC9DfN3R" },
        { root = ROOT, now = 1 }
    ), nil)
    eq(sessions.delivered(
        { op = "prompt", text = "hello", from = "does-not-exist" },
        { root = ROOT, now = 1 }
    ), nil)
    eq(files[path], nil)
end)

test("inbox delivery from a worker records the report sidecar", function()
    local path = ROOT .. "/workers/2GohDAjyiduY9ggfmURFd5/reported"
    files[path] = nil
    maki.session = { notify = function() return true end }
    eq(inbox.deliver({ op = "prompt", text = "body", from = "selinux-converge" }, "5r43j1xSUuNsGFoC9DfN3R"), true)
    truthy(files[path] and files[path]:match("^%d+$"), "an epoch second")
    eq(files[path]:find("body", 1, true), nil)
end)

test("inbox delivery from the orchestrator writes no report", function()
    local path = ROOT .. "/workers/5r43j1xSUuNsGFoC9DfN3R/reported"
    files[path] = nil
    maki.session = { notify = function() return true end }
    eq(inbox.deliver({ op = "prompt", text = "body", from = "5r43j1xSUuNsGFoC9DfN3R" }, "2GohDAjyiduY9ggfmURFd5"), true)
    eq(files[path], nil)
end)

io.write(string.format("%d passed, %d failed\n", passed, failed))
if failed > 0 then os.exit(1) end
