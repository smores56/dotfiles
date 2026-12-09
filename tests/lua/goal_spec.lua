-- Goal mode's loop is pure Lua: the arm, gate, idle, pass, and cap rules are
-- driven through the autocmd callbacks with no maki host.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/common/.config/maki/lua/?.lua;"
    .. package.path
local goal = require("goal")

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

local function event(data) return { data = data } end

local function controller(opts)
    opts = opts or {}
    local calls = { gates = {}, prompts = {} }
    local handle = goal.controls({
        max = opts.max or 10,
        gate = opts.gate or "mise run check",
        warn = function(message) calls.warn = message end,
        run_gate = function(sid, command, done)
            calls.gates[#calls.gates + 1] = { sid = sid, command = command, done = done }
        end,
        prompt = function(sid, text)
            calls.prompts[#calls.prompts + 1] = { sid = sid, text = text }
            if opts.prompt_ok == false then return nil, "NOT_LIVE" end
            return true
        end,
    })
    return handle, calls
end

local function arm(handle, sid, text)
    handle.turn_start(event({ session_id = sid, text = text or "GOAL: make it pass" }))
end
local function finish_turn(handle, sid)
    handle.turn_end(event({ session_id = sid, reason = "finished" }))
end
local function idle(handle, sid)
    handle.status_changed(event({ session_id = sid, status = "idle" }))
end

test("a GOAL prompt arms at zero and one finished turn runs the gate once", function()
    local handle, calls = controller()
    arm(handle, "s")
    eq(handle.sessions.s.iterations, 0)
    eq(#calls.gates, 0)

    finish_turn(handle, "s")
    eq(#calls.gates, 1)
    eq(calls.gates[1].sid, "s")
    eq(calls.gates[1].command, "mise run check")
    eq(handle.sessions.s.iterations, 1)

    -- A second TurnEnd for the same turn must not spend another gate.
    finish_turn(handle, "s")
    eq(#calls.gates, 1)
end)

test("a non-GOAL prompt never arms", function()
    local handle, calls = controller()
    handle.turn_start(event({ session_id = "s", text = "just fix the tests" }))
    eq(handle.sessions.s, nil)
    finish_turn(handle, "s")
    eq(#calls.gates, 0)

    handle.turn_start(event({ session_id = "s", text = nil }))
    finish_turn(handle, "s")
    eq(#calls.gates, 0)
end)

test("a passing gate disarms", function()
    local handle, calls = controller()
    arm(handle, "s")
    finish_turn(handle, "s")
    calls.gates[1].done(true, "")

    eq(handle.sessions.s, nil)
    idle(handle, "s")
    eq(#calls.prompts, 0)
    finish_turn(handle, "s")
    eq(#calls.gates, 1)
end)

test("a failing gate queues its output and idle injects it", function()
    local handle, calls = controller()
    arm(handle, "s")
    finish_turn(handle, "s")
    calls.gates[1].done(false, "boom: tests failed")

    -- The gate finished before the host reported idle: nothing is injected yet.
    eq(#calls.prompts, 0)
    eq(handle.sessions.s.next ~= nil, true)

    idle(handle, "s")
    eq(#calls.prompts, 1)
    eq(calls.prompts[1].sid, "s")
    contains(calls.prompts[1].text, "boom: tests failed")
    contains(calls.prompts[1].text, "mise run check")
    eq(handle.sessions.s.next, nil)

    -- The injected prompt is a new turn, so its TurnEnd gates again.
    finish_turn(handle, "s")
    eq(#calls.gates, 2)
    eq(handle.sessions.s.iterations, 2)
end)

test("a gate that finishes after idle injects from its completion", function()
    local handle, calls = controller()
    arm(handle, "s")
    finish_turn(handle, "s")
    idle(handle, "s")
    eq(#calls.prompts, 0)

    calls.gates[1].done(false, "late failure")
    eq(#calls.prompts, 1)
    contains(calls.prompts[1].text, "late failure")
    eq(handle.sessions.s.next, nil)
end)

test("the loop disarms at the cap and does not re-arm", function()
    local handle, calls = controller({ max = 2 })
    arm(handle, "s")

    finish_turn(handle, "s")
    calls.gates[1].done(false, "one")
    idle(handle, "s")
    eq(#calls.prompts, 1)

    finish_turn(handle, "s")
    eq(#calls.gates, 2)
    calls.gates[2].done(false, "two")

    eq(handle.sessions.s, nil)
    idle(handle, "s")
    eq(#calls.prompts, 1)
    finish_turn(handle, "s")
    eq(#calls.gates, 2)
end)

test("a gate that cannot start disarms", function()
    local handle, calls = controller()
    arm(handle, "s")
    finish_turn(handle, "s")
    calls.gates[1].done(nil, "gate did not start: bash missing")
    eq(handle.sessions.s, nil)
    idle(handle, "s")
    eq(#calls.prompts, 0)
    finish_turn(handle, "s")
    eq(#calls.gates, 1)
end)

test("a gate timeout disarms", function()
    local handle, calls = controller()
    arm(handle, "s")
    finish_turn(handle, "s")
    calls.gates[1].done(nil, "gate timed out")
    eq(handle.sessions.s, nil)
    idle(handle, "s")
    eq(#calls.prompts, 0)
end)

test("a failed prompt disarms instead of retrying forever", function()
    local handle, calls = controller({ prompt_ok = false })
    arm(handle, "s")
    finish_turn(handle, "s")
    calls.gates[1].done(false, "still broken")
    idle(handle, "s")
    eq(#calls.prompts, 1)
    eq(handle.sessions.s, nil)

    idle(handle, "s")
    eq(#calls.prompts, 1)
end)

test("a new GOAL prompt restarts the iteration count", function()
    local handle, calls = controller()
    arm(handle, "s")
    finish_turn(handle, "s")
    calls.gates[1].done(false, "one")
    idle(handle, "s")
    eq(handle.sessions.s.iterations, 1)

    arm(handle, "s", "GOAL: a different target")
    eq(handle.sessions.s.iterations, 0)
    eq(handle.sessions.s.next, nil)
end)

test("the gate command and cap come from the environment with defaults", function()
    local defaults = goal.settings(function() return nil end)
    eq(defaults.gate, "mise run check")
    eq(defaults.max, 10)

    local env = { MAKI_GOAL_GATE = "just check", MAKI_GOAL_MAX = "3" }
    local configured = goal.settings(function(name) return env[name] end)
    eq(configured.gate, "just check")
    eq(configured.max, 3)

    eq(goal.max_iterations("not a number"), 10)
    eq(goal.max_iterations("0"), 10)
    eq(goal.max_iterations("4"), 4)
end)

test("the configured gate command travels in the continuation", function()
    local handle, calls = controller({ gate = "just check" })
    arm(handle, "s")
    finish_turn(handle, "s")
    eq(calls.gates[1].command, "just check")
    calls.gates[1].done(false, "nope")
    idle(handle, "s")
    contains(calls.prompts[1].text, "just check")
end)

io.write(string.format("%d passed, %d failed\n", passed, failed))
if failed > 0 then os.exit(1) end
