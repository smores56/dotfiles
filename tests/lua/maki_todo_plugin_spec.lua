-- Plugin wiring tests: load todo.lua against a stubbed maki host and drive the
-- registered handler. The state machine itself is covered by
-- maki_todo_spec.lua.
local script = (arg and arg[0]) or ""
local dir = script:match("^(.*)[/\\][^/\\]+$") or "."
package.path = dir .. "/../../home/.config/maki/lua/?.lua;" .. package.path

local root = os.tmpname()
os.remove(root)
os.execute("mkdir -p '" .. root .. "'")

local registered = {}
local warnings = {}
local data_dir_sessions = {}
local segments = {}
local renames = {}
local mode = {}
local autocmds = {}

maki = {
  api = {
    register_tool = function(spec)
      registered.tool = spec
    end,
    register_prompt_hint = function(spec)
      registered.hint = spec
    end,
    create_autocmd = function(name, spec)
      autocmds[name] = spec.callback
    end,
  },
  async = {
    semaphore = function()
      return {
        acquire = function()
          return { release = function() end }
        end,
      }
    end,
  },
  session = {
    data_dir = function(opts)
      data_dir_sessions[#data_dir_sessions + 1] = opts and opts.session
      return root, nil
    end,
    current = function()
      return "S1"
    end,
  },
  keymap = {
    set = function() end,
  },
  ui = {
    status_segment = function(segment)
      segments[#segments + 1] = segment
    end,
    buf = function()
      return { set_lines = function() end, line = function() end }
    end,
    open_win = function()
      return {
        is_open = function()
          return true
        end,
        hide = function() end,
        show = function() end,
        set_config = function() end,
      }
    end,
  },
  fs = {
    mkdir = function(path)
      os.execute("mkdir -p '" .. path .. "'")
      return true, nil
    end,
    joinpath = function(a, b)
      return a .. "/" .. b
    end,
    read = function(path)
      if mode.read_error then
        return nil, mode.read_error
      end
      if path:find("plan%-sub1%-") then
        return "seeded", nil
      end
      if mode.read_text then
        return mode.read_text, nil
      end
      local file = io.open(path, "r")
      if not file then
        return nil, "not found"
      end
      local text = file:read("*a")
      file:close()
      return text, nil
    end,
    metadata = function(path)
      local file = io.open(path, "r")
      if not file then
        return nil, nil
      end
      file:close()
      return {}, nil
    end,
    rename = function(from, to)
      renames[#renames + 1] = { from = from, to = to }
      os.remove(from)
      return true, nil
    end,
    atomic_write = function(path, content)
      local file = io.open(path, "w")
      if not file then
        return nil, "write failed"
      end
      file:write(content)
      file:close()
      return true, nil
    end,
  },
  json = {
    decode = function(text)
      if text == "seeded" then
        return {
          version = 1,
          next_id = 2,
          items = { { id = "t1", content = "loaded step", status = "pending" } },
        }
      end
      if text == "bad json" then
        error("bad json")
      end
      error("unexpected decode: " .. tostring(text))
    end,
  },
  log = {
    warn = function(message)
      warnings[#warnings + 1] = message
    end,
  },
}

require("todo")

local passed, failed = 0, 0
local function check(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
  else
    failed = failed + 1
    io.stderr:write("FAIL " .. name .. ": " .. tostring(err) .. "\n")
  end
end
local function truthy(value, what)
  if not value then
    error(what .. ": expected a truthy value", 2)
  end
end
local function eq(actual, expected, what)
  if actual ~= expected then
    error(string.format("%s: expected %q, got %q", what, tostring(expected), tostring(actual)), 2)
  end
end

local function ctx_for(task)
  return {
    session_id = function()
      return "S1"
    end,
    task_id = function()
      return task
    end,
  }
end

local function read_plan()
  local file = io.open(root .. "/todo/plan.json", "r")
  assert(file, "plan.json was not written")
  local text = file:read("*a")
  file:close()
  return text
end

check("the tool registers with the freed name", function()
  truthy(registered.tool, "tool")
  eq(registered.tool.name, "todo_write", "name")
  truthy(registered.hint, "prompt hint")
end)

check("a handler call writes the plan and returns a terse ack", function()
  local result = registered.tool.handler({
    ops = {
      { op = "add", content = "first" },
      { op = "add", content = "second" },
    },
  }, ctx_for("main"))
  truthy(not result.is_error, result.llm_output)
  truthy(result.llm_output:find("Added t1, t2", 1, true), "ack names ids")
  local json = read_plan()
  truthy(json:find('"content":"first"', 1, true), "first step in the file")
  truthy(json:find('"content":"second"', 1, true), "second step in the file")
end)

check("the handler updates the status pointer", function()
  local found = false
  for _, segment in ipairs(segments) do
    if segment.text and segment.text:find("/2", 1, true) then
      found = true
    end
  end
  truthy(found, "status segment")
end)

check("an invalid batch leaves the file unchanged", function()
  local before = read_plan()
  local result = registered.tool.handler({
    ops = { { op = "update", id = "t9", status = "completed" } },
  }, ctx_for("main"))
  truthy(result.is_error, "error result")
  truthy(result.llm_output:find("t9", 1, true), "error names the id")
  eq(read_plan(), before, "file bytes")
end)

check("a task loads its own plan from disk", function()
  local result = registered.tool.handler({
    ops = { { op = "update", id = "t1", status = "completed" } },
  }, ctx_for("sub1"))
  truthy(not result.is_error, result.llm_output)
  truthy(result.llm_output:find("1/1 done", 1, true), "loaded state was used")
  for _, session in ipairs(data_dir_sessions) do
    eq(session, "S1", "data_dir session argument")
  end
end)

check("no warnings were logged", function()
  eq(#warnings, 0, "warnings: " .. table.concat(warnings, "; "))
end)

check("a corrupt plan is quarantined and the turn succeeds", function()
  mode.read_text = "bad json"
  local result = registered.tool.handler({
    ops = { { op = "add", content = "after corruption" } },
  }, ctx_for("bad1"))
  mode.read_text = nil
  truthy(not result.is_error, result.llm_output)
  truthy(renames[#renames].to:find("%.corrupt%-"), "corrupt backup")
end)

check("an unreadable plan is quarantined and the turn succeeds", function()
  mode.read_error = "permission denied"
  local result = registered.tool.handler({
    ops = { { op = "add", content = "after unreadable" } },
  }, ctx_for("bad2"))
  mode.read_error = nil
  truthy(not result.is_error, result.llm_output)
  truthy(renames[#renames].to:find("%.unreadable%-"), "unreadable backup")
end)

check("restore renders the stored diff", function()
  local body = registered.tool.restore({}, nil, false, {
    state = function()
      return { diff = { "+ t1 added" } }
    end,
  })
  truthy(body, "body")
end)

check("TurnStart rehydrates the pointer", function()
  segments = {}
  truthy(autocmds.TurnStart, "TurnStart callback")
  autocmds.TurnStart({ data = { session_id = "S1" } })
  local found = false
  for _, segment in ipairs(segments) do
    if segment.text and segment.text:find("/2", 1, true) then
      found = true
    end
  end
  truthy(found, "status segment after TurnStart")
end)

check("SessionFocusChanged reads the current session", function()
  segments = {}
  truthy(autocmds.SessionFocusChanged, "SessionFocusChanged callback")
  autocmds.SessionFocusChanged({ data = { previous_session_id = "S0" } })
  local found = false
  for _, segment in ipairs(segments) do
    if segment.text and segment.text:find("/2", 1, true) then
      found = true
    end
  end
  truthy(found, "status segment after focus")
end)

os.execute("rm -rf '" .. root .. "'")
io.write(string.format("%d passed, %d failed\n", passed, failed))
if failed > 0 then
  os.exit(1)
end
