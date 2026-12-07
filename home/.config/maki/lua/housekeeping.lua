-- The orchestrator's headroom, summarised from records that already exist:
-- the worker watch's live pane map, the dispatcher's worker records, and the
-- `reported` sidecar sessions.lua writes. The digest names free lanes, panes
-- that reported and stayed open, and the approved queue. It never closes a
-- pane or dispatches: a change is only an observation.
--
-- The ledger scan shells out, so it runs as a job with a timeout and the
-- digest is emitted from its exit callback. A failed call says
-- `ledger: unavailable` rather than guessing a queue depth.
--
-- Every tick also publishes <root>/status.json for the status pane: the same
-- lanes, resting lanes, queue count, and rendered lines, written atomically and
-- best-effort. A failed write never breaks the digest.
--
-- Only init.lua's orchestrator branch loads this module. Delivery is gated by
-- the interval and a persisted per-digest count: one digest speaks at most
-- three times before it must change, so a steady board goes quiet. After ten
-- quiet intervals the budget re-arms, so a board that never changes still
-- reports periodically instead of going silent forever.

local M = {}

local worker_watch = require("worker_watch")

local DEFAULT_INTERVAL = 60
local DEFAULT_CAP = 5
local MAX_DELIVERIES = 3
local REARM_INTERVALS = 10
local JOB_TIMEOUT_MS = 5000
local REST = { idle = true, done = true }

local function status(value)
  return tostring(value or ""):lower()
end

local function env_number(name)
  local raw = maki.uv.os_getenv(name)
  if raw == nil then return nil end
  return tonumber(raw)
end

local function slug_of(dispatched, entry)
  local slug = type(dispatched) == "table" and dispatched.slug or dispatched
  if type(slug) ~= "string" or slug == "" then slug = entry and entry.slug end
  if type(slug) ~= "string" or slug == "" then slug = entry and entry.id end
  return slug
end

-- Live dispatch-recorded workers from the watch map. The watch prunes a pane
-- that left the pane table, and it carries the idle transition (`active_at`);
-- an id without a dispatch record is never a lane. A record the watch has not
-- adopted yet is still a lane: worker_watch fills its row a tick later, so the
-- dispatch record supplies the pane and the lane reads as working. The record
-- alone proves nothing - agents-collect never retires a parked lane's mapping -
-- so that fallback requires the pane in `panes`, the live listing from this
-- render. A missing listing seeds nobody rather than guessing.
function M.live(watch, dispatched, session, panes)
  local out = {}
  for id, raw in pairs(watch or {}) do
    local entry = type(raw) == "table" and raw or { status = raw }
    local pane = entry.pane ~= nil and tostring(entry.pane) or nil
    -- A pane set scoped to the orchestrator's tab drops a watch row whose pane
    -- is gone or lives elsewhere. nil means the scope could not be trusted, so
    -- the watch's own adoption is the only filter then.
    local in_scope = panes == nil
      or (pane ~= nil and panes[(pane:gsub("^terminal_", ""))] == true)
    if id ~= session and dispatched and dispatched[id] and pane and pane ~= ""
      and in_scope then
      out[#out + 1] = {
        id = id,
        slug = slug_of(dispatched[id], entry) or id,
        status = entry.status,
        active_at = tonumber(entry.active_at) or 0,
        pane = pane,
      }
    end
  end
  for id, record in pairs(dispatched or {}) do
    if id ~= session and not (watch and watch[id]) then
      local dispatched_record = type(record) == "table" and record or {}
      local pane = dispatched_record.pane ~= nil
        and tostring(dispatched_record.pane) or nil
      local number = pane and pane:gsub("^terminal_", "") or nil
      if pane and pane ~= "" and panes and number and panes[number] then
        out[#out + 1] = {
          id = id,
          slug = slug_of(dispatched_record, nil) or id,
          status = "Working",
          active_at = 0,
          pane = pane,
        }
      end
    end
  end
  table.sort(out, function(a, b)
    if a.slug ~= b.slug then return a.slug < b.slug end
    return a.id < b.id
  end)
  return out
