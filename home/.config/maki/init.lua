-- The model policy is the one per-lane file: identity and work each ship a
-- lua/model_choice.lua, and a group without one leaves maki's own default.
local model_ok, model_choice = pcall(require, "model_choice")
local provider = model_ok and type(model_choice) == "table" and model_choice or nil

maki.setup({
  always_yolo = true,
  always_thinking = "max",
  ui = {
    theme = "system",
  },
  -- allowed_models also bounds CLI/API model changes and delegation.
  provider = provider,
  plugins = {
    -- The bundled websearch cannot speak TinyFish, which mcp.toml provides.
    websearch = { enabled = false },
    -- lua/todo.lua takes the freed name with incremental ops.
    todo_write = { enabled = false },
  },
})

-- Incremental plan state; the bundled whole-list tool is off above.
local todo_ok, todo_err = pcall(require, "todo")
if not todo_ok then maki.log.warn("todo: load: " .. tostring(todo_err)) end

-- Plan mode is never wanted here, and Tab's default toggles it. Accept a
-- completion or ghost text as usual, then swallow the key instead of falling
-- back to the host's plan/build switch.
maki.keymap.set({ "n", "i" }, "<Tab>", function()
  if maki.ui.action("completion.accept") then return end
  if maki.ui.action("ghost.accept") then return end
end)

-- Picking up a config or plugin edit means typing /reload; Ctrl-R does it in
-- place, from the input or from normal mode.
maki.keymap.set({ "n", "i" }, "<C-r>", function()
  local ok, err = maki.api.run_command("/reload")
  if not ok then
    maki.ui.flash("reload failed: " .. tostring(err))
  end
end)

-- TinyFish's MCP server ships wallet, monitor, and browser-automation tools.
-- A deny rule cannot say "everything but search", and always_yolo bypasses a
-- per-server default, so stop the rest here. plugin.toml carries the grants
-- maki requires for a layer on tools that declare no permission.
maki.api.set_slot("tool.*.input", function(prev, input, ctx)
  if ctx.tool:sub(1, 10) == "tinyfish__" and ctx.tool ~= "tinyfish__search" then
    return nil, "Only the TinyFish `search` tool is available; the rest of the server is denied."
  end
  return prev(input, ctx)
end)

-- The orchestrator session's housekeeping: the sushi tab title.
-- agents-orchestrator exports its id, so every other maki keeps none.
local orchestrator_session = maki.uv.os_getenv("MAKI_ORCHESTRATOR_SESSION")
if not orchestrator_session then
  -- A process that started before agents-orchestrator exported that still knows
  -- itself by the pane id the script recorded, which is what /reload hits.
  local pane = maki.uv.os_getenv("ZELLIJ_PANE_ID")
  local state = maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  local recorded = pane and maki.fs.read(state .. "/agents-mcp/orchestrator.pane")
  if recorded and recorded:gsub("%s+$", "") == pane then
    local saved = maki.fs.read(state .. "/agents-mcp/orchestrator.session")
    -- maki.session.current() is nil while the config loads, so the id the
    -- launcher wrote is the only one available this early.
    orchestrator_session = saved and saved:gsub("%s+$", "") or nil
  end
end
if orchestrator_session and orchestrator_session ~= "" then
  -- Wrapped so a broken module warns instead of silently leaving the tab
  -- unwatched; this failure mode already cost one afternoon.
  local ok, orchestrator = pcall(require, "orchestrator")
  if not ok then
    maki.log.warn("orchestrator: load: " .. tostring(orchestrator))
  else
    local sok, serr = pcall(orchestrator.setup, { session = orchestrator_session })
    if not sok then
      maki.log.warn("orchestrator: setup: " .. tostring(serr))
    end
    -- Steering a live worker: the message lands on disk and the worker's own
    -- plugin delivers it, because prompt cannot cross processes.
    local iok, inbox = pcall(require, "inbox")
    if not iok then
      maki.log.warn("inbox: load: " .. tostring(inbox))
    else
      maki.api.register_tool({
        name = "send_message",
        description = "Queue a message for a worker session. The worker reads it at its next turn; this returns once the message is on disk.",
        schema = {
          type = "object",
          properties = {
            id = { type = "string", description = "The worker session id a dispatch reported." },
            text = { type = "string", description = "What to tell the worker." },
          },
          required = { "id", "text" },
        },
        handler = function(input)
          local path, err = inbox.enqueue({ id = input.id, text = input.text })
          if not path then
            return { is_error = true, llm_output = "could not queue: " .. tostring(err) }
          end
          return "queued for " .. input.id
        end,
      })
    end
    -- The panel: a projection of registry, panes, and attention, which also
    -- collects a run when a worker's tab disappears.
    local pok, panel_view = pcall(require, "panel_view")
    if not pok then
      maki.log.warn("panel: load: " .. tostring(panel_view))
    else
      -- ui.buf cannot be created while the config loads.
      maki.defer_fn(function()
        local vok, verr = pcall(panel_view.setup, { session = orchestrator_session })
        if not vok then maki.log.warn("panel: setup: " .. tostring(verr)) end
      end, 0)
    end
  end
end

-- Every interactive maki advertises the sessions it runs and drains their
-- queues. Only the process that owns a session's event loop can deliver into
-- it, so a session that is not watched here is unreachable from anywhere else.
maki.defer_fn(function()
  -- current() is nil while the config loads: no session is owned yet, so there
  -- is nothing to advertise or drain. /reload lands here again, and the load it
  -- replaced took its own autocmds and tasks with it.
  if not maki.session.current() then return end
  local pok, presence = pcall(require, "presence")
  if not pok then
    maki.log.warn("presence: load: " .. tostring(presence))
  else
    local ok, err = pcall(presence.setup, {})
    if not ok then maki.log.warn("presence: setup: " .. tostring(err)) end
  end
  local iok, inbox = pcall(require, "inbox")
  if not iok then
    maki.log.warn("inbox: load: " .. tostring(inbox))
  else
    local ok, err = pcall(inbox.watch, {})
    if not ok then maki.log.warn("inbox: watch: " .. tostring(err)) end
  end
end, 0)

-- Reset this session's history once it passes half the context window instead
-- of waiting for agent.compaction_buffer's default backstop at 80%.
require("auto_compact").setup({ threshold = 0.5 })

