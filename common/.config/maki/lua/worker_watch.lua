-- Turning a dispatched worker's status change into the orchestrator's next
-- turn. The orchestrator used to run a bash loop in a tool call: it could only
-- report at the call boundary, and the model had to keep it open. This runs in
-- the orchestrator's own process instead, so maki.session.notify reaches the
-- session it belongs to.
--
-- Zellij has no attention event, so the loop reads list-panes every second and
-- joins the panes against the presence records under <state>/agents/sessions,
-- limited to panes in the orchestrator's tab and to the sessions whose
-- <state>/agents/workers records say the orchestrator dispatched them.
-- A last-status map on disk makes one transition notify once, including across
-- a /reload, which recreates the async task. Lanes are one-shot: an unreported
-- lane that stays resting past GRACE_TICKS is finished, so the watch closes it
-- and tells the orchestrator how to resume it. The grace exists because a lane
-- can go idle between turns and be messaged again; five ticks is the compromise.
-- A lane that has reported is left open: the report is written by another
-- process and may land after the watch first sees the lane rest.

local M = {}

local factory = require("factory")
local sessions = require("sessions")

local INTERVAL_MS = 1000
local JOB_TIMEOUT_MS = 5000
local close_seq = 0
-- A note that keeps failing is dropped after this many delivery attempts. The
-- count rides the state row so a reload cannot reset the retry budget.
local MAX_ATTEMPTS = 3
-- Consecutive resting ticks before a lane is finished. The lane may be idle
-- between turns and about to be messaged, so a short grace comes first.
local GRACE_TICKS = 5

-- The statuses worth waking the orchestrator for. Done is quiet because the
-- worker already reports completion with send_message; Working, Idle, Quiet,
-- and NewOutput are noise until Failed or NeedsYou wins. A finish is handled
-- separately: idle and done are quiet only when a report arrived this turn.
M.WATCH = { Failed = true, NeedsYou = true }

local REST = { idle = true, done = true }

function M.rest(status)
  return REST[tostring(status or ""):lower()] == true
end

-- The worker flag is what makes this process care about its own pane. It is
-- deliberately separate from MAKI_ORCHESTRATOR_SESSION, which a worker also
-- carries: an orchestrator process never sets it, so every existing path stays
-- the orchestrator's. A blank flag means no worker, not a worker named "".
function M.worker_env()
  local slug = maki.uv.os_getenv("MAKI_WORKER")
  if type(slug) ~= "string" then return nil end
  slug = slug:gsub("%s+$", "")
  if slug == "" then return nil end
  return slug
end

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
        local slug = type(dispatched) == "table" and dispatched[record.id] or nil
        if type(slug) ~= "string" or slug == "" then slug = nil end
        if not before or (tonumber(record.updated_at) or 0) >= (tonumber(before.updated_at) or 0) then
          out[pane] = {
            id = record.id,
            name = (type(record.title) == "string" and record.title ~= "")
              and record.title or record.id,
            slug = slug,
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
          tab = pane.tab_id,
          worker = worker,
        }
      end
    end
  end
  return out
end

-- The saved state predates the turn clock, so a bare status is still valid.
-- Pane ids can be stored prefixed or bare depending on the writer's age, so
-- normalize on read; the watch compares them against list-panes' bare ids.
local function entry(value)
  if type(value) == "table" then
    return {
      status = value.status,
      active_at = tonumber(value.active_at) or 0,
      slug = type(value.slug) == "string" and value.slug or nil,
      pane = value.pane ~= nil and M.normalize(value.pane) or nil,
      attempts = tonumber(value.attempts) or 0,
      idle_ticks = tonumber(value.idle_ticks) or 0,
      settled = value.settled == true,
    }
  end
  if type(value) == "string" then
    return { status = value, active_at = 0, attempts = 0, idle_ticks = 0, settled = false }
  end
  return nil
end

local function report_at(source, id)
  if type(source) == "function" then return tonumber(source(id)) end
  if type(source) == "table" then return tonumber(source[id]) end
  return nil
end

