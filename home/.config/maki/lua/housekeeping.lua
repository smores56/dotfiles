-- The orchestrator's headroom, summarised from records that already exist:
-- the worker watch's live pane map, the dispatcher's worker records, and the
-- `reported` sidecar sessions.lua writes. The digest names free lanes, panes
-- that reported and stayed open, and the feature queue. It never closes a
-- pane or dispatches: a change is only an observation.
--
-- The queue reads the state tree once through M.tree: a feature's status and
-- approval are its state.json, a task's status is its state.json, and its
-- blocked_by is the task.md headmatter. A landed feature is deleted when it
-- lands its claims, so the record's presence is the whole approved count. The
-- walk is cached for TREE_TTL_SECONDS, keeps the tick's local-read budget, and
-- never shells out; a missing root is an honest empty tree.
--
-- Every tick also publishes <root>/status.json for the status pane: the same
-- lanes, resting lanes, queue count, rendered lines, the tree block, and each
-- lane's run fields (gate phase, commit, report stamp). It is written atomically
-- and best-effort. A failed write never breaks the digest.
--
-- Only init.lua's orchestrator branch loads this module. Delivery is a
-- dead-man's switch: a notice speaks only when no lane has been Working for
-- fifteen minutes while queued work awaits a worker, at most every thirty
-- minutes. An empty queue parks once per transition. The board itself is published for
-- the status pane on every tick; only the spoken notice narrows.

local M = {}

local worker_watch = require("worker_watch")

local DEFAULT_INTERVAL = 60
local DEFAULT_CAP = 5
local STALL_SECONDS = 15 * 60
local NOTICE_SECONDS = 30 * 60
local JOB_TIMEOUT_MS = 5000
local REST = { idle = true, done = true }

local function status(value)
  return tostring(value or ""):lower()
end

local function trim(value)
  return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- maki.fs.read raises on non-UTF-8 bytes, and a tick that raises once would
-- leave the poll flag latched, so every read is guarded here.
local function read_text(path)
  local ok, raw = pcall(maki.fs.read, path)
  if ok then return raw end
  return nil
end

