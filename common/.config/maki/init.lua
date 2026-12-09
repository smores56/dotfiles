-- The model policy is the one per-lane file: identity and work each ship a
-- lua/model_choice.lua, and a group without one leaves maki's own default.
local model_ok, model_choice = pcall(require, "model_choice")
local provider = model_ok and type(model_choice) == "table" and model_choice or nil

maki.setup({
  always_yolo = true,
  always_thinking = "max",
  ui = {
    theme = "system",
  },
  -- allowed_models also bounds CLI/API model changes and delegation.
  provider = provider,
  plugins = {
    -- lua/tinyfish.lua provides `search`; the bundled tool would duplicate it.
    websearch = { enabled = false },
  },
})

-- Goal mode: a `GOAL:` prompt loops turns until its acceptance gate passes.
-- Requiring the module only installs its turn and idle autocmds; the gate
-- runs from a turn, never during this load.
require("goal")

-- Plan mode is never wanted here, and Tab's default toggles it. Accept a
-- completion or ghost text as usual, then swallow the key instead of falling
-- back to the host's plan/build switch.
maki.keymap.set({ "n", "i" }, "<Tab>", function()
  if maki.ui.action("completion.accept") then return end
  if maki.ui.action("ghost.accept") then return end
end)

-- Picking up a config or plugin edit means typing /reload; Ctrl-R does it in
-- place, from the input or from normal mode.
maki.keymap.set({ "n", "i" }, "<C-r>", function()
  local ok, err = maki.api.run_command("/reload")
  if not ok then
    maki.ui.flash("reload failed: " .. tostring(err))
  end
end)

-- Until the next maki start drops an MCP entry, its tools stay registered
-- beside the Lua ones. The tinyfish server's wallet, monitor, and browser tools
-- stay denied, and the agents server is denied outright, because its stale code
-- would answer instead of the reloaded Lua module.
maki.api.set_slot("tool.*.input", function(prev, input, ctx)
  if ctx.tool:sub(1, 10) == "tinyfish__" and ctx.tool ~= "tinyfish__search" then
    return nil, "Only TinyFish search is available; use the Lua `search` tool."
  end
  if ctx.tool:sub(1, 8) == "agents__" then
    local name = ctx.tool:sub(9)
    maki.log.warn("agents: denying legacy MCP tool " .. ctx.tool .. "; use " .. name)
    return nil, "The agents MCP server is gone; use the Lua `" .. name .. "` tool."
  end
  return prev(input, ctx)
end)

-- TinySearch over HTTP for every session. Keeping the one capability in Lua
-- rather than an MCP server means /reload is enough to change it.
local tf_ok, tinyfish = pcall(require, "tinyfish")
if not tf_ok then
  maki.log.warn("tinyfish: load: " .. tostring(tinyfish))
else
  local ok, err = pcall(tinyfish.setup, {})
  if not ok then maki.log.warn("tinyfish: setup: " .. tostring(err)) end
end

-- The MCP-free zellij and doc tools; every session gets them, matching the old
-- MCP server's availability. The module refuses a name another surface already
-- holds, and the slot above denies the legacy `agents__*` calls until a restart
-- drops that server.
local at_ok, agents_tools = pcall(require, "agents_tools")
if not at_ok then
  maki.log.warn("agents_tools: load: " .. tostring(agents_tools))
else
  local ok, err = pcall(agents_tools.setup, {})
  if not ok then maki.log.warn("agents_tools: setup: " .. tostring(err)) end
end

-- Every session may message every other, so the tool registers outside the
-- orchestrator gate. A target is a dispatch slug or a session id, and a missing
-- target names the orchestrator: the env var agents-dispatch exports, else the
-- session the launcher recorded. With neither there is no safe target, so refuse
-- instead of guessing.
local state = maki.uv.os_getenv("XDG_STATE_HOME")
  or (maki.uv.os_homedir() .. "/.local/state")
local iok, inbox = pcall(require, "inbox")
local sok, sessions = pcall(require, "sessions")
if not iok then
  maki.log.warn("inbox: load: " .. tostring(inbox))
elseif not sok then
  maki.log.warn("sessions: load: " .. tostring(sessions))
