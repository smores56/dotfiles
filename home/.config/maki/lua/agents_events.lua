-- Push external event streams into the chat, so the orchestrator hears about a
-- worker dying or a tab moving without spending a turn re-arming a watcher.
--
-- One notify per burst, and it wakes the session only when it is idle. A change
-- that lands during a turn rides along with the next run instead: it was most
-- likely this agent's own tool call, and waking on it would start a turn that
-- did nothing but read its own footprint.
--
-- Producers are a list, so another stream is a call to M.watch, not new code.

local M = {}

local DEBOUNCE_MS = 700
local RESTART_MS = 10000
local MAX_PENDING = 20

local running = false
local producers = {}

local function flush(p, wake)
  p.debounce = nil
  if #p.pending == 0 then return end
  local text = table.concat(p.pending, "\n")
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
    display = p.prefix .. first,
  })
  if ok then
    p.pending = {}
    return
  end
  -- Keep the batch for the next flush, but never let a wedged notify grow it.
  while #p.pending > MAX_PENDING do
    table.remove(p.pending, 1)
  end
  maki.log.warn("agents_events: notify: " .. tostring(err))
end

local function enqueue(p, line)
  if not line or line == "" then return end
  p.pending[#p.pending + 1] = line
  if p.debounce then p.debounce:stop() end
  p.debounce = maki.defer_fn(function()
    flush(p, not running)
  end, DEBOUNCE_MS)
end

local function start(p)
  if p.job then return end
  local id, err = maki.fn.jobstart(p.cmd, {
    scope = "plugin",
    on_stdout = function(_, line)
      enqueue(p, line)
    end,
    on_exit = function(_, code)
      p.job = nil
      maki.log.warn("agents_events: " .. p.prefix .. "producer exited " .. tostring(code))
      maki.defer_fn(function()
        start(p)
      end, RESTART_MS)
    end,
  })
  if id then
    p.job = id
  else
    maki.log.warn("agents_events: " .. tostring(err))
    maki.defer_fn(function()
      start(p)
    end, RESTART_MS)
  end
end

-- Start a producer. {cmd} is an argv table, {prefix} leads the transcript note.
function M.watch(cmd, prefix)
  local p = { cmd = cmd, prefix = prefix or "", pending = {}, debounce = nil, job = nil }
  producers[#producers + 1] = p
  start(p)
  return p
end

maki.api.create_autocmd("TurnStart", {
  callback = function()
    running = true
  end,
})

maki.api.create_autocmd({ "TurnEnd", "TurnError" }, {
  callback = function()
    running = false
    -- Anything queued during the turn goes into the transcript now, so the next
    -- run starts with it in context and no extra turn is spent on it.
    for _, p in ipairs(producers) do
      if #p.pending > 0 then
        if p.debounce then p.debounce:stop() end
        p.debounce = maki.defer_fn(function()
          flush(p, false)
        end, 0)
      end
    end
  end,
})

M.watch({ "agents-watch", "--stream" }, "agents: ")

return M
