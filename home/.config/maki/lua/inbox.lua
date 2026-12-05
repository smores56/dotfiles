-- Delivery for a worker session. The orchestrator's send_message tool writes
-- one JSON file per message; the worker drains them into its own conversation
-- and renames each into delivered/, which is the acknowledgement. The rename
-- is the only record: there is no receipt document to disagree with it.
--
-- maki.session.prompt round-trips to the event loop that owns the live session,
-- so it cannot cross processes. That is why this file exists at all.

local M = {}

local SLEEP_MS = 2000
local seq = 0

-- Millisecond-ish ordering without a clock API; the counter keeps two messages
-- in the same second distinct.
local function stamp()
  seq = seq + 1
  return os.time() * 1000 + (seq % 1000)
end

local function state_root()
  local state = maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  return state .. "/agents/workers"
end

function M.io()
  return {
    dir = function(path) return maki.fs.dir(path) end,
    read = function(path) return maki.fs.read(path) end,
    write = function(path, text) return maki.fs.write(path, text) end,
    rename = function(from, to) return maki.fs.rename(from, to) end,
    mkdir = function(path) return maki.fs.mkdir(path, { parents = true }) end,
  }
end

-- Numeric-aware: 2.json lands before 10.json.
function M.order(names)
  table.sort(names, function(a, b)
    local na = tonumber(a:match("^(%d+)") or "") or math.huge
    local nb = tonumber(b:match("^(%d+)") or "") or math.huge
    if na ~= nb then return na < nb end
    return a < b
  end)
  return names
end

-- Queue one message. {id}, {text}, {now} (optional), {root} (optional), {io}.
function M.enqueue(opts)
  local text = assert(opts.text, "inbox.enqueue needs text")
  assert(opts.id and opts.id ~= "", "inbox.enqueue needs an id")
  local io = opts.io or M.io()
  local base = opts.root or state_root()
  local dir = base .. "/" .. opts.id .. "/inbox"
  local ok, err = io.mkdir(dir)
  if not ok then return nil, err end
  local ts = opts.now or stamp()
  local path = string.format("%s/%d.json", dir, ts)
  local tmp = path .. ".tmp"
  local wrote, werr = io.write(tmp, "{\"text\":\"" .. M.escape(text) .. "\"}")
  if not wrote then return nil, werr end
  local moved, merr = io.rename(tmp, path)
  if not moved then return nil, merr end
  return path
end

-- JSON string escaping for the one field we write. Every C0 control needs an
-- escape, or the file is not valid JSON and decode refuses it.
local ESCAPES = {
  ['"'] = '\\"',
  ["\\"] = "\\\\",
  ["\b"] = "\\b",
  ["\f"] = "\\f",
  ["\n"] = "\\n",
  ["\r"] = "\\r",
  ["\t"] = "\\t",
}

function M.escape(text)
  return (text:gsub('[%z\1-\31\\"]', function(char)
    return ESCAPES[char] or string.format("\\u%04x", char:byte())
  end))
end

-- Deliver everything currently queued, oldest first. Stops at the first
-- failure so the next tick retries the same message rather than skipping it.
function M.drain(opts)
  local dir = assert(opts.dir, "inbox.drain needs a dir")
  local deliver = assert(opts.deliver, "inbox.drain needs a deliver function")
  local io = opts.io or M.io()
  local decode = opts.decode or function(raw) return maki.json.decode(raw) end

  local entries, err = io.dir(dir)
  if not entries then return 0, err end
  local names = {}
  for _, entry in ipairs(entries) do
    if entry[2] == "file" and entry[1]:match("%.json$") then
      names[#names + 1] = entry[1]
    end
  end
  M.order(names)

  local base = dir:match("^(.*)/inbox$") or dir
  local delivered = base .. "/delivered"
  local bad = base .. "/bad"
  local done = 0
  for _, name in ipairs(names) do
    local raw = io.read(dir .. "/" .. name)
    if not raw then
      -- fs.read refuses invalid UTF-8; move it aside rather than wedge on it.
      io.mkdir(bad)
      io.rename(dir .. "/" .. name, bad .. "/" .. name)
      return done, "unreadable message " .. name
    end
    local okd, msg = pcall(decode, raw)
    local text = okd and type(msg) == "table" and msg.text or nil
    if type(text) ~= "string" or text == "" then
      io.mkdir(bad)
      io.rename(dir .. "/" .. name, bad .. "/" .. name)
      return done, "unreadable message " .. name
    end
    local ok, derr = deliver(text)
    if not ok then return done, derr end
    io.mkdir(delivered)
    local moved, merr = io.rename(dir .. "/" .. name, delivered .. "/" .. name)
    if not moved then return done, merr end
    done = done + 1
  end
  return done
end

-- Drain on every turn end and while idle, so a message reaches a sleeping
-- worker without one being woken to poll.
function M.setup(opts)
  local id = assert(opts.id, "inbox.setup needs an id")
  local root = opts.root or state_root()
  local dir = root .. "/" .. id .. "/inbox"
  local io = opts.io or M.io()
  -- One drain at a time: prompt can yield, and the other tick must not read a
  -- message this one has already delivered but not yet renamed.
  local draining = false
  local function tick()
    if draining then return end
    draining = true
    local ok, err = pcall(function()
      local _, derr = M.drain({
        dir = dir,
        io = io,
        deliver = function(text)
          return maki.session.prompt(text, { session = id })
        end,
      })
      if derr then maki.log.warn("inbox: " .. derr) end
    end)
    draining = false
    if not ok then maki.log.warn("inbox: " .. tostring(err)) end
  end
  maki.api.create_autocmd("TurnEnd", { callback = tick })
  maki.async.spawn(function()
    while true do
      maki.async.sleep(SLEEP_MS)
      tick()
    end
  end)
end

return M
