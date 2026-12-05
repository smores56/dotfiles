-- The worker panel: a projection of the registry, Zellij panes, and attention.
-- It never asks the model for anything, and it is the only thing that collects
-- a run when a worker's tab disappears.
local panel = require("panel")

local M = {}

local REFRESH_MS = 2000
local WIDTH = 38

local function state_root()
  local state = maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  return state .. "/agents"
end

local function zellij(session, args)
  local cmd = { "zellij", "--session", session, "action" }
  for _, arg in ipairs(args) do cmd[#cmd + 1] = arg end
  local id = maki.fn.jobstart(cmd, { scope = "plugin" })
  if not id then return nil end
  local result = maki.fn.jobwait(id, 5000)
  local out = result and result.stdout
  if type(out) == "table" then out = table.concat(out, "\n") end
  return out
end

local function registry(root)
  local workers = {}
  for _, entry in ipairs(maki.fs.dir(root .. "/workers") or {}) do
    if entry[2] == "file" and entry[1]:match("%.json$") then
      local raw = maki.fs.read(root .. "/workers/" .. entry[1])
      local doc = raw and maki.json.decode(raw)
      if type(doc) == "table" then
        doc.id = entry[1]:gsub("%.json$", "")
        workers[#workers + 1] = doc
      end
    end
  end
  return workers
end

local function inbox_count(root, id)
  local n = 0
  for _, entry in ipairs(maki.fs.dir(root .. "/workers/" .. id .. "/inbox") or {}) do
    if entry[2] == "file" and entry[1]:match("%.json$") then n = n + 1 end
  end
  return n
end

local function verdict_of(root, worker)
  if not (worker.run and worker.task) then return nil end
  local raw = maki.fs.read(root .. "/runs/" .. worker.run .. "/tasks/" .. worker.task .. "/verdict.json")
  local doc = raw and maki.json.decode(raw)
  return type(doc) == "table" and doc.verdict or nil
end

function M.setup(opts)
  local session = assert(opts.session, "panel_view.setup needs a session")
  if not (maki.ui and maki.ui.buf and maki.ui.open_win) then return end
  local root = state_root()
  local buf = maki.ui.buf({ scratch = true })
  local win = maki.ui.open_win(buf, {
    split = "right",
    width = WIDTH,
    title = " Workers ",
    focus = false,
    keys = { "<CR>", "<Down>", "<Up>" },
    footer = { { "Enter", "focus" }, { "Up/Down", "move" } },
    session = session,
  })
  if not win then return end

  local selected = 1
  local rows = {}
  local seen = {}
  local collected = {}

  local function collect(worker)
    if not (worker.run and worker.task) or collected[worker.id] then return end
    collected[worker.id] = true
    local dir = root .. "/runs/" .. worker.run .. "/tasks/" .. worker.task
    maki.fn.jobstart({ "agents-run", "collect", "--task-dir", dir }, { scope = "plugin" })
  end

  local function draw()
    local panes = maki.json.decode(zellij(session, { "list-panes", "-j" }) or "[]") or {}
    local workers = registry(root)
    local unread = {}
    local verdict = {}
    for _, worker in ipairs(workers) do
      unread[worker.id] = inbox_count(root, worker.id)
      verdict[worker.id] = verdict_of(root, worker)
    end
    rows = panel.rows({ workers = workers, panes = panes, unread = unread, verdict = verdict })

    for _, row in ipairs(rows) do
      local was = seen[row.id]
      if was and not row.pane then collect(row) end
      seen[row.id] = row.pane
    end

    if selected > #rows then selected = math.max(1, #rows) end
    local spans = {}
    if #rows == 0 then
      spans[1] = { { " no workers", "comment" } }
    end
    for index, row in ipairs(rows) do
      local marker = index == selected and ">" or " "
      local style = row.state == "NeedsYou" and "warning"
        or row.state == "Failed" and "error"
        or "foreground"
      spans[#spans + 1] = { { marker .. " " .. panel.label(row), style } }
    end
    buf:set_lines(spans)
    win:show()
  end

  local function focus()
    local row = rows[selected]
    if not row then return end
    if row.pane then
      zellij(session, { "focus-pane-id", "terminal_" .. row.pane })
    else
      maki.fn.jobstart({ "zellij", "--session", session, "action", "new-tab",
        "--name", row.tab, "--", "agents-worker", row.id }, { scope = "plugin" })
    end
  end

  local function safe_draw()
    local ok, err = pcall(draw)
    if not ok then maki.log.warn("panel: " .. tostring(err)) end
  end

  maki.async.spawn(function()
    while win:is_open() do
      safe_draw()
      local ev = win:recv(REFRESH_MS)
      if not ev then break end
      if ev.type == "key" then
        if ev.key == "<Down>" then
          selected = math.min(#rows, selected + 1)
        elseif ev.key == "<Up>" then
          selected = math.max(1, selected - 1)
        elseif ev.key == "<CR>" then
          pcall(focus)
        end
      end
    end
  end)
end

return M
