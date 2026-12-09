-- The factory pause marker: one file whose existence alone stops new lanes and
-- the digest. The orchestrator's maki flips it; readers check it at the point
-- of use, so a /reload or a reboot cannot lose the pause. The same tool can
-- drain: wait for each live lane's TurnEnd, park its work as a wip commit and
-- a brief, then close only the pane the lane's own records confirm.

local M = {}

-- Existence is the authority; the contents only have to be whole JSON.
local BODY = "{}\n"

-- A bounded drain: a lane still working after ten minutes is cut, because the
-- end of the day is not worth waiting on an unbounded turn.
M.DRAIN_TIMEOUT_MS = 10 * 60 * 1000
M.DRAIN_POLL_MS = 1000
M.DRAIN_GRACE_MS = 2000

-- Queued to every live lane before the drain waits, through the same inbox
-- path send_message uses: a running lane gets a chance to stop on its own.
M.WRAP_UP = "The factory is pausing: wrap up now. Finish only the current step,"
  .. " commit your work, report to the orchestrator, and stop. Do not start new"
  .. " work."

-- Attention statuses that still mean a turn is running. Everything else is a
-- safe point: idle/done, a question, or a failed turn all mean no more output
-- is coming without the human.
local WORKING = { Working = true, NewOutput = true }

function M.root()
  local state = maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  return state .. "/agents"
end

function M.marker(root)
  return (root or M.root()) .. "/paused.json"
end

function M.parked_dir(root)
  return (root or M.root()) .. "/parked"
end

function M.io()
  return {
    read = function(path) return maki.fs.read(path) end,
    write = function(path, text) return maki.fs.atomic_write(path, text) end,
    rm = function(path, opts) return maki.fs.rm(path, opts or { force = true }) end,
    mkdir = function(path, opts) return maki.fs.mkdir(path, opts or { parents = true }) end,
    dir = function(path) return maki.fs.dir(path) end,
  }
end

-- {root}, {marker} and {io} pin the tree and the host calls for the spec.
function M.paused(opts)
  opts = opts or {}
  local marker = opts.marker or M.marker(opts.root)
  local io = opts.io or M.io()
  return io.read(marker) ~= nil
end

-- Writing is idempotent: a marker already there is left untouched, so a pause
-- racing a reload still leaves exactly one whole file.
function M.pause(opts)
  opts = opts or {}
  local root = opts.root or M.root()
  local marker = opts.marker or M.marker(root)
  local io = opts.io or M.io()
  if io.read(marker) ~= nil then return marker, false end
  local made, mkdir_err = io.mkdir(root, { parents = true })
  if not made then return nil, mkdir_err end
  local wrote, write_err = io.write(marker, BODY)
  if not wrote then return nil, write_err end
  return marker, true
end

-- Removing the marker is the whole resume until the drain lands; a missing
-- marker is already running, not an error.
function M.resume(opts)
  opts = opts or {}
  local marker = opts.marker or M.marker(opts.root)
  local io = opts.io or M.io()
  if io.read(marker) == nil then return marker, false end
  local removed, rm_err = io.rm(marker)
  if not removed then return nil, rm_err end
  return marker, true
end

local function trim(text)
  return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- list-panes spells a pane `terminal_80`; the records compare the bare number.
function M.normalize_pane(pane)
  return (tostring(pane or ""):gsub("^terminal_", ""))
end

function M.valid_name(name)
  return type(name) == "string" and name:match("^[A-Za-z0-9][A-Za-z0-9._-]*$") ~= nil
end