local function read_json(path)
  local raw = read_text(path)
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
      local dispatch = type(dispatched[id]) == "table" and dispatched[id] or {}
      out[#out + 1] = {
        id = id,
        slug = slug_of(dispatched[id], entry) or id,
        task = type(dispatch.task) == "string" and dispatch.task or nil,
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
          task = type(dispatched_record.task) == "string"
            and dispatched_record.task or nil,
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

-- The legacy listing parser the pure board tests still use: one path per
-- feature waiting for a worker. Production reads the tree through M.tree; this
-- keeps the old input shape testable. nil means the scan failed; an empty
-- listing is a zero queue.
function M.queue(output)
  if output == nil then return nil end
  local count = 0
  for line in tostring(output):gmatch("[^\n]+") do
    if line:match("%S") then count = count + 1 end
  end
  return count
end

-- The approval scan counts its matching paths, so success is one bare number.
-- Prose, an empty answer, or a nil callback is a failed scan, never a zero: a
-- failed approval read must not turn into "nothing queued".
function M.registry(output)
  if output == nil then return nil end
  local count = tostring(output):match("^%s*(%d+)%s*$")
  if not count then return nil end
  return tonumber(count)
end

-- The board's rows, one string each. M.board joins them for tests; the status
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
  if opts.queue_ok == false and opts.approved_ok == nil then
    -- A caller that does not track approvals has only the ledger, so a
    -- failed scan is the whole queue fault.
    queue_line = "ledger: unavailable"
  else
    local parts = {}
    if opts.queue_ok then
      parts[#parts + 1] = string.format(
        "%d proposed",
        tonumber(opts.queue) or 0
      )
    else
      parts[#parts + 1] = "ledger: unavailable"
    end
    if opts.approved_ok == true then
      parts[#parts + 1] = string.format(
        "%d approved feature",
        tonumber(opts.approved) or 0
      )
    elseif opts.approved_ok == false then
      parts[#parts + 1] = "approvals: unavailable"
    end
    queue_line = "queue: " .. table.concat(parts, ", ")
  end

  local lines = { lane_line }
  if free_line then lines[#lines + 1] = free_line end
  lines[#lines + 1] = finished_line
  lines[#lines + 1] = queue_line
  return lines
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
-- or the rendered lines twice. A `tree` is the single production source; the
-- queue_output/approved inputs remain for the pure board tests.
local function board(opts)
  opts = opts or {}
  local lanes = M.lanes(opts.workers, opts.cap)
  local finished = M.finished(opts.workers, opts.reported)
  local queue_ok, queue, approved_ok, approved
  if opts.tree then
    local available = opts.tree.available ~= false
    queue_ok, queue = available, tonumber(opts.tree.proposed) or 0
    approved_ok, approved = available, tonumber(opts.tree.approved) or 0
  else
    queue_ok = opts.queue_ok
    if queue_ok == nil then queue_ok = opts.queue_output ~= nil end
    queue = M.queue(opts.queue_output)
    approved_ok = opts.approved_ok
    approved = tonumber(opts.approved)
    if approved_ok == nil and approved ~= nil then approved_ok = true end
    if approved_ok == true and approved == nil then approved_ok = false end
  end
  local lines = render_lines({
    lanes = lanes,
    finished = finished,
    queue_ok = queue_ok,
    queue = queue,
    approved_ok = approved_ok,
    approved = approved,
  })
  return {
    lanes = lanes,
    working = working(opts.workers),
    finished = finished,
    queue = queue,
    queue_ok = queue_ok,
    approved = approved,
    approved_ok = approved_ok,
    lines = lines,
  }
end

-- The full lane board, never the spoken notice: the status pane keeps reading
-- this even while the digest is silent.
function M.board(opts)
  return table.concat(board(opts).lines, "\n")
end

-- How a stall names the work it counted. Proposed and approved features come
-- from the same tree, but the notice still reports each count separately.
local function waiting_phrase(proposed, approved)
  local parts = {}
  proposed = tonumber(proposed) or 0
  approved = tonumber(approved) or 0
  if proposed > 0 then
    parts[#parts + 1] = string.format(
      "%d proposed feature%s", proposed, proposed == 1 and "" or "s")
  end
  if approved > 0 then
    parts[#parts + 1] = string.format(
      "%d approved feature%s", approved, approved == 1 and "" or "s")
  end
  return table.concat(parts, " and ")
end

-- The dead-man's switch. `state` is the persisted observation clock; the
-- return value is the one notice this tick may speak (or nil) and the state to
-- save. A Working lane refreshes the clock; fifteen quiet minutes with waiting
-- work is a stall, and any notice spaces the next stall by thirty minutes. A
-- zero queue parks once per transition, so silence after that means parked,
-- not stalled. Only known work can stall; a scan that failed speaks neither the
-- stall nor the park on its own.
--
-- `approved_ok` nil means the caller does not track approvals: the old
-- proposed-only behaviour. true carries a fresh count; false is a failed scan,
-- which falls back to the last count in `state` but can never park the digest.
function M.observe(state, opts)
  state = state or {}
  opts = opts or {}
  local now = tonumber(opts.now) or os.time()
  local last_working_at = tonumber(state.last_working_at)
  local last_notice_at = tonumber(state.last_notice_at)
  local was_parked = state.parked == true
  local active = tonumber(opts.working)
  if active == nil then active = working(opts.workers) end
  active = active > 0
  if active then last_working_at = now end

  local proposed = tonumber(opts.queue)
  local proposed_ok = opts.queue_ok == true and proposed ~= nil

  local tracked = opts.approved_ok ~= nil
  local approved, approved_fresh
  if tracked then
    approved = tonumber(opts.approved)
    approved_fresh = opts.approved_ok == true and approved ~= nil
    -- A failed scan keeps the last good count, so known approved work still
    -- breaks silence; it is never fresh enough to park.
    if not approved_fresh then approved = tonumber(state.approved) end
  end

  local known = proposed_ok or approved ~= nil
  local total = (proposed_ok and proposed or 0) + (approved or 0)
  local nothing = proposed_ok and total == 0
    and (not tracked or approved_fresh == true)

  local next_state = {
    last_working_at = last_working_at,
    last_notice_at = last_notice_at,
    parked = was_parked,
  }
  if tracked then next_state.approved = approved end

  if nothing then
    next_state.parked = true
    if not was_parked then
      next_state.last_notice_at = now
      return "parked: nothing queued", next_state
    end
  elseif known and total > 0 then
    next_state.parked = false
    -- Work that just left the park starts a fresh idle clock; the old work was
    -- never waiting, so it must not count against the new queue's fifteen.
    if was_parked and not active then
      last_working_at = now
      next_state.last_working_at = now
    end
    if not active and last_working_at == nil then
      next_state.last_working_at = now
    elseif not active and now - last_working_at >= STALL_SECONDS
      and (last_notice_at == nil or now - last_notice_at >= NOTICE_SECONDS) then
      next_state.last_notice_at = now
      return string.format(
        "stalled: no lane has been Working for %d minutes while %s wait",
        math.floor(STALL_SECONDS / 60),
        waiting_phrase(proposed_ok and proposed or 0, approved or 0)
      ), next_state
    end
  end
  return nil, next_state
end

-- list-panes spells a pane `80`; a watch row may carry `terminal_80`, and the
-- status pane wants the number.
local function pane_number(pane)
  return (tostring(pane):gsub("^terminal_", ""))
end

-- The run task behind a lane. agents-run writes the phase to
-- <root>/runs/<run>/tasks/<task>/status and the verdict, gate, and commit to
-- verdict.json; sessions.lua wrote the report stamp beside the dispatch record.
-- A field the run has not produced yet stays absent instead of rendering as
-- unknown.
local function lane_run(root, worker, reported)
  local fields = {}
  if type(root) == "string" and root ~= "" then
    local run, task = worker.slug, worker.task
    if type(run) == "string" and run ~= "" then
      local task_dir
      if type(task) == "string" and task ~= "" then
        task_dir = root .. "/runs/" .. run .. "/tasks/" .. task
      else
        local found = read_dir(root .. "/runs/" .. run .. "/tasks")
        if #found == 1 and type(found[1][1]) == "string" then
          task_dir = root .. "/runs/" .. run .. "/tasks/" .. found[1][1]
        end
      end
      if task_dir then
        local phase = maki.fs.read(task_dir .. "/status")
        local verdict = read_json(task_dir .. "/verdict.json")
        local outcome = type(verdict) == "table" and verdict.verdict or nil
        if type(outcome) ~= "string" or trim(outcome) == "" then outcome = phase end
        if type(outcome) == "string" and trim(outcome) ~= "" then
          fields.outcome = trim(outcome)
        end
        local gate = type(verdict) == "table" and verdict.gate or nil
        if type(gate) == "string" and trim(gate) ~= "" then
          fields.gate = trim(gate)
        end
        local diff = type(verdict) == "table" and verdict.diff or nil
        if type(diff) == "table" and type(diff.head) == "string" and diff.head ~= "" then
          fields.commit = diff.head
        end
      end
    end
  end
  local at = tonumber((reported or {})[worker.id])
  if at ~= nil then fields.reported = at end
  return fields
end

-- The lanes array the status pane reads: the same workers the digest counted,
-- in their sorted order. A worker with no status or pane omits that key, and a
-- run that has not produced an outcome, gate, commit, or report omits that
-- field.
local function lane_rows(workers, root, reported)
  local rows = {}
  for _, worker in ipairs(workers or {}) do
    local row = { name = worker.slug or worker.id }
    if worker.status ~= nil and tostring(worker.status) ~= "" then
      row.status = tostring(worker.status)
    end
    if worker.pane ~= nil and tostring(worker.pane) ~= "" then
      row.pane = pane_number(worker.pane)
    end
    for key, value in pairs(lane_run(root, worker, reported)) do
      row[key] = value
    end
    rows[#rows + 1] = row
  end
  return rows
end

-- The document is built from the tick's one computation. The tree supplies
-- `proposed` and `approved`; an explicit board input can still supply them for
-- the pure tests. A failed scan omits its own count rather than inventing a
-- zero. The `tree` block is the features, task counts, and blocked tasks the
-- pane renders.
local function status_doc(opts, b)
  local doc = {
    updated = tonumber(opts.now) or os.time(),
    session = opts.session,
    cap = b.lanes.cap,
    lanes = lane_rows(opts.workers, opts.root, opts.reported),
    resting = b.finished,
    lines = b.lines,
  }
  if opts.tree then doc.tree = opts.tree end
  local queue = {}
  if b.queue_ok then queue.proposed = b.queue end
  if b.approved_ok == true then queue.approved = b.approved end
  if next(queue) ~= nil then doc.queue = queue end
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

-- The tick: compute once, publish the status document, and return the notice
-- this tick may speak (nil when silent), the document, and the next clock. The
-- write never gates the notice.
function M.publish(opts)
  opts = opts or {}
  local b = board(opts)
  local doc = status_doc(opts, b)
  if opts.root then write_status(opts, doc) end
  local notice, state = M.observe(opts.state, {
    workers = opts.workers,
    working = b.working,
    queue = b.queue,
    queue_ok = b.queue_ok,
    approved = b.approved,
    approved_ok = b.approved_ok,
    now = opts.now,
  })
  return notice, doc, state
end

function M.display(notice)
  return "housekeeping: " .. tostring(notice or ""):match("^[^\n]*")
end

-- The state tree reader. One direct walk replaces the two git greps: a
-- feature's status and approval are its state.json, a task's status is its
-- state.json, and its blocked_by is the task.md headmatter. The walk is small -
-- one state file per feature plus two files per task - but the tick runs often,
-- so a caller-supplied cache keeps it to one walk per TREE_TTL_SECONDS. A warm
-- tick is a single table return, which is what keeps a 2 s pane redraw and the
-- poller inside their budget.
local TREE_TTL_SECONDS = 5
local TERMINAL_TASK = { done = true, abandoned = true }

-- The tree only reads a full `{ at, sha }` stamp; a legacy `{ at }` record
-- approves nothing, exactly as `sdlc list --format json` reports it.
local function approved_stamp(value)
  if type(value) ~= "table" then return false end
  local keys = 0
  for key in pairs(value) do
    if key ~= "at" and key ~= "sha" then return false end
    keys = keys + 1
  end
  if keys ~= 2 then return false end
  local sha, at = value.sha, value.at
  if type(sha) ~= "string" or #sha ~= 64 or not sha:match("^[0-9a-f]+$") then
    return false
  end
  return type(at) == "string"
    and at:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d") ~= nil
end

-- blocked_by is a list of `task:<slug>` refs in the task.md headmatter. Only the
-- keys the tree needs are read; the prose and the rest of the headmatter stay
-- untouched.
local function blocked_by(raw)
  if type(raw) ~= "string" then return {} end
  local head = raw:match("^%s*%+%+%+%s*\n(.-)\n%+%+%+")
  if not head then return {} end
  local list = head:match("blocked_by%s*=%s*%[(.-)%]")
  if not list then return {} end
  local out = {}
  for ref in list:gmatch('"([^"]+)"') do out[#out + 1] = ref end
  for ref in list:gmatch("'([^']+)'") do out[#out + 1] = ref end
  return out
end

local function tree_walk(root, io)
  local tree = {
    features = {},
    proposed = 0,
    approved = 0,
    tasks = { open = 0, total = 0 },
    blocked = {},
  }
  tree.available = false
  if type(root) ~= "string" or root == "" then return tree end
  io = io or { read = read_text, dir = maki.fs.dir, decode = maki.json.decode }
  local listed, root_entries = pcall(io.dir, root)
  if not listed then return tree end
  tree.available = true

  local function read(path)
    local ok, raw = pcall(io.read, path)
    if ok then return raw end
    return nil
  end

  local function decode(path)
    local raw = read(path)
    if type(raw) ~= "string" then return nil end
    local ok, value = pcall(io.decode, raw)
    if not ok or type(value) ~= "table" then return nil end
    return value
  end

  local tasks = {}
  for _, entry in ipairs(io.dir(root .. "/features") or {}) do
    local name, kind = entry[1], entry[2]
    if kind ~= "file" and type(name) == "string" and name ~= "" then
      local state = decode(root .. "/features/" .. name .. "/state.json")
      local feature = { name = name }
      local abandoned = state and state.status == "abandoned"
      if state then
        if type(state.status) == "string" and state.status ~= "" then
          feature.status = state.status
        end
        feature.approval = approved_stamp(state.approval) and "approved" or "missing"
      else
        feature.approval = "missing"
      end
      if not abandoned then
        tree.features[#tree.features + 1] = feature
        if feature.status == "proposed" then tree.proposed = tree.proposed + 1 end
        if feature.approval == "approved" then tree.approved = tree.approved + 1 end
      end

      local task_dir = root .. "/features/" .. name .. "/tasks"
      for _, task_entry in ipairs(io.dir(task_dir) or {}) do
        local task_name, task_kind = task_entry[1], task_entry[2]
        if task_kind ~= "file" and type(task_name) == "string" and task_name ~= "" then
          local state_path = task_dir .. "/" .. task_name .. "/state.json"
          local task_state = decode(state_path)
          local status = task_state and type(task_state.status) == "string"
            and task_state.status or "proposed"
          tasks[#tasks + 1] = {
            feature = name,
            name = task_name,
            status = status,
            blocked_by = blocked_by(read(task_dir .. "/" .. task_name .. "/task.md")),
          }
        end
      end
    end
  end

  table.sort(tree.features, function(a, b) return a.name < b.name end)
  local status_of = {}
  for _, task in ipairs(tasks) do
    status_of["task:" .. task.name] = task.status
  end
  for _, task in ipairs(tasks) do
    tree.tasks.total = tree.tasks.total + 1
    if not TERMINAL_TASK[task.status] then
      tree.tasks.open = tree.tasks.open + 1
      local blocked = false
      for _, ref in ipairs(task.blocked_by) do
        if not TERMINAL_TASK[status_of[ref]] then blocked = true end
      end
      if blocked then
        tree.blocked[#tree.blocked + 1] = {
          feature = task.feature,
          name = task.name,
          blocked_by = task.blocked_by,
        }
      end
    end
  end
  table.sort(tree.blocked, function(a, b)
    if a.feature ~= b.feature then return a.feature < b.feature end
    return a.name < b.name
  end)
  return tree
end

-- `cache` is the caller's table, so a public caller's tests and the setup's
-- tick never share one. A missing root is the honest empty tree, not a fault.
function M.tree(root, opts)
  opts = opts or {}
  local now = tonumber(opts.now) or os.time()
  local cache = opts.cache
  if cache and cache.value ~= nil and cache.root == root
    and now >= (cache.at or 0) and now - cache.at < TREE_TTL_SECONDS then
    return cache.value
  end
  local value = tree_walk(root, opts.io)
  if cache then cache.root, cache.at, cache.value = root, now, value end
  return value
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
          task = type(record.task) == "string" and record.task or nil,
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
    local raw = read_text(root .. "/workers/" .. worker.id .. "/reported")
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

-- The observation clock and the last-spoken time survive /reload and restarts:
-- a reload must not reset the fifteen-minute stall clock or the thirty-minute
-- notice spacing. The approved count is the last successful approval scan, so
-- a failed scan still knows whether approved work was waiting. A corrupt or
-- partial file starts an empty clock.
local function load_state(root)
  local decoded = read_json(root .. "/housekeeping.json")
  if type(decoded) ~= "table" then return { parked = false } end
  return {
    last_working_at = tonumber(decoded.last_working_at) or nil,
    last_notice_at = tonumber(decoded.last_notice_at) or nil,
    parked = decoded.parked == true,
    approved = tonumber(decoded.approved) or nil,
  }
end

local function save_state(root, state)
  local ok, body = pcall(maki.json.encode, state)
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

-- The tree is walked once per tick at most: M.tree's cache absorbs the rest.
-- The walk is local reads, so no git, gh, or network call sits on this path.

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
  -- One tree cache per setup: the pane reads status.json, never this cache, so
  -- a redraw and a tick never multiply the walk. A reload starts fresh.
  local tree_cache = {}
  local clock = load_state(root)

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
    local tree = M.tree(state_repo, { cache = tree_cache })
    -- The snapshot may read the pane table while a pause lands; check again
    -- before the tree walk's result is published.
    if M.paused(root) then
      polling = false
      return
    end
    local now = os.time()
    local notice, _, next_clock = M.publish({
      workers = snap.workers,
      reported = snap.reported,
      cap = cap,
      tree = tree,
      root = root,
      session = host,
      now = now,
      state = clock,
    })
    polling = false
    if not notice then
      clock = next_clock
      save_state(root, clock)
      return
    end
    local sent, nerr = maki.session.notify("[housekeeping]\n" .. notice, {
      session = session,
      wake = true,
      display = M.display(notice),
    })
    if not sent then
      maki.log.warn("housekeeping: notify: " .. tostring(nerr))
      -- Keep the old stamp and park flag so a failed notice is retried; the
      -- working clock and the fresh approved count still advance.
      clock = {
        last_working_at = next_clock.last_working_at,
        last_notice_at = clock.last_notice_at,
        parked = clock.parked,
        approved = next_clock.approved,
      }
      save_state(root, clock)
      return
    end
    clock = next_clock
    save_state(root, clock)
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
