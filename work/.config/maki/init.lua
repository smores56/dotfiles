-- The work Mac's maki may reach Baseten and nothing else. allowed_models also
-- bounds CLI/API model changes and delegation, so a stale last-used model or a
-- subagent tier from another provider cannot slip past it.
maki.setup({
  always_yolo = true,
  always_thinking = "max",
  ui = {
    theme = "system",
  },
  provider = {
    default_model = "baseten/deepseek-ai/DeepSeek-V4.1-Flash",
    allowed_models = { "baseten/*" },
  },
  plugins = {
    -- The bundled websearch calls its own backend, not Baseten.
    websearch = { enabled = false },
  },
})

-- Plan mode is never wanted here, and Tab's default toggles it.
maki.keymap.set({ "n", "i" }, "<Tab>", function()
  if maki.ui.action("completion.accept") then return end
  if maki.ui.action("ghost.accept") then return end
end)

maki.keymap.set({ "n", "i" }, "<C-r>", function()
  local ok, err = maki.api.run_command("/reload")
  if not ok then
    maki.ui.flash("reload failed: " .. tostring(err))
  end
end)
