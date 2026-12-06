-- The send_message tool lives in init.lua, so the spec loads that file against a
-- stubbed maki host and drives the registered handler. Both cases are about who
-- may be messaged: a worker reporting to the orchestrator yes, a session
-- messaging itself no.
local script = (arg and arg[0]) or ""
local dir = script:match("^(.*)[/\\][^/\\]+$") or "."
local root = os.tmpname()
os.remove(root)
os.execute("mkdir -p '" .. root .. "'")
package.path = dir .. "/../../home/.config/maki/lua/?.lua;" .. package.path

local ORCHESTRATOR = "orch1"
local CURRENT = "worker1"
local PANE = "45"

local registered = {}
local writes = {}

local function noop() end

local function shellquote(path)
  return "'" .. path:gsub("'", "'\\''") .. "'"
end

maki = {
  setup = noop,
  defer_fn = noop,
  log = {
    warn = noop,
    info = noop,
  },
  api = {
    set_slot = noop,
    run_command = function() return true end,
    register_prompt_hint = noop,
    register_tool = function(spec)
      registered[spec.name] = spec
    end,
    create_autocmd = noop,
  },
  keymap = {
    set = noop,
  },
  async = {
    spawn = noop,
    semaphore = function()
      return { acquire = function() return { release = noop } end }
    end,
  },
  ui = {
    action = function() return false end,
    flash = noop,
    set_window_title = noop,
    status_segment = noop,
    buf = function()
      return { set_lines = noop, line = noop }
    end,
    open_win = function()
      return { is_open = function() return false end, hide = noop, show = noop, set_config = noop }
    end,
  },
  session = {
    current = function() return CURRENT end,
    -- nil keeps the orchestrator's startup title pass from touching a tab.
    read = function() return nil end,
    data_dir = function() return root, nil end,
    live = function() return {} end,
  },
  uv = {
    os_getenv = function(name)
      if name == "MAKI_ORCHESTRATOR_SESSION" then return ORCHESTRATOR end
      if name == "ZELLIJ_PANE_ID" then return PANE end
      if name == "XDG_STATE_HOME" then return root end
      return nil
    end,
    os_homedir = function() return root end,
  },
  fs = {
    mkdir = function(path)
      os.execute("mkdir -p " .. shellquote(path))
      return true, nil
    end,
    joinpath = function(a, b) return a .. "/" .. b end,
    read = function(path)
      if path == root .. "/agents-mcp/orchestrator.pane" then return PANE .. "\n" end
      return nil, "not found"
    end,
    metadata = function() return nil, nil end,
    rename = function(from, to)
      os.remove(to)
      return os.rename(from, to) ~= nil, nil
    end,
    atomic_write = function(path, content)
      writes[#writes + 1] = { path = path, content = content }
      os.execute("mkdir -p " .. shellquote(path:match("^(.*)/[^/]+$")))
      local file = io.open(path, "w")
      if not file then return nil, "write failed" end
      file:write(content)
      file:close()
      return true, nil
    end,
    dir = function() return {} end,
  },
  json = {
    decode = function() error("unexpected decode") end,
    encode = function() error("unexpected encode") end,
  },
}

dofile(dir .. "/../../home/.config/maki/init.lua")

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

local tool = registered.send_message

check("the tool registers", function()
  truthy(tool, "send_message")
end)

check("the neuralwatt status tool registers in the orchestrator block", function()
  truthy(registered.neuralwatt_status, "neuralwatt_status")
end)

check("a session may not queue a message to itself", function()
  writes = {}
  local result = tool.handler({ id = CURRENT, text = "hello me" })
  truthy(result.is_error, "error result")
  truthy(result.llm_output:find("itself", 1, true), "error names the self target")
  eq(#writes, 0, "files written")
end)

check("a worker may queue a message to the orchestrator", function()
  writes = {}
  local result = tool.handler({ id = ORCHESTRATOR, text = "report" })
  truthy(not result.is_error, tostring(result.llm_output))
  eq(result, "queued for " .. ORCHESTRATOR, "ack")
  eq(#writes, 1, "files written")
  truthy(
    writes[1].path:find("/agents/queue/" .. ORCHESTRATOR .. "/inbox/%d+%.json") ~= nil,
    "queue path: " .. tostring(writes[1].path)
  )
  eq(writes[1].content, '{"op":"prompt","text":"report"}', "body")
end)

os.execute("rm -rf '" .. shellquote(root) .. "'")
io.write(string.format("%d passed, %d failed\n", passed, failed))
if failed > 0 then
  os.exit(1)
end
