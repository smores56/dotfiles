-- The pause marker is pure enough to test against an in-memory filesystem:
-- existence is the authority, the write is idempotent, and resume is the only
-- remover.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/home/.config/maki/lua/?.lua;"
    .. package.path
local factory = require("factory")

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

local ROOT = "/state/agents"
local MARKER = ROOT .. "/paused.json"

local function memory(files)
    local fs = { files = files or {}, dirs = {}, writes = 0, removes = 0 }
    function fs.read(path)
        local body = fs.files[path]
        if body == nil then return nil, path .. ": no such file" end
        return body
    end
    function fs.mkdir(path, opts)
        fs.dirs[path] = opts
        return true
    end
    function fs.write(path, text)
        fs.files[path] = text
        fs.writes = fs.writes + 1
        return true
    end
    function fs.rm(path)
        if fs.files[path] == nil then return nil, "missing " .. path end
        fs.files[path] = nil
        fs.removes = fs.removes + 1
        return true
    end
    return fs
end

test("the marker is <state>/agents/paused.json", function()
    eq(factory.marker(ROOT), MARKER)
end)

test("pause writes the marker atomically under the agents root", function()
    local fs = memory()
    local marker, changed = factory.pause({ root = ROOT, io = fs })
    eq(marker, MARKER)
    eq(changed, true)
    eq(fs.files[MARKER], "{}\n")
    eq(fs.writes, 1)
    eq(fs.dirs[ROOT].parents, true)
end)

test("pause is idempotent and leaves the existing marker whole", function()
    local fs = memory({ [MARKER] = '{"paused_at":1}\n' })
    local marker, changed = factory.pause({ root = ROOT, io = fs })
    eq(marker, MARKER)
    eq(changed, false)
    eq(fs.files[MARKER], '{"paused_at":1}\n')
    eq(fs.writes, 0)
end)

test("resume removes the marker and is idempotent", function()
    local fs = memory({ [MARKER] = "{}\n" })
    local marker, changed = factory.resume({ root = ROOT, io = fs })
    eq(marker, MARKER)
    eq(changed, true)
    eq(fs.files[MARKER], nil)
    eq(fs.removes, 1)

    marker, changed = factory.resume({ root = ROOT, io = fs })
    eq(marker, MARKER)
    eq(changed, false)
    eq(fs.removes, 1)
end)

test("paused is existence-authoritative", function()
    local fs = memory()
    eq(factory.paused({ root = ROOT, io = fs }), false)
    fs.files[MARKER] = ""
    eq(factory.paused({ root = ROOT, io = fs }), true)
    factory.resume({ root = ROOT, io = fs })
    eq(factory.paused({ root = ROOT, io = fs }), false)
end)

test("setup registers the orchestrator tool pair", function()
    local registered = {}
    maki = {
        api = {
            register_tool = function(tool)
                registered[#registered + 1] = tool
                return true
            end,
        },
    }
    eq(factory.setup(), true)
    eq(#registered, 2)
    eq(registered[1].name, "factory_pause")
    eq(registered[2].name, "factory_resume")
    eq(type(registered[1].handler), "function")
    eq(type(registered[2].handler), "function")
end)

print(string.format("factory: %d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
