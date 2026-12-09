-- Goal mode: a turn that starts with `GOAL:` keeps running until an acceptance
-- gate passes. TurnStart arms a session, TurnEnd runs the gate, and an idle
-- SessionStatusChanged injects the queued prompt.
--
-- The gate must not park the plugin host, and the only Lua thread is shared:
-- `maki.fn.jobwait` inside the TurnEnd callback would stall every plugin for
-- the gate's whole runtime. The gate therefore runs in a `maki.async.spawn`
-- task, where jobwait parks that task instead, and reports back through a
-- completion callback. The gate can finish after the idle event, so the
-- completion callback also injects when idle is already known; the idle event
-- covers the other order.
--
-- State is per session and dies with the process: a reload cancels an armed
-- loop, which the design accepts. A non-`GOAL:` prompt never arms.

local M = {}

local DEFAULT_GATE = "mise run check"
local DEFAULT_MAX = 10
local GATE_TIMEOUT_MS = 900000
local OUTPUT_TAIL = 2000
local GOAL_PREFIX = "^GOAL:"

-- `MAKI_GOAL_MAX` counts gate runs, not turns: a goal that misses ten gates is
-- mis-specified, not slow.
function M.max_iterations(raw)
  local n = tonumber(raw)
  if not n or n < 1 then return DEFAULT_MAX end
  return math.floor(n)
end

function M.settings(getenv)
  local gate = getenv and getenv("MAKI_GOAL_GATE") or nil
  if type(gate) ~= "string" or gate:match("^%s*$") then gate = DEFAULT_GATE end
  return { gate = gate, max = M.max_iterations(getenv and getenv("MAKI_GOAL_MAX")) }
end

function M.goal_prompt(text)
  return type(text) == "string" and text:match(GOAL_PREFIX) ~= nil
end

-- opts: max, gate, prompt(sid, text) -> true|nil, err,
-- run_gate(sid, command, done(ok, detail)), warn(message).
-- ok is true on a pass, false on a failing gate, and nil when the gate could
-- not start or did not finish.
function M.controls(opts)
  local sessions = {}
  local max = opts.max
  local warn = opts.warn or function() end

  local function disarm(sid)
    sessions[sid] = nil
  end

  local function deliver(sid)
    local g = sessions[sid]
    if not g or not g.idle or not g.next then return end
    local text = g.next
    g.next = nil
    g.idle = false
    local ok, err = opts.prompt(sid, text)
    if not ok then
      disarm(sid)
      warn("goal: prompt: " .. tostring(err))
    end
  end

  local function gate_done(sid, g, ok, detail)
    -- A fresh GOAL or a disarm while the gate ran owns the state now.
    if sessions[sid] ~= g then return end
    g.gate = false
    if ok == true then
      disarm(sid)
      return
    end
    if ok ~= false then
      disarm(sid)
      warn("goal: gate: " .. tostring(detail))
      return
    end
    if g.iterations >= max then
      disarm(sid)
      return
    end
    g.next = string.format(
      "The acceptance gate still fails (`%s`):\n%s\nContinue until it exits 0.",
      opts.gate,
      tostring(detail or "")
    )
    deliver(sid)
  end

  local handlers = {}

  function handlers.turn_start(ev)
    local data = ev and ev.data or {}
    if not data.session_id or not M.goal_prompt(data.text) then return end
    sessions[data.session_id] = { iterations = 0, next = nil, gate = false, idle = false }
  end

  function handlers.turn_end(ev)
    local data = ev and ev.data or {}
    local sid = data.session_id
    local g = sid and sessions[sid]
    if not g or data.reason ~= "finished" then return end
    -- One gate per turn: an in-flight gate or an undelivered prompt means this
    -- turn already spent its gate run.
    if g.gate or g.next then return end
    if g.iterations >= max then
      disarm(sid)
      return
    end
    g.iterations = g.iterations + 1
    g.gate = true
    local ok, err = pcall(opts.run_gate, sid, opts.gate, function(gok, detail)
      gate_done(sid, g, gok, detail)
    end)
    if not ok then gate_done(sid, g, nil, err) end
  end

  function handlers.status_changed(ev)
    local data = ev and ev.data or {}
    local sid = data.session_id
    local g = sid and sessions[sid]
    if not g then return end
    g.idle = data.status == "idle"
    if g.idle then deliver(sid) end
  end

  handlers.sessions = sessions
  return handlers
end

-- The session cwd is a UI round-trip. It is read inside the spawned task, never
-- in the TurnEnd callback, so it parks the task rather than the plugin host.
local function session_cwd(sid)
  local snapshot = maki.session.read({ session = sid })
  if type(snapshot) == "table" and snapshot.cwd then return snapshot.cwd end
  return maki.uv.cwd()
end

local function gate_runner(timeout_ms)
  return function(sid, command, done)
    maki.async.spawn(function()
      local id, err = maki.fn.jobstart({ "bash", "-lc", command }, {
        cwd = session_cwd(sid),
        scope = { session = sid },
      })
      if not id then
        done(nil, "gate did not start: " .. tostring(err))
        return
      end
      local result, wait_err = maki.fn.jobwait(id, timeout_ms)
      if not result then
        maki.fn.jobstop(id)
        done(nil, "gate did not finish: " .. tostring(wait_err))
        return
      end
      local output = tostring(result.stdout or "") .. tostring(result.stderr or "")
      done(result.exit_code == 0, output:sub(-OUTPUT_TAIL))
    end)
  end
end

function M.setup(opts)
  opts = opts or {}
  local getenv = opts.getenv or function(name) return maki.uv.os_getenv(name) end
  local settings = M.settings(getenv)
  local handlers = M.controls({
    max = opts.max or settings.max,
    gate = opts.gate or settings.gate,
    run_gate = opts.run_gate or gate_runner(opts.timeout_ms or GATE_TIMEOUT_MS),
    prompt = opts.prompt or function(sid, text)
      local state, err = maki.session.prompt(text, { session = sid })
      if not state then return nil, err end
      return true
    end,
    warn = opts.warn or function(message) maki.log.warn(message) end,
  })
  maki.api.create_autocmd("TurnStart", { callback = handlers.turn_start })
  maki.api.create_autocmd("TurnEnd", { callback = handlers.turn_end })
  maki.api.create_autocmd("SessionStatusChanged", { callback = handlers.status_changed })
  return handlers
end

-- In maki, requiring this module is the wiring: it installs autocmds and
-- nothing else, so nothing can fire before a session exists. The spec harness
-- has no `maki` global and drives `controls` directly.
if type(maki) == "table" and maki.api then M.setup() end

return M
