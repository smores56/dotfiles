-- A running maki can rebuild its plugins and config with /reload, but only from
-- a callback and only between turns: the command tears down the host, so a run
-- in flight would be cancelled. A request therefore waits on disk, one empty
-- sentinel per session id under <state>/agents/reload/<id>, and this module
-- consumes it from the tick the inbox already runs (TurnEnd plus every 2s).
--
-- The ack is the rename to <id>.taken BEFORE the dispatch. The inbox's own
-- contract deletes after delivery, which a reload would replay on the next
-- generation; taking the request first makes it at-most-once. A failed dispatch
-- renames it back so the next tick retries instead of looping.

local M = {}

function M.root()
  local state = maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  return state .. "/agents/reload"
end

function M.io()
  return {
    read = function(path) return maki.fs.read(path) end,
    rename = function(from, to) return maki.fs.rename(from, to) end,
    mkdir = function(path) return maki.fs.mkdir(path, { parents = true }) end,
    write = function(path, text) return maki.fs.atomic_write(path, text) end,
    rm = function(path) return maki.fs.rm(path, { force = true }) end,
  }
end

-- The one writer of the sentinel, for the `reload` tool and anything else in
-- Lua; agents-reload writes the same file from outside maki. The stamp, not an
-- empty file, is what lets a stale request show its age.
function M.request(session, opts)
  opts = opts or {}
  if type(session) ~= "string" or session == "" or session:find("[/\\]")
      or session:find("..", 1, true) then
    return nil, "invalid session id"
  end
  local root = opts.root or M.root()
  local io = opts.io or M.io()
  local now = opts.now or os.time
  local ok, err = io.mkdir(root)
  if not ok then return nil, err end
  return io.write(root .. "/" .. session, string.format("%d\n", now()))
end

-- `idle` already means no turn, no queued input and no background task. A
-- missing row set is not idle: without an answer from the host, wait.
function M.all_idle(rows)
  if not rows then return false end
  for _, row in ipairs(rows) do
    if row.status ~= "idle" then return false end
  end
  return true
end

-- The inbox is required lazily: init.lua loads it before this module, but the
-- spec loads reload alone and pins {enqueue} itself.
local function enqueue(opts)
  local ok, inbox = pcall(require, "inbox")
  if not ok or type(inbox) ~= "table" or type(inbox.enqueue) ~= "function" then
    return nil, "inbox unavailable: " .. tostring(inbox)
  end
  return inbox.enqueue(opts)
end

local function warn(message)
  if maki and maki.log and maki.log.warn then maki.log.warn(message) end
end

local function nudge_text(stamp)
  local text = "maki just reloaded, so the turn in flight was cancelled."
    .. " Resume the work you were doing; do not wait for new input."
  local at = tonumber((stamp:gsub("%s+$", "")))
  if at then
    text = text .. string.format(" The reload was stamped at unix time %d.",
      math.floor(at))
  end
  return text
end

-- One reload per process, for any session this process runs: /reload rebuilds
-- every tab, so a sentinel naming a session it does not own is left for the
-- process that does. {root}, {io}, {live}, {enqueue} and {reload} pin the state
-- tree and the host calls for the spec; the defaults are maki's own.
function M.tick(opts)
  opts = opts or {}
  local root = opts.root or M.root()
  local io = opts.io or M.io()
  local live = opts.live or function() return maki.session.live() end
  local dispatch = opts.reload or function() return maki.api.run_command("/reload") end

  local rows, lerr = live()
  if not rows then return nil, lerr end

  -- The ack is the only on-disk evidence that a reload cancelled a turn in
  -- flight, so settle it before looking at new requests. inbox.watch runs its
  -- drain before these ticks, so the nudge is delivered on the following 2 s
  -- tick, which also makes the session busy rather than idle. Removing the ack
  -- is the once-only rule; a Ctrl-R reload writes no sentinel and so leaves no
  -- ack to nudge from.
  local push = opts.enqueue or enqueue
  for _, row in ipairs(rows) do
    local ack = root .. "/" .. row.id .. ".taken"
    local stamp = io.read(ack)
    if stamp ~= nil then
      local ok, err = push({
        id = row.id,
        text = nudge_text(stamp),
        from = "reload",
      })
      if not ok then
        warn("reload: nudge " .. tostring(row.id) .. ": " .. tostring(err))
      else
        local removed, rerr = io.rm(ack)
        if not removed then
          warn("reload: ack " .. tostring(row.id) .. ": " .. tostring(rerr))
        end
      end
    end
  end

  local requests = {}
  for _, row in ipairs(rows) do
    local path = root .. "/" .. row.id
    if io.read(path) ~= nil then requests[#requests + 1] = path end
  end
  if #requests == 0 then return nil end
  if not M.all_idle(rows) then return nil end

  local taken = {}
  for _, path in ipairs(requests) do
    local ok, err = io.rename(path, path .. ".taken")
    if not ok then
      for _, done in ipairs(taken) do io.rename(done .. ".taken", done) end
      return nil, err
    end
    taken[#taken + 1] = path
  end

  local ok, err = dispatch()
  if not ok then
    for _, path in ipairs(taken) do io.rename(path .. ".taken", path) end
    return nil, err
  end
  return true
end

return M