-- The orchestrator's own pane comes from the presence record it wrote while it
-- was still in its pane. ZELLIJ_PANE_ID is a plugin-host variable and need not
-- survive a /reload, but the record does; the environment is only the fallback
-- for a record that has not been written. {env} and {opts} pin the host for the
-- spec. A nil host or pane means the caller must wait, not guess.
function M.locate(root, session, env, opts)
  opts = opts or {}
  env = env or {}
  local read = opts.read or maki.fs.read
  local decode = opts.decode or maki.json.decode
  local host, pane
  local raw = read(root .. "/sessions/" .. session .. ".json")
  if type(raw) == "string" then
    local ok, record = pcall(decode, raw)
    if ok and type(record) == "table" then
      host, pane = record.zellij_session, record.pane
    end
  end
  if type(host) ~= "string" or host == "" then host = env.host end
  if type(pane) ~= "string" or pane == "" then pane = env.pane end
  if type(host) ~= "string" or host == "" then host = nil end
  if pane == nil then return host, nil end
  pane = M.normalize(pane)
  if pane == "" then return host, nil end
  return host, pane
end

-- The orchestrator's own live row is its presence in the pane listing: the
-- session record carries a pane but no tab, so the listing is the only source
-- for the tab. No row means no tab, and the tick must not guess one.
function M.orchestrator_tab(panes, pane)
  local wanted = pane and M.normalize(pane)
  if not wanted then return nil end
  for _, row in ipairs(panes or {}) do
    if not row.is_plugin and M.normalize(row.id) == wanted then return row.tab_id end
  end
  return nil
end

