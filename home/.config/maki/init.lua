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

-- The orchestrator session's housekeeping: the watched event streams and the
-- sushi tab title. agents-orchestrator exports its id, so every other maki
-- keeps neither.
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
  -- Wrapped so a broken module warns instead of silently leaving the session
  -- unwatched; this failure mode already cost one afternoon.
  local ok, orchestrator = pcall(require, "orchestrator")
  if not ok then
    maki.log.warn("orchestrator: load: " .. tostring(orchestrator))
  else
    local sok, serr = pcall(orchestrator.setup, { session = orchestrator_session })
    if not sok then
      maki.log.warn("orchestrator: setup: " .. tostring(serr))
    else
      -- The agents Zellij session's changes: a worker dying, a tab opened or closed.
      -- Renames stay out of the watch entirely: an app echoing its OSC title
      -- (yazi, editors) looks identical to a deliberate rename.
      local wok, werr = pcall(orchestrator.watch, {
        cmd = { "agents-watch", "--stream" },
        prefix = "agents: ",
      })
      if not wok then maki.log.warn("orchestrator: watch: " .. tostring(werr)) end
    end
  end
end

-- Reset this session's history once it passes half the context window instead
-- of waiting for agent.compaction_buffer's default backstop at 80%.
require("auto_compact").setup({ threshold = 0.5 })