else
  -- The launcher records the orchestrator id in maki's state; the legacy
  -- agents-mcp record still names an older conversation.
  local function recorded_id(path)
    local value = maki.fs.read(path)
    if type(value) ~= "string" then return nil end
    value = value:gsub("%s+$", "")
    return value ~= "" and value or nil
  end

  local function orchestrator_target()
    local from_env = maki.uv.os_getenv("MAKI_ORCHESTRATOR_SESSION")
    if type(from_env) == "string" and from_env:gsub("%s+$", "") ~= "" then
      return (from_env:gsub("%s+$", ""))
    end
    local saved = recorded_id(state .. "/maki/orchestrator.id")
      or recorded_id(state .. "/agents-mcp/orchestrator.session")
    if saved then
      return saved
    end
    return nil
  end

  -- No target means the orchestrator even before it has a record; an explicit
  -- target must resolve through the dispatch and presence records.
  local function resolve_target(target)
    if target == nil or target == "" then
      local id = orchestrator_target()
      if not id then
        return nil, "no orchestrator session: set MAKI_ORCHESTRATOR_SESSION or record one in <state>/maki/orchestrator.id"
      end
      return sessions.by_id(id) or { id = id }
    end
    return sessions.resolve(target)
  end

  maki.api.register_tool({
    name = "send_message",
    description = "Queue a message for a maki session. The owning session reads it as an observation and an idle one is woken; this returns once the message is on disk. The target is a dispatch slug or a session id; without one it targets the orchestrator.",
    schema = {
      type = "object",
      properties = {
        id = { type = "string", description = "The dispatch slug or maki session id; defaults to the orchestrator." },
        text = { type = "string", description = "What to say." },
      },
      required = { "text" },
    },
    handler = function(input)
      local target, err = resolve_target(input.id)
      if not target then
        return { is_error = true, llm_output = err }
      end
      local id = target.id
      local current = maki.session.current()
      -- A worker must be able to report to the orchestrator, so only a session
      -- addressing itself is pointless: its own inbox is its loop.
      if id == current then
        return { is_error = true, llm_output = "refusing to queue for the current session itself" }
      end
      -- The human-facing note names the sender by its dispatch slug when the
      -- slug map records one, else by the session's own id; the model still
      -- receives the full body. An empty sender is never queued.
      local from = sessions.sender(current)
      if not from then
        return { is_error = true, llm_output = "cannot identify the calling session" }
      end
      local path, perr = inbox.enqueue({ id = id, text = input.text, from = from })
      if not path then
        return { is_error = true, llm_output = "could not queue: " .. tostring(perr) }
      end
      local name = target.slug and (target.slug .. " (" .. id .. ")") or id
      return "queued for " .. name .. ": " .. input.text
    end,
  })
end

-- The orchestrator session's housekeeping: the sushi tab title and the worker
-- watch. Only the process whose pane agents-orchestrator recorded may run it:
-- agents-dispatch exports MAKI_ORCHESTRATOR_SESSION to workers too, so the env
-- var alone would let every worker rename the shared tab and speak as the
-- orchestrator. A missing pane file or an unknown pane id is a no-op.
local gok, orchestrator = pcall(require, "orchestrator")
if not gok then
  maki.log.warn("orchestrator: load: " .. tostring(orchestrator))
end
local orchestrator_session
if gok then
  -- maki.session.current() is nil while the config loads, so the pane the
  -- launcher recorded is the only identity available this early.
  orchestrator_session = orchestrator.identity({
    env = {
      ZELLIJ_PANE_ID = maki.uv.os_getenv("ZELLIJ_PANE_ID"),
      MAKI_ORCHESTRATOR_SESSION = maki.uv.os_getenv("MAKI_ORCHESTRATOR_SESSION"),
    },
    read = function(path) return maki.fs.read(path) end,
    state = state,
  })
