-- The panel: a projection of every maki session in this Zellij session, the
-- dispatch mappings behind them, and Zellij's own pane attention. It never
-- asks the model for anything, and it is the only thing that collects a run
-- once its worker's pane and presence record are both gone.
local panel = require("panel")

local M = {}

local REFRESH_MS = 2000
local WIDTH = 38
-- Presence heartbeats every 30s, so a record whose pane is gone may just be
-- mid-restart; only a record this stale is pruned.
local PRUNE_S = 90

local function state_home()
  return maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
end

local function state_root()
  return state_home() .. "/agents"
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

-- A directory of JSON records: the file name is the id when the document has
-- none, and the path is kept for its mtime.
local function records(dir)
  local out = {}
  for _, entry in ipairs(maki.fs.dir(dir) or {}) do
    if entry[2] == "file" and entry[1]:match("%.json$") then
      local path = dir .. "/" .. entry[1]
      local raw = maki.fs.read(path)
      local doc = raw and maki.json.decode(raw)
      if type(doc) == "table" then
        doc.id = doc.id or entry[1]:gsub("%.json$", "")
        doc.path = path
        out[#out + 1] = doc
      end
    end
  end
  return out
end

-- Presence records a pane as "terminal_3"; Zellij's listing gives 3.
local function pane_key(value)
  if value == nil then return nil end
  return (tostring(value):gsub("^terminal_", ""))
end

-- Queued messages live in the process-wide queue, one directory per id.
local function inbox_count(root, id)
  local n = 0
  for _, entry in ipairs(maki.fs.dir(root .. "/queue/" .. id .. "/inbox") or {}) do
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

local function orchestrator_pane()
  local raw = maki.fs.read(state_home() .. "/agents-mcp/orchestrator.pane")
  if not raw then return nil end
  return pane_key((raw:gsub("%s+$", "")))
end

-- {id, op}: the session's own plugin drains it, because switching session
-- inside one pane is a move only the process holding it can make.
local function enqueue(payload)
  local ok, inbox = pcall(require, "inbox")
  if not ok then
    maki.log.warn("panel: inbox: " .. tostring(inbox))
    return
  end
  local queued, err = pcall(inbox.enqueue, payload)
  if not queued then maki.log.warn("panel: queue: " .. tostring(err)) end
end

function M.setup(opts)
  local session = assert(opts.session, "panel_view.setup needs a session")
  if not (maki.ui and maki.ui.buf and maki.ui.open_win) then return end
  -- The maki session id owns the window; Zellij is addressed by its own name.
  local zsession = maki.uv.os_getenv("ZELLIJ_SESSION_NAME")
  if not zsession or zsession == "" then return end
  local root = state_root()
  local buf = maki.ui.buf({ scratch = true })
  local win = maki.ui.open_win(buf, {
    split = "right",
    width = WIDTH,
    title = " Workers ",
    focus = false,
    -- An unfocused window's claimed keys are taken before the chat input, so
    -- plain Enter and arrows here would stop the orchestrator being messaged.
    -- Alt keeps the panel usable without eating the conversation keys.
    keys = { "<M-CR>", "<M-Down>", "<M-Up>", "<M-x>" },
    footer = { { "Alt+Enter", "focus" }, { "Alt+Up/Down", "move" }, { "Alt+X", "close" } },
    session = session,
  })
  if not win then return end

  local selected = 1
  local rows = {}
  local collected = {}
  -- How many live sessions share each pane: closing one destroys the others.
  local holders = {}
  local confirming = false

  local function collect(worker)
    if collected[worker.id] then return end
    local dir = root .. "/runs/" .. worker.run .. "/tasks/" .. worker.task
    local id = maki.fn.jobstart({ "agents-run", "collect", "--task-dir", dir }, { scope = "plugin" })
    if id then collected[worker.id] = true end
  end

  local function draw()
    local raw = zellij(zsession, { "list-panes", "-j" })
    local panes = raw and maki.json.decode(raw)
    if not panes then
      -- A failed listing must not read as "every worker died".
      buf:set_lines({ { { " zellij unavailable", "comment" } } })
      win:show()
      return
    end
    local live = {}
    for _, pane in ipairs(panes) do
      if not pane.is_plugin then live[pane_key(pane.id)] = pane end
    end

    local now = os.time()
    local sessions, present = {}, {}
    for _, record in ipairs(records(root .. "/sessions")) do
      if record.zellij_session == zsession then
        local alive = record.pane ~= nil and live[pane_key(record.pane)] ~= nil
        local fresh = now - (tonumber(record.updated_at) or 0) <= PRUNE_S
        if alive or fresh then
          sessions[#sessions + 1] = record
          present[record.id] = record
        end
      end
    end

    holders = {}
    for _, record in ipairs(sessions) do
      local key = record.pane and pane_key(record.pane)
      if key and live[key] then holders[key] = (holders[key] or 0) + 1 end
    end

    local workers = records(root .. "/workers")
    local unread, verdict = {}, {}
    for _, worker in ipairs(workers) do
      unread[worker.id] = inbox_count(root, worker.id)
      verdict[worker.id] = verdict_of(root, worker)
    end
    -- A session the panel never dispatched can still be queued a message.
    for _, record in ipairs(sessions) do
      if unread[record.id] == nil then
        unread[record.id] = inbox_count(root, record.id)
      end
    end
    rows = panel.rows({
      sessions = sessions,
      workers = workers,
      panes = panes,
      unread = unread,
      verdict = verdict,
    })

    for _, worker in ipairs(workers) do
      -- "Gone" is the pruned set, not the file: a crashed session never writes
      -- its own removal, so only the staleness rule can retire the record.
      local record = present[worker.id]
      local meta = worker.path and maki.fs.metadata(worker.path)
      local last = math.max((meta and meta.mtime) or 0,
        (record and tonumber(record.updated_at)) or 0)
      -- A mapping written before its pane exists must not read as a dead
      -- worker, which is what the staleness bound buys.
      if panel.collect_ready({
        run = worker.run,
        task = worker.task,
        live = worker.pane ~= nil and live[pane_key(worker.pane)] ~= nil,
        present = record ~= nil,
        updated_at = last,
        now = now,
      }) then
        collect(worker)
      end
    end

    if #rows == 0 then selected = 1 end
    selected = math.max(1, math.min(#rows, selected))
    local spans = {}
    if #rows == 0 then
      spans[1] = { { " no sessions", "comment" } }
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

  local function focus(row)
    if row.pane then
      zellij(zsession, { "focus-pane-id", "terminal_" .. row.pane })
      -- One process can hold several sessions; the pane is only half the move.
      if (holders[row.pane] or 0) > 1 then enqueue({ id = row.id, op = "focus" }) end
      return
    end
    -- Nothing live to focus: start or resume the session in a new pane.
    maki.fn.jobstart({ "agents-pane",
      "--name", row.title,
      "--cwd", row.cwd or maki.uv.os_homedir(),
      "--", "agents-session", row.id }, { scope = "plugin" })
  end

  -- Some panes must never be closed from here: the orchestrator's own, and one
  -- shared by several sessions, whose other sessions would go with it.
  local function close_refusal(row)
    if row.pane == orchestrator_pane() then
      return "that pane is the orchestrator"
    end
    if (holders[row.pane] or 0) > 1 then
      return "that pane holds more than one session"
    end
    return nil
  end

  local function close_pane(row)
    zellij(zsession, { "close-pane", "-p", "terminal_" .. row.pane })
  end

  -- Closing kills the pane's process, so it asks first, and only in a window
  -- that names the row: the selection can move under a stale footer.
  local function confirm_close(row)
    local prompt = maki.ui.buf({ scratch = true })
    prompt:set_lines({
      { { "Close " .. row.title .. "?", "warning" } },
      { { "", "foreground" } },
      { { "y closes the pane, n keeps it.", "comment" } },
    })
    local popup = maki.ui.open_win(prompt, {
      title = " Close pane ",
      width = 44,
      height = 5,
      border = "rounded",
      footer = { { "y", "close" }, { "n", "keep" } },
      session = session,
    })
    if not popup then
      confirming = false
      return
    end
    maki.async.spawn(function()
      while popup:is_open() do
        local ev = popup:recv(REFRESH_MS)
        if not ev then break end
        if ev.type == "key" then
          if ev.key == "y" then pcall(close_pane, row) end
          if ev.key == "y" or ev.key == "n" or ev.key == "<Esc>" then
            popup:close()
            break
          end
        end
      end
      confirming = false
    end)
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
      if ev.type == "key" and not confirming then
        if ev.key == "<M-Down>" then
          selected = math.min(#rows, selected + 1)
        elseif ev.key == "<M-Up>" then
          selected = math.max(1, selected - 1)
        elseif ev.key == "<M-CR>" then
          local row = rows[selected]
          if row then pcall(focus, row) end
        elseif ev.key == "<M-x>" then
          local row = rows[selected]
          if row and row.pane then
            local refusal = close_refusal(row)
            if refusal then
              maki.ui.flash(refusal)
            else
              confirming = true
              local ok, err = pcall(confirm_close, row)
              if not ok then
                confirming = false
                maki.log.warn("panel: close: " .. tostring(err))
              end
            end
          end
        end
      end
    end
  end)
end

return M
