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
-- Only init.lua's orchestrator branch loads this module. Delivery is gated by
-- the interval and a persisted per-digest count: one digest speaks at most
-- three times before it must change, so a steady board goes quiet. After ten
-- quiet intervals the budget re-arms, so a board that never changes still
-- reports periodically instead of going silent forever.

local M = {}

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
  local slug = dispatched
  if type(slug) ~= "string" or slug == "" then slug = entry and entry.slug end
  if type(slug) ~= "string" or slug == "" then slug = entry and entry.id end
  return slug
end

-- Live dispatch-recorded workers from the watch map. The watch prunes a pane
-- that left the pane table, and it carries the idle transition (`active_at`);
-- an id without a dispatch record is never a lane.
function M.live(watch, dispatched, session)
  local out = {}
  for id, raw in pairs(watch or {}) do
    local entry = type(raw) == "table" and raw or { status = raw }
    local pane = entry.pane ~= nil and tostring(entry.pane) or nil
    if id ~= session and dispatched and dispatched[id] and pane and pane ~= "" then
      out[#out + 1] = {
        id = id,
        slug = slug_of(dispatched[id], entry) or id,
        status = entry.status,
        active_at = tonumber(entry.active_at) or 0,
        pane = pane,
      }
    end
  end
  table.sort(out, function(a, b)
    if a.slug ~= b.slug then return a.slug < b.slug end
    return a.id < b.id
  end)
  return out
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

function M.render(opts)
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
  return table.concat(lines, "\n")
end

-- A full board with nothing waiting on a human says nothing: headroom and queue
-- depth cannot change what the orchestrator does, so the digest would only be
-- noise. A finished lane breaks the silence immediately, because the next step
-- is a decision.
function M.digest(opts)
  opts = opts or {}
  local workers = opts.workers or {}
  local lanes = M.lanes(workers, opts.cap)
  local finished = M.finished(workers, opts.reported)
  if lanes.count >= lanes.cap and #finished == 0 then return nil end
  local queue_ok = opts.queue_ok
  if queue_ok == nil then queue_ok = opts.queue_output ~= nil end
  return M.render({
    lanes = lanes,
    finished = finished,
    queue_ok = queue_ok,
    queue = M.queue(opts.queue_output),
  })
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

-- The dispatcher's <state>/agents/workers/<id>.json, keyed by session id. A
-- record's run slug, then its pane name, then the id itself names the lane.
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
        out[id] = (type(slug) == "string" and slug ~= "") and slug or id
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

local function snapshot(root, session)
  local dispatched = read_dispatched(root)
  local workers = M.live(read_watch(root, session), dispatched, session)
  return { workers = workers, reported = read_reported(root, workers) }
end

-- The delivery count survives /reload and restarts. A corrupt or partial file
-- seeds an empty count, which only costs the current digest its first three.
local function load_delivery(root)
  local decoded = read_json(root .. "/housekeeping.json")
  if type(decoded) ~= "table" then return { digest = nil, count = 0 } end
  return {
    digest = type(decoded.digest) == "string" and decoded.digest or nil,
    count = tonumber(decoded.count) or 0,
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

  local state_repo = maki.uv.os_getenv("AI_SDLC_STATE")

  local interval = env_number("MAKI_HOUSEKEEPING_INTERVAL")
  if not interval or interval <= 0 then interval = DEFAULT_INTERVAL end
  local cap = env_number("MAKI_LANE_CAP")
  if not cap or cap < 0 then cap = DEFAULT_CAP end
  cap = math.floor(cap)

  local polling, last_delivery = false, nil
  local delivery = load_delivery(root)

  local function poll()
    if polling then return end
    if M.paused(root) then return end
    polling = true
    local ok, snap = pcall(snapshot, root, session)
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
      local digest = M.digest({
        workers = snap.workers,
        reported = snap.reported,
        cap = cap,
        queue_output = output,
        queue_ok = output ~= nil,
      })
      if not digest then return end
      -- A change resets the count even if the interval still suppresses the
      -- delivery, so a reload cannot resurrect the old digest's silence.
      if delivery.digest ~= digest then
        delivery = { digest = digest, count = 0 }
        save_delivery(root, delivery)
      end
      local now = os.time()
      local due, fresh = M.due(delivery, digest, last_delivery, now, interval, MAX_DELIVERIES)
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
      last_delivery = now
      delivery = M.record(delivery, digest, fresh)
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
