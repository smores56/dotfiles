-- Turning a dispatched worker's status change into the orchestrator's next
-- turn. The orchestrator used to run a bash loop in a tool call: it could only
-- report at the call boundary, and the model had to keep it open. This runs in
-- the orchestrator's own process instead, so maki.session.notify reaches the
-- session it belongs to.
--
-- Zellij has no attention event, so the loop reads list-panes every second and
-- joins the panes against the presence records under <state>/agents/sessions,
-- limited to the sessions whose <state>/agents/workers records say the
-- orchestrator dispatched them.
-- A last-status map on disk makes one transition notify once, including across
-- a /reload, which recreates the async task.

local M = {}

local sessions = require("sessions")

local INTERVAL_MS = 1000
local JOB_TIMEOUT_MS = 5000

-- The statuses worth waking the orchestrator for. Done is quiet because the
-- worker already reports completion with send_message; Working, Idle, Quiet,
-- and NewOutput are noise until Failed or NeedsYou wins.
M.WATCH = { Failed = true, NeedsYou = true }

function M.root(state)
  return state .. "/agents"
end

function M.state_path(root, session)
  return root .. "/watch/" .. session .. ".json"
end

-- list-panes spells a pane `80` but a presence record stores `terminal_80`.
function M.normalize(pane)
  return (tostring(pane):gsub("^terminal_", ""))
end

-- {records} are decoded presence documents. The panes a worker can own are the
-- ones a live session recorded, and only ids in {opts.dispatched} are workers
-- the orchestrator started; the orchestrator's own record is skipped so a
-- status change there never notifies itself. A pane claimed twice keeps the
-- newest record.
function M.workers(records, opts)
  local skip_pane = opts and opts.pane and M.normalize(opts.pane)
  local skip_id = opts and opts.session
  local dispatched = opts and opts.dispatched
  local out = {}
  for _, record in ipairs(records or {}) do
    if type(record) == "table" and record.pane and record.id then
      local pane = M.normalize(record.pane)
      local skip = (skip_pane and pane == skip_pane) or (skip_id and record.id == skip_id)
        or (dispatched and not dispatched[record.id])
      if not skip and pane ~= "" then
        local before = out[pane]
        if not before or (tonumber(record.updated_at) or 0) >= (tonumber(before.updated_at) or 0) then
          out[pane] = {
            id = record.id,
            name = (type(record.title) == "string" and record.title ~= "")
              and record.title or record.id,
            updated_at = record.updated_at,
          }
        end
      end
    end
  end
  return out
end

-- The status of every watched pane right now: {session id = {status, text,
-- pane, worker}}. The session id, not the pane, is the dedupe key: a zellij
-- restart reuses pane numbers, but a session id is never handed out twice.
function M.current(panes, workers)
  local out = {}
  for _, pane in ipairs(panes or {}) do
    if not pane.is_plugin then
      local key = M.normalize(pane.id)
      local worker = workers[key]
      local attention = pane.attention or {}
      if worker and attention.status then
        out[worker.id] = {
          status = attention.status,
          text = attention.text,
          pane = key,
          worker = worker,
        }
      end
    end
  end
  return out
end

-- The notifications a tick owes, in a stable order, plus the state the next
-- tick (or a reload) compares against. A worker seen for the first time seeds
-- without notifying; only a change into a watched status speaks.
function M.diff(prev, current)
  local notes, next_prev = {}, {}
  for id, row in pairs(current) do
    next_prev[id] = row.status
    if prev[id] ~= nil and prev[id] ~= row.status and M.WATCH[row.status] then
      notes[#notes + 1] = {
        id = id,
        pane = row.pane,
        status = row.status,
        text = row.text,
        worker = row.worker,
      }
    end
  end
  table.sort(notes, function(a, b) return a.pane < b.pane end)
  return notes, next_prev
end

-- A failed delivery leaves the old status in place, so the next tick retries
-- the same transition instead of losing it.
function M.tick(opts)
  local prev = opts.prev or {}
  local notes, next_prev = M.diff(prev, M.current(opts.panes, opts.workers))
  local sent = 0
  for _, note in ipairs(notes) do
    local ok = opts.notify(note)
    if ok then
      sent = sent + 1
    else
      next_prev[note.id] = prev[note.id]
    end
  end
  return sent, next_prev
end