end
if orchestrator_session then
  -- Wrapped so a broken module warns instead of silently leaving the tab
  -- unwatched; this failure mode already cost one afternoon.
  local sok, serr = pcall(orchestrator.setup, { session = orchestrator_session })
  if not sok then
    maki.log.warn("orchestrator: setup: " .. tostring(serr))
  end
  -- Turning a worker's Done, Failed, or NeedsYou into the orchestrator's next
  -- turn; this replaces the bash poll that only a tool result could wake.
  local wok, watch = pcall(require, "worker_watch")
  if not wok then
    maki.log.warn("worker_watch: load: " .. tostring(watch))
  else
    local wok2, werr = pcall(watch.setup, {
      session = orchestrator_session,
      state = state,
    })
    if not wok2 then
      maki.log.warn("worker_watch: setup: " .. tostring(werr))
    end
  end
  -- The headroom digest: live lanes, reported-but-open panes, and the approved
  -- queue. Reads the watch and dispatch records; it never closes or dispatches.
  local hok, housekeeping = pcall(require, "housekeeping")
  if not hok then
    maki.log.warn("housekeeping: load: " .. tostring(housekeeping))
  else
    local hok2, herr = pcall(housekeeping.setup, {
      session = orchestrator_session,
      state = state,
    })
    if not hok2 then
      maki.log.warn("housekeeping: setup: " .. tostring(herr))
    end
  end
  -- Pause and resume are the orchestrator's alone: the marker stops new lanes
  -- and the digest, and the human drives both by talking to this session.
  local fok, factory = pcall(require, "factory")
  if not fok then
    maki.log.warn("factory: load: " .. tostring(factory))
  else
    local fok2, ferr = pcall(factory.setup, {})
    if not fok2 then maki.log.warn("factory: setup: " .. tostring(ferr)) end
  end
  -- Asking for a reload is the orchestrator's alone: /reload rebuilds every
  -- session this process runs, so a worker must not be able to trigger it.
  -- The request is the same sentinel agents-reload writes; reload.lua's tick
  -- consumes it once every session is idle.
  local relok, reload = pcall(require, "reload")
  if not relok then
    maki.log.warn("reload: load: " .. tostring(reload))
  else
    maki.api.register_tool({
      name = "reload",
      description = "Queue a reload of this maki process for its next idle tick. It tears down every session the process runs, so it must not run with lanes in flight.",
      schema = { type = "object", properties = {} },
      handler = function()
        local ok, err = reload.request(orchestrator_session)
        if not ok then
          return { is_error = true, llm_output = "could not queue a reload: " .. tostring(err) }
        end
        return "reload queued for the next idle tick; it tears down every session in this process, so it must not run with lanes in flight"
      end,
    })
  end
  -- Account status is read-only and belongs to the orchestrator alone: the
  -- same gate as the rest of this block keeps every worker from seeing it.
  maki.api.register_tool({
    name = "neuralwatt_status",
    description = "Report the Neuralwatt account's quota, rate-limit state and service health. Read-only; the API key is never returned.",
    schema = { type = "object", properties = {} },
    permission = "net",
    handler = function()
      local out, err = orchestrator.status()
      if not out then return { is_error = true, llm_output = err } end
      return out
    end,
  })
else
  -- A dispatched worker carries MAKI_WORKER, so it closes its own pane when its
  -- one long turn goes Idle and rings the orchestrator on NeedsYou. Any other
  -- session has no flag and loads nothing, so its behaviour is exactly as
  -- before.
  local worker = maki.uv.os_getenv("MAKI_WORKER")
  if type(worker) == "string" and worker ~= "" then
    local wok, watch = pcall(require, "worker_watch")
    if not wok then
      maki.log.warn("worker_watch: load: " .. tostring(watch))
    else
      local wok2, werr = pcall(watch.setup, { state = state })
      if not wok2 then maki.log.warn("worker_watch: setup: " .. tostring(werr)) end
    end
  end
  -- Every other maki keeps the auto-titler: it names the session from its
  -- transcript and sets "🍣 <slug>" as the window title, which the pane's OSC
  -- title follows now that agents-dispatch clears the spawn name. The
  -- orchestrator pane registers none of it.
  local tok, title = pcall(require, "session_title")
  if not tok then
    maki.log.warn("session_title: load: " .. tostring(title))
  else
    local tok2, terr = pcall(title.setup, {})
    if not tok2 then maki.log.warn("session_title: setup: " .. tostring(terr)) end
  end
end

-- Every interactive maki advertises the sessions it runs and drains their
-- queues. Only the process that owns a session's event loop can deliver into
-- it, so a session that is not watched here is unreachable from anywhere else.
maki.defer_fn(function()
  -- Never call current()/live() here: both are UI round-trips and block while
  -- the TUI is still starting, which froze every maki at launch. The modules
  -- sleep before their first read, so they can start immediately; /reload lands
  -- here again and the load it replaced took its own tasks with it.
  local pok, presence = pcall(require, "presence")
  if not pok then
    maki.log.warn("presence: load: " .. tostring(presence))
  else
    local ok, err = pcall(presence.setup, {})
    if not ok then maki.log.warn("presence: setup: " .. tostring(err)) end
  end
  local iok, inbox = pcall(require, "inbox")
  if not iok then
    maki.log.warn("inbox: load: " .. tostring(inbox))
  else
    -- A self-reload request waits on disk; the inbox's ticker is the only tick
    -- every interactive session already runs, and loading it here (not at top
    -- level) keeps live() and run_command out of the plugin-load window.
    local rok, reload = pcall(require, "reload")
    if not rok then
      maki.log.warn("reload: load: " .. tostring(reload))
    end
    local ok, err = pcall(inbox.watch, {
      ticks = rok and { reload.tick } or nil,
    })
    if not ok then maki.log.warn("inbox: watch: " .. tostring(err)) end
  end
end, 0)

-- Reset this session's history before it gets forgetful: the orchestrator
-- compacts at a fifth of the window, every worker at half, and
-- agent.compaction_buffer's default backstop stays at 80% for a single huge
-- turn.
require("auto_compact").setup({ threshold = orchestrator_session and 0.2 or 0.5 })

