-- The send_message tool lives in init.lua, so the spec loads that file against a
-- stubbed maki host and drives the registered handler. The cases are about who
-- may be messaged (a worker reporting to the orchestrator yes, a session
-- messaging itself no) and what a queued message becomes on delivery: an
-- observation that wakes an idle session, never a user prompt.
local script = (arg and arg[0]) or ""
local dir = script:match("^(.*)[/\\][^/\\]+$") or "."
local root = os.tmpname()
os.remove(root)
os.execute("mkdir -p '" .. root .. "'")
package.path = dir .. "/../../common/.config/maki/lua/?.lua;" .. package.path
local inbox = require("inbox")

local ORCHESTRATOR = "2GohDAjyiduY9ggfmURFd5"
local CURRENT = "4b2cAVXeAV5v7fUH8fPyuq"
local PANE = "45"

local registered = {}
local writes = {}
-- Dispatch records the sessions helper reads: <state>/agents/workers/<id>.json.
local records = {}

-- The fixtures are flat records, so a minimal reader stands in for
-- maki.json.decode; the one nested map gets its own branch.
local function decode_map(raw)
  local out = {}
  for slug, id, pane, created in raw:gmatch(
    '"([^"]+)"%s*:%s*{%s*"id"%s*:%s*"([^"]+)"%s*,%s*"pane"%s*:%s*"([^"]*)"%s*,%s*"created"%s*:%s*(%d+)%s*}'
  ) do
    out[slug] = { id = id, pane = pane, created = tonumber(created) }
  end
  return out
end

local function decode(raw)
  if raw:find('"created"%s*:') then return decode_map(raw) end
  local out = {}
  for key, value in raw:gmatch('"([%w_]+)"%s*:%s*([^,}]+)') do
    value = value:gsub("^%s+", ""):gsub("%s+$", "")
    if value == "null" then
      out[key] = nil
    elseif value == "true" then
      out[key] = true
    elseif value == "false" then
      out[key] = false
    elseif value:match('^".*"$') then
      out[key] = value:sub(2, -2)
    else
      out[key] = tonumber(value)
    end
  end
  return out
end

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
      if records[path] then return records[path] end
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
    dir = function(path)
      local entries = {}
      for name in pairs(records) do
        local parent, leaf = name:match("^(.*)/([^/]+)$")
        if parent == path then entries[#entries + 1] = { leaf, "file" } end
      end
      return entries
    end,
  },
  json = {
    decode = decode,
    encode = function() error("unexpected encode") end,
  },
}

dofile(dir .. "/../../common/.config/maki/init.lua")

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

-- Reload init.lua as another process shape: every session registers the tool,
-- so a non-orchestrator run is what must expose send_message and default it.
local function reload(envvars, files)
  registered = {}
  maki.uv.os_getenv = function(name) return envvars[name] end
  maki.fs.read = function(path)
    if path == root .. "/agents-mcp/orchestrator.pane" then return PANE .. "\n" end
    if files and files[path] then return files[path] end
    if records[path] then return records[path] end
    return nil, "not found"
  end
  dofile(dir .. "/../../common/.config/maki/init.lua")
  return registered.send_message
end

local tool = registered.send_message

check("the tool registers", function()
  truthy(tool, "send_message")
end)

check("the neuralwatt status tool registers in the orchestrator block", function()
  truthy(registered.neuralwatt_status, "neuralwatt_status")
end)

check("the reload tool registers in the orchestrator block", function()
  truthy(registered.reload, "reload")
end)