local function squeeze(text)
  return (tostring(text or ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function clip(text, max)
  if #text <= max then return text end
  return text:sub(1, max)
end

-- One line for the session, one for the transcript. The model reads the text;
-- the display note is what the human sees when the report lands.
function M.notice(note)
  local name = note.worker and (note.worker.name or note.worker.id) or nil
  name = clip(squeeze(name or ("pane " .. tostring(note.pane))), 120)
  local text = "[worker-watch] " .. name .. " (" .. note.pane .. ") " .. note.status
  local detail = squeeze(note.text)
  if detail ~= "" then text = text .. ": " .. clip(detail, 300) end
  return text
end

function M.display(note)
  local name = note.worker and (note.worker.name or note.worker.id) or ("pane " .. tostring(note.pane))
  return clip(squeeze(name), 120) .. ": " .. tostring(note.status)
end

function M.same(a, b)
  for key, value in pairs(a) do
    if b[key] ~= value then return false end
  end
  for key in pairs(b) do
    if a[key] == nil then return false end
  end
  return true
end

-- The last-status map. A corrupt or unreadable file seeds empty, which only
-- costs one notification after a manual edit.
function M.load(root, session)
  local raw = maki.fs.read(M.state_path(root, session))
  if not raw then return {} end
  local ok, decoded = pcall(maki.json.decode, raw)
  if not ok or type(decoded) ~= "table" then return {} end
  local out = {}
  for key, value in pairs(decoded) do
    if type(value) == "string" then out[tostring(key)] = value end
  end
  return out
end

function M.save(root, session, prev)
  local path = M.state_path(root, session)
  local mok, merr = maki.fs.mkdir(maki.fs.dirname(path), { parents = true })
  if not mok then
    maki.log.warn("worker_watch: state dir: " .. tostring(merr))
    return
  end
  local body = maki.json.encode(prev)
  if type(body) ~= "string" then
    maki.log.warn("worker_watch: state: could not encode")
    return
  end
  local ok, err = maki.fs.atomic_write(path, body)
  if not ok then maki.log.warn("worker_watch: state: " .. tostring(err)) end
end

local function list_panes(host)
  local id, err = maki.fn.jobstart(
    { "zellij", "--session", host, "action", "list-panes", "-j" },
    { scope = "plugin" }
  )
  if not id then return nil, err end
  local result, werr = maki.fn.jobwait(id, JOB_TIMEOUT_MS)
  if not result then return nil, werr end
  if result.exit_code ~= 0 then
    return nil, "list-panes exited " .. tostring(result.exit_code)
  end
  local raw = result.stdout
  if type(raw) == "table" then raw = table.concat(raw, "\n") end
  if type(raw) ~= "string" or raw == "" then return nil, "no pane output" end
  local ok, panes = pcall(maki.json.decode, raw)
  if not ok or type(panes) ~= "table" then return nil, "bad pane JSON" end
  return panes
end

local function read_records(dir)
  local entries = maki.fs.dir(dir)
  local out = {}
  for _, entry in ipairs(entries or {}) do
    local name, kind = entry[1], entry[2]
    if kind == "file" and name:match("%.json$") then
      local raw = maki.fs.read(dir .. "/" .. name)
      if raw then
        local ok, record = pcall(maki.json.decode, raw)
        if ok and type(record) == "table" then out[#out + 1] = record end
      end
    end
  end
  return out
end

-- The human's own maki sessions share the presence tree, so only the ids the
-- dispatcher recorded under <state>/agents/workers are watched.
local function dispatched_ids(root)
  local ids = {}
  for _, entry in ipairs(sessions.list({ root = root })) do
    if entry.dispatched then ids[entry.id] = true end
  end
  return ids
end

local function deliver(note, session)
  local ok, err = maki.session.notify(M.notice(note), {
    session = session,
    wake = true,
    display = M.display(note),
  })
  if not ok then
    maki.log.warn("worker_watch: notify: " .. tostring(err))
    return false
  end
  return true
end

-- {session} is the orchestrator id; {state} pins the state tree for the spec.
-- Called only from init.lua's identity-gated block, so a worker never starts
-- this loop.
function M.setup(opts)
  opts = opts or {}
  local session = assert(opts.session, "worker_watch.setup needs the orchestrator session id")
  local host = maki.uv.os_getenv("ZELLIJ_SESSION_NAME")
  local pane = maki.uv.os_getenv("ZELLIJ_PANE_ID")
  if not host or not pane then return nil, "not in a zellij pane" end

  local state = opts.state or maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  local root = M.root(state)
  local interval = opts.interval_ms or INTERVAL_MS
  local prev = M.load(root, session)
  local last_error

  local function tick()
    local panes, perr = list_panes(host)
    if not panes then
      -- A missing zellij or a dead server would otherwise log every second.
      if perr ~= last_error then
        last_error = perr
        maki.log.warn("worker_watch: " .. tostring(perr))
      end
      return
    end
    last_error = nil
    local workers = M.workers(read_records(root .. "/sessions"), {
      pane = pane,
      session = session,
      dispatched = dispatched_ids(root),
    })
    local _, next_prev = M.tick({
      prev = prev,
      workers = workers,
      panes = panes,
      notify = function(note) return deliver(note, session) end,
    })
    if not M.same(next_prev, prev) then M.save(root, session, next_prev) end
    prev = next_prev
  end

  maki.async.spawn(function()
    -- Let the TUI register the session before the first delivery, and keep one
    -- bad tick from ending the watch.
    maki.async.sleep(interval)
    while true do
      local ok, err = pcall(tick)
      if not ok then maki.log.warn("worker_watch: tick: " .. tostring(err)) end
      maki.async.sleep(interval)
    end
  end)
  return true
end

return M
