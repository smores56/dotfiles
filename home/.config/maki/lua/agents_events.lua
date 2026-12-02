-- Push agents-session changes into the chat, so the orchestrator hears about a
-- worker dying or a tab moving without spending a turn re-arming a watcher.
--
-- One notify per burst, and it wakes the session only when it is idle. A change
-- that lands during a turn is delivered with the next run instead: it was most
-- likely this agent's own tool call, and waking on it would start a turn that
-- did nothing but read its own footprint.

local WATCH = "agents-watch"
local DEBOUNCE_MS = 700
local RESTART_MS = 10000
local MAX_PENDING = 20

local running = false
local pending = {}
local debounce = nil
local job = nil

local function flush(wake)
  debounce = nil
  if #pending == 0 then return end
  local text = table.concat(pending, "\n")
  local first = text:match("[^\n]+") or text
  -- notify has no focused-session default, unlike prompt; name it every time.
  local session = maki.session.current()
  if not session then
    maki.log.warn("agents_events: notify: no live session")
    return
  end
  local ok, err = maki.session.notify(text, {
    session = session,
    wake = wake,
    display = "agents: " .. first,
  })
  if ok then
    pending = {}
    return
  end
  -- Keep the batch for the next flush, but never let a wedged notify grow it.
  while #pending > MAX_PENDING do
    table.remove(pending, 1)
  end
  maki.log.warn("agents_events: notify: " .. tostring(err))
end

local function enqueue(line)
  if not line or line == "" then return end
  pending[#pending + 1] = line
  if debounce then debounce:stop() end
  debounce = maki.defer_fn(function()
    flush(not running)
  end, DEBOUNCE_MS)
end

local function start()
  if job then return end
  local id, err = maki.fn.jobstart({ WATCH, "--stream" }, {
    scope = "plugin",
    on_stdout = function(_, line)
      enqueue(line)
    end,
    on_exit = function(_, code)
      job = nil
      maki.log.warn("agents_events: watcher exited " .. tostring(code))
      maki.defer_fn(start, RESTART_MS)
    end,
  })
  if id then
    job = id
  else
    maki.log.warn("agents_events: " .. tostring(err))
    maki.defer_fn(start, RESTART_MS)
  end
end

maki.api.create_autocmd("TurnStart", {
  callback = function()
    running = true
  end,
})

maki.api.create_autocmd({ "TurnEnd", "TurnError" }, {
  callback = function()
    running = false
    -- Anything queued during the turn goes with the transcript now, so the
    -- next run starts with it in context and no extra turn is spent on it.
    if #pending > 0 then
      if debounce then debounce:stop() end
      debounce = maki.defer_fn(function()
        flush(false)
      end, 0)
    end
  end,
})

start()
