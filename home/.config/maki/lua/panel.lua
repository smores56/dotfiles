-- The worker panel's state. A worker is a mapping file; a row is its pane,
-- matched by the tab name the dispatch recorded; state is Zellij attention.
--
-- Nothing here asks the model for anything: the panel is a projection.
local M = {}

local RANK = {
  NeedsYou = 0,
  Failed = 1,
  Stopped = 2,
  NewOutput = 3,
  Working = 4,
  Done = 5,
  Quiet = 6,
}

local ICON = {
  NeedsYou = "!",
  Failed = "x",
  Stopped = "o",
  NewOutput = "*",
  Working = ">",
  Done = "v",
  Quiet = ".",
}

function M.rank(state)
  return RANK[state] or 9
end

local function repo_of(cwd)
  if not cwd then return "" end
  return (cwd:gsub("/%.worktrees/.*$", ""):match("([^/]+)$")) or ""
end

-- {workers} = {{id, run, task, tab}}, {panes} = zellij list-panes entries,
-- {unread} = {[id] = n}, {verdict} = {[id] = "green"|"red"}.
function M.rows(opts)
  local by_tab = {}
  for _, pane in ipairs(opts.panes or {}) do
    if not pane.is_plugin and pane.tab_name then
      by_tab[pane.tab_name] = pane
    end
  end

  local rows = {}
  for _, worker in ipairs(opts.workers or {}) do
    local pane = worker.tab and by_tab[worker.tab] or nil
    local attention = pane and pane.attention or nil
    local state = "Stopped"
    if pane then
      state = (attention and attention.status) or "Quiet"
    end
    rows[#rows + 1] = {
      id = worker.id,
      tab = worker.tab or worker.id,
      run = worker.run,
      task = worker.task,
      pane = pane and tostring(pane.id) or nil,
      state = state,
      text = (attention and attention.text) or "",
      seen = (attention and attention.seen) or false,
      repo = repo_of(pane and pane.pane_cwd),
      unread = (opts.unread or {})[worker.id] or 0,
      verdict = (opts.verdict or {})[worker.id],
    }
  end

  table.sort(rows, function(a, b)
    local ra, rb = M.rank(a.state), M.rank(b.state)
    if ra ~= rb then return ra < rb end
    return a.tab < b.tab
  end)
  return rows
end

function M.label(row)
  local out = string.format("%s %s", ICON[row.state] or "?", row.tab)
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