-- The listing split by the orchestrator's tab. `inside` is the only set this
-- watch may adopt, notify on, or close; `outside` is every other live pane, the
-- human's mail, editor, or scratch tab. A pane in `outside` is not a lane even
-- when a stale record still names its id, so it is never reported or closed.
function M.split(panes, tab)
  local inside, outside = {}, {}
  for _, row in ipairs(panes or {}) do
    if type(row) == "table" and not row.is_plugin then
      if row.tab_id == tab then
        inside[#inside + 1] = row
      else
        outside[#outside + 1] = row
      end
    end
  end
  return inside, outside
end

-- The close marker is consumed when the vanished pane is accounted for, so a
-- resurrected id is watched again; a plain table lets the spec stay pure.
local function closed_at(source, id)
  if type(source) == "function" then return source(id) == true end
  if type(source) == "table" then return source[id] == true end
  return false
end

-- The idle check must not consume a close marker: the lane's pane is still
-- live, so only the vanished path may take it.
local function marked_at(source, id)
  if type(source) == "function" then return source(id) == true end
  if type(source) == "table" then return source[id] == true end
  return false
end

-- The notifications a tick owes, in a stable order, plus the state the next
-- tick (or a reload) compares against. A worker seen for the first time seeds
-- without notifying. A change into a watched status speaks; a change into idle
-- or done also speaks when no report arrived after the worker last woke. The
-- report is timestamped at delivery, which can lag the status change, so the
-- turn start is the reference, not the idle transition itself.
function M.diff(prev, current, opts)
  opts = opts or {}
  local now = tonumber(opts.now) or os.time()
  local notes, next_prev = {}, {}

  for id, row in pairs(current) do
    local before = entry(prev[id])
    local active_at, idle_ticks, settled
    if M.rest(row.status) then
      if before and M.rest(before.status) then
        active_at = before.active_at
        idle_ticks = before.idle_ticks + 1
        settled = before.settled
      else
        active_at = now
        idle_ticks = 1
        settled = false
      end
    else
      active_at = before and before.active_at or 0
      idle_ticks = 0
      settled = false
    end
    next_prev[id] = {
      status = row.status,
      active_at = active_at,
      slug = (row.worker and row.worker.slug) or (before and before.slug) or nil,
      pane = row.pane,
      attempts = (before and before.attempts) or 0,
      idle_ticks = idle_ticks,
      settled = settled,
    }
    if before and before.status ~= row.status then
      if M.WATCH[row.status] then
        notes[#notes + 1] = {
          kind = "attention",
          id = id,
          pane = row.pane,
          status = row.status,
          text = row.text,
          worker = row.worker,
        }
      elseif M.rest(row.status) and not M.rest(before.status) and opts.reported ~= nil then
        local reported = report_at(opts.reported, id)
        if reported == nil or reported < before.active_at then
          notes[#notes + 1] = {
            kind = "silent",
            id = id,
            pane = row.pane,
            status = row.status,
            worker = row.worker,
            slug = row.worker and row.worker.slug or before.slug,
          }
        end
      end
    end
  end

  -- Every id the watch carried last tick must still have a pane. An id the
  -- dispatcher never recorded is not ours to report, and a missing presence
  -- record with the pane still open is a bad tick, not a vanished pane. A pane
  -- the orchestrator closed on purpose has a marker and is silent.
  local present = {}
  for _, pane in ipairs(opts.panes or {}) do present[M.normalize(pane.id)] = true end
  local elsewhere = {}
  for _, pane in ipairs(opts.outside or {}) do elsewhere[M.normalize(pane.id)] = true end
  for id, value in pairs(prev or {}) do
    local before = entry(value)
    local pane = before and before.pane
    if before and pane and elsewhere[pane] then
      -- The pane is live in another tab: the human's, not a lane. Forget the
      -- state without a vanished notice; it is never closed.
      next_prev[id] = nil
    else
      -- A pane still in the listing is never gone, whatever shape its id was
      -- stored under. The close marker is only consumed for a pane that really
      -- left, so an open pane cannot lose the marker a later tick needs.
      local gone = opts.panes == nil or pane == nil or not present[pane]
      if before and gone and id ~= opts.session and current[id] == nil
        and (opts.dispatched == nil or opts.dispatched[id]) then
        if closed_at(opts.closed, id) then
          -- The marker is consumed, so the close is settled for good: the id
          -- must not survive into the next tick or it would notify again.
          next_prev[id] = nil
        else
          notes[#notes + 1] = {
            kind = "vanished",
            id = id,
            status = before.status,
            slug = before.slug,
            pane = before.pane,
          }
        end
      elseif before and not gone and current[id] == nil then
        -- Keep the id for the next tick; the pane is still there.
        next_prev[id] = before
      end
    end
  end

  table.sort(notes, function(a, b)
    local left, right = a.pane or "", b.pane or ""
    if left ~= right then return left < right end
    return a.id < b.id
  end)
  return notes, next_prev
end

-- A close or message failure is a warning, never a retry loop: the lane is one
-- shot, and a repeated close on every tick would be worse than one miss.
local function warn(line)
  if maki and maki.log and maki.log.warn then maki.log.warn(line) end
end

-- The finished lane's one message: it says the lane is done, whether it
-- reported this episode, and the command that brings it back.
local function finish_text(row, id, reported)
  local name = (row.worker and row.worker.slug) or row.slug or id
  return "(" .. name .. ") finished "
    .. (reported and "and reported" or "without a report")
    .. " - pane closed; resume with agents-session " .. tostring(id)
end

-- The lanes this tick finishes, plus the notice for a resting lane it may not
-- close. A resting lane past the grace is finished only when its pane sits in
-- the orchestrator's tab; another tab, a parked brief, a paused factory, or an
-- unknown orchestrator pane leaves it open. A lane with a report marker is
-- left open too, because the report may land after this tick first looked and
-- its presence, not an earlier absence, is what proves the lane finished. The
-- marker check never consumes a marker, and a lane that already has one is
-- settled without a second close. {opts.log} is called when the orchestrator's
-- own pane is missing, and the caller dedupes that line; this function never
-- guesses a tab.
function M.finishes(current, next_prev, opts)
  local out, notices = {}, {}
  if opts.paused then return out, notices end
  local tab = M.orchestrator_tab(opts.panes, opts.pane)
  if tab == nil then
    if opts.log then
      opts.log("worker_watch: no orchestrator pane " .. tostring(opts.pane)
        .. " in list-panes; not closing lanes")
    end
    return out, notices
  end
  local now = tonumber(opts.now) or os.time()
  for id, row in pairs(current) do
    local state = next_prev[id]
    if state and M.rest(row.status) and state.idle_ticks >= GRACE_TICKS
      and not state.settled then
      -- Read the report at the decision, not only at the first look: the lane
      -- writes its report from another process, so a marker that appeared
      -- during the grace must veto the close here.
      local reported = opts.reported ~= nil and report_at(opts.reported, id) or nil
      if reported == nil then
        state.settled = true
        if marked_at(opts.marked, id) then
          -- Already closed on purpose; nothing to say and nothing to do.
        elseif (opts.parked and opts.parked(id)) or row.tab == nil or row.tab ~= tab then
          notices[#notices + 1] = {
            kind = "idle",
            id = id,
            pane = row.pane,
            status = row.status,
            worker = row.worker,
            slug = (row.worker and row.worker.slug) or state.slug,
            idle_seconds = math.max(0, now - state.active_at),
          }
        else
          out[#out + 1] = { id = id, row = row, state = state }
        end
      end
    end
  end
  table.sort(out, function(a, b)
    local left, right = a.row.pane or "", b.row.pane or ""
    if left ~= right then return left < right end
    return a.id < b.id
  end)
  return out, notices
end

-- A failed delivery of a vanished note keeps the old state so the next tick
-- retries, bounded by MAX_ATTEMPTS. A note whose pane is still listed is never
-- retried: the lane is alive, so the transition stands and the next tick starts
-- from the new status. A drained lane's brief means its pane was closed on
-- purpose, so its vanished/silent note is consumed instead of spoken.
-- {opts.paused} turns every other note into a silent observation.
function M.tick(opts)
  local prev = opts.prev or {}
  local tab = opts.pane ~= nil and M.orchestrator_tab(opts.panes, opts.pane) or nil
  if opts.pane ~= nil and tab == nil then
    -- The pane is known but the listing does not place it in a tab, so there is
    -- no honest scope to watch. Guessing would report the human's panes, so a
    -- tick in this state adopts, notifies, and closes nothing.
    if opts.log then
      opts.log("worker_watch: no orchestrator tab for pane " .. tostring(opts.pane)
        .. " in list-panes; not watching or closing lanes")
    end
    return 0, prev
  end
  local scoped, outside = opts.panes, nil
  if tab ~= nil then scoped, outside = M.split(opts.panes, tab) end
  local current = M.current(scoped, opts.workers)
  local notes, next_prev = M.diff(prev, current, {
    now = opts.now,
    reported = opts.reported,
    dispatched = opts.dispatched,
    session = opts.session,
    closed = opts.closed,
    panes = scoped,
    outside = outside,
  })
  local finishes, notices = M.finishes(current, next_prev, {
    paused = opts.paused,
    panes = scoped,
    pane = opts.pane,
    now = opts.now,
    reported = opts.reported,
    marked = opts.marked,
    parked = opts.parked,
    log = opts.log,
  })
  for _, note in ipairs(notices) do notes[#notes + 1] = note end
  if #notices > 0 then
    table.sort(notes, function(a, b)
      local left, right = a.pane or "", b.pane or ""
      if left ~= right then return left < right end
      return a.id < b.id
    end)
  end

  local sent = 0
  local wake = not opts.paused
  local present = {}
  for _, pane in ipairs(scoped or {}) do present[M.normalize(pane.id)] = true end
  for _, note in ipairs(notes) do
    local parked = (note.kind == "silent" or note.kind == "vanished")
      and opts.briefed ~= nil and opts.briefed(note.id)
    local pane = note.pane ~= nil and M.normalize(note.pane) or nil
    if parked then
      if next_prev[note.id] then next_prev[note.id].attempts = 0 end
    elseif opts.notify(note, wake) then
      sent = sent + 1
      if next_prev[note.id] then next_prev[note.id].attempts = 0 end
    elseif pane ~= nil and present[pane] then
      -- The pane is still on screen, so this is not a vanished retry.
      if next_prev[note.id] then next_prev[note.id].attempts = 0 end
    else
      local before = entry(prev[note.id])
      local attempts = (before and before.attempts or 0) + 1
      if attempts >= MAX_ATTEMPTS then
        next_prev[note.id] = nil
        local name = (note.worker and note.worker.slug) or note.slug or note.id
        if maki and maki.log and maki.log.warn then
          maki.log.warn("worker_watch: delivery abandoned for " .. tostring(name)
            .. " (" .. tostring(note.id) .. ") after " .. MAX_ATTEMPTS .. " attempts")
        end
      elseif before then
        next_prev[note.id] = {
          status = before.status,
          active_at = before.active_at,
          slug = before.slug,
          pane = before.pane,
          attempts = attempts,
          idle_ticks = before.idle_ticks,
          settled = before.settled,
        }
      end
    end
  end

  -- The close happens after the notes above so the vanished accounting still
  -- sees the pane. The marker is written before the RPC (the helper repeats it
  -- immediately before its own call), so a tick in the window sees a settled
  -- lane and the vanished notice never fires.
  for _, finish in ipairs(finishes) do
    local reported = report_at(opts.reported, finish.id)
    if opts.mark then
      local marked, merr = opts.mark(finish.id)
      if not marked then
        warn("worker_watch: close marker for " .. tostring(finish.id) .. ": " .. tostring(merr))
      end
    end
    if opts.enqueue then
      local ok, err = opts.enqueue({
        id = opts.session,
        from = "worker-watch",
        text = finish_text(finish.row, finish.id, reported ~= nil and reported >= finish.state.active_at),
      })
      if not ok then
        warn("worker_watch: finish message for " .. tostring(finish.id) .. ": " .. tostring(err))
      end
    end
    if opts.close then
      opts.close({
        id = finish.id,
        slug = finish.row.worker and finish.row.worker.slug or finish.state.slug,
        status = finish.row.status,
        active_at = finish.state.active_at,
        pane = finish.row.pane,
      })
    end
  end
  return sent, next_prev
end

-- The worker's own tick: it watches only the pane this process owns, so there
-- is no dispatch record, no tab scope, and no grace. A lane runs one long turn,
-- so Idle is the end of the work; closing the pane is what lets agents-collect
-- read the exit. NeedsYou is a question, so the pane stays open and the
-- orchestrator gets the bell once per episode. The state map is the guard
-- against a repeated close or a repeated message on the next tick.
function M.worker_tick(opts)
  opts = opts or {}
  local slug = opts.worker
  local pane = opts.pane ~= nil and M.normalize(opts.pane) or nil
  local status = opts.status
  local before = opts.prev or {}
  local next_prev = {
    status = status,
    closed = before.closed == true,
    messaged = before.messaged == true,
  }
  local actions = 0
  if status == "Idle" then
    if not next_prev.closed then
      next_prev.closed = true
      actions = actions + 1
      -- A failed close is retried on the next tick, so the lane still exits
      -- rather than waiting forever on one bad RPC.
      if opts.close and pane and not opts.close({
        id = slug,
        slug = slug,
        status = status,
        pane = pane,
      }) then
        next_prev.closed = false
      end
    end
  elseif status == "NeedsYou" then
    if not next_prev.messaged then
      next_prev.messaged = true
      actions = actions + 1
      local note = {
        kind = "attention",
        id = slug,
        pane = pane,
        status = status,
        text = opts.text,
        worker = { id = slug, name = slug, slug = slug },
      }
      if opts.enqueue and not opts.enqueue({
        id = opts.orchestrator,
        from = "worker-watch",
        text = M.notice(note),
      }) then
        next_prev.messaged = false
      end
    end
  else
    -- A later question is a new episode and gets its own message.
    next_prev.messaged = false
  end
  return actions, next_prev
end

-- The drain names a brief after the dispatch record's pane slug. Reading the
-- record here keeps the filter on the same name agents-collect checks.
function M.briefed(root, id, opts)
  opts = opts or {}
  local read = opts.read or maki.fs.read
  local decode = opts.decode or maki.json.decode
  local raw = read(root .. "/workers/" .. id .. ".json")
  if type(raw) ~= "string" then return false end
  local ok, record = pcall(decode, raw)
  if not ok or type(record) ~= "table" then return false end
  local name = record.name
  if type(name) ~= "string" or not name:match("^[A-Za-z0-9][A-Za-z0-9._-]*$") then
    return false
  end
  return read(root .. "/parked/" .. name .. ".json") ~= nil
end

local function squeeze(text)
  return (tostring(text or ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function clip(text, max)
  if #text <= max then return text end
  return text:sub(1, max)
end

-- The idle notice names how long the lane has sat unreported; a whole-minute
-- idle is the case the human sees, so minutes and hours stay short.
local function age_text(seconds)
  seconds = math.max(0, math.floor(tonumber(seconds) or 0))
  if seconds < 60 then return seconds .. "s" end
  if seconds < 3600 then return math.floor(seconds / 60) .. "m" end
  return math.floor(seconds / 3600) .. "h"
end

-- The slug names the worker in the idle/vanished notices; the attention
-- notice keeps the presence title the human already sees.
local function title(note)
  if note.kind == "silent" or note.kind == "vanished" or note.kind == "idle" then
    local slug = (note.worker and note.worker.slug) or note.slug
    if type(slug) == "string" and slug ~= "" then return slug end
  end
  return note.worker and (note.worker.name or note.worker.id) or note.id
end

-- One line for the session, one for the transcript. The model reads the text;
-- the display note is what the human sees when the report lands.
function M.notice(note)
  local name = clip(squeeze(title(note) or ("pane " .. tostring(note.pane))), 120)
  if note.kind == "silent" then
    return "(" .. name .. ") went idle without a report - open its pane"
  end
  if note.kind == "vanished" then
    return "(" .. name .. ") pane vanished - open its pane"
  end
  if note.kind == "idle" then
    return "(" .. name .. ") idle " .. age_text(note.idle_seconds)
      .. " with no report - close it or message it"
  end
  local text = "[worker-watch] " .. name .. " (" .. note.pane .. ") " .. note.status
  local detail = squeeze(note.text)
  if detail ~= "" then text = text .. ": " .. clip(detail, 300) end
  return text
end

function M.display(note)
  local name = clip(squeeze(title(note) or ("pane " .. tostring(note.pane))), 120)
  if note.kind == "silent" then return name .. ": went idle without a report" end
  if note.kind == "vanished" then return name .. ": pane vanished" end
  if note.kind == "idle" then
    return name .. ": idle " .. age_text(note.idle_seconds) .. " with no report"
  end
  return name .. ": " .. tostring(note.status)
end

local function fields(value)
  if type(value) == "table" then
    return value.status, tonumber(value.active_at) or 0, value.slug,
      value.pane ~= nil and M.normalize(value.pane) or nil,
      tonumber(value.attempts) or 0,
      tonumber(value.idle_ticks) or 0,
      value.settled == true
  end
  return value, 0, nil, nil, 0, 0, false
end

function M.same(a, b)
  for key, value in pairs(a) do
    if b[key] == nil then return false end
    local sa, aa, ga, pa, ta, ia, na = fields(value)
    local sb, ab, gb, pb, tb, ib, nb = fields(b[key])
    if sa ~= sb or aa ~= ab or ga ~= gb or pa ~= pb or ta ~= tb
      or ia ~= ib or na ~= nb then return false end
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
    local normalized = entry(value)
    if normalized then out[tostring(key)] = normalized end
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
    if entry.dispatched then ids[entry.id] = entry.slug or entry.id end
  end
  return ids
end

-- The report marker is one epoch second written by sessions.lua at delivery.
function M.reported(root, id)
  local text = maki.fs.read(root .. "/workers/" .. id .. "/reported")
  if type(text) ~= "string" then return nil end
  return tonumber(text)
end

-- A live lane's close marker is only a reason to stay quiet; the vanished path
-- owns consuming it, so this check never takes it.
function M.closed(root, id)
  return maki.fs.read(sessions.closed_path(root, id)) ~= nil
end

local function helper_bin()
  local value = maki.uv.os_getenv("AGENTS_ZELLIJ_RPC")
  if type(value) == "string" and value ~= "" then return value end
  return "agents-zellij-rpc"
end

local function request_path(root)
  close_seq = close_seq + 1
  local sec, usec = maki.uv.gettimeofday()
  return string.format(
    "%s/tool-state/tmp/close-%d-%06d-%d.json",
    root,
    sec,
    usec,
    close_seq
  )
end

-- One close through agents-zellij-rpc: the helper writes the worker's `closed`
-- marker before the close RPC, so the next tick consumes it instead of raising
-- a vanished notice. The request rides a file and an argv table, never a shell
-- string. A failure leaves the lane open for the next tick to retry.
local function close_pane(root, session, pane)
  local request = { op = "close_pane", pane = "terminal_" .. tostring(pane), session = session }
  local encoded, encode_err = maki.json.encode(request)
  if type(encoded) ~= "string" then
    return nil, "could not encode close request: " .. tostring(encode_err)
  end
  local dir = root .. "/tool-state/tmp"
  local made, mkdir_err = maki.fs.mkdir(dir, { parents = true })
  if not made then
    return nil, "could not prepare close dir: " .. tostring(mkdir_err)
  end
  local path = request_path(root)
  local wrote, write_err = maki.fs.atomic_write(path, encoded)
  if not wrote then
    return nil, "could not write close request: " .. tostring(write_err)
  end
  local id, start_err = maki.fn.jobstart(
    { helper_bin(), "--request", path },
    { scope = "plugin" }
  )
  if not id then
    maki.fs.rm(path, { force = true })
    return nil, "could not start agents-zellij-rpc: " .. tostring(start_err)
  end
  local result, wait_err = maki.fn.jobwait(id, JOB_TIMEOUT_MS)
  maki.fs.rm(path, { force = true })
  if not result then
    return nil, "agents-zellij-rpc did not finish: " .. tostring(wait_err)
  end
  local raw = result.stdout
  if type(raw) == "table" then raw = table.concat(raw, "\n") end
  if type(raw) ~= "string" then raw = "" end
  local ok, decoded = pcall(maki.json.decode, raw)
  if not ok or type(decoded) ~= "table" or decoded == maki.NIL then
    return nil, "agents-zellij-rpc returned invalid JSON"
  end
  if not decoded.ok then return nil, tostring(decoded.error) end
  return true
end

-- Without wake the note still lands at the session's next turn; it just does
-- not start one while the factory is paused.
function M.deliver(note, session, wake)
  local ok, err = maki.session.notify(M.notice(note), {
    session = session,
    wake = wake ~= false,
    display = M.display(note),
  })
  if not ok then
    maki.log.warn("worker_watch: notify: " .. tostring(err))
    return false
  end
  return true
end

-- init.lua loads inbox before the watch, but a failed load must not break the
-- tick: the close still happens and the missing message is a warning.
local function enqueue_inbox(message)
  local ok, inbox = pcall(require, "inbox")
  if not ok or type(inbox) ~= "table" or type(inbox.enqueue) ~= "function" then
    return nil, "inbox unavailable: " .. tostring(inbox)
  end
  return inbox.enqueue(message)
end

-- A worker's own loop: it polls the pane listing for its own pane because
-- Zellij has no attention event, exactly like the orchestrator loop. {state}
-- pins the state tree for the spec; the worker's identity comes from the
-- environment the dispatcher wrote, not from a session record.
function M.worker_setup(opts, worker)
  opts = opts or {}
  local state = opts.state or maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  local root = M.root(state)
  local interval = opts.interval_ms or INTERVAL_MS
  local prev = {}
  local last_error

  local function tick()
    local host = maki.uv.os_getenv("ZELLIJ_SESSION_NAME")
    local pane = maki.uv.os_getenv("ZELLIJ_PANE_ID")
    pane = pane and M.normalize(pane) or nil
    if type(host) ~= "string" or host == "" or not pane or pane == "" then return end
    local panes, perr = list_panes(host)
    if not panes then
      if perr ~= last_error then
        last_error = perr
        maki.log.warn("worker_watch: " .. tostring(perr))
      end
      return
    end
    last_error = nil
    local row
    for _, candidate in ipairs(panes) do
      if not candidate.is_plugin and M.normalize(candidate.id) == pane then row = candidate end
    end
    if not row then return end
    local attention = row.attention or {}
    if not attention.status then return end
    local orchestrator = maki.uv.os_getenv("MAKI_ORCHESTRATOR_SESSION")
    if type(orchestrator) == "string" then
      orchestrator = orchestrator:gsub("%s+$", "")
      if orchestrator == "" then orchestrator = nil end
    else
      orchestrator = nil
    end
    local _, next_prev = M.worker_tick({
      worker = worker,
      pane = pane,
      status = attention.status,
      text = attention.text,
      orchestrator = orchestrator,
      prev = prev,
      close = function(action)
        local ok, cerr = close_pane(root, host, action.pane)
        if not ok then
          maki.log.warn("worker_watch: close " .. tostring(worker) .. ": " .. tostring(cerr))
        end
        return ok
      end,
      enqueue = enqueue_inbox,
    })
    prev = next_prev
  end

  maki.async.spawn(function()
    -- Let the TUI register the pane before the first look, and keep one bad
    -- tick from ending the watch.
    maki.async.sleep(interval)
    while true do
      local ok, err = pcall(tick)
      if not ok then maki.log.warn("worker_watch: tick: " .. tostring(err)) end
      maki.async.sleep(interval)
    end
  end)
  return true, tick
end

-- {session} is the orchestrator id; {state} pins the state tree for the spec.
-- A process carrying MAKI_WORKER runs the worker loop instead: its job is its
-- own pane, not the orchestrator's tab.
function M.setup(opts)
  opts = opts or {}
  local worker = M.worker_env()
  if worker then return M.worker_setup(opts, worker) end
  local session = assert(opts.session, "worker_watch.setup needs the orchestrator session id")
  local env = {
    host = maki.uv.os_getenv("ZELLIJ_SESSION_NAME"),
    pane = maki.uv.os_getenv("ZELLIJ_PANE_ID"),
  }

  local state = opts.state or maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  local root = M.root(state)
  local interval = opts.interval_ms or INTERVAL_MS
  local is_paused = opts.paused or function() return factory.paused({ root = root }) end
  local prev = M.load(root, session)
  local last_error
  local missing_logged = false
  local unresolved_logged = false

  local function tick()
    local host, pane = M.locate(root, session, env)
    if not host or not pane then
      -- A reload may drop ZELLIJ_PANE_ID before the presence record is
      -- readable; warn once and keep looking on later ticks instead of ending
      -- the watch.
      if not unresolved_logged then
        unresolved_logged = true
        maki.log.warn("worker_watch: no orchestrator pane in the presence record or environment; waiting")
      end
      return
    end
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
    local dispatched = dispatched_ids(root)
    local workers = M.workers(read_records(root .. "/sessions"), {
      pane = pane,
      session = session,
      dispatched = dispatched,
    })
    local _, next_prev = M.tick({
      prev = prev,
      workers = workers,
      panes = panes,
      pane = pane,
      dispatched = dispatched,
      session = session,
      now = os.time(),
      paused = is_paused(),
      reported = function(id) return M.reported(root, id) end,
      marked = function(id) return M.closed(root, id) end,
      closed = function(id) return sessions.take_closed(root, id) end,
      briefed = function(id) return M.briefed(root, id) end,
      parked = function(id) return M.briefed(root, id) end,
      mark = function(id) return sessions.mark_closed(id, { root = root }) end,
      enqueue = enqueue_inbox,
      log = function(line)
        if missing_logged then return end
        missing_logged = true
        maki.log.warn(line)
      end,
      close = function(worker)
        if type(worker.pane) ~= "string" or worker.pane == "" then return end
        local ok, cerr = close_pane(root, host, worker.pane)
        if not ok then
          local name = worker.slug or worker.id
          maki.log.warn("worker_watch: close " .. tostring(name) .. ": " .. tostring(cerr))
        end
      end,
      notify = function(note, wake) return M.deliver(note, session, wake) end,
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
  -- The tick is returned so the spec steps the loop without a host; the caller
  -- only checks the boolean.
  return true, tick
end

return M
