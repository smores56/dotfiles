-- The dispatch and presence records are plain JSON on disk, so slug, id, and
-- pane resolution is testable outside maki.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/home/.config/maki/lua/?.lua;" .. package.path

local ROOT = "/state/agents"
local files = {}

-- A fixture object, decoded the way maki.json.decode would return it. The
-- fixtures are flat records, so a minimal reader is enough.
local function decode(raw)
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
}

local sessions = require("sessions")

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

io.write(string.format("%d passed, %d failed\n", passed, failed))
if failed > 0 then os.exit(1) end
