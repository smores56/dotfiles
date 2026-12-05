-- Incremental replacement for the bundled todo_write. The model sends ops,
-- the plugin owns one JSON plan per (session, task), and the UI is a
-- projection. Pure state logic lives in todo_state.lua.
local Planner = require("todo_state")

local sessions = {}
local locks = {}
local views = {}
local focused_session = nil

local function sanitize_task(task)
  return ((task or "main"):gsub("[^%w_-]", "_"))
end

local function short_hash(text)
  local hash = 0
  for index = 1, #text do
    hash = math.floor((hash * 31 + text:byte(index)) % 2147483647)
  end
  return string.format("%08x", hash)
end

-- Subagent task ids share the session; a hash keeps sanitized collisions and a
-- task id literally named "main" out of the parent's plan.
local function plan_name(task)
  if task == "main" then
    return "plan.json"
  end
  return string.format("plan-%s-%s.json", sanitize_task(task), short_hash(task))
end

local function plan_path(session, task)
  local base, err = maki.session.data_dir({ session = session })
  if not base then
    return nil, err
  end
  -- A require()d module shares init.lua's plugin namespace, so keep our own
  -- subdirectory rather than assuming data_dir is already ours. Archived
  -- sessions keep sessions/data/<id>/ until the session is deleted; the plan
  -- is part of that history and is not pruned separately.
  local dir = maki.fs.joinpath(base, "todo")
  local ok, mkdir_err = maki.fs.mkdir(dir, { parents = true })
  if not ok then
    return nil, mkdir_err
  end
  return maki.fs.joinpath(dir, plan_name(task)), nil
end

local function lock_for(session, task)
  local key = session .. "\0" .. task
  locks[key] = locks[key] or maki.async.semaphore(1)
  return locks[key]
end

local quarantine_seq = 0
local function quarantine(path, kind)
  quarantine_seq = quarantine_seq + 1
  local backup = string.format("%s.%s-%d-%d", path, kind, os.time(), quarantine_seq)
  local moved, move_err = maki.fs.rename(path, backup)
  if not moved then
    return nil, move_err
  end
  maki.log.warn("todo: " .. kind .. " plan moved to " .. backup)
  return true, nil
end

local function state_for(session, task)
  sessions[session] = sessions[session] or {}
  if sessions[session][task] then
    return sessions[session][task], nil
  end

  local path, path_err = plan_path(session, task)
  if not path then
    return nil, path_err
  end

  local text, read_err = maki.fs.read(path)
  if read_err then
    local missing = read_err:match("[Nn]o such file")
      or read_err:match("[Nn]ot found")
      or read_err:match("ENOENT")
    if missing then
      text = nil
    else
      local quarantined, quarantine_err = quarantine(path, "unreadable")
      if not quarantined then
        return nil, "could not read or quarantine the plan: " .. tostring(quarantine_err)
      end
      text = nil
    end
  end

  local loaded, corrupt = Planner.load(text, maki.json.decode)
  if corrupt then
    local quarantined, quarantine_err = quarantine(path, "corrupt")
    if not quarantined then
      return nil, "corrupt plan and could not quarantine it: " .. tostring(quarantine_err)
    end
    loaded = Planner.new()
  end

  sessions[session][task] = loaded
  return loaded, nil
end

local function save_state(session, task, plan)
  local path, err = plan_path(session, task)
  if not path then
    return nil, err
  end
  local ok, write_err = maki.fs.atomic_write(path, Planner.encode(plan))
  if not ok then
    return nil, write_err
  end
  sessions[session] = sessions[session] or {}
  sessions[session][task] = plan
  return true
end

local function body_for(lines)
  if not (maki.ui and maki.ui.buf) then
    return nil
  end
  local spans = {}
  for index, line in ipairs(lines) do
    local style = "foreground"
    local prefix = line:sub(1, 1)
    if prefix == "+" then
      style = "diff_new"
    elseif prefix == "-" then
      style = "diff_old"
    end
    spans[index] = { { line, style } }
  end
  local buf = maki.ui.buf({ scratch = true })
  if not buf then
    return nil
  end
  buf:set_lines(spans)
  return buf
end

local function view_for(session)
  views[session] = views[session] or { hidden = false, details = false, manual = false }
  return views[session]
end

local function close_view(view)
  if view.win and view.win:is_open() then
    view.win:hide()
  end
end

local STYLE = {
  current = "todo_in_progress",
  pending = "todo_pending",
  detail = "dim",
  muted = "dim",
}

