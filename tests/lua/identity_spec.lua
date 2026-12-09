-- The orchestrator block is identity-gated: agents-dispatch exports
-- MAKI_ORCHESTRATOR_SESSION to workers too, so only the pane the launcher
-- recorded may run the block. init.lua is executed with a stubbed host, so the
-- assertion is about the whole block, not the helper alone.
local script = (arg and arg[0]) or ""
local dir = script:match("^(.*)[/\\][^/\\]+$") or "."
local root = dir .. "/../.."
package.path = root .. "/common/.config/maki/lua/?.lua;" .. package.path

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

local real_orchestrator = require("orchestrator")

-- Run init.lua with the given process env and state files, and report which
-- process-level pieces it started.
local function run_init(envvars, files)
    local calls = { setup = {}, watch = {}, titlers = {}, tools = {}, thresholds = {}, window_titles = {}, session_titles = {}, slots = {}, warns = {} }
    local env = setmetatable({}, { __index = _G })
    env.require = function(name)
        if name == "orchestrator" then
            return {
                identity = real_orchestrator.identity,
                setup = function(opts) calls.setup[#calls.setup + 1] = opts end,
            }
        elseif name == "inbox" then
            return { enqueue = function() return "/x" end }
        elseif name == "worker_watch" then
            return { setup = function(opts) calls.watch[#calls.watch + 1] = opts end }
        elseif name == "session_title" then
            return { setup = function(opts) calls.titlers[#calls.titlers + 1] = opts end }
        elseif name == "auto_compact" then
            return { setup = function(opts) calls.thresholds[#calls.thresholds + 1] = opts.threshold end }
        elseif name == "agents_tools" then
            return { setup = function() end }
        elseif name == "model_choice" then
            return nil
        end
        return _G.require(name)
    end
    env.maki = {
        setup = function() end,
        keymap = { set = function() end },
        api = {
            set_slot = function(name, wrapper) calls.slots[#calls.slots + 1] = { name = name, wrapper = wrapper } end,
            register_tool = function(spec) calls.tools[#calls.tools + 1] = spec.name end,
        },
        defer_fn = function() end,
        fs = { read = function(path) return files[path] end },
        session = {
            set_title = function(opts) calls.session_titles[#calls.session_titles + 1] = opts end,
        },
        ui = {
            set_window_title = function(title) calls.window_titles[#calls.window_titles + 1] = title end,
        },
        log = { warn = function(message) calls.warns[#calls.warns + 1] = message end },
        uv = {
            os_getenv = function(name) return envvars[name] end,
            os_homedir = function() return "/home/s" end,
        },
    }
    local chunk = assert(loadfile(root .. "/common/.config/maki/init.lua", "t", env))
    chunk()
    return calls
end

local orchestrator_id = "D8ji69XbVZJDpber7Mt5G1"

test("a worker keeps maki's auto title and runs no orchestrator block", function()
    local calls = run_init({
        ZELLIJ_PANE_ID = "84",
        MAKI_ORCHESTRATOR_SESSION = orchestrator_id,
        XDG_STATE_HOME = "/state",
    }, {
        ["/state/agents-mcp/orchestrator.pane"] = "45\n",
        ["/state/maki/orchestrator.id"] = orchestrator_id .. "\n",
    })
    eq(#calls.setup, 0)
    eq(#calls.watch, 0)
    -- send_message is not orchestrator-only; it registers in every session.
    eq(#calls.tools, 1)
    eq(calls.tools[1], "send_message")
    -- A worker keeps the auto-titler; the static orchestrator name never
    -- reaches it.
    eq(#calls.titlers, 1)
    eq(#calls.window_titles, 0)
    eq(#calls.session_titles, 0)
    -- A worker keeps the shared half-window threshold.
    eq(calls.thresholds[1], 0.5)
end)

test("the recorded pane runs the block, the watcher, and send_message", function()
    local calls = run_init({
        ZELLIJ_PANE_ID = "45",
        MAKI_ORCHESTRATOR_SESSION = orchestrator_id,
        XDG_STATE_HOME = "/state",
    }, {
        ["/state/agents-mcp/orchestrator.pane"] = "45\n",
        ["/state/maki/orchestrator.id"] = orchestrator_id .. "\n",
    })
    eq(#calls.setup, 1)
    eq(calls.setup[1].session, orchestrator_id)
    eq(#calls.watch, 1)
    eq(calls.watch[1].session, orchestrator_id)
    eq(#calls.tools, 3)
    eq(calls.tools[1], "send_message")
    eq(calls.tools[2], "reload")
    eq(calls.tools[3], "neuralwatt_status")
    -- The orchestrator registers none of the auto-titler.
    eq(#calls.titlers, 0)
    -- The orchestrator compacts earlier than every worker.
    eq(calls.thresholds[1], 0.2)
end)

test("a missing pane file is a no-op even when the env is set", function()
    local calls = run_init({
        ZELLIJ_PANE_ID = "45",
        MAKI_ORCHESTRATOR_SESSION = orchestrator_id,
        XDG_STATE_HOME = "/state",
    }, {})
    eq(#calls.setup, 0)
    eq(#calls.tools, 1)
    eq(calls.tools[1], "send_message")
end)

test("no pane id is a no-op even when the env and pane file exist", function()
    local calls = run_init({
        MAKI_ORCHESTRATOR_SESSION = orchestrator_id,
        XDG_STATE_HOME = "/state",
    }, {
        ["/state/agents-mcp/orchestrator.pane"] = "45\n",
    })
    eq(#calls.setup, 0)
end)

test("a matching pane takes the id from the maki state file when the env is absent", function()
    local calls = run_init({
        ZELLIJ_PANE_ID = "45",
        XDG_STATE_HOME = "/state",
    }, {
        ["/state/agents-mcp/orchestrator.pane"] = "45\n",
        ["/state/maki/orchestrator.id"] = "FROM-FILE\n",
    })
    eq(#calls.setup, 1)
    eq(calls.setup[1].session, "FROM-FILE")
    eq(#calls.watch, 1)
    eq(calls.watch[1].session, "FROM-FILE")
    eq(#calls.titlers, 0)
end)

test("a legacy agents-mcp record still names the orchestrator", function()
    local calls = run_init({
        ZELLIJ_PANE_ID = "45",
        XDG_STATE_HOME = "/state",
    }, {
        ["/state/agents-mcp/orchestrator.pane"] = "45\n",
        ["/state/agents-mcp/orchestrator.session"] = "OLD-ID\n",
    })
    eq(#calls.setup, 1)
    eq(calls.setup[1].session, "OLD-ID")
end)

test("the agents overlap guard denies agents__* and lets the Lua names through", function()
    local calls = run_init({ XDG_STATE_HOME = "/state" }, {})
    local guard
    for _, slot in ipairs(calls.slots) do
        if slot.name == "tool.*.input" then guard = slot.wrapper end
    end
    if not guard then error("init.lua registered no tool.*.input layer") end

    local called = false
    local result, reason = guard(function() called = true end, {}, { tool = "agents__pane_list" })
    eq(result, nil)
    if not reason or not reason:find("pane_list", 1, true) then
        error("denial does not name the Lua replacement: " .. tostring(reason))
    end
    eq(called, false)
    local logged = false
    for _, message in ipairs(calls.warns) do
        if message:find("agents__pane_list", 1, true) then logged = true end
    end
    if not logged then error("the denial wrote no log line") end

    local passthrough = guard(function() return "ok" end, {}, { tool = "pane_list" })
    eq(passthrough, "ok")
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
