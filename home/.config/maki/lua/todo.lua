-- Incremental replacement for the bundled todo_write. The model sends ops,
-- the plugin owns one JSON plan per (session, task), and the UI is a
-- projection. Pure state logic lives in todo_state.lua.
local Planner = require("todo_state")

local sessions = {}
local locks = {}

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
  -- subdirectory rather than assuming data_dir is already ours.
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
    if not missing then
      return nil, "could not read the plan: " .. tostring(read_err)
    end
    text = nil
  end

  local loaded, corrupt = Planner.load(text, maki.json.decode)
  if corrupt then
    local backup = path .. ".corrupt-" .. os.time()
    local moved, move_err = maki.fs.rename(path, backup)
    if not moved then
      return nil, "corrupt plan and could not back it up: " .. tostring(move_err)
    end
    maki.log.warn("todo: corrupt plan moved to " .. backup)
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
    else
      local saved, save_err = save_state(session, task, next_state)
      if not saved then
        return finish({ llm_output = "todo: could not save the plan: " .. tostring(save_err), is_error = true })
      end
    end
    return finish({ llm_output = ack })
  end,
})

maki.api.create_autocmd("SessionEnd", {
  callback = function(ev)
    local session = ev.data and ev.data.session_id
    if not session then
      return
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
