-- The panel's state. A row is one maki session: its presence record names the
-- pane it lives in, the dispatch mapping adds the run behind it, and Zellij
-- attention says what it is doing. Without presence records the panel falls
-- back to the dispatch mappings alone, which is what it rendered before every
-- session registered itself.
--
-- Nothing here asks the model for anything: the panel is a projection.
local M = {}

local RANK = {
  NeedsYou = 0,
  Failed = 1,
  Stopped = 2,
  Idle = 3,
  NewOutput = 4,
  Working = 5,
  Done = 6,
  Quiet = 7,
}

local ICON = {
  NeedsYou = "!",
  Failed = "x",
  Stopped = "o",
  Idle = ".",
  NewOutput = "*",
  Working = ">",
  Done = "v",
  Quiet = ".",
}

-- A collect races the pane's own teardown and the presence record's last
-- heartbeat, so it waits until both have had time to disappear.
M.COLLECT_AFTER_S = 30

-- Presence writes the status in maki's spelling; the panel keeps its own.
local STATUS = {
  needs_input = "NeedsYou",
  working = "Working",
  idle = "Idle",
}

function M.rank(state)
  return RANK[state] or 9
end

local function repo_of(cwd)
  if not cwd then return "" end
  return (cwd:gsub("/%.worktrees/.*$", ""):match("([^/]+)$")) or ""
end

-- Presence records a pane as "terminal_3"; Zellij's own listing gives 3.
local function pane_key(value)
  if value == nil then return nil end
  return (tostring(value):gsub("^terminal_", ""))
end

-- A tree that failed or finished is the pane's own verdict on the work, so it
-- outranks the session status the presence record repeats.
local function state_of(status, attention)
  local signal = attention and attention.status
  if signal == "Failed" or signal == "Done" then return signal end
  if type(status) == "string" and STATUS[status] then return STATUS[status] end
  return "Idle"
end

local function index_panes(panes)
  local by_pane = {}
  for _, pane in ipairs(panes or {}) do
    if not pane.is_plugin then
      by_pane[pane_key(pane.id)] = pane
    end
  end
  return by_pane
end

local function index_mappings(workers)
  local by_id = {}
  for _, worker in ipairs(workers or {}) do
    by_id[worker.id] = worker
  end
  return by_id
end

-- One row per session. The mapping only adds run/task: a session the panel
-- never dispatched is still a row.
local function session_rows(opts, by_pane, mappings)
  local rows = {}
  for _, session in ipairs(opts.sessions) do
    local pane = session.pane and by_pane[pane_key(session.pane)] or nil
    local mapping = mappings[session.id] or {}
    local attention = pane and pane.attention or nil
    local cwd = (pane and pane.pane_cwd) or session.cwd
    local title = session.title
    if type(title) ~= "string" or title == "" then
      title = (pane and pane.title) or session.id
    end
    rows[#rows + 1] = {
      id = session.id,
      -- A Zellij tab names itself after its active pane, so stacked panes all
      -- wear the tab's name. The session's title is the pane's own name.
      title = title,
      cwd = cwd,
      pane = pane and tostring(pane.id) or nil,
      tab = pane and pane.tab_name or nil,
      state = state_of(session.status, attention),
      text = (attention and attention.text) or "",
      seen = (attention and attention.seen) or false,
      repo = repo_of(cwd),
      unread = (opts.unread or {})[session.id] or 0,
      verdict = (opts.verdict or {})[session.id],
      run = type(mapping.run) == "string" and mapping.run or nil,
      task = type(mapping.task) == "string" and mapping.task or nil,
      known = session.pane ~= nil,
      resumable = session.resumable == true,
    }
  end
  return rows
end

-- One row per dispatch mapping, joined on the pane id it recorded: Zellij
-- rewrites a tab's name to its pane's title, so the name is a label, never an
-- identity.
local function worker_rows(opts, by_pane)
  local rows = {}
  for _, worker in ipairs(opts.workers or {}) do
    local run = type(worker.run) == "string" and worker.run or nil
    local task = type(worker.task) == "string" and worker.task or nil
    local pane = worker.pane and by_pane[pane_key(worker.pane)] or nil
    local attention = pane and pane.attention or nil
    local state = "Stopped"
    if pane then
      state = (attention and attention.status) or "Quiet"
    end
    local tab = worker.tab or (pane and pane.tab_name) or worker.id
    rows[#rows + 1] = {
      id = worker.id,
      title = tab,
      tab = tab,
      cwd = (pane and pane.pane_cwd) or worker.cwd,
      run = run,
      task = task,
      pane = pane and tostring(pane.id) or nil,
      known = type(worker.pane) == "string" and worker.pane ~= "" or nil,
      state = state,
      text = (attention and attention.text) or "",
      seen = (attention and attention.seen) or false,
      repo = repo_of(pane and pane.pane_cwd),
      unread = (opts.unread or {})[worker.id] or 0,
      verdict = (opts.verdict or {})[worker.id],
      resumable = worker.resumable == true,
    }
  end
  return rows
end

-- {sessions} = presence records, {workers} = {{id, run, task, tab, pane}},
-- {panes} = zellij list-panes entries, {unread} = {[id] = n},
-- {verdict} = {[id] = "green"|"red"}.
function M.rows(opts)
  opts = opts or {}
  local by_pane = index_panes(opts.panes)
  local rows
  if opts.sessions and #opts.sessions > 0 then
    rows = session_rows(opts, by_pane, index_mappings(opts.workers))
  else
    rows = worker_rows(opts, by_pane)
  end

  table.sort(rows, function(a, b)
    local ra, rb = M.rank(a.state), M.rank(b.state)
    if ra ~= rb then return ra < rb end
    return a.title < b.title
  end)
  return rows
end

-- Collecting destroys the worktree and branch a run used, so it waits for a
-- mapping with a run and task whose pane and presence record are both gone,
-- and whose last write is old enough that neither is merely late.
-- {run, task, live, present, updated_at, now}
function M.collect_ready(spec)
  spec = spec or {}
  if type(spec.run) ~= "string" or spec.run == "" then return false end
  if type(spec.task) ~= "string" or spec.task == "" then return false end
  if spec.live then return false end
  if spec.present then return false end
  local now = tonumber(spec.now) or os.time()
  local last = tonumber(spec.updated_at) or 0
  return now - last > M.COLLECT_AFTER_S
end

function M.label(row)
  local out = string.format("%s %s", ICON[row.state] or "?", row.title)
  if row.repo ~= "" then out = out .. " " .. row.repo end
  if row.unread > 0 then out = out .. " [" .. row.unread .. "]" end
  if row.verdict then out = out .. " (" .. row.verdict .. ")" end
  return out
end

function M.lines(rows)
  local out = {}
  for _, row in ipairs(rows) do
    out[#out + 1] = M.label(row)
  end
  return out
end

return M
