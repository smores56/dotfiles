-- The inbox is pure enough to test against an in-memory filesystem.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/home/.config/maki/lua/?.lua;" .. package.path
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

local function decode(raw)
    local text = raw:match('^{"text":"(.*)"}$')
    if not text then error("bad json") end
    return { text = text }
end

local function memory(files)
    local fs = { files = files or {}, dirs = {} }
    function fs.mkdir(path) fs.dirs[path] = true; return true end
    function fs.write(path, text) fs.files[path] = text; return true end
    function fs.read(path) return fs.files[path] end
    function fs.rename(from, to)
        if not fs.files[from] then return nil, "missing " .. from end
        fs.files[to] = fs.files[from]
        fs.files[from] = nil
        return true
    end
    function fs.dir(path)
        local out = {}
        local prefix = path:gsub("/+$", "") .. "/"
        for name in pairs(fs.files) do
            if name:sub(1, #prefix) == prefix then
                local rest = name:sub(#prefix + 1)
                if not rest:find("/") then out[#out + 1] = { rest, "file" } end
            end
        end
        return out
    end
    return fs
end

test("messages are ordered numerically", function()
    local names = inbox.order({ "10.json", "2.json", "1.json" })
    eq(table.concat(names, ","), "1.json,2.json,10.json")
end)

test("drain delivers oldest first and acknowledges by rename", function()
    local fs = memory()
    fs.files["/w/inbox/2.json"] = '{"text":"second"}'
    fs.files["/w/inbox/1.json"] = '{"text":"first"}'
    local got = {}
    local n, err = inbox.drain({
        dir = "/w/inbox",
        io = fs,
        decode = decode,
        deliver = function(text) got[#got + 1] = text; return "started" end,
    })
    eq(err, nil)
    eq(n, 2)
    eq(table.concat(got, ","), "first,second")
    eq(fs.files["/w/inbox/1.json"], nil)
    eq(fs.files["/w/delivered/1.json"], '{"text":"first"}')
    eq(fs.files["/w/delivered/2.json"], '{"text":"second"}')
end)

test("a failed delivery leaves the message for the next tick", function()
    local fs = memory()
    fs.files["/w/inbox/1.json"] = '{"text":"hello"}'
    local n, err = inbox.drain({
        dir = "/w/inbox",
        io = fs,
        decode = decode,
        deliver = function() return nil, "not live" end,
    })
    eq(n, 0)
    eq(err, "not live")
    eq(fs.files["/w/inbox/1.json"], '{"text":"hello"}')
    eq(fs.files["/w/delivered/1.json"], nil)
end)

test("an unreadable message is moved aside, not retried forever", function()
    local fs = memory()
    fs.files["/w/inbox/1.json"] = "not json"
    local n, err = inbox.drain({
        dir = "/w/inbox",
        io = fs,
        decode = decode,
        deliver = function() return "started" end,
    })
    eq(n, 0)
    eq(err, "unreadable message 1.json")
    eq(fs.files["/w/inbox/1.json"], nil)
    eq(fs.files["/w/bad/1.json"], "not json")
end)

test("every control character is escaped", function()
    eq(inbox.escape("a\b\1z\"q"), "a\\b\\u0001z\\\"q")
end)

test("enqueue writes atomically and escapes the text", function()
    local fs = memory()
    local path = inbox.enqueue({
        id = "abc",
        text = 'say "hi"\nnow',
        now = 7,
        root = "/root",
        io = fs,
    })
    eq(path, "/root/abc/inbox/7.json")
    eq(fs.files["/root/abc/inbox/7.json"], '{"text":"say \\"hi\\"\\nnow"}')
    eq(fs.files["/root/abc/inbox/7.json.tmp"], nil)
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
