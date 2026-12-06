-- The orchestrator's title path, driven through the autocmds it installs: the
-- agent tab is pinned once to a fixed name, while the completion names the
-- session and terminal window from the transcript rather than from the first
-- prompt's prefix. A stubbed maki host keeps the spec offline.
local script = (arg and arg[0]) or ""
local dir = script:match("^(.*)[/\\][^/\\]+$") or "."
package.path = dir .. "/../../home/.config/maki/lua/?.lua;" .. package.path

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

-- A maki host shaped like the one the plugin runs against. Everything the
-- orchestrator touches is observed: the zellij argv, the completion request,
-- the two titles, and the autocmds setup installs.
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

    maki = {
        api = {
            create_autocmd = function(event, opts)
                local events = type(event) == "table" and event or { event }
                for _, name in ipairs(events) do host.autocmds[name] = opts.callback end
            end,
        },
        async = {
            spawn = function(fn) fn() end,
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
                if raw == "PANES" then return { { id = 80, tab_id = 3 } } end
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
            jobwait = function() return { stdout = "PANES" } end,
        },
        net = {
            request = function(_, opts)
                if host.net_error then return nil, host.net_error end
                return { status = 200, body = "REPLY" }
            end,
        },
        session = {
            read = function() return { id = "S", cwd = host.cwd, title = host.stored_title } end,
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

    -- The module keeps one session's state in locals, so a fresh require is
    -- what isolates one test from the next.
    package.loaded["orchestrator"] = nil
    return require("orchestrator")
end

local function turn_start(text)
    host.autocmds.TurnStart({ data = { session_id = "S", text = text } })
end
local function turn_end()
    host.autocmds.TurnEnd({ data = { session_id = "S", reason = "finished" } })
end
local function focus()
    host.autocmds.SessionFocusChanged({ data = { session_id = "S" } })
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
    "not the maki core). Everything is in home/.config/maki/lua/orchestrator.lua: " ..
    "it derives a session title today by slugifying the maki session title."
local prose = "Could you please take a look at why the flaky exporter test fails " ..
    "on the second run and then make it stop depending on wall-clock time?"

test("the agent tab is pinned once to a fixed name", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    eq(zellij_calls(),
        "zellij --session smorespro action list-panes -j\n" ..
        "zellij --session smorespro action rename-tab -t 3 agents")

    -- Neither the first turn nor a focus change renames the tab from the
    -- session's title: the pinned name is the whole behavior.
    host.messages = { user_message(brief) }
    turn_start(brief)
    turn_end()
    focus()
    eq(zellij_calls(),
        "zellij --session smorespro action list-panes -j\n" ..
        "zellij --session smorespro action rename-tab -t 3 agents")
end)

test("the first completion never offers the prompt prefix as the current slug", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    host.messages = { user_message(brief) }
    turn_start(brief)

    eq(#host.bodies, 1)
    local request = host.bodies[1].messages[2].content
    eq(request:find("Current slug", 1, true), nil)
    truthy(request:find(brief, 1, true), "the transcript reaches the model")
    eq(host.window_title, "🍣: maki-agent-tab-title")
    eq(host.session_title, "maki-agent-tab-title")
    eq(host.session_title_id, "S")
end)

test("a brief and a prose first prompt are both named by the completion", function()
    for _, prompt in ipairs({ brief, prose }) do
        local orchestrator = reset()
        orchestrator.setup({ session = "S" })
        host.messages = { user_message(prompt) }
        turn_start(prompt)
        eq(host.session_title, "maki-agent-tab-title")
        eq(host.window_title, "🍣: maki-agent-tab-title")
    end
end)

test("a bare nudge is still named from the transcript", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    host.messages = { user_message(brief) }
    turn_start("continue")
    eq(host.session_title, "maki-agent-tab-title")
end)

test("a failed completion leaves the checkout name, never the prompt prefix", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    host.net_error = "offline"
    host.messages = { user_message(brief) }
    turn_start(brief)
    eq(host.window_title, "🍣: dotfiles")
    eq(host.session_title, nil)
    eq(#host.warnings, 1)
    truthy(host.warnings[1]:find("offline", 1, true), "the failure is logged")
end)

test("a reloaded session keeps its stored slug in the window title", function()
    local orchestrator = reset()
    host.stored_title = "maki-agent-tab-title"
    orchestrator.setup({ session = "S" })
    eq(host.window_title, "🍣: maki-agent-tab-title")
end)

test("later completions reuse the generated slug", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    host.messages = { user_message(brief) }
    turn_start(brief)
    turn_end()
    eq(#host.bodies, 2)
    truthy(host.bodies[2].messages[2].content:find(
        "Current slug: maki-agent-tab-title", 1, true), "the good slug is offered back")
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
