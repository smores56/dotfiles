-- The inbox is pure enough to test against an in-memory filesystem.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/common/.config/maki/lua/?.lua;" .. package.path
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

-- The message documents the spec writes and reads back: one flat object.
local function decode(raw)
    local op = raw:match('^{"op":"([a-z]+)"')
    if not op then error("bad json") end
    if op == "focus" then return { op = "focus" } end
    local text, from = raw:match('^{"op":"prompt","text":"(.-)","from":"(.-)"}$')
    if not text then
        text = raw:match('^{"op":"prompt","text":"(.*)"}$')
    end
    if not text then error("bad json") end
    return { op = "prompt", text = text, from = from }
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
    function fs.remove(path)
        if not fs.files[path] then return nil, "missing " .. path end
        fs.files[path] = nil
        return true
    end
    function fs.dir(path)
        if not fs.dirs[path] then return nil, "dir: path does not exist: " .. path end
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

test("a session's queue sits under the state root", function()
    eq(inbox.dir("/state/agents", "abc"), "/state/agents/queue/abc/inbox")
end)

test("drain delivers oldest first as decoded messages", function()
    local fs = memory()
    fs.dirs["/q/abc/inbox"] = true
    fs.files["/q/abc/inbox/2.json"] = '{"op":"prompt","text":"second"}'
    fs.files["/q/abc/inbox/1.json"] = '{"op":"prompt","text":"first"}'
    local got = {}
    local n, err = inbox.drain({
        dir = "/q/abc/inbox",
        io = fs,
        decode = decode,
        deliver = function(msg)
            got[#got + 1] = msg.op .. ":" .. msg.text
            return "started"
        end,
    })
    eq(err, nil)
    eq(n, 2)
    eq(table.concat(got, ","), "prompt:first,prompt:second")
    eq(fs.files["/q/abc/inbox/1.json"], nil)
    eq(fs.files["/q/abc/inbox/2.json"], nil)
    eq(fs.files["/q/abc/delivered/1.json"], nil)
    eq(fs.files["/q/abc/delivered/2.json"], nil)
end)

test("delivery runs before the message is deleted", function()
    local fs = memory()
    fs.dirs["/q/abc/inbox"] = true
    fs.files["/q/abc/inbox/1.json"] = '{"op":"prompt","text":"hello"}'
    local present
    local n = inbox.drain({
        dir = "/q/abc/inbox",
        io = fs,
        decode = decode,
        deliver = function()
            present = fs.files["/q/abc/inbox/1.json"]
            return true
        end,
    })
    eq(n, 1)
    eq(present, '{"op":"prompt","text":"hello"}')
    eq(fs.files["/q/abc/inbox/1.json"], nil)
end)

test("a bare text is a prompt", function()
    local fs = memory()
    fs.dirs["/q/abc/inbox"] = true
    fs.files["/q/abc/inbox/1.json"] = '{"text":"hello"}'
    local got
    local n, err = inbox.drain({
        dir = "/q/abc/inbox",
        io = fs,
        decode = function() return { text = "hello" } end,
        deliver = function(msg) got = msg; return true end,
    })
    eq(err, nil)
    eq(n, 1)
    eq(got.op, "prompt")
    eq(got.text, "hello")
end)

test("a drained prompt keeps its sender", function()
    local fs = memory()
    fs.dirs["/q/abc/inbox"] = true
    fs.files["/q/abc/inbox/1.json"] = '{"op":"prompt","text":"hi","from":"worker-one"}'
    local got
    local n = inbox.drain({
        dir = "/q/abc/inbox",
        io = fs,
        decode = decode,
        deliver = function(msg) got = msg; return true end,
    })
    eq(n, 1)
    eq(got.text, "hi")
    eq(got.from, "worker-one")
end)

test("a focus message carries no text", function()
    local fs = memory()
    fs.dirs["/q/abc/inbox"] = true
    fs.files["/q/abc/inbox/1.json"] = '{"op":"focus"}'
    local got
    local n = inbox.drain({
        dir = "/q/abc/inbox",
        io = fs,
        decode = decode,
        deliver = function(msg) got = msg; return true end,
    })
    eq(n, 1)
    eq(got.op, "focus")
    eq(got.text, nil)
    eq(fs.files["/q/abc/inbox/1.json"], nil)
    eq(fs.files["/q/abc/delivered/1.json"], nil)
end)

test("a missing queue is empty, not an error", function()
    local fs = memory()
    local n, err = inbox.drain({
        dir = "/q/abc/inbox",
        io = fs,
        decode = decode,
        deliver = function() error("nothing to deliver") end,
    })
    eq(n, 0)
    eq(err, nil)
end)

test("an unknown op is moved aside, not retried forever", function()
    local fs = memory()
    fs.dirs["/q/abc/inbox"] = true
    fs.files["/q/abc/inbox/1.json"] = '{"op":"reboot"}'
    local n, err = inbox.drain({
        dir = "/q/abc/inbox",
        io = fs,
        decode = decode,
        deliver = function() return "started" end,
    })
    eq(n, 0)
    eq(err, "unreadable message 1.json")
    eq(fs.files["/q/abc/bad/1.json"], '{"op":"reboot"}')
end)

test("a prompt with no text is moved aside", function()
    local fs = memory()
    fs.dirs["/q/abc/inbox"] = true
    fs.files["/q/abc/inbox/1.json"] = '{"op":"prompt"}'
    local n, err = inbox.drain({
        dir = "/q/abc/inbox",
        io = fs,
        decode = decode,
        deliver = function() return "started" end,
    })
    eq(n, 0)
    eq(err, "unreadable message 1.json")
    eq(fs.files["/q/abc/bad/1.json"], '{"op":"prompt"}')
end)

test("a failed delivery leaves the message for the next tick", function()
    local fs = memory()
    fs.dirs["/q/abc/inbox"] = true
    fs.files["/q/abc/inbox/1.json"] = '{"op":"prompt","text":"hello"}'
    local n, err = inbox.drain({
        dir = "/q/abc/inbox",
        io = fs,
        decode = decode,
        deliver = function() return nil, "not live" end,
    })
    eq(n, 0)
    eq(err, "not live")
    eq(fs.files["/q/abc/inbox/1.json"], '{"op":"prompt","text":"hello"}')
    eq(fs.files["/q/abc/delivered/1.json"], nil)
end)

test("an unreadable message is moved aside, not retried forever", function()
    local fs = memory()
    fs.dirs["/q/abc/inbox"] = true
    fs.files["/q/abc/inbox/1.json"] = "not json"
    local n, err = inbox.drain({
        dir = "/q/abc/inbox",
        io = fs,
        decode = decode,
        deliver = function() return "started" end,
    })
    eq(n, 0)
    eq(err, "unreadable message 1.json")
    eq(fs.files["/q/abc/inbox/1.json"], nil)
    eq(fs.files["/q/abc/bad/1.json"], "not json")
end)

test("every control character is escaped", function()
    eq(inbox.escape("a\b\1z\"q"), "a\\b\\u0001z\\\"q")
end)

test("enqueue writes a prompt atomically and escapes the text", function()
    local fs = memory()
    local path = inbox.enqueue({
        id = "abc",
        text = 'say "hi"\nnow',
        now = 7,
        root = "/root",
        io = fs,
    })
    eq(path, "/root/queue/abc/inbox/7.json")
    eq(fs.dirs["/root/queue/abc/inbox"], true)
    eq(fs.files["/root/queue/abc/inbox/7.json"], '{"op":"prompt","text":"say \\"hi\\"\\nnow"}')
end)

test("enqueue records the sender in the message", function()
    local fs = memory()
    local path = inbox.enqueue({
        id = "abc",
        text = "hi",
        from = 'work"er',
        now = 9,
        root = "/root",
        io = fs,
    })
    eq(path, "/root/queue/abc/inbox/9.json")
    eq(fs.files["/root/queue/abc/inbox/9.json"], '{"op":"prompt","text":"hi","from":"work\\"er"}')
end)

test("enqueue writes a focus op with no text", function()
    local fs = memory()
    local path = inbox.enqueue({ id = "abc", op = "focus", now = 8, root = "/root", io = fs })
    eq(path, "/root/queue/abc/inbox/8.json")
    eq(fs.files["/root/queue/abc/inbox/8.json"], '{"op":"focus"}')
end)

test("enqueue refuses a prompt with no text", function()
    local fs = memory()
    local path, err = inbox.enqueue({ id = "abc", root = "/root", io = fs })
    eq(path, nil)
    eq(err, "a prompt needs text")
end)

test("enqueue refuses an op the drainer would call poison", function()
    local fs = memory()
    local path, err = inbox.enqueue({ id = "abc", op = "reboot", root = "/root", io = fs })
    eq(path, nil)
    eq(err, "unknown inbox op: reboot")
end)

test("a prompt is delivered as a waking observation, never a user prompt", function()
    local calls = {}
    maki = {
        session = {
            notify = function(text, opts)
                calls.notify = { text = text, session = opts.session, wake = opts.wake, display = opts.display }
                return true
            end,
            prompt = function() error("a message must not become a user prompt") end,
            focus = function() error("unexpected focus") end,
        },
    }
    local ok, err = inbox.deliver({ op = "prompt", text = "hello" }, "abc")
    eq(ok, true)
    eq(err, nil)
    eq(calls.notify.text, "hello")
    eq(calls.notify.session, "abc")
    eq(calls.notify.wake, true)
    eq(calls.notify.display, "[from unknown] hello")
end)

test("a delivered prompt shows its sender and text to the human", function()
    local calls = {}
    maki = {
        session = {
            notify = function(text, opts)
                calls.notify = { text = text, display = opts.display }
                return true
            end,
        },
    }
    eq(inbox.deliver({ op = "prompt", text = "gate is green", from = "selinux-converge" }, "abc"), true)
    eq(calls.notify.text, "gate is green")
    eq(calls.notify.display, "[from selinux-converge] gate is green")
end)

test("a prompt with no sender still renders its text", function()
    local display
    maki = {
        session = {
            notify = function(_, opts) display = opts.display; return true end,
        },
    }
    eq(inbox.deliver({ op = "prompt", text = "hello" }, "abc"), true)
    eq(display, "[from unknown] hello")
end)

test("an empty sender is not hidden as unknown", function()
    local fs = memory()
    fs.dirs["/q/abc/inbox"] = true
    fs.files["/q/abc/inbox/1.json"] = '{"op":"prompt","text":"hi","from":""}'
    local display
    maki = {
        session = {
            notify = function(_, opts) display = opts.display; return true end,
        },
    }
    local n = inbox.drain({
        dir = "/q/abc/inbox",
        io = fs,
        decode = decode,
        deliver = function(msg) return inbox.deliver(msg, "abc") end,
    })
    eq(n, 1)
    eq(display, "[from ] hi")
end)

test("a newly delivered message carries a real sender", function()
    local fs = memory()
    fs.dirs["/q/abc/inbox"] = true
    fs.files["/q/abc/inbox/1.json"] = '{"op":"prompt","text":"hi","from":"worker-one"}'
    local display
    maki = {
        session = {
            notify = function(_, opts) display = opts.display; return true end,
        },
    }
    local n = inbox.drain({
        dir = "/q/abc/inbox",
        io = fs,
        decode = decode,
        deliver = function(msg) return inbox.deliver(msg, "abc") end,
    })
    eq(n, 1)
    eq(display, "[from worker-one] hi")
    eq(display:find("unknown", 1, true), nil)
end)

test("the display note is one line and bounded, the body is not", function()
    local calls = {}
    maki = {
        session = {
            notify = function(text, opts)
                calls.notify = { text = text, display = opts.display }
                return true
            end,
        },
    }
    local body = string.rep("line\n", 100)
    eq(inbox.deliver({ op = "prompt", text = body, from = "worker" }, "abc"), true)
    eq(calls.notify.text, body)
    eq(calls.notify.display:find("\n", 1, true), nil)
    eq(#calls.notify.display <= 200, true)
    eq(calls.notify.display:find("[from worker] ", 1, true), 1)
end)

test("a focus message still focuses the session", function()
    local got
    maki = {
        session = {
            focus = function(id) got = id; return true end,
            notify = function() error("unexpected notify") end,
        },
    }
    eq(inbox.deliver({ op = "focus" }, "abc"), true)
    eq(got, "abc")
end)

test("a paused delivery still lands as an observation", function()
    local calls = {}
    maki = {
        session = {
            notify = function(text, opts)
                calls = { text = text, wake = opts.wake }
                return true
            end,
        },
    }
    eq(inbox.deliver({ op = "prompt", text = "hello" }, "abc", false), true)
    eq(calls.text, "hello")
    eq(calls.wake, false)
    eq(inbox.deliver({ op = "prompt", text = "hello" }, "abc"), true)
    eq(calls.wake, true, "the default still wakes")
end)

test("a paused watch drains without waking and resumes on unpause", function()
    local fs = memory()
    fs.dirs["/state/agents/queue/abc/inbox"] = true
    fs.files["/state/agents/queue/abc/inbox/1.json"] = '{"op":"prompt","text":"hello"}'
    local calls, autocmd = {}, nil
    maki = {
        fs = {
            dir = fs.dir,
            read = fs.read,
            rename = fs.rename,
            rm = fs.remove,
            mkdir = fs.mkdir,
            atomic_write = fs.write,
        },
        json = { decode = decode },
        session = {
            notify = function(text, opts)
                calls[#calls + 1] = { text = text, wake = opts.wake }
                return true
            end,
        },
        api = { create_autocmd = function(_, spec) autocmd = spec.callback; return true end },
        async = { spawn = function() end, sleep = function() end },
        log = { warn = function() end },
    }
    local paused = true
    inbox.watch({
        root = "/state/agents",
        ids = function() return { "abc" } end,
        paused = function() return paused end,
    })

    autocmd()
    eq(#calls, 1)
    eq(calls[1].text, "hello")
    eq(calls[1].wake, false)
    eq(fs.files["/state/agents/queue/abc/inbox/1.json"], nil)
    eq(fs.files["/state/agents/queue/abc/delivered/1.json"], nil)

    fs.files["/state/agents/queue/abc/inbox/2.json"] = '{"op":"prompt","text":"again"}'
    paused = false
    autocmd()
    eq(#calls, 2)
    eq(calls[2].text, "again")
    eq(calls[2].wake, true)
    eq(fs.files["/state/agents/queue/abc/inbox/2.json"], nil)
    eq(fs.files["/state/agents/queue/abc/delivered/2.json"], nil)
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
