-- The auto-titler every non-orchestrator maki runs: names the session from its
-- transcript and shows "🍣 <slug>" on the window and pane. A stubbed maki host
-- keeps the spec offline.
local script = (arg and arg[0]) or ""
local dir = script:match("^(.*)[/\\][^/\\]+$") or "."
package.path = dir .. "/../../common/.config/maki/lua/?.lua;" .. package.path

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
local function truthy(got, what)
    if not got then error("expected " .. (what or "a truthy value"), 2) end
end

local host = {}

-- A generated id: base58 over a UUIDv7 whose ms timestamp is 2023-11-14.
local GEN = "C5Gabyw2W3dRvG6ZQo4e9"

local function reset()
    host.autocmds = {}
    host.window_title = nil
    host.session_title = nil
    host.session_title_id = nil
    host.zellij = {}
    host.bodies = {}
    host.warnings = {}
    host.messages = nil
    host.cwd = "/srv/git/github.com/smores56/dotfiles"
    host.stored_title = "New session"
    host.reply = "maki-agent-tab-title"
    host.net_error = nil
    host.pane = "80"
    host.session_id = GEN
    host.cmdline = nil
    host.spawns = 0

    maki = {
        api = {
            create_autocmd = function(event, opts)
                local events = type(event) == "table" and event or { event }
                for _, name in ipairs(events) do host.autocmds[name] = opts.callback end
            end,
        },
        async = {
            spawn = function(fn)
                host.spawns = host.spawns + 1
                fn()
            end,
        },
        uv = {
            os_getenv = function(name)
                if name == "ZELLIJ_SESSION_NAME" then return "smorespro" end
                if name == "ZELLIJ_PANE_ID" then return host.pane end
                if name == "XDG_STATE_HOME" then return "/state" end
                return nil
            end,
            os_homedir = function() return "/home/s" end,
        },
        fs = {
            read = function(path)
                if path == "/state/maki/auth/neuralwatt.json" then return "AUTH" end
                if path == "/proc/self/cmdline" then return host.cmdline end
                return nil
            end,
            basename = function(path) return (path:gsub("/+$", ""):match("([^/]+)$")) end,
            dirname = function(path) return (path:gsub("/+$", ""):match("^(.*)/[^/]+$")) end,
        },
        json = {
            encode = function(value)
                host.bodies[#host.bodies + 1] = value
                return "encoded"
            end,
            decode = function(raw)
                if raw == "AUTH" then return { api_key = "key" } end
                if raw == "REPLY" then
                    return { choices = { { message = { content = host.reply } } } }
                end
                return nil, "unexpected input"
            end,
        },
        fn = {
            jobstart = function(cmd)
                host.zellij[#host.zellij + 1] = cmd
                return #host.zellij
            end,
            jobwait = function() return { stdout = "" } end,
        },
        net = {
            request = function(_, opts)
                if host.net_error then return nil, host.net_error end
                return { status = 200, body = "REPLY" }
            end,
        },
        session = {
            read = function()
                return { id = host.session_id, cwd = host.cwd, title = host.stored_title }
            end,
            messages = function() return host.messages end,
            set_title = function(opts)
                host.session_title = opts.title
                host.session_title_id = opts.id
                return true
            end,
        },
        ui = {
            set_window_title = function(title) host.window_title = title end,
        },
        log = {
            warn = function(msg) host.warnings[#host.warnings + 1] = msg end,
        },
        text = {
            to_utf8 = function(s) return s end,
        },
    }

    package.loaded["session_title"] = nil
    return require("session_title")
end

local function turn_start(text)
    host.autocmds.TurnStart({ data = { session_id = host.session_id, text = text } })
end
local function turn_end()
    host.autocmds.TurnEnd({ data = { session_id = host.session_id, reason = "finished" } })
end
local function user_message(text)
    return { id = "m1", role = "user", kind = "turn", content = { { type = "text", text = text } } }
end
local function zellij_calls()
    local out = {}
    for _, cmd in ipairs(host.zellij) do out[#out + 1] = table.concat(cmd, " ") end
    return table.concat(out, "\n")
end

local brief = "Goal: Build #1420 (Auto-title and static agent tab in the Lua plugin, " ..
    "not the maki core). Everything is in common/.config/maki/lua/orchestrator.lua: " ..
    "it derives a session title today by slugifying the maki session title."

test("a turn names the session and the window", function()
    local title = reset()
    title.setup({})
    host.messages = { user_message(brief) }
    turn_start(brief)

    eq(host.window_title, "🍣 maki-agent-tab-title")
    eq(host.session_title, "maki-agent-tab-title")
    eq(host.session_title_id, GEN)
    -- Each window title renames the pane to the same string.
    eq(zellij_calls(),
        "zellij --session smorespro action rename-pane -p 80 🍣 dotfiles\n" ..
        "zellij --session smorespro action rename-pane -p 80 🍣 maki-agent-tab-title")
end)

test("the window follows every later title", function()
    local title = reset()
    title.setup({})
    host.messages = { user_message(brief) }
    turn_start(brief)

    host.reply = "second-title"
    turn_end()
    eq(host.window_title, "🍣 second-title")
    eq(zellij_calls(),
        "zellij --session smorespro action rename-pane -p 80 🍣 dotfiles\n" ..
        "zellij --session smorespro action rename-pane -p 80 🍣 maki-agent-tab-title\n" ..
        "zellij --session smorespro action rename-pane -p 80 🍣 second-title")
end)

test("a failed completion leaves the checkout name on the window", function()
    local title = reset()
    title.setup({})
    host.net_error = "offline"
    host.messages = { user_message(brief) }
    turn_start(brief)

    eq(host.window_title, "🍣 dotfiles")
    eq(zellij_calls(),
        "zellij --session smorespro action rename-pane -p 80 🍣 dotfiles")
    eq(host.session_title, nil)
    eq(#host.warnings, 1)
    truthy(host.warnings[1]:find("offline", 1, true), "the failure is logged")
end)

test("a bare nudge is still named from the transcript", function()
    local title = reset()
    title.setup({})
    host.messages = { user_message(brief) }
    turn_start("continue")
    eq(host.session_title, "maki-agent-tab-title")
end)

test("a resumed session keeps its stored slug until the completion returns", function()
    local title = reset()
    host.stored_title = "maki-agent-tab-title"
    title.setup({})
    host.messages = { user_message(brief) }
    turn_start(brief)

    eq(host.window_title, "🍣 maki-agent-tab-title")
    eq(zellij_calls(),
        "zellij --session smorespro action rename-pane -p 80 🍣 maki-agent-tab-title\n" ..
        "zellij --session smorespro action rename-pane -p 80 🍣 maki-agent-tab-title")
    eq(#host.bodies, 1)
end)

-- Shape table: only a base58 UUIDv7 is generated; every other id was named at
-- the CLI boundary, so its own id is the title and no completion runs.
test("only a base58 UUIDv7 counts as generated", function()
    local cases = {
        { "generated", GEN, true },
        { "custom", "work", false },
        { "forged version", "C5GabyvyF3t8tA2UGuei9", false },
        { "forged timestamp", "1111117twkZmBXTc9mkR", false },
        { "non-base58", "custom-id", false },
    }
    for _, case in ipairs(cases) do
        local title = reset()
        host.session_id = case[2]
        title.setup({})
        host.messages = { user_message(brief) }
        turn_start(brief)
        if case[3] then
            if #host.bodies ~= 1 then error(case[1] .. ": expected a completion", 2) end
            if host.window_title ~= "🍣 maki-agent-tab-title" then
                error(case[1] .. ": got " .. tostring(host.window_title), 2)
            end
        else
            if #host.bodies ~= 0 then error(case[1] .. ": expected no completion", 2) end
            if host.window_title ~= "🍣 " .. case[2] then
                error(case[1] .. ": got " .. tostring(host.window_title), 2)
            end
        end
    end
end)

-- maki accepts base58 ids only, so a launch it refuses (an id with '-' or '_')
-- must leave the pane it was started in alone instead of pinning that id.
test("an invalid argv id never paints a title", function()
    local title = reset()
    host.session_id = GEN
    host.cmdline = "maki\0--session-id\0probe_dash\0"
    title.setup({})
    eq(host.window_title, nil)
    eq(#zellij_calls(), 0)
end)

-- An argv fixture pins at load even when the id's shape says generated, and
-- paints before the first host event.
test("--session-id in argv pins regardless of shape", function()
    local title = reset()
    host.session_id = GEN
    host.cmdline = "maki\0--session-id\0" .. GEN .. "\0"
    title.setup({})
    eq(host.window_title, "🍣 " .. GEN)
    eq(zellij_calls(),
        "zellij --session smorespro action rename-pane -p 80 🍣 " .. GEN)
    host.messages = { user_message(brief) }
    turn_start(brief)
    turn_end()
    eq(host.window_title, "🍣 " .. GEN)
    eq(#host.bodies, 0)
    eq(host.spawns, 0)
end)

test("a pinned session schedules no jobstart at all", function()
    local title = reset()
    host.pane = nil
    host.session_id = "work"
    title.setup({})
    host.messages = { user_message(brief) }
    turn_start(brief)
    turn_end()
    eq(#host.zellij, 0)
    eq(#host.bodies, 0)
    eq(host.spawns, 0)
    eq(host.window_title, "🍣 work")
end)

test("a pinned session never requests a completion", function()
    local title = reset()
    host.session_id = "work"
    title.setup({})
    host.messages = { user_message(brief) }
    turn_start(brief)
    turn_end()
    eq(#host.bodies, 0)
    eq(host.spawns, 0)
    eq(host.window_title, "🍣 work")
    -- Only the pane rename that carries the fixed title.
    eq(zellij_calls(), "zellij --session smorespro action rename-pane -p 80 🍣 work")
end)

test("a generated session still generates", function()
    local title = reset()
    title.setup({})
    host.messages = { user_message(brief) }
    turn_start(brief)
    eq(#host.bodies, 1)
    eq(host.spawns, 1)
    eq(host.window_title, "🍣 maki-agent-tab-title")
    host.reply = "second-title"
    turn_end()
    eq(#host.bodies, 2)
    eq(host.window_title, "🍣 second-title")
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