-- A lane's own name is the only thing that may become a file under parked/.
function M.inside(path, root)
  if type(path) ~= "string" or type(root) ~= "string" then return false end
  local base = root:gsub("(.)/+$", "%1")
  return path == base or path:sub(1, #base + 1) == base .. "/"
end

function M.resting(status)
  if status == nil then return true end
  return WORKING[tostring(status)] ~= true
end

-- `git status --porcelain` lines: the path starts at column four, and a rename
-- names its destination after the arrow. Quotes are git's own escaping for
-- paths with spaces or control characters.
function M.touched(porcelain)
  local out = {}
  for line in tostring(porcelain or ""):gmatch("[^\n]+") do
    if #line > 3 then
      local path = line:sub(4)
      local renamed = path:match("^.+ %-> (.+)$")
      if renamed then path = renamed end
      path = path:gsub('^"(.*)"$', "%1")
      if path ~= "" then out[#out + 1] = path end
    end
  end
  return out
end

-- task.toml is a flat contract of strings, numbers and booleans. Only the
-- worktree/base/gate keys matter here, but reading the whole file keeps a
-- future field from looking like a parse failure.
function M.parse_contract(text)
  local out = {}
  for line in tostring(text or ""):gmatch("[^\n]+") do
    local key, value = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
    if key and value ~= "" then
      if value:sub(1, 1) == '"' and value:sub(-1) == '"' then
        local inner = value:sub(2, -2)
        inner = inner:gsub('\\"', '"'):gsub("\\\\", "\\")
        out[key] = inner
      elseif value == "true" then
        out[key] = true
      elseif value == "false" then
        out[key] = false
      else
        out[key] = tonumber(value) or value
      end
    end
  end
  return out
end

-- The next step is derived so a drain stays non-interactive. Every branch ends
-- with the one command that reopens the lane; collect would otherwise run its
-- gate on a parked worktree.
function M.next_step(info)
  local id = tostring(info.id)
  local tail = "resume with agents-session " .. id
  if info.worktree then
    tail = tail .. "; do not re-dispatch: the worktree is still the lane's"
  end
  if info.question then
    return "answer the question in " .. tostring(info.inbox) .. ", then " .. tail
  end
  local touched = info.touched or {}
  if #touched > 0 then
    return string.format(
      "commit or discard the %d uncommitted paths in the worktree, then %s",
      #touched,
      tail
    )
  end
  if info.head and info.base and info.head ~= info.base then
    return string.format("review %s..%s and land or continue, then %s", info.base, info.head, tail)
  end
  if info.worktree then
    return "resume with agents-session " .. id
      .. " and restate the goal; do not re-dispatch: the worktree is still the lane's"
  end
  return "resume with agents-session " .. id .. " and restate the goal"
end

local ESCAPES = {
  ['"'] = '\\"',
  ["\\"] = "\\\\",
  ["\b"] = "\\b",
  ["\f"] = "\\f",
  ["\n"] = "\\n",
  ["\r"] = "\\r",
  ["\t"] = "\\t",
}

local function json_string(value)
  return '"' .. tostring(value):gsub('[%z\1-\31\\"]', function(char)
    return ESCAPES[char] or string.format("\\u%04x", char:byte())
  end) .. '"'
end

local function json_value(value)
  if value == nil then return "null" end
  if type(value) == "boolean" then return tostring(value) end
  if type(value) == "number" then return string.format("%d", math.floor(value)) end
  if type(value) == "table" then
    local parts = {}
    for _, item in ipairs(value) do parts[#parts + 1] = json_string(item) end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  return json_string(value)
end

local BRIEF_KEYS = {
  "lane", "session", "parked_at", "worktree", "branch", "head", "base",
  "status", "uncommitted", "touched", "gate", "next",
}

function M.brief(info)
  local parts = {}
  for _, key in ipairs(BRIEF_KEYS) do
    parts[#parts + 1] = json_string(key) .. ":" .. json_value(info[key])
  end
  return "{" .. table.concat(parts, ",") .. "}\n"
end

-- One lane per entry, settled in place as the drain runs: an external cancel
-- leaves the last whole write as the durable truth, since no return is reached.
local function drain_body(progress)
  local lanes = {}
  for _, lane in ipairs(progress.lanes) do
    local parts = {
      json_string("name") .. ":" .. json_value(lane.name),
      json_string("id") .. ":" .. json_value(lane.id),
      json_string("state") .. ":" .. json_value(lane.state),
    }
    if lane.brief then
      parts[#parts + 1] = json_string("brief") .. ":" .. json_value(lane.brief)
    end
    if lane.error then
      parts[#parts + 1] = json_string("error") .. ":" .. json_value(lane.error)
    end
    lanes[#lanes + 1] = "{" .. table.concat(parts, ",") .. "}"
  end
  local parts = {
    json_string("ok") .. ":" .. json_value(progress.ok),
    json_string("complete") .. ":" .. json_value(progress.complete),
    json_string("start") .. ":" .. json_value(progress.start),
    json_string("updated") .. ":" .. json_value(progress.updated),
    json_string("lanes") .. ":[" .. table.concat(lanes, ",") .. "]",
  }
  if progress.still_working then
    parts[#parts + 1] = json_string("still_working") .. ":"
      .. json_value(progress.still_working)
  end
  if progress.failed then
    parts[#parts + 1] = json_string("failed") .. ":" .. json_value(progress.failed)
  end
  if progress.lines then
    parts[#parts + 1] = json_string("lines") .. ":" .. json_value(progress.lines)
  end
  return "{" .. table.concat(parts, ",") .. "}\n"
end

local function shell_quote(word)
  return "'" .. tostring(word):gsub("'", "'\\''") .. "'"
end

local function host_run(argv, opts)
  local words = {}
  for index, word in ipairs(argv) do words[index] = shell_quote(word) end
  local id, start_err = maki.fn.jobstart(table.concat(words, " "), {
    cwd = opts and opts.cwd,
  })
  if not id then return nil, tostring(start_err) end
  local result, wait_err = maki.fn.jobwait(id, (opts and opts.timeout_ms) or 30000)
  if not result then return nil, "timed out: " .. tostring(wait_err) end
  local stdout = result.stdout
  if type(stdout) == "table" then stdout = table.concat(stdout, "\n") end
  local stderr = result.stderr
  if type(stderr) == "table" then stderr = table.concat(stderr, "\n") end
  return {
    stdout = stdout or "",
    stderr = stderr or "",
    exit_code = result.exit_code or 0,
  }
end

local function host_sleep(ms)
  if not ms or ms <= 0 then return end
  local id = maki.fn.jobstart(string.format("sleep %.3f", ms / 1000))
  if id then maki.fn.jobwait(id, ms + 5000) end
end

local function host_now()
  local sec, usec = maki.uv.gettimeofday()
  return sec * 1000 + math.floor((usec or 0) / 1000)
end

local function host_list_panes(host)
  if type(host) ~= "string" or host == "" then return nil, "no zellij session" end
  local result, err = host_run(
    { "zellij", "--session", host, "action", "list-panes", "-j" },
    { timeout_ms = 5000 }
  )
  if not result then return nil, "list-panes could not start: " .. tostring(err) end
  if result.exit_code ~= 0 then
    return nil, "list-panes exited " .. tostring(result.exit_code)
  end
  local ok, panes = pcall(maki.json.decode, result.stdout)
  if not ok or type(panes) ~= "table" then return nil, "bad pane JSON" end
  return panes
end

local function host_pids()
  local entries = maki.fs.dir("/proc")
  local out = {}
  for _, entry in ipairs(entries or {}) do
    local pid = tonumber(entry[1])
    if pid then out[#out + 1] = pid end
  end
  return out
end

local function host_cwd(pid)
  local result = host_run({ "readlink", "/proc/" .. tostring(pid) .. "/cwd" }, { timeout_ms = 2000 })
  if not result or result.exit_code ~= 0 then return nil end
  local path = trim(result.stdout)
  if path == "" then return nil end
  return path
end

local function host_self_pid()
  local raw = maki.fs.read("/proc/self/stat")
  return raw and tonumber(raw:match("^(%d+)")) or nil
end

local function host_ancestors(pid)
  local out, seen = {}, {}
  pid = tonumber(pid)
  while pid and pid > 1 and not seen[pid] do
    seen[pid] = true
    local raw = maki.fs.read("/proc/" .. pid .. "/stat")
    if not raw then break end
    local rest = raw:match("%)%s+(.*)$")
    local parent = rest and tonumber(rest:match("^%S+%s+(%d+)"))
    if not parent or parent == pid then break end
    out[#out + 1] = parent
    pid = parent
  end
  return out
end

local function host_kill(pid, signal)
  host_run({ "kill", "-" .. signal, tostring(pid) }, { timeout_ms = 2000 })
end

-- Every host call is overridable so the drain can run against a fake clock,
-- fake pane table and fake process tree outside maki.
function M.system(opts)
  local given = (opts and opts.ops) or {}
  return {
    list_panes = given.list_panes or host_list_panes,
    run = given.run or host_run,
    now = given.now or host_now,
    sleep = given.sleep or host_sleep,
    pids = given.pids or host_pids,
    cwd = given.cwd or host_cwd,
    self_pid = given.self_pid or host_self_pid,
    ancestors = given.ancestors or host_ancestors,
    kill = given.kill or host_kill,
  }
end

local function decode(io, path)
  local raw = io.read(path)
  if type(raw) ~= "string" then return nil end
  local ok, value = pcall(maki.json.decode, raw)
  if ok and type(value) == "table" then return value end
  return nil
end

-- The drain writes <root>/drain/<start>.json as each lane settles; a cancel
-- tears the coroutine down before it can return, so the newest whole file is
-- the only record of what actually happened.
local SETTLED = { parked = true, gone = true, failed = true }

local function names_in(lanes, wanted)
  local names = {}
  for _, lane in ipairs(lanes) do
    if type(lane) == "table" and lane.state == wanted then
      names[#names + 1] = tostring(lane.name or lane.id)
    end
  end
  return table.concat(names, ", ")
end

-- An incomplete file never gets still_working written, so its lanes left in
-- state "working" are the ones the cancel caught mid-turn.
local function still_names(progress)
  local lanes = progress.lanes or {}
  if type(progress.still_working) == "table" then
    return table.concat(progress.still_working, ", ")
  end
  local names = {}
  for _, lane in ipairs(lanes) do
    if type(lane) == "table" and not SETTLED[lane.state] then
      names[#names + 1] = tostring(lane.name or lane.id)
    end
  end
  return table.concat(names, ", ")
end

local function drain_line(progress)
  return string.format(
    "last drain started %s (%s): parked [%s]; gone [%s]; failed [%s]; still working [%s]",
    tostring(progress.start or "?"),
    progress.complete and "complete" or "incomplete",
    names_in(progress.lanes or {}, "parked"),
    names_in(progress.lanes or {}, "gone"),
    names_in(progress.lanes or {}, "failed"),
    still_names(progress)
  )
end

-- Best-effort by design: the report is a convenience for the human, so a
-- missing, empty or unreadable drain dir returns a reason instead of raising.
function M.drain_report(opts)
  opts = opts or {}
  local root = opts.root or M.root()
  local io = opts.io or M.io()
  local dir = root .. "/drain"
  local listed, entries = pcall(io.dir, dir)
  if not listed then
    return nil, "could not list " .. dir .. ": " .. tostring(entries)
  end
  local list = type(entries) == "table" and entries or {}
  local newest
  for _, entry in ipairs(list) do
    local file = type(entry) == "table" and entry[1] or nil
    local stamp = type(file) == "string" and file:match("^(%d+)%.json$") or nil
    if stamp and (entry[2] == nil or entry[2] == "file") then
      local start = tonumber(stamp)
      if not newest or start > newest.start then
        newest = { start = start, path = dir .. "/" .. file }
      end
    end
  end
  if not newest then return nil, "no drain reports under " .. dir end
  local progress = decode(io, newest.path)
  if not progress then return nil, "could not decode " .. newest.path end
  if type(progress.lanes) ~= "table" then
    return nil, newest.path .. " has no lanes"
  end
  return drain_line(progress)
end

-- One lane per workers/<id>.json: the dispatch record names the pane and the
-- run, the presence record supplies the session and cwd, and the task contract
-- supplies the worktree/base/gate for a gated lane.
function M.load_lanes(opts)
  opts = opts or {}
  local root = opts.root or M.root()
  local io = opts.io or M.io()
  local lanes = {}
  local entries = io.dir(root .. "/workers") or {}
  for _, entry in ipairs(entries) do
    local file, kind = entry[1], entry[2]
    if kind == "file" and file:match("%.json$") then
      local id = file:match("^(.*)%.json$")
      local record = decode(io, root .. "/workers/" .. file)
      if record and id and id ~= "" and M.valid_name(record.name) then
        local lane = {
          id = id,
          name = record.name,
          pane = M.normalize_pane(record.pane),
        }
        local presence = decode(io, root .. "/sessions/" .. id .. ".json")
        if presence then
          lane.presence_session = presence.zellij_session
          lane.presence_pane = M.normalize_pane(presence.pane)
          lane.cwd = presence.cwd
        end
        if type(record.run) == "string" and type(record.task) == "string" then          local task_dir = root .. "/runs/" .. record.run .. "/tasks/" .. record.task
          local contract = M.parse_contract(io.read(task_dir .. "/task.toml") or "")
          lane.task_dir = task_dir
          lane.status = trim(io.read(task_dir .. "/status") or "")
          lane.question = io.read(task_dir .. "/inbox/orchestrator.json") ~= nil
          if contract.worktree then
            lane.worktree = contract.worktree
            lane.base = contract.base
            lane.gate = contract.gate
          end
        end
        lanes[#lanes + 1] = lane
      end
    end
  end
  table.sort(lanes, function(a, b) return (a.name or a.id) < (b.name or b.id) end)
  return lanes
end

local function live_row(panes, pane)
  local wanted = M.normalize_pane(pane)
  for _, row in ipairs(panes or {}) do
    if type(row) == "table" and not row.is_plugin and not row.exited
      and M.normalize_pane(row.id) == wanted then
      return row
    end
  end
  return nil
end

-- Pane numbers are reused across a Zellij restart, so a live row is not enough:
-- the lane's own presence record must name the same pane and the host session.
-- Dispatch writes the worker record first and the presence record a few seconds
-- later, so inside that window a live row running a turn IS the lane; dropping it
-- would let a drain report success while never parking a lane it had just started.
function M.owned(lane, row, host)
  if not row then return false, "pane gone" end
  if type(host) ~= "string" or host == "" then return false, "no zellij session" end
  if lane.presence_session == nil then
    local attention = row.attention
    local status = type(attention) == "table" and attention.status or nil
    if status == "Working" or status == "NewOutput" then return true end
    return false, "no presence record and the pane is resting"
  end
  if lane.presence_session ~= host then
    return false, "presence names session " .. tostring(lane.presence_session)
  end
  if M.normalize_pane(lane.presence_pane or "") ~= M.normalize_pane(lane.pane or "") then
    return false, "presence names pane " .. tostring(lane.presence_pane)
  end
  return true
end

local function attention_status(row)
  local attention = row and row.attention
  return type(attention) == "table" and attention.status or nil
end

-- Wait until every lane that started Working reaches a safe point, bounded by
-- one shared deadline so a single stuck turn cannot hold the drain past ten
-- minutes. {on_rest(lane, panes)} runs the moment that lane settles, so a fast
-- lane is parked without waiting on a slow one; lanes still working at the
-- deadline are handed over too, because the deadline is the cut. A pane that
-- disappears counts as resting: its lane is already gone. A list-panes failure
-- names the lanes still pending so the caller can report partial progress.
function M.wait(lanes, opts)
  opts = opts or {}
  lanes = lanes or {}
  local ops = opts.ops_resolved or M.system(opts)
  local timeout = opts.timeout_ms or M.DRAIN_TIMEOUT_MS
  local poll = opts.poll_ms or M.DRAIN_POLL_MS
  local on_rest = opts.on_rest
  local panes = opts.panes
  if panes == nil then
    local err
    panes, err = ops.list_panes(opts.host)
    if not panes then return nil, err, lanes end
  end
  local now = ops.now()
  local deadline = now + timeout
  local pending = {}
  for _, lane in ipairs(lanes) do
    local row = live_row(panes, lane.pane)
    if row and M.owned(lane, row, opts.host)
      and not M.resting(attention_status(row)) then
      pending[lane.id] = lane
    end
  end
  for _, lane in ipairs(lanes) do
    if not pending[lane.id] and on_rest then on_rest(lane, panes) end
  end
  while next(pending) ~= nil do
    now = ops.now()
    if now >= deadline then break end
    ops.sleep(math.min(poll, deadline - now))
    local next_panes, err = ops.list_panes(opts.host)
    if not next_panes then
      local still = {}
      for _, lane in ipairs(lanes) do
        if pending[lane.id] then still[#still + 1] = lane end
      end
      return nil, err, still
    end
    panes = next_panes
    for _, lane in ipairs(lanes) do
      if pending[lane.id] then
        local row = live_row(panes, lane.pane)
        if not row or not M.owned(lane, row, opts.host)
          or M.resting(attention_status(row)) then
          pending[lane.id] = nil
          if on_rest then on_rest(lane, panes) end
        end
      end
    end
  end
  for _, lane in ipairs(lanes) do
    if pending[lane.id] then
      pending[lane.id] = nil
      if on_rest then on_rest(lane, panes) end
    end
  end
  return panes
end

-- Terminate every process whose cwd is inside the worktree, but never the
-- drain's own process or its ancestors. SIGTERM first, then SIGKILL for what
-- outlives the grace period; an unreadable cwd is not a survivor.
function M.reap(worktree, opts)
  opts = opts or {}
  local ops = opts.ops_resolved or M.system(opts)
  local grace = opts.grace_ms or M.DRAIN_GRACE_MS
  local self_pid = ops.self_pid
  if type(self_pid) == "function" then self_pid = self_pid() end
  self_pid = tonumber(self_pid)
  local excluded = {}
  if self_pid then excluded[self_pid] = true end
  local ancestors = ops.ancestors
  if type(ancestors) == "function" and self_pid then
    for _, pid in ipairs(ancestors(self_pid) or {}) do
      local number = tonumber(pid)
      if number then excluded[number] = true end
    end
  elseif type(ancestors) == "table" then
    for _, pid in ipairs(ancestors) do
      local number = tonumber(pid)
      if number then excluded[number] = true end
    end
  end
  local targets = {}
  for _, pid in ipairs(ops.pids() or {}) do
    local number = tonumber(pid)
    if number and not excluded[number] and M.inside(ops.cwd(number), worktree) then
      targets[#targets + 1] = number
    end
  end
  for _, pid in ipairs(targets) do ops.kill(pid, "TERM") end
  if #targets > 0 then ops.sleep(grace) end
  local survivors = {}
  for _, pid in ipairs(targets) do
    if M.inside(ops.cwd(pid), worktree) then survivors[#survivors + 1] = pid end
  end
  for _, pid in ipairs(survivors) do ops.kill(pid, "KILL") end
  return #targets, #survivors, targets
end

-- Park one lane. The brief is written as a claim, the pane is closed only after
-- ownership is confirmed, and the claim is renamed only after the close, so a
-- drain killed midway leaves a collectable lane rather than a skipped one.
function M.park_lane(lane, ctx)
  local name = lane.name
  if not M.valid_name(name) then
    return { failed = true, error = "invalid lane name: " .. tostring(name) }
  end
  local row = live_row(ctx.panes, lane.pane)
  if not row then
    local reaped, survivors = 0, 0
    if lane.worktree then
      reaped, survivors = M.reap(lane.worktree, {
        ops_resolved = ctx.ops,
        grace_ms = ctx.grace_ms,
      })
    end
    return { gone = true, reaped = reaped, survivors = survivors }
  end
  local owned, why = M.owned(lane, row, ctx.host)
  if not owned then
    return { failed = true, error = "unconfirmed pane: " .. tostring(why) }
  end

  local touched, head, branch = {}, lane.head, lane.branch
  if lane.worktree then
    local worktree = lane.worktree
    local status, status_err = ctx.ops.run({ "git", "-C", worktree, "status", "--porcelain" })
    if not status or status.exit_code ~= 0 then
      return {
        failed = true,
        error = "git status failed: " .. tostring(status_err or (status and status.stderr) or "no result"),
      }
    end
    touched = M.touched(status.stdout)
    if #touched > 0 then
      local added, add_err = ctx.ops.run({ "git", "-C", worktree, "add", "-A" })
      if not added or added.exit_code ~= 0 then
        return {
          failed = true,
          error = "git add failed: " .. tostring(add_err or (added and added.stderr) or "no result"),
        }
      end
      local committed, commit_err = ctx.ops.run({
        "git", "-C", worktree, "commit", "-m", "wip(" .. name .. "): parked at EOD",
      })
      if not committed or committed.exit_code ~= 0 then
        return {
          failed = true,
          error = "git commit failed: "
            .. tostring(commit_err or (committed and committed.stderr) or "no result"),
        }
      end
    end
    local rev, rev_err = ctx.ops.run({ "git", "-C", worktree, "rev-parse", "HEAD" })
    if rev and rev.exit_code == 0 then head = trim(rev.stdout) end
    local named, named_err = ctx.ops.run({
      "git", "-C", worktree, "rev-parse", "--abbrev-ref", "HEAD",
    })
    if named and named.exit_code == 0 then branch = trim(named.stdout) end
    if not head then
      return { failed = true, error = "rev-parse HEAD failed: " .. tostring(rev_err or "no result") }
    end
  end

  local info = {
    lane = name,
    session = lane.id,
    parked_at = math.floor(ctx.ops.now() / 1000),
    worktree = lane.worktree,
    branch = branch,
    head = head,
    base = lane.base,
    status = lane.status,
    uncommitted = #touched,
    touched = touched,
    gate = lane.gate,
    question = lane.question,
    inbox = lane.task_dir and (lane.task_dir .. "/inbox/orchestrator.json") or nil,
  }
  info.next = M.next_step(info)
  local body = M.brief(info)
  local claim = ctx.parked_dir .. "/" .. name .. ".claim"
  local final = ctx.parked_dir .. "/" .. name .. ".json"
  local wrote, write_err = ctx.io.write(claim, body)
  if not wrote then
    return { failed = true, error = "could not write brief: " .. tostring(write_err) }
  end
  local closed, close_err = ctx.ops.run({
    "zellij", "--session", ctx.host, "action", "close-pane",
    "--pane-id", "terminal_" .. M.normalize_pane(lane.pane),
  })
  if not closed or closed.exit_code ~= 0 then
    ctx.io.rm(claim, { force = true })
    return {
      failed = true,
      error = "close-pane failed: " .. tostring(close_err or (closed and closed.stderr) or "no result"),
    }
  end
  local finished, finish_err = ctx.io.write(final, body)
  ctx.io.rm(claim, { force = true })
  if not finished then
    return { failed = true, error = "could not finish brief: " .. tostring(finish_err) }
  end

  local reaped, survivors = 0, 0
  if lane.worktree then
    reaped, survivors = M.reap(lane.worktree, {
      ops_resolved = ctx.ops,
      grace_ms = ctx.grace_ms,
    })
  end
  return { parked = true, head = head, touched = touched, reaped = reaped, survivors = survivors }
end

-- The drain queues through inbox.enqueue, the same on-disk queue send_message
-- writes: factory loads before inbox, so the require has to stay lazy.
local function inbox_enqueue(message)
  local ok, inbox = pcall(require, "inbox")
  if not ok or type(inbox) ~= "table" or type(inbox.enqueue) ~= "function" then
    return nil, "inbox unavailable: " .. tostring(inbox)
  end
  return inbox.enqueue(message)
end

-- Drain every lane in name order, parking each as it settles. A wrap-up message
-- goes to every live lane first. A missing pane reaps and reports without a
-- brief; an unconfirmed pane is never closed; a list-panes failure closes
-- nothing at all because the board is unknown. One lane's failure is recorded
-- and the rest continue; a throw or cancellation mid-drain returns the lanes
-- parked so far alongside which are still working and which failed.
function M.drain(opts)
  opts = opts or {}
  local root = opts.root or M.root()
  local io = opts.io or M.io()
  local ops = opts.ops_resolved or M.system(opts)
  local host = opts.host
  if host == nil then host = maki.uv.os_getenv("ZELLIJ_SESSION_NAME") end
  local lanes = opts.lanes or M.load_lanes({ root = root, io = io })
  local result = {
    ok = true, parked = {}, gone = {}, failed = {}, reaped = {},
    still_working = {}, lines = {},
  }
  local settled = {}
  local parked_dir = M.parked_dir(root)

  -- Seeded before any waiting, then rewritten as each lane settles: an external
  -- cancel tears the coroutine down without a return, so only these writes last.
  local start = math.floor(ops.now() / 1000)
  local progress = {
    ok = true, complete = false, start = start, updated = start, lanes = {},
  }
  local progress_by_id = {}
  for _, lane in ipairs(lanes) do
    local entry = { name = lane.name, id = lane.id, state = "working" }
    progress.lanes[#progress.lanes + 1] = entry
    progress_by_id[lane.id] = entry
  end
  local drain_dir = root .. "/drain"
  local drain_path = drain_dir .. "/" .. tostring(start) .. ".json"

  -- Best-effort: a failed progress write must never abort the drain or a park.
  local function save_progress(complete)
    pcall(function()
      progress.updated = math.floor(ops.now() / 1000)
      progress.complete = complete
      progress.ok = result.ok
      if complete then
        progress.still_working = result.still_working
        local names = {}
        for _, entry in ipairs(result.failed) do names[#names + 1] = entry.lane end
        progress.failed = names
        progress.lines = result.lines
      end
      io.mkdir(drain_dir, { parents = true })
      io.write(drain_path, drain_body(progress))
    end)
  end
  save_progress(false)

  local function fail(line)
    result.ok = false
    result.lines[#result.lines + 1] = line
  end

  local function record(lane, outcome)
    settled[lane.id] = true
    if outcome.parked then
      result.parked[#result.parked + 1] = { name = lane.name, id = lane.id, head = outcome.head }
      result.lines[#result.lines + 1] = string.format(
        "parked %s (%s) %s", lane.name, lane.id, outcome.head or "no-head"
      )
    elseif outcome.gone then
      result.gone[#result.gone + 1] = lane.name
      result.lines[#result.lines + 1] = "already gone " .. lane.name
    else
      fail("failed " .. tostring(lane.name) .. ": " .. tostring(outcome.error))
      result.failed[#result.failed + 1] = { lane = lane.name, error = outcome.error }
    end
    if outcome.reaped and outcome.reaped > 0 then
      result.reaped[#result.reaped + 1] = {
        name = lane.name, count = outcome.reaped, survivors = outcome.survivors,
      }
      result.lines[#result.lines + 1] = string.format(
        "reaped %s: %d processes", lane.name, outcome.reaped
      )
    end
    if outcome.survivors and outcome.survivors > 0 then
      fail(string.format(
        "failed %s: %d processes survived SIGKILL", lane.name, outcome.survivors
      ))
    end
    local entry = progress_by_id[lane.id]
    if entry then
      if outcome.parked then
        entry.state = "parked"
        entry.brief = parked_dir .. "/" .. lane.name .. ".json"
      elseif outcome.gone then
        entry.state = "gone"
      else
        entry.state = "failed"
        entry.error = outcome.error
      end
    end
    save_progress(false)
  end

  local send = opts.enqueue or inbox_enqueue
  local ctx = {
    ops = ops,
    io = io,
    host = host,
    panes = nil,
    parked_dir = parked_dir,
    grace_ms = opts.grace_ms,
  }

  local function run()
    local panes, list_err = opts.panes, nil
    if panes == nil then panes, list_err = ops.list_panes(host) end
    if panes == nil then
      result.error = tostring(list_err)
      fail("failed drain: list-panes failed: " .. tostring(list_err))
      return
    end

    for _, lane in ipairs(lanes) do
      if live_row(panes, lane.pane) then
        local sent, path, send_err = pcall(send, {
          id = lane.id, text = M.WRAP_UP, from = opts.from or "factory",
        })
        local why
        if not sent then why = tostring(path) end
        if not sent or not path then
          if not why then why = tostring(send_err) end
          fail("failed " .. tostring(lane.name) .. ": could not queue wrap-up: " .. why)
          result.failed[#result.failed + 1] = {
            lane = lane.name, error = "could not queue wrap-up: " .. why,
          }
        end
      end
    end

    local made, mkdir_err = io.mkdir(ctx.parked_dir, { parents = true })
    if not made then
      result.error = tostring(mkdir_err)
      fail("failed drain: could not make " .. ctx.parked_dir .. ": " .. tostring(mkdir_err))
      return
    end

    ctx.panes = panes
    local waited, wait_err = M.wait(lanes, {
      ops_resolved = ops,
      host = host,
      panes = panes,
      timeout_ms = opts.timeout_ms,
      poll_ms = opts.poll_ms,
      on_rest = function(lane, current)
        ctx.panes = current or ctx.panes
        local ok, outcome = pcall(M.park_lane, lane, ctx)
        if not ok then outcome = { failed = true, error = tostring(outcome) } end
        record(lane, outcome)
      end,
    })
    if not waited then
      result.error = tostring(wait_err)
      fail("failed drain: list-panes failed while waiting: " .. tostring(wait_err))
    end
  end

  local ok, err = pcall(run)
  if not ok then
    result.error = tostring(err)
    fail("aborted drain: " .. tostring(err))
  end

  local still = {}
  for _, lane in ipairs(lanes) do
    if not settled[lane.id] then still[#still + 1] = lane.name end
  end
  result.still_working = still
  if result.error then
    local parked, failed = {}, {}
    for _, entry in ipairs(result.parked) do parked[#parked + 1] = entry.name end
    for _, entry in ipairs(result.failed) do failed[#failed + 1] = entry.lane end
    result.lines[#result.lines + 1] = string.format(
      "drain progress: parked [%s]; still working [%s]; failed [%s]",
      table.concat(parked, ", "), table.concat(still, ", "), table.concat(failed, ", ")
    )
  end
  if #lanes == 0 then result.lines[#result.lines + 1] = "no live lanes to drain" end
  save_progress(true)
  return result
end

-- A cancelled drain never returns, so the pause surface reads the newest
-- on-disk drain: that file names the lanes the cancel left settled.
local function last_drain_line()
  local line = M.drain_report()
  if line then return "\n" .. line end
  return ""
end

local function pause_tool(input)
  input = input or {}
  local marker, changed = M.pause()
  if not marker then
    return { is_error = true, llm_output = "could not pause: " .. tostring(changed) }
  end
  local prefix = changed and ("factory paused: " .. marker)
    or ("factory already paused: " .. marker)
  if not input.drain then return prefix .. last_drain_line() end
  local drained = M.drain()
  local text = prefix .. "\n" .. table.concat(drained.lines, "\n")
  if not drained.ok then return { is_error = true, llm_output = text } end
  return text
end

local function resume_tool(_input)
  local marker, changed = M.resume()
  if not marker then
    return { is_error = true, llm_output = "could not resume: " .. tostring(changed) }
  end
  if not changed then
    return "factory already running: " .. marker .. " is absent" .. last_drain_line()
  end
  return "factory resumed: removed " .. marker .. last_drain_line()
end

local TOOLS = {
  {
    name = "factory_pause",
    description = "Pause the factory: atomically write ~/.local/state/agents/paused.json. While it exists, agents-dispatch refuses new lanes and housekeeping sends no digest. Idempotent. Pass drain=true to also wait for each live lane's TurnEnd (bounded at 10 minutes), commit its uncommitted work as wip(<slug>): parked at EOD without running the gate, write ~/.local/state/agents/parked/<slug>.json, close only the lane's confirmed pane, and reap processes in its worktree. Without drain=true, reports the newest on-disk drain so a call after an interrupted drain names the lanes it settled.",
    schema = {
      type = "object",
      properties = {
        drain = { type = "boolean", description = "park every live lane before returning" },
      },
      additionalProperties = false,
    },
    -- The drain's own ten-minute cut bounds the call; the tool deadline has to
    -- outlive it, and 0 means "no deadline" (the agent's cut then applies).
    timeout = 900,
    handler = pause_tool,
  },
  {
    name = "factory_resume",
    description = "Resume the factory: remove ~/.local/state/agents/paused.json. Idempotent when the marker is already absent. Reports the newest on-disk drain when one exists.",
    schema = { type = "object", properties = {}, additionalProperties = false },
    handler = resume_tool,
  },
}

function M.setup()
  for _, tool in ipairs(TOOLS) do
    local ok, err = pcall(maki.api.register_tool, tool)
    if not ok then return nil, err end
  end
  return true
end

return M
