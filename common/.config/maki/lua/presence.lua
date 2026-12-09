-- What this maki process is running, written where another process can read
-- it. maki has no cross-process control: prompt, focus and live() all
-- round-trip to the event loop that owns a session, so a record on disk plus
-- the per-session queue in inbox.lua is the only way one maki reaches another.
--
-- One file per live session at <state>/agents/sessions/<id>.json, written on
-- every host event that changes what the record says and on a 30s heartbeat.
-- A session that leaves its pane (load, replaced), finishes, or is deleted or
-- reset loses its file. A reload or shutdown keeps the last write, so a crashed
-- process still shows up until the reader's staleness rule drops it.

local M = {}

local HEARTBEAT_MS = 30000
-- How long a record whose pane is gone still counts, so one heartbeat gap is
-- not read as a death.
local STALE_AFTER = 90

-- cwd is the one field live() does not answer, so it is remembered from the
-- SessionCwdChanged event; the process cwd is the seed for a new session.
local cwd = {}

local ESCAPES = {
  ['"'] = '\\"',
  ["\\"] = "\\\\",
  ["\b"] = "\\b",
  ["\f"] = "\\f",
  ["\n"] = "\\n",
  ["\r"] = "\\r",
  ["\t"] = "\\t",
}

-- Every C0 control needs an escape, or the file is not valid JSON.
function M.escape(text)
  return (text:gsub('[%z\1-\31\\"]', function(char)
    return ESCAPES[char] or string.format("\\u%04x", char:byte())
  end))
end

function M.root()
  local state = maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  return state .. "/agents"
end

function M.path(root, id)
  return root .. "/sessions/" .. id .. ".json"
end

-- The session a record describes must be one this process runs, and its pane
-- is what the panel joins on. Without both variables nothing is advertised.
function M.enabled(env)
  local session = env and env.zellij_session
  local pane = env and env.pane
  return type(session) == "string" and session ~= ""
    and type(pane) == "string" and pane ~= ""
end

-- The record names a session in a pane, not a transcript. `load` swapped
-- another session into the tab and `replaced` is an ACP claim, so the pane no
-- longer runs this id; `completed` means the turn loop is gone. A reload or a
-- shutdown keeps the session in the process, so the record stays until the
-- next heartbeat.
function M.removes(reason)
  return reason == "delete" or reason == "reset" or reason == "load"
    or reason == "replaced" or reason == "completed"
end

-- {id, row} = one entry of maki.session.live(), {cwd, zellij_session, pane,
-- now} = this process. Pure, so the mapping is testable without a host.
function M.entry(opts)
  local row = opts.row or {}
  return {
    id = opts.id,
    title = row.title,
    cwd = opts.cwd,
    status = row.status,
    attention = row.attention,
    focused = row.focused == true,
    resumable = row.resumable == true,
    zellij_session = opts.zellij_session,
    pane = opts.pane,
    updated_at = opts.now,
  }
end

local function json(key, value)
  if value == nil then return '"' .. key .. '":null' end
  if type(value) == "boolean" then return '"' .. key .. '":' .. tostring(value) end
  if type(value) == "number" then
    return '"' .. key .. '":' .. string.format("%d", math.floor(value))
  end
  return '"' .. key .. '":"' .. M.escape(tostring(value)) .. '"'
end

-- The record document. A fixed key order keeps a diff of two writes readable.
function M.encode(entry)
  local parts = {
    json("id", entry.id),
    json("title", entry.title),
    json("cwd", entry.cwd),
    json("status", entry.status),
    json("attention", entry.attention),
    json("focused", entry.focused),
    json("resumable", entry.resumable),
    json("zellij_session", entry.zellij_session),
    json("pane", entry.pane),
    json("updated_at", entry.updated_at),
  }
  return "{" .. table.concat(parts, ",") .. "}"
end

-- list-panes answers `terminal_3` or `3` depending on the call, so compare
-- the bare id rather than the spelling. Accepts a set or an array of names.
local function pane_missing(pane, panes)
  local wanted = tostring(pane):gsub("^terminal_", "")
  for key, value in pairs(panes or {}) do
    local names = { key, value }
    for _, name in ipairs(names) do
      if type(name) == "string" or type(name) == "number" then
        if tostring(name):gsub("^terminal_", "") == wanted then return false end
      end
    end
  end
  return true
end

-- Drop a record whose pane is gone and whose write is old: the process died
-- between two heartbeats, or its pane was closed while it was idle.
function M.stale(entry, panes, now)
  if not entry or not entry.pane then return false end
  if not pane_missing(entry.pane, panes) then return false end
  local updated = tonumber(entry.updated_at) or 0
  return (tonumber(now) or 0) - updated > STALE_AFTER
end

local function write_all(only)
  local rows = maki.session.live()
  -- No event loop answers yet (config load, a headless run): nothing to say.
  if not rows then return end
  local host = maki.uv.os_getenv("ZELLIJ_SESSION_NAME")
  local pane = maki.uv.os_getenv("ZELLIJ_PANE_ID")
  local root = M.root()
  local now = maki.uv.gettimeofday()
  maki.fs.mkdir(root .. "/sessions", { parents = true })
  for _, row in ipairs(rows) do
    if only == nil or only == row.id then
      local entry = M.entry({
        id = row.id,
        row = row,
        cwd = cwd[row.id] or maki.uv.cwd(),
        zellij_session = host,
        pane = pane,
        now = now,
      })
      local ok, err = maki.fs.atomic_write(M.path(root, row.id), M.encode(entry))
      if not ok then maki.log.warn("presence: write: " .. tostring(err)) end
    end
  end
end

-- opts.session names one session; without it every session this process runs
-- is advertised, which is what the shared init.lua wants.
function M.setup(opts)
  opts = opts or {}
  local host = maki.uv.os_getenv("ZELLIJ_SESSION_NAME")
  local pane = maki.uv.os_getenv("ZELLIJ_PANE_ID")
  if not M.enabled({ zellij_session = host, pane = pane }) then
    return nil, "not in a zellij pane"
  end

  local function refresh()
    local ok, err = pcall(write_all, opts.session)
    if not ok then maki.log.warn("presence: " .. tostring(err)) end
  end

  maki.api.create_autocmd(
    { "SessionStatusChanged", "SessionTitleChanged", "SessionFocusChanged", "SessionCwdChanged" },
    {
      callback = function(ev)
        local data = ev.data or {}
        if ev.event == "SessionCwdChanged" and data.session_id and data.cwd then
          cwd[data.session_id] = data.cwd
        end
        refresh()
      end,
    }
  )
  maki.api.create_autocmd("SessionEnd", {
    callback = function(ev)
      local data = ev.data or {}
      if not data.session_id or not M.removes(data.reason) then return end
      cwd[data.session_id] = nil
      maki.fs.rm(M.path(M.root(), data.session_id), { force = true })
    end,
  })

  -- live() is a UI round-trip, so the first read waits for the TUI to start:
  -- reading it from a deferred 0 froze the whole launch. After that the
  -- heartbeat keeps the record fresh.
  maki.async.spawn(function()
    maki.async.sleep(1000)
    while true do
      refresh()
      maki.async.sleep(HEARTBEAT_MS)
    end
  end)
  return true
end

return M
