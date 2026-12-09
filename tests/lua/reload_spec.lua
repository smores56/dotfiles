-- The reload sentinel: one file per session, consumed only when every session
-- this process runs is idle. Pure Lua, so it runs outside maki.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/common/.config/maki/lua/?.lua;" .. package.path
local reload = require("reload")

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

local ROOT = "/state/agents/reload"

local function memory(files)
    local fs = { files = files or {}, dirs = {} }
    function fs.read(path) return fs.files[path] end
    function fs.rename(from, to)
        if fs.files[from] == nil then return nil, "missing " .. from end
        fs.files[to] = fs.files[from]
        fs.files[from] = nil
        return true
    end
    function fs.mkdir(path)
        fs.dirs[path] = true
        return true
    end
    function fs.write(path, text)
        fs.files[path] = text
        return true
    end
    function fs.rm(path)
        fs.files[path] = nil
        return true
    end
    return fs
end

local function rows(...)
    local out = {}
    for _, pair in ipairs({ ... }) do
        out[#out + 1] = { id = pair[1], status = pair[2] }
    end
    return out
end

local function idle() return rows({ "a", "idle" }) end

test("no request is a quiet tick", function()
    local fs = memory()
    local called = false
    local ok = reload.tick({
        root = ROOT, io = fs, live = idle,
        reload = function() called = true; return true end,
    })
    eq(ok, nil)
    eq(called, false)
end)

test("any session that is not idle blocks the reload and keeps the request", function()
    local fs = memory({ [ROOT .. "/a"] = "" })
    local live = function() return rows({ "a", "idle" }, { "b", "working" }) end
    local called = false
    for _ = 1, 2 do
        reload.tick({
            root = ROOT, io = fs, live = live,
            reload = function() called = true; return true end,
        })
    end
    eq(called, false)
    eq(fs.files[ROOT .. "/a"], "")
    eq(fs.files[ROOT .. "/a.taken"], nil)
end)

test("the sentinel is taken before the reload is dispatched", function()
    local fs = memory({ [ROOT .. "/a"] = "" })
    local seen
    local ok = reload.tick({
        root = ROOT, io = fs, live = idle,
        reload = function()
            seen = { pending = fs.files[ROOT .. "/a"], taken = fs.files[ROOT .. "/a.taken"] }
            return true
        end,
    })
    eq(ok, true)
    eq(seen.pending, nil)
    eq(seen.taken, "")
    eq(fs.files[ROOT .. "/a.taken"], "")
end)

test("a failed dispatch restores the sentinel and the next tick retries", function()
    local fs = memory({ [ROOT .. "/a"] = "" })
    local attempts = 0
    local function tick(dispatch)
        return reload.tick({ root = ROOT, io = fs, live = idle, reload = dispatch })
    end
    local ok, err = tick(function()
        attempts = attempts + 1
        return nil, "still streaming"
    end)
    eq(ok, nil)
    eq(err, "still streaming")
    eq(attempts, 1)
    eq(fs.files[ROOT .. "/a"], "")
    eq(fs.files[ROOT .. "/a.taken"], nil)

    eq(tick(function() attempts = attempts + 1; return true end), true)
    eq(attempts, 2)
    eq(fs.files[ROOT .. "/a"], nil)
    eq(fs.files[ROOT .. "/a.taken"], "")
end)

test("a request for a session this process does not run is left alone", function()
    local fs = memory({ [ROOT .. "/other"] = "" })
    local called = false
    local ok = reload.tick({
        root = ROOT, io = fs,
        live = function() return rows({ "mine", "idle" }) end,
        reload = function() called = true; return true end,
    })
    eq(ok, nil)
    eq(called, false)
    eq(fs.files[ROOT .. "/other"], "")
end)

test("a host that cannot answer is treated as busy", function()
    local fs = memory({ [ROOT .. "/a"] = "" })
    local called = false
    local ok = reload.tick({
        root = ROOT, io = fs,
        live = function() return nil, "no event loop" end,
        reload = function() called = true; return true end,
    })
    eq(ok, nil)
    eq(called, false)
    eq(fs.files[ROOT .. "/a"], "")
end)

test("the tool writes the same sentinel agents-reload writes", function()
    local fs = memory()
    local ok = reload.request("a", {
        root = ROOT, io = fs, now = function() return 1700000000 end,
    })
    eq(ok, true)
    eq(fs.dirs[ROOT], true)
    eq(fs.files[ROOT .. "/a"], "1700000000\n")
end)

test("a request written by the tool is consumed by the next idle tick", function()
    local fs = memory()
    eq(reload.request("a", { root = ROOT, io = fs, now = function() return 1 end }), true)
    local seen
    local ok = reload.tick({
        root = ROOT, io = fs, live = idle,
        reload = function()
            seen = fs.files[ROOT .. "/a.taken"]
            return true
        end,
    })
    eq(ok, true)
    eq(seen, "1\n")
    eq(fs.files[ROOT .. "/a"], nil)
end)

test("a taken ack nudges the cancelled session and is cleared", function()
    local fs = memory({ [ROOT .. "/a.taken"] = "1700000000\n" })
    local queued = {}
    local ok = reload.tick({
        root = ROOT, io = fs, live = idle,
        enqueue = function(msg) queued[#queued + 1] = msg; return "/queue/1.json" end,
        reload = function() error("a settled reload must not dispatch") end,
    })
    eq(ok, nil)
    eq(#queued, 1)
    eq(queued[1].id, "a")
    eq(queued[1].from, "reload")
    eq(queued[1].text:find("reload", 1, true) ~= nil, true)
    eq(queued[1].text:find("cancelled", 1, true) ~= nil, true)
    eq(queued[1].text:find("1700000000", 1, true) ~= nil, true)
    eq(fs.files[ROOT .. "/a.taken"], nil)
end)

test("a taken ack for a session this process does not run is left alone", function()
    local fs = memory({
        [ROOT .. "/a.taken"] = "1\n",
        [ROOT .. "/other.taken"] = "2\n",
    })
    local queued = {}
    local ok = reload.tick({
        root = ROOT, io = fs, live = idle,
        enqueue = function(msg) queued[#queued + 1] = msg; return "/queued" end,
        reload = function() return true end,
    })
    eq(ok, nil)
    eq(#queued, 1)
    eq(queued[1].id, "a")
    eq(fs.files[ROOT .. "/a.taken"], nil)
    eq(fs.files[ROOT .. "/other.taken"], "2\n")
end)

test("a settled ack nudges only once", function()
    local fs = memory({ [ROOT .. "/a.taken"] = "1\n" })
    local queued = 0
    local function tick()
        return reload.tick({
            root = ROOT, io = fs, live = idle,
            enqueue = function() queued = queued + 1; return "/queued" end,
            reload = function() return true end,
        })
    end
    eq(tick(), nil)
    eq(tick(), nil)
    eq(queued, 1)
    eq(fs.files[ROOT .. "/a.taken"], nil)
end)

test("a failed nudge leaves the ack for the next tick", function()
    local fs = memory({ [ROOT .. "/a.taken"] = "1\n" })
    local attempts = 0
    local function tick(push)
        return reload.tick({
            root = ROOT, io = fs, live = idle, enqueue = push,
            reload = function() return true end,
        })
    end
    eq(tick(function()
        attempts = attempts + 1
        return nil, "queue down"
    end), nil)
    eq(attempts, 1)
    eq(fs.files[ROOT .. "/a.taken"], "1\n")
    eq(tick(function() attempts = attempts + 1; return "/queued" end), nil)
    eq(attempts, 2)
    eq(fs.files[ROOT .. "/a.taken"], nil)
end)

test("a path-like session id is refused before it reaches the state tree", function()
    local fs = memory()
    local ok, err = reload.request("../a", { root = ROOT, io = fs })
    eq(ok, nil)
    eq(err, "invalid session id")
    eq(next(fs.files), nil)
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