check("the reload tool queues this session's sentinel and names the teardown", function()
  writes = {}
  local result = registered.reload.handler({})
  truthy(not result.is_error, tostring(result.llm_output))
  truthy(result:find("next idle tick", 1, true), "message names the idle tick: " .. tostring(result))
  truthy(result:find("every session", 1, true), "message names the teardown: " .. tostring(result))
  eq(#writes, 1, "files written")
  eq(writes[1].path, root .. "/agents/reload/" .. ORCHESTRATOR, "sentinel path")
  truthy(writes[1].content:match("^%d+\n$") ~= nil, "sentinel content: " .. tostring(writes[1].content))
end)

check("a session may not queue a message to itself", function()
  records = {}
  writes = {}
  local result = tool.handler({ id = CURRENT, text = "hello me" })
  truthy(result.is_error, "error result")
  truthy(result.llm_output:find("itself", 1, true), "error names the self target")
  eq(#writes, 0, "files written")
end)

check("a session with no dispatch record sends its own id", function()
  records = {}
  writes = {}
  local result = tool.handler({ id = ORCHESTRATOR, text = "report" })
  truthy(not result.is_error, tostring(result.llm_output))
  eq(result, "queued for " .. ORCHESTRATOR .. ": report", "ack")
  eq(#writes, 1, "files written")
  truthy(
    writes[1].path:find("/agents/queue/" .. ORCHESTRATOR .. "/inbox/%d+%.json") ~= nil,
    "queue path: " .. tostring(writes[1].path)
  )
  eq(writes[1].content, '{"op":"prompt","text":"report","from":"' .. CURRENT .. '"}', "body")
end)

check("a queued message is delivered as a waking observation", function()
  local calls = {}
  maki.session.notify = function(text, opts)
    calls.notify = { text = text, session = opts.session, wake = opts.wake, display = opts.display }
    return true
  end
  maki.session.prompt = function() error("a message must not become a user prompt") end
  local ok, err = inbox.deliver({ op = "prompt", text = "report" }, ORCHESTRATOR)
  truthy(ok, tostring(err))
  eq(calls.notify.text, "report", "notify text")
  eq(calls.notify.session, ORCHESTRATOR, "notify session")
  eq(calls.notify.wake, true, "notify wake")
  eq(calls.notify.display, "[from unknown] report", "display note")
end)

check("the sender is recorded by dispatch slug when one exists", function()
  records = {
    [root .. "/agents/workers/" .. CURRENT .. ".json"] =
      '{"run":"worker-one","name":"worker-one","pane":"terminal_45"}',
  }
  writes = {}
  local result = tool.handler({ id = ORCHESTRATOR, text = "report" })
  truthy(not result.is_error, tostring(result.llm_output))
  eq(writes[1].content, '{"op":"prompt","text":"report","from":"worker-one"}', "body")
end)

check("a slug id sends the slug the map records as from", function()
  local current = maki.session.current
  maki.session.current = function() return "fix-the-flaky-test" end
  records = {
    [root .. "/agents/sid-map.json"] =
      '{"fix-the-flaky-test":{"id":"fix-the-flaky-test","pane":"terminal_71","created":1700000000}}',
  }
  writes = {}
  local result = tool.handler({ id = ORCHESTRATOR, text = "report" })
  maki.session.current = current
  truthy(not result.is_error, tostring(result.llm_output))
  eq(writes[1].content, '{"op":"prompt","text":"report","from":"fix-the-flaky-test"}', "body")
end)

check("a message send_message queues never renders from unknown", function()
  records = {}
  writes = {}
  local result = tool.handler({ id = ORCHESTRATOR, text = "report" })
  truthy(not result.is_error, tostring(result.llm_output))
  local msg = decode(writes[1].content)
  eq(msg.from, CURRENT, "sender")
  local display
  maki.session.notify = function(_, opts)
    display = opts.display
    return true
  end
  eq(inbox.deliver(msg, ORCHESTRATOR), true)
  truthy(display and not display:find("unknown", 1, true), "display note: " .. tostring(display))
end)

check("a delivered message shows its sender and text on one line", function()
  local calls = {}
  maki.session.notify = function(text, opts)
    calls.notify = { text = text, display = opts.display }
    return true
  end
  local ok, err = inbox.deliver({ op = "prompt", text = "gate is green", from = "selinux-converge" }, ORCHESTRATOR)
  truthy(ok, tostring(err))
  eq(calls.notify.text, "gate is green", "full body")
  eq(calls.notify.display, "[from selinux-converge] gate is green", "display note")
end)

check("a dispatch slug resolves to its session id and is echoed by name", function()
  records = {
    [root .. "/agents/workers/2GohDAjyiduY9ggfmURFd5.json"] =
      '{"run":"selinux-converge","task":"2GohDAjyiduY9ggfmURFd5","name":"selinux-converge","pane":"terminal_119"}',
  }
  writes = {}
  local result = tool.handler({ id = "selinux-converge", text = "gate is green" })
  truthy(not result.is_error, tostring(result.llm_output))
  eq(result, "queued for selinux-converge (2GohDAjyiduY9ggfmURFd5): gate is green", "ack")
  eq(#writes, 1, "files written")
  truthy(
    writes[1].path:find("/agents/queue/2GohDAjyiduY9ggfmURFd5/inbox/%d+%.json") ~= nil,
    "queue path: " .. tostring(writes[1].path)
  )
end)

check("a session id resolves back to the dispatch slug", function()
  records = {
    [root .. "/agents/workers/2GohDAjyiduY9ggfmURFd5.json"] =
      '{"run":"selinux-converge","task":"2GohDAjyiduY9ggfmURFd5","name":"selinux-converge","pane":"terminal_119"}',
  }
  local result = tool.handler({ id = "2GohDAjyiduY9ggfmURFd5", text = "status" })
  truthy(not result.is_error, tostring(result.llm_output))
  eq(result, "queued for selinux-converge (2GohDAjyiduY9ggfmURFd5): status", "ack")
end)

check("a slug shared by two dispatches is an error naming both", function()
  records = {
    [root .. "/agents/workers/3ZzQdh1dzqX2Gmd4wFxE4s.json"] =
      '{"run":"duplicate","name":"duplicate","pane":"terminal_99"}',
    [root .. "/agents/workers/4WkQRkqCQA1dDuakEq2rry.json"] =
      '{"run":"duplicate","name":"duplicate","pane":"terminal_65"}',
  }
  writes = {}
  local result = tool.handler({ id = "duplicate", text = "hi" })
  truthy(result.is_error, "error result")
  truthy(result.llm_output:find("ambiguous", 1, true), "error says ambiguous")
  truthy(result.llm_output:find("3ZzQdh1dzqX2Gmd4wFxE4s", 1, true), "first candidate")
  truthy(result.llm_output:find("4WkQRkqCQA1dDuakEq2rry", 1, true), "second candidate")
  eq(#writes, 0, "files written")
end)

check("an unknown slug is an error naming the candidates", function()
  records = {
    [root .. "/agents/workers/2GohDAjyiduY9ggfmURFd5.json"] =
      '{"run":"selinux-converge","name":"selinux-converge","pane":"terminal_119"}',
  }
  writes = {}
  local result = tool.handler({ id = "no-such-slug", text = "hi" })
  truthy(result.is_error, "error result")
  truthy(result.llm_output:find("unknown session", 1, true), "error says unknown")
  truthy(result.llm_output:find("selinux-converge", 1, true), "error names the candidate")
  eq(#writes, 0, "files written")
end)

check("the self guard applies after a slug resolves", function()
  records = {
    [root .. "/agents/workers/" .. CURRENT .. ".json"] =
      '{"run":"me-slug","name":"me-slug","pane":"terminal_45"}',
  }
  writes = {}
  local result = tool.handler({ id = "me-slug", text = "hi" })
  truthy(result.is_error, "error result")
  truthy(result.llm_output:find("itself", 1, true), "error names the self target")
  eq(#writes, 0, "files written")
end)

check("a non-orchestrator session registers send_message and defaults to the orchestrator", function()
  records = {}
  local worker_tool = reload({
    MAKI_ORCHESTRATOR_SESSION = ORCHESTRATOR,
    ZELLIJ_PANE_ID = "99",
    XDG_STATE_HOME = root,
  })
  truthy(worker_tool, "send_message in a worker")
  writes = {}
  local result = worker_tool.handler({ text = "status" })
  truthy(not result.is_error, tostring(result.llm_output))
  eq(result, "queued for " .. ORCHESTRATOR .. ": status", "ack")
  eq(#writes, 1, "files written")
  truthy(
    writes[1].path:find("/agents/queue/" .. ORCHESTRATOR .. "/inbox/%d+%.json") ~= nil,
    "queue path: " .. tostring(writes[1].path)
  )
end)

check("a worker branch registers no reload tool", function()
  local worker_tool = reload({
    MAKI_ORCHESTRATOR_SESSION = ORCHESTRATOR,
    ZELLIJ_PANE_ID = "99",
    XDG_STATE_HOME = root,
  })
  truthy(worker_tool, "send_message in a worker")
  eq(registered.reload, nil, "worker reload")
end)

check("without the env, the recorded orchestrator session is the default", function()
  records = {}
  local worker_tool = reload({
    ZELLIJ_PANE_ID = "99",
    XDG_STATE_HOME = root,
  }, {
    [root .. "/maki/orchestrator.id"] = ORCHESTRATOR .. "\n",
  })
  truthy(worker_tool, "send_message in a worker")
  writes = {}
  local result = worker_tool.handler({ text = "status" })
  truthy(not result.is_error, tostring(result.llm_output))
  eq(result, "queued for " .. ORCHESTRATOR .. ": status", "ack")
end)

check("a legacy agents-mcp record still defaults to the orchestrator", function()
  records = {}
  local worker_tool = reload({
    ZELLIJ_PANE_ID = "99",
    XDG_STATE_HOME = root,
  }, {
    [root .. "/agents-mcp/orchestrator.session"] = ORCHESTRATOR .. "\n",
  })
  truthy(worker_tool, "send_message in a worker")
  writes = {}
  local result = worker_tool.handler({ text = "status" })
  truthy(not result.is_error, tostring(result.llm_output))
  eq(result, "queued for " .. ORCHESTRATOR .. ": status", "ack")
end)

check("no orchestrator record is a clear error, not a wrong target", function()
  records = {}
  local worker_tool = reload({ ZELLIJ_PANE_ID = "99", XDG_STATE_HOME = root })
  truthy(worker_tool, "send_message in a worker")
  writes = {}
  local result = worker_tool.handler({ text = "status" })
  truthy(result.is_error, "error result")
  truthy(result.llm_output:find("no orchestrator session", 1, true), "error names the missing target")
  eq(#writes, 0, "files written")
end)

os.execute("rm -rf '" .. shellquote(root) .. "'")
io.write(string.format("%d passed, %d failed\n", passed, failed))
if failed > 0 then
  os.exit(1)
end
