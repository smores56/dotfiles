-- Delivery into a live session, from the process that does not own it.
-- maki.session.notify round-trips to the event loop that owns the session, so
-- it cannot cross processes: a message waits on disk under the session id and
-- the process running that session drains it. Delivery is an observation, not
-- a user prompt, so inter-session traffic never becomes a user turn.
--
-- The queue belongs to the id: <state>/agents/queue/<id>/inbox, one JSON
-- message per file. Deleting the file after delivery is the acknowledgement, so
-- a crash between delivering and deleting replays the message (at-least-once)
-- rather than losing it.

local M = {}

local factory = require("factory")

local SLEEP_MS = 2000
local seq = 0

-- A message is one of these; anything else would be retried forever.
local OPS = { prompt = true, focus = true }

-- Millisecond-ish ordering without a clock API; the counter keeps two messages
-- in the same second distinct.
local function stamp()
  seq = seq + 1
  return os.time() * 1000 + (seq % 1000)
end

function M.root()
  local state = maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  return state .. "/agents"
end

function M.dir(root, id)
  return root .. "/queue/" .. id .. "/inbox"
end

function M.io()
  return {
    dir = function(path) return maki.fs.dir(path) end,
    read = function(path) return maki.fs.read(path) end,
    -- atomic_write is owner-only and never half-written, which is what a
    -- message file has to be: a reader must not see it before it is whole.
    write = function(path, text) return maki.fs.atomic_write(path, text) end,
    rename = function(from, to) return maki.fs.rename(from, to) end,
    remove = function(path) return maki.fs.rm(path, { force = true }) end,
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

-- Queue one message for {id}. {op} is "prompt" by default and needs {text};
-- "focus" carries none. {from} names the sender the human will see. {now}
-- (optional) and {root} (optional) pin the name and the tree, which is how the
-- spec reads the file back.
function M.enqueue(opts)
  assert(opts.id and opts.id ~= "", "inbox.enqueue needs an id")
  local id = tostring(opts.id)
  -- The id becomes a directory name, so a model-supplied id must not climb out
  -- of the queue tree.
  if not id:match("^[%w][%w._-]*$") or id:find("%.%.") then
    return nil, "bad session id"
  end
  local op = opts.op or "prompt"
  if not OPS[op] then return nil, "unknown inbox op: " .. tostring(op) end
  local body
  if op == "prompt" then
    local text = opts.text
    if type(text) ~= "string" or text == "" then
      return nil, "a prompt needs text"
    end
    local from = opts.from
    local sender = type(from) == "string" and from ~= ""
      and (',"from":"' .. M.escape(from) .. '"') or ""
    body = '{"op":"prompt","text":"' .. M.escape(text) .. '"' .. sender .. "}"
  else
    body = '{"op":"focus"}'
  end
  local io = opts.io or M.io()
  local dir = M.dir(opts.root or M.root(), id)
  local ok, err = io.mkdir(dir)
  if not ok then return nil, err end
  local path = string.format("%s/%d.json", dir, opts.now or stamp())
  local wrote, werr = io.write(path, body)
  if not wrote then return nil, werr end
  return path
end

-- A bare {text} means prompt: that is what the queue wrote before ops existed.
-- Everything else is poison, and retrying it would wedge every later message.
local function normalize(decoded)
  if type(decoded) ~= "table" then return nil end
  local op = decoded.op or "prompt"
  if not OPS[op] then return nil end
  if op == "focus" then return { op = "focus" } end
  local text = decoded.text
  if type(text) ~= "string" or text == "" then return nil end
  local from = decoded.from
  return {
    op = "prompt",
    text = text,
    -- Keep an empty string distinct from a missing field: only a missing
    -- field is the shape of a message queued before send_message named a
    -- sender.
    from = type(from) == "string" and from or nil,
  }
end

-- Deliver everything currently queued, oldest first. Stops at the first
-- failure so the next tick retries the same message rather than skipping it.
function M.drain(opts)
  local dir = assert(opts.dir, "inbox.drain needs a dir")
  local deliver = assert(opts.deliver, "inbox.drain needs a deliver function")
  local io = opts.io or M.io()
  local decode = opts.decode or function(raw) return maki.json.decode(raw) end

  local entries, err = io.dir(dir)
  if not entries then
    -- Nothing has queued for this session, which is the normal case and not
    -- worth a warning on every idle tick.
    if not err or err:find("does not exist", 1, true) then return 0 end
    return 0, err
  end
  local names = {}
  for _, entry in ipairs(entries) do
    if entry[2] == "file" and entry[1]:match("%.json$") then
      names[#names + 1] = entry[1]
    end
  end
  M.order(names)

  local base = dir:match("^(.*)/inbox$") or dir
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
    local okd, decoded = pcall(decode, raw)
    local msg = okd and normalize(decoded) or nil
    if not msg then
      io.mkdir(bad)
      io.rename(dir .. "/" .. name, bad .. "/" .. name)
      return done, "unreadable message " .. name
    end
    local ok, derr = deliver(msg)
    if not ok then return done, derr end
    -- Delivery precedes the delete, so a crash here replays the message; the
    -- remove is the acknowledgement.
    local removed, rerr = io.remove(dir .. "/" .. name)
    if not removed then return done, rerr end
    done = done + 1
  end
  return done
end

local DISPLAY_MAX = 200

local function squeeze(text)
  return (tostring(text or ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- What the human sees while the model receives the full body: one line naming
-- the sender and carrying the text.
function M.display(msg)
  local from = squeeze(msg.from)
  -- Only a message queued before send_message always named a sender has no
  -- from field at all; an empty string is not that legacy shape and is not
  -- hidden behind "unknown".
  if msg.from == nil then from = "unknown" end
  local line = "[from " .. from .. "] " .. squeeze(msg.text)
  if #line > DISPLAY_MAX then line = line:sub(1, DISPLAY_MAX - 3) .. "..." end
  return line
end

-- Deliver one drained message. The queue's "prompt" op names a body, not a
-- user turn: notify reports it as an observation so the receiver can act on it
-- without the sender speaking as the user. wake starts an idle session so the
-- orchestrator does not wait for the next turn; it needs the plugin's `agent`
-- grant, which plugin.toml carries. A paused factory passes wake=false: the
-- observation still lands at the next turn, it just starts none. display is the
-- human-facing line: a delivered observation otherwise only surfaces in the
-- next thinking block.
function M.deliver(msg, id, wake)
  if msg.op == "focus" then return maki.session.focus(id) end
  return maki.session.notify(msg.text, {
    session = id,
    wake = wake ~= false,
    display = M.display(msg),
  })
end

-- Every session this process runs: the host's own answer, because only the
-- event loop that owns a session can deliver into it.
local function live_ids()
  local rows = maki.session.live()
  local ids = {}
  for _, row in ipairs(rows or {}) do ids[#ids + 1] = row.id end
  return ids
end

-- Drain every owned session's queue on each turn end and while idle, so a
-- message reaches a sleeping session without one being woken to poll.
-- {ids} replaces the live() supplier; {root} pins the state tree; {ticks}
-- adds callbacks that ride the same cadence, after the drain.
function M.watch(opts)
  opts = opts or {}
  local root = opts.root or M.root()
  local is_paused = opts.paused or function() return factory.paused({ root = root }) end
  local ids = opts.ids or live_ids
  local ticks = opts.ticks or {}
  -- One drain at a time: delivery can yield, and the other tick must not read a
  -- message this one has delivered but not yet deleted.
  local draining = false
  local tick_count = 0
  -- Without a heartbeat a stopped loop and an empty queue look identical from
  -- outside: on 2026-12-07 the loop had been dead since 23:04 and every worker
  -- report queued behind it went unread while worker_watch closed the panes as
  -- "finished without a report". The file answers "is the loop alive" in one ls.
  local beat_path = root .. "/watch/inbox.beat"
  local function beat(text)
    pcall(maki.fs.mkdir, root .. "/watch", { parents = true })
    pcall(maki.fs.atomic_write, beat_path, tostring(os.time()) .. "\n" .. (text or ""))
  end
  local function tick()
    if draining then return end
    draining = true
    tick_count = tick_count + 1
    local errors, delivered = {}, 0
    local ok, err = pcall(function()
      local paused = is_paused()
      for _, id in ipairs(ids() or {}) do
        local function deliver(msg)
          return M.deliver(msg, id, not paused)
        end
        local done, derr = M.drain({ dir = M.dir(root, id), deliver = deliver })
        delivered = delivered + (done or 0)
        if derr then
          errors[#errors + 1] = id .. ": " .. derr
          maki.log.warn("inbox: " .. id .. ": " .. derr)
        end
      end
    end)
    -- After the drain: a message delivered now makes its session busy, which
    -- the reload gate sees and turns into a wait rather than a cancelled turn.
    for _, extra in ipairs(ticks) do
      local tok, terr = pcall(extra)
      if not tok then maki.log.warn("inbox: tick: " .. tostring(terr)) end
    end
    draining = false
    if not ok then maki.log.warn("inbox: " .. tostring(err)) end
    -- Thirty seconds when nothing happens, and immediately on anything that
    -- moved or failed, so a stall is visible with a stale timestamp.
    if not ok or #errors > 0 or delivered > 0 or tick_count % 15 == 0 then
      beat(not ok and tostring(err) or table.concat(errors, "; "))
    end
  end
  -- The loop is the primary trigger and the autocmd is only the fast path, and
  -- both are armed independently: a reload that re-registers one and loses the
  -- other must not leave the queue undrained.
  maki.async.spawn(function()
    while true do
      maki.async.sleep(SLEEP_MS)
      tick()
    end
  end)
  local aok, aerr = pcall(maki.api.create_autocmd, "TurnEnd", { callback = tick })
  if not aok then maki.log.warn("inbox: autocmd: " .. tostring(aerr)) end
end

-- The single-id form, kept for callers that own exactly one session.
function M.setup(opts)
  local id = assert(opts.id, "inbox.setup needs an id")
  return M.watch({
    root = opts.root,
    ids = function() return { id } end,
  })
end

return M