end

-- The panes a lane may occupy: the non-plugin rows of the orchestrator's tab.
-- nil means "filter nothing", the safe answer whenever the tab cannot be
-- trusted. That is a missing tab, a missing listing, or a tab that resolves to
-- no row at all: an empty set would drop every adopted lane and publish a false
-- zero while a lane works. M.live reads nil as no filter, so the watch's own
-- adopted rows still count; only a dispatch record needs a resolved tab to seed
-- a lane it has not adopted yet.
function M.scope(panes, tab)
  if tab == nil or panes == nil then return nil end
  local inside = worker_watch.split(panes, tab)
  if #inside == 0 then return nil end
  local out = {}
  for _, pane in ipairs(inside) do
    out[worker_watch.normalize(pane.id)] = true
  end
  return out
end

-- The lane scope from the same pair the watch ticks on: the orchestrator's own
-- row in the listing names the tab, and that tab's rows name the lanes. Keeping
-- the derivation here, not in the caller, is what makes housekeeping and
-- worker_watch agree on a lane set.
function M.scope_for(panes, pane)
  return M.scope(panes, worker_watch.orchestrator_tab(panes, pane))
end

function M.lanes(workers, cap)
  cap = tonumber(cap)
  if not cap or cap < 0 then cap = DEFAULT_CAP end
  local names = {}
  for _, worker in ipairs(workers or {}) do
    names[#names + 1] = worker.slug or worker.id
  end
  table.sort(names)
  return { count = #names, cap = math.floor(cap), names = names }
end

-- A worker that went idle or done and then reported still has an open pane the
-- orchestrator owes a close. The report marker is newer than the transition
-- only when its timestamp is strictly greater. The close sweeper filters this
-- same list by its pause and park exemptions, so the digest and the close
-- always agree on which panes are finished.
function M.resting(workers, reported)
  local out = {}
  for _, worker in ipairs(workers or {}) do
    if REST[status(worker.status)] then
      local active_at = tonumber(worker.active_at) or 0
      local at = tonumber((reported or {})[worker.id])
      if active_at > 0 and at and at > active_at then
        out[#out + 1] = worker
      end
    end
  end
  table.sort(out, function(a, b)
    local left, right = a.slug or a.id, b.slug or b.id
    if left ~= right then return left < right end
    return a.id < b.id
  end)
  return out
end

function M.finished(workers, reported)
  local names = {}
  for _, worker in ipairs(M.resting(workers, reported)) do
    names[#names + 1] = worker.slug or worker.id
  end
  return names
end

-- The tree is the queue: `git grep -l '^status = "proposed"'` prints one path
-- per feature waiting for a worker. A feature in flight is `active`, so only
-- the proposed status counts. nil means the scan failed; an empty listing is a
-- zero queue.
function M.queue(output)
  if output == nil then return nil end
  local count = 0
  for line in tostring(output):gmatch("[^\n]+") do
    if line:match("%S") then count = count + 1 end
  end
  return count
end

-- The digest's rows, one string each. M.render joins them; the status
-- document wants the same strings as an array, so both read this.
local function render_lines(opts)
  opts = opts or {}
  local lanes = opts.lanes or { count = 0, cap = DEFAULT_CAP, names = {} }
  local lane_line
  if #lanes.names > 0 then
    lane_line = string.format(
      "%d/%d lanes: %s",
      lanes.count,
      lanes.cap,
      table.concat(lanes.names, ", ")
    )
  else
    lane_line = string.format("%d/%d lanes", lanes.count, lanes.cap)
  end

  -- Below the cap the headroom is an instruction, not a number: the
  -- orchestrator should fill it now instead of waiting for the next tick.
  local free_line
  if lanes.count < lanes.cap then
    free_line = string.format(
      "free %d of %d lanes: dispatch ready work in parallel",
      lanes.cap - lanes.count,
      lanes.cap
    )
  end

  local finished = opts.finished or {}
  local finished_line = "finished but open: "
    .. (#finished > 0 and table.concat(finished, ", ") or "none")

  local queue_line
  if opts.queue_ok == false then
    queue_line = "ledger: unavailable"
  else
    queue_line = string.format("queue: %d proposed", tonumber(opts.queue) or 0)
  end

  local lines = { lane_line }
  if free_line then lines[#lines + 1] = free_line end
  lines[#lines + 1] = finished_line
  lines[#lines + 1] = queue_line
  return lines
end

function M.render(opts)
  return table.concat(render_lines(opts), "\n")
end

-- A lane is live and working when it is Working or NeedsYou: NeedsYou is a
-- question, which still holds a slot. Idle and done leave headroom to fill.
local function working(workers)
  local count = 0
  for _, worker in ipairs(workers or {}) do
    local state = status(worker.status)
    if state == "working" or state == "needsyou" then count = count + 1 end
  end
  return count
end

-- One pass over the tick's inputs. The digest and the status document both
-- read this, so a tick never computes the lanes, the finished set, the queue,
-- or the rendered lines twice.
local function board(opts)
  opts = opts or {}
  local lanes = M.lanes(opts.workers, opts.cap)
  local finished = M.finished(opts.workers, opts.reported)
  local queue_ok = opts.queue_ok
  if queue_ok == nil then queue_ok = opts.queue_output ~= nil end
  local queue = M.queue(opts.queue_output)
  local lines = render_lines({
    lanes = lanes,
    finished = finished,
    queue_ok = queue_ok,
    queue = queue,
  })
  return {
    lanes = lanes,
    working = working(opts.workers),
    finished = finished,
    queue = queue,
    queue_ok = queue_ok,
    lines = lines,
  }
end

-- A board whose every lane is live and working says nothing: headroom and queue
-- depth cannot change what the orchestrator does, so the digest would only be
-- noise. An idle or done lane leaves headroom the orchestrator can fill, and a
-- finished lane breaks the silence immediately, because the next step is a
-- decision. NeedsYou is still a live lane, so it works toward the cap.
local function digest_of(b)
  if b.working >= b.lanes.cap and #b.finished == 0 then return nil end
  return table.concat(b.lines, "\n")
end

function M.digest(opts)
  return digest_of(board(opts))
end

-- list-panes spells a pane `80`; a watch row may carry `terminal_80`, and the
-- status pane wants the number.
local function pane_number(pane)
  return (tostring(pane):gsub("^terminal_", ""))
end

-- The lanes array the status pane reads: the same workers the digest counted,
-- in their sorted order. A worker with no status or pane omits that key.
local function lane_rows(workers)
  local rows = {}
  for _, worker in ipairs(workers or {}) do
    local row = { name = worker.slug or worker.id }
    if worker.status ~= nil and tostring(worker.status) ~= "" then
      row.status = tostring(worker.status)
    end
    if worker.pane ~= nil and tostring(worker.pane) ~= "" then
      row.pane = pane_number(worker.pane)
    end
    rows[#rows + 1] = row
  end
  return rows
end

-- The document is built from the tick's one computation. Only what the tick
-- knows is set: the queue is the proposed count it already scanned, so todo
-- and approved are omitted rather than invented, and a failed scan omits the
-- queue entirely.
local function status_doc(opts, b)
  local doc = {
    updated = tonumber(opts.now) or os.time(),
    session = opts.session,
    cap = b.lanes.cap,
    lanes = lane_rows(opts.workers),
    resting = b.finished,
    lines = b.lines,
  }
  if b.queue_ok then doc.queue = { proposed = b.queue } end
  return doc
end

-- Best-effort: the status pane is an observation, so a failed encode or write
-- only warns. atomic_write writes a temp file in the same directory and renames
-- it, so a failed write leaves the previous document whole.
local function write_status(opts, doc)
  local encode = opts.encode or maki.json.encode
  local ok, body = pcall(encode, doc)
  if not ok or type(body) ~= "string" then
    maki.log.warn("housekeeping: status: could not encode")
    return false
  end
  local mok, merr = maki.fs.mkdir(opts.root, { parents = true })
  if not mok then
    maki.log.warn("housekeeping: status dir: " .. tostring(merr))
    return false
  end
  local write = opts.write or maki.fs.atomic_write
  local wrote, werr = write(opts.root .. "/status.json", body)
  if not wrote then
    maki.log.warn("housekeeping: status: " .. tostring(werr))
    return false
  end
  return true
end

-- The tick: compute once, publish the status document, and return the digest
-- (nil when the board is silent). The write never gates the digest.
function M.publish(opts)
  opts = opts or {}
  local b = board(opts)
  local doc = status_doc(opts, b)
  if opts.root then write_status(opts, doc) end
  return digest_of(b), doc
end

local function deliveries(delivery)
  return tonumber(delivery and delivery.count) or 0
end

-- The count belongs to the digest it was written for. Any other digest has
-- no deliveries yet, which is what makes a change reset the cap.
function M.allowed(delivery, digest, max)
  max = tonumber(max) or MAX_DELIVERIES
  if delivery and delivery.digest == digest and deliveries(delivery) >= max then
    return false
  end
  return true
end

-- `fresh` starts the count over for a re-armed window instead of extending the
-- exhausted one.
function M.record(delivery, digest, fresh)
  local count = 1
  if not fresh and delivery and delivery.digest == digest then
    count = deliveries(delivery) + 1
  end
  return { digest = digest, count = count }
end

-- A digest that has been quiet for ten intervals gets a fresh delivery budget.
local function rearmed(last_at, now, interval)
  local since = tonumber(last_at)
  if not since then return false end
  local wait = tonumber(interval) or DEFAULT_INTERVAL
  return (tonumber(now) or 0) - since >= wait * REARM_INTERVALS
end

-- A digest may speak again after the interval until its count runs out. The
-- first run has no prior delivery, so it speaks without waiting. The second
-- return value says the window re-armed, so the caller resets the budget.
function M.due(delivery, digest, last_at, now, interval, max)
  if type(digest) ~= "string" or digest == "" then return false end
  local wait = tonumber(interval) or DEFAULT_INTERVAL
  local since = tonumber(last_at)
  local fresh = rearmed(since, now, wait)
  if not fresh and not M.allowed(delivery, digest, max) then return false end
  if not since then return true, false end
  return (tonumber(now) or 0) - since >= wait, fresh
end

function M.display(digest)
  return "housekeeping: " .. tostring(digest or ""):match("^[^\n]*")
end

local function read_json(path)
  local raw = maki.fs.read(path)
  if type(raw) ~= "string" then return nil end
  local ok, decoded = pcall(maki.json.decode, raw)
  if not ok or type(decoded) ~= "table" then return nil end
  return decoded
end

local function read_dir(dir)
  local ok, entries = pcall(maki.fs.dir, dir)
  if not ok then return {} end
  return entries or {}
end

-- The host's live panes, read once for this render. The raw rows keep tab_id
-- so the caller can scope them to the orchestrator's tab; a failed listing is
-- nil, which makes M.live seed no unadopted record instead of trusting a file.
local function list_panes(host)
  if type(host) ~= "string" or host == "" then return nil end
  local id = maki.fn.jobstart(
    { "zellij", "--session", host, "action", "list-panes", "-j" },
    { scope = "plugin" }
  )
  if not id then return nil end
  local result = maki.fn.jobwait(id, JOB_TIMEOUT_MS)
  if not result or result.exit_code ~= 0 then return nil end
  local raw = result.stdout
  if type(raw) == "table" then raw = table.concat(raw, "\n") end
  if type(raw) ~= "string" or raw == "" then return nil end
  local ok, panes = pcall(maki.json.decode, raw)
  if not ok or type(panes) ~= "table" then return nil end
  return panes
end

-- The dispatcher's <state>/agents/workers/<id>.json, keyed by session id. A
-- record's run slug, then its pane name, then the id itself names the lane; its
-- pane lets the digest count a lane the watch has not adopted yet.
local function read_dispatched(root)
  local out = {}
  for _, entry in ipairs(read_dir(root .. "/workers")) do
    local name, kind = entry[1], entry[2]
    if kind == "file" and name:match("%.json$") then
      local id = name:match("^(.*)%.json$")
      local record = read_json(root .. "/workers/" .. name)
      if id and record then
        local slug = record.run
        if type(slug) ~= "string" or slug == "" then slug = record.name end
        out[id] = {
          slug = (type(slug) == "string" and slug ~= "") and slug or id,
          pane = record.pane ~= nil and tostring(record.pane) or nil,
        }
      end
    end
  end
  return out
end

-- worker_watch's per-session last-status map; the digest reads it rather than
-- writing state of its own. Older string entries have no pane and drop out.
local function read_watch(root, session)
  local decoded = read_json(root .. "/watch/" .. session .. ".json") or {}
  local out = {}
  for id, value in pairs(decoded) do
    if type(value) == "table" then
      out[tostring(id)] = {
        status = value.status,
        active_at = tonumber(value.active_at) or 0,
        slug = type(value.slug) == "string" and value.slug or nil,
        pane = value.pane ~= nil and tostring(value.pane) or nil,
      }
    elseif type(value) == "string" then
      out[tostring(id)] = { status = value, active_at = 0 }
    end
  end
  return out
end

local function read_reported(root, workers)
  local out = {}
  for _, worker in ipairs(workers) do
    local raw = maki.fs.read(root .. "/workers/" .. worker.id .. "/reported")
    out[worker.id] = raw ~= nil and tonumber(raw) or nil
  end
  return out
end

-- Existence of the pause marker is the whole authority: a paused factory
-- delivers no digest, so the board is not read and the ledger is not scanned.
function M.paused(root, read)
  read = read or maki.fs.read
  return read(root .. "/paused.json") ~= nil
end

local function snapshot(root, session, env)
  local host, pane = worker_watch.locate(root, session, env)
  local panes = list_panes(host)
  local dispatched = read_dispatched(root)
  local workers = M.live(read_watch(root, session), dispatched, session,
    M.scope_for(panes, pane))
  return { workers = workers, reported = read_reported(root, workers) }
end

-- The delivery count and last delivery time survive /reload and restarts. The
-- time is what lets an exhausted digest re-arm after a reload instead of
-- staying silent forever. A corrupt or partial file seeds an empty count,
-- which only costs the current digest its first three.
local function load_delivery(root)
  local decoded = read_json(root .. "/housekeeping.json")
  if type(decoded) ~= "table" then
    return { digest = nil, count = 0, last_at = nil }
  end
  return {
    digest = type(decoded.digest) == "string" and decoded.digest or nil,
    count = tonumber(decoded.count) or 0,
    last_at = tonumber(decoded.last_at) or nil,
  }
end

local function save_delivery(root, delivery)
  local ok, body = pcall(maki.json.encode, delivery)
  if not ok or type(body) ~= "string" then
    maki.log.warn("housekeeping: state: could not encode")
    return
  end
  local mok, merr = maki.fs.mkdir(root, { parents = true })
  if not mok then
    maki.log.warn("housekeeping: state dir: " .. tostring(merr))
    return
  end
  local wrote, werr = maki.fs.atomic_write(root .. "/housekeeping.json", body)
  if not wrote then maki.log.warn("housekeeping: state: " .. tostring(werr)) end
end

-- The state tree scan as a plugin-scoped job: one path per feature waiting for
-- a worker. on_done always runs from a callback, never in the caller's stack: a
-- failed start is deferred too.
local function queue_list(state, on_done)
  local lines, timed_out, finished = {}, false, false
  local function done(output, err)
    if finished then return end
    finished = true
    local ok, problem = pcall(on_done, output, err)
    if not ok then maki.log.warn("housekeeping: callback: " .. tostring(problem)) end
  end

  if not state then
    maki.defer_fn(function() done(nil, "AI_SDLC_STATE is unset") end, 0)
    return
  end

  local id, err = maki.fn.jobstart({
    "git", "grep", "-l", '^status = "proposed"', "--", "features/*/feature.md",
  }, {
    cwd = state,
    scope = "plugin",
    on_stdout = function(_, line) lines[#lines + 1] = line end,
    on_exit = function(_, code)
      local output, problem
      if timed_out then
        problem = "timeout"
      elseif code == 0 then
        output = table.concat(lines, "\n")
      elseif code == 1 then
        -- git grep exits 1 for no match, which is an empty queue, not a fault.
        output = ""
      else
        problem = "exit " .. tostring(code)
      end
      done(output, problem)
    end,
  })
  if not id then
    maki.defer_fn(function() done(nil, tostring(err or "jobstart failed")) end, 0)
    return
  end
  maki.defer_fn(function()
    if finished then return end
    timed_out = true
    maki.fn.jobstop(id)
  end, JOB_TIMEOUT_MS)
end

-- {session} is the orchestrator id; {state} pins the state tree. Called only
-- from init.lua's identity-gated block, so a worker never starts this loop.
function M.setup(opts)
  opts = opts or {}
  local session = assert(opts.session, "housekeeping.setup needs the orchestrator session id")
  local state = opts.state or maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  local root = state .. "/agents"
  local host = opts.host or maki.uv.os_getenv("ZELLIJ_SESSION_NAME")
  local env = { host = host, pane = maki.uv.os_getenv("ZELLIJ_PANE_ID") }

  local state_repo = maki.uv.os_getenv("AI_SDLC_STATE")

  local interval = env_number("MAKI_HOUSEKEEPING_INTERVAL")
  if not interval or interval <= 0 then interval = DEFAULT_INTERVAL end
  local cap = env_number("MAKI_LANE_CAP")
  if not cap or cap < 0 then cap = DEFAULT_CAP end
  cap = math.floor(cap)

  local polling = false
  local delivery = load_delivery(root)

  local function poll()
    if polling then return end
    if M.paused(root) then return end
    polling = true
    local ok, snap = pcall(snapshot, root, session, env)
    if not ok then
      polling = false
      maki.log.warn("housekeeping: snapshot: " .. tostring(snap))
      return
    end
    queue_list(state_repo, function(output, err)
      polling = false
      if err then maki.log.warn("housekeeping: ledger: " .. tostring(err)) end
      -- The ledger job can outlive the tick that started it. A pause that
      -- lands while it runs must still keep the digest silent.
      if M.paused(root) then return end
      local digest = M.publish({
        workers = snap.workers,
        reported = snap.reported,
        cap = cap,
        queue_output = output,
        queue_ok = output ~= nil,
        root = root,
        session = host,
        now = os.time(),
      })
      if not digest then return end
      -- A change resets the count even if the interval still suppresses the
      -- delivery, so a reload cannot resurrect the old digest's silence.
      if delivery.digest ~= digest then
        -- The count belongs to the old digest, but the last delivery still
        -- gates the new one's first interval; a reload must keep both.
        delivery = { digest = digest, count = 0, last_at = delivery.last_at }
        save_delivery(root, delivery)
      end
      local now = os.time()
      local due, fresh = M.due(delivery, digest, delivery.last_at, now, interval, MAX_DELIVERIES)
      if not due then
        return
      end
      local sent, nerr = maki.session.notify("[housekeeping]\n" .. digest, {
        session = session,
        wake = true,
        display = M.display(digest),
      })
      if not sent then
        maki.log.warn("housekeeping: notify: " .. tostring(nerr))
        return
      end
      delivery = M.record(delivery, digest, fresh)
      delivery.last_at = now
      save_delivery(root, delivery)
    end)
  end

  maki.api.create_autocmd("TurnEnd", {
    callback = function(ev)
      local data = ev and ev.data or {}
      if data.session_id and data.session_id ~= session then return end
      poll()
    end,
  })

  maki.async.spawn(function()
    -- Let the TUI start before the first ledger call, and never let one bad
    -- poll end the loop.
    maki.async.sleep(interval * 1000)
    while true do
      local ok, err = pcall(poll)
      if not ok then maki.log.warn("housekeeping: poll: " .. tostring(err)) end
      maki.async.sleep(interval * 1000)
    end
  end)
  return true
end

return M
