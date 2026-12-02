-- Compact an idle session once its context crosses a share of the window, so a
-- long orchestration session resets before it gets expensive or forgetful.
--
-- The hard backstop stays agent.compaction_buffer (default 20%): a single huge
-- turn compacts before it overflows there, whatever this plugin wants. A manual
-- /compact fires no TurnEnd, so compacting cannot re-trigger itself.

local M = {}

local DEFAULT_THRESHOLD = 0.5

local threshold = DEFAULT_THRESHOLD

local function maybe_compact(session)
  local s, err = maki.session.read(session and { session = session } or nil)
  if not s then
    maki.log.warn("auto_compact: read: " .. tostring(err))
    return
  end
  if s.status ~= "idle" or not s.context_window or not s.id then return end
  if s.context_size < s.context_window * threshold then return end
  local ok, cerr = maki.session.request_compact({ session = s.id })
  if ok then
    maki.log.info(string.format("auto_compact: %d of %d tokens", s.context_size, s.context_window))
  else
    maki.log.warn("auto_compact: " .. tostring(cerr))
  end
end

-- {threshold} is the share of the context window that triggers a compaction.
function M.setup(opts)
  if opts and opts.threshold then threshold = opts.threshold end
end

maki.api.create_autocmd({ "TurnEnd", "TurnError" }, {
  callback = function(ev)
    if ev.data.reason == "dropped" then return end
    -- Name the session that just ran: reading the focused one would compact a
    -- background chat when a foreground turn ends, and skip the reverse.
    local session = ev.data.session_id
    -- The status flips to idle just after the turn ends; read it late enough
    -- that the snapshot is the resting one.
    maki.defer_fn(function()
      maybe_compact(session)
    end, 250)
  end,
})

return M