-- The panel is a fixed-height split, so fold the overflow instead of clipping.
local function fit(lines, max)
  if #lines <= max then
    return lines
  end
  local out = {}
  for index = 1, max - 1 do
    out[index] = lines[index]
  end
  out[max] = { text = string.format("+%d more", #lines - (max - 1)), style = "muted" }
  return out
end

local function clamp_lines(lines, max)
  if #lines <= max then
    return lines
  end
  local out = {}
  for index = 1, max - 1 do
    out[index] = lines[index]
  end
  out[max] = string.format("+%d more", #lines - (max - 1))
  return out
end

local function sync(session)
  if not (maki.ui and maki.ui.status_segment) then
    return
  end
  local view = view_for(session)
  local plan, err = state_for(session, "main")
  if not plan then
    maki.log.warn("todo: " .. tostring(err))
    maki.ui.status_segment({ id = "plan", session = session, remove = true })
    close_view(view)
    return
  end

  if #plan.items == 0 then
    maki.ui.status_segment({ id = "plan", session = session, remove = true })
    close_view(view)
    return
  end

  local pointer = Planner.pointer(plan)
  if pointer then
    maki.ui.status_segment({ id = "plan", session = session, text = pointer })
  else
    maki.ui.status_segment({ id = "plan", session = session, remove = true })
  end

  local active = false
  for _, item in ipairs(plan.items) do
    if item.status == "pending" or item.status == "in_progress" then
      active = true
      break
    end
  end
  if view.hidden or not active or not (maki.ui.buf and maki.ui.open_win) then
    close_view(view)
    return
  end

  local lines = fit(Planner.panel_lines(plan, { show_details = view.details }), 5)
  local height = math.max(3, #lines + 2)
  if not (view.win and view.win:is_open()) then
    view.buf = maki.ui.buf({ scratch = true })
    view.win = maki.ui.open_win(view.buf, {
      split = "panel",
      height = height,
      order = 10,
      title = " Plan ",
      focus = false,
      session = session,
      footer = { { "Ctrl+T", "hide" }, { "Alt+E", "details" } },
    })
  end
  if not (view.buf and view.win) then
    return
  end

  local spans = {}
  for index, line in ipairs(lines) do
    spans[index] = { { line.text, STYLE[line.style] or "foreground" } }
  end
  view.buf:set_lines(spans)
  view.win:set_config({ height = height })
  view.win:show()
end

local function safe_sync(session)
  local ok, err = pcall(sync, session)
  if not ok then
    maki.log.warn("todo: sync: " .. tostring(err))
  end
end

local DESCRIPTION = [[Update this session's plan in place. Send only the changes, never the whole list.

Ops:
- { op = "add", content, priority?, detail? }
- { op = "update", id, content?, status?, priority?, detail? }
- { op = "remove", id }
- { op = "move", id, before? }
- { op = "clear" }
- { op = "list" }

Use after EACH completed step: mark it completed and the next one in_progress in one batch. Keep at most one in_progress; setting a new one demotes the old one. detail is an optional extended body for a non-obvious step; leave it out for short steps. A batch is atomic: one invalid op rejects all of it. list returns the ids and statuses if you lost them.]]

maki.api.register_prompt_hint({
  slot = "tool_usage",
  content = "- Use todo_write for multi-step tasks; send ops, not the whole list, and update after EACH step (done + next in_progress).",
})

maki.api.register_tool({
  name = "todo_write",
  description = DESCRIPTION,
  schema = {
    type = "object",
    required = { "ops" },
    properties = {
      ops = {
        type = "array",
        description = "Changes to apply in order.",
        items = {
          type = "object",
          required = { "op" },
          properties = {
            op = {
              type = "string",
              enum = { "add", "update", "remove", "move", "clear", "list" },
            },
            id = { type = "string", description = "Item id for update/remove/move." },
            content = { type = "string", description = "The step name." },
            status = {
              type = "string",
              enum = { "pending", "in_progress", "completed", "cancelled" },
              value_alias = { done = "completed" },
            },
            priority = { type = "string", enum = { "high", "medium", "low" } },
            detail = { type = "string", description = "Optional extended body; \"\" clears it." },
            before = { type = "string", description = "Insert ahead of this id; omit to append." },
          },
        },
      },
    },
  },
  audiences = { "main", "research_sub", "general_sub" },
  -- No `permission`: fs_write requires a schema `mutable_path`, which a fixed
  -- internal path cannot honestly provide, and {} would advertise an inert
  -- tool. Omission prices it as Unbounded, which is what it reaches.
  header = function(input)
    local count = #(input.ops or {})
    return string.format("%d op%s", count, count == 1 and "" or "s")
  end,

  restore = function(input, output, is_error, ctx)
    local stored = ctx and ctx.state and ctx:state()
    local diff = type(stored) == "table" and stored.diff or nil
    local clean = {}
    if type(diff) == "table" then
      for _, line in ipairs(diff) do
        if type(line) == "string" then
          clean[#clean + 1] = line
        end
      end
    end
    if #clean == 0 then
      return nil
    end
    return body_for(clean)
  end,

  handler = function(input, ctx)
    local session = ctx:session_id()
    if not session then
      return { llm_output = "todo: no session attached", is_error = true }
    end
    local task = ctx:task_id() or "main"
    local permit = lock_for(session, task):acquire()
    local function finish(result)
      permit:release()
      return result
    end

    local current, state_err = state_for(session, task)
    if not current then
      return finish({ llm_output = "todo: " .. tostring(state_err), is_error = true })
    end

    local next_state, ack, apply_err = Planner.apply(current, input.ops, os.time())
    if apply_err then
      return finish({ llm_output = apply_err, is_error = true })
    end

    local read_only = true
    for _, op in ipairs(input.ops) do
      if type(op) == "table" and op.op ~= "list" then
        read_only = false
        break
      end
    end

    if read_only then
      sessions[session][task] = next_state
      permit:release()
      return { llm_output = ack }
    end

    local saved, save_err = save_state(session, task, next_state)
    if not saved then
      return finish({ llm_output = "todo: could not save the plan: " .. tostring(save_err), is_error = true })
    end

    local diff = clamp_lines(Planner.diff_lines(current, next_state), 8)
    permit:release()
    safe_sync(session)
    local result = { llm_output = ack, state = { diff = diff } }
    local body = body_for(diff)
    if body then
      result.body = body
    end
    return result
  end,
})

local function current_session()
  if focused_session then
    return focused_session
  end
  if maki.session.current then
    return maki.session.current()
  end
  return nil
end

local function toggle_panel()
  local session = current_session()
  if not session then
    return false
  end
  local view = view_for(session)
  local plan = state_for(session, "main")
  if not plan then
    return false
  end
  local active = false
  for _, item in ipairs(plan.items) do
    if item.status == "pending" or item.status == "in_progress" then
      active = true
      break
    end
  end
  if not active then
    return false
  end
  view.manual = true
  view.hidden = not view.hidden
  safe_sync(session)
  return true
end

local function toggle_details()
  local session = current_session()
  if not session then
    return false
  end
  local view = view_for(session)
  local plan = state_for(session, "main")
  if not plan then
    return false
  end
  local active = false
  for _, item in ipairs(plan.items) do
    if item.status == "pending" or item.status == "in_progress" then
      active = true
      break
    end
  end
  if not active then
    return false
  end
  view.details = not view.details
  safe_sync(session)
  return true
end

maki.keymap.set({ "n", "i" }, "<C-t>", toggle_panel, { desc = "Toggle plan panel" })
maki.keymap.set({ "n", "i" }, "<A-e>", toggle_details, { desc = "Toggle plan details" })

maki.api.create_autocmd("SessionFocusChanged", {
  callback = function(ev)
    -- The event names the session being left; the new one is the current one.
    local session = maki.session.current()
    if session then
      focused_session = session
      safe_sync(session)
    end
  end,
})

maki.api.create_autocmd("TurnStart", {
  callback = function(ev)
    local session = ev.data and ev.data.session_id
    if not session then
      return
    end
    local view = view_for(session)
    if not view.manual then
      view.hidden = false
    end
    safe_sync(session)
  end,
})

maki.api.create_autocmd("TurnEnd", {
  callback = function(ev)
    local session = ev.data and ev.data.session_id
    if not session then
      return
    end
    local view = view_for(session)
    if not view.manual then
      view.hidden = true
    end
    safe_sync(session)
  end,
})

maki.api.create_autocmd("TaskFocusChanged", {
  callback = function(ev)
    local session = ev.data and ev.data.session_id
    if not session then
      return
    end
    focused_session = session
    safe_sync(session)
  end,
})

if maki.defer_fn then
  maki.defer_fn(function()
    local session = maki.session.current()
    if session then
      focused_session = session
      safe_sync(session)
    end
  end, 0)
end

maki.api.create_autocmd("SessionEnd", {
  callback = function(ev)
    local session = ev.data and ev.data.session_id
    if not session then
      return
    end
    if maki.ui and maki.ui.status_segment then
      maki.ui.status_segment({ id = "plan", session = session, remove = true })
    end
    if views[session] then
      close_view(views[session])
    end
    views[session] = nil
    if focused_session == session then
      focused_session = nil
    end
    sessions[session] = nil
    local prefix = session .. "\0"
    for key in pairs(locks) do
      if key:sub(1, #prefix) == prefix then
        locks[key] = nil
      end
    end
  end,
})
