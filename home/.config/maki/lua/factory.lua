-- The factory pause marker: one file whose existence alone stops new lanes and
-- the digest. The orchestrator's maki flips it; readers check it at the point
-- of use, so a /reload or a reboot cannot lose the pause.

local M = {}

-- Existence is the authority; the contents only have to be whole JSON.
local BODY = "{}\n"

function M.root()
  local state = maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  return state .. "/agents"
end

function M.marker(root)
  return (root or M.root()) .. "/paused.json"
end

function M.io()
  return {
    read = function(path) return maki.fs.read(path) end,
    write = function(path, text) return maki.fs.atomic_write(path, text) end,
    rm = function(path) return maki.fs.rm(path, { force = true }) end,
    mkdir = function(path) return maki.fs.mkdir(path, { parents = true }) end,
  }
end

-- {root}, {marker} and {io} pin the tree and the host calls for the spec.
function M.paused(opts)
  opts = opts or {}
  local marker = opts.marker or M.marker(opts.root)
  local io = opts.io or M.io()
  return io.read(marker) ~= nil
end

-- Writing is idempotent: a marker already there is left untouched, so a pause
-- racing a reload still leaves exactly one whole file.
function M.pause(opts)
  opts = opts or {}
  local root = opts.root or M.root()
  local marker = opts.marker or M.marker(root)
  local io = opts.io or M.io()
  if io.read(marker) ~= nil then return marker, false end
  local made, mkdir_err = io.mkdir(root, { parents = true })
  if not made then return nil, mkdir_err end
  local wrote, write_err = io.write(marker, BODY)
  if not wrote then return nil, write_err end
  return marker, true
end

-- Removing the marker is the whole resume until the drain lands; a missing
-- marker is already running, not an error.
function M.resume(opts)
  opts = opts or {}
  local marker = opts.marker or M.marker(opts.root)
  local io = opts.io or M.io()
  if io.read(marker) == nil then return marker, false end
  local removed, rm_err = io.rm(marker)
  if not removed then return nil, rm_err end
  return marker, true
end

local function pause_tool(_input)
  local marker, changed = M.pause()
  if not marker then
    return { is_error = true, llm_output = "could not pause: " .. tostring(changed) }
  end
  if not changed then return "factory already paused: " .. marker end
  return "factory paused: " .. marker
end

local function resume_tool(_input)
  local marker, changed = M.resume()
  if not marker then
    return { is_error = true, llm_output = "could not resume: " .. tostring(changed) }
  end
  if not changed then return "factory already running: " .. marker .. " is absent" end
  return "factory resumed: removed " .. marker
end

local TOOLS = {
  {
    name = "factory_pause",
    description = "Pause the factory: atomically write ~/.local/state/agents/paused.json. While it exists, agents-dispatch refuses new lanes and housekeeping sends no digest. Idempotent.",
    schema = { type = "object", properties = {}, additionalProperties = false },
    handler = pause_tool,
  },
  {
    name = "factory_resume",
    description = "Resume the factory: remove ~/.local/state/agents/paused.json. Idempotent when the marker is already absent.",
    schema = { type = "object", properties = {}, additionalProperties = false },
    handler = resume_tool,
  },
}

function M.setup()
  for _, tool in ipairs(TOOLS) do
    local ok, err = pcall(maki.api.register_tool, tool)
    if not ok then return nil, err end
  end
  return true
end

return M
