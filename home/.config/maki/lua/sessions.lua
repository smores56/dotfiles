-- One lookup for the two records the dispatcher leaves on disk:
-- <state>/agents/workers/<id>.json names a dispatched session (its run slug and
-- pane) and <state>/agents/sessions/<id>.json is the live presence record. A
-- caller addresses a session by either name and gets the one id the inbox needs,
-- so the slug -> id -> pane mapping lives here instead of in every caller.

local M = {}

function M.root()
  local state = maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  return state .. "/agents"
end

-- list-panes spells a pane `terminal_80`; the watcher and the records compare
-- the bare number.
function M.normalize(pane)
  return (tostring(pane):gsub("^terminal_", ""))
end

-- The dispatch slug: the run a gated dispatch started, falling back to the name
-- it spawned the pane under. Read-only work has run = null.
function M.slug(record)
  if type(record) ~= "table" then return nil end
  for _, key in ipairs({ "run", "name" }) do
    local value = record[key]
    if type(value) == "string" and value ~= "" then return value end
  end
  return nil
end

-- A maki id is base58 (21-22 chars) or a legacy hex UUID; a slug is not. This
-- only decides whether an unmatched target can still be an id, because an id
-- that has no record yet is how a session is addressed before it advertises.
function M.looks_id(target)
  return target:match("^[%w]+$") ~= nil and #target >= 20
end

local function files(dir)
  local entries = maki.fs.dir(dir)
  local out = {}
  for _, entry in ipairs(entries or {}) do
    local name, kind = entry[1], entry[2]
    if kind == "file" and name:match("%.json$") then out[#out + 1] = name end
  end
  table.sort(out)
  return out
end

local function records(dir)
  local out = {}
  for _, name in ipairs(files(dir)) do
    local raw = maki.fs.read(dir .. "/" .. name)
    if raw then
      local ok, decoded = pcall(maki.json.decode, raw)
      if ok and type(decoded) == "table" then out[#out + 1] = decoded end
    end
  end
  return out
end

local function label(entry)
  if entry.slug then return entry.slug .. " (" .. entry.id .. ")" end
  return entry.id
end

local function candidates(entries)
  if #entries == 0 then return "none" end
  local names = {}
  for _, entry in ipairs(entries) do names[#names + 1] = label(entry) end
  return table.concat(names, ", ")
end

-- Every session either record knows: dispatches carry a slug and a pane, the
-- live presence records add the orchestrator and refresh a dispatch's pane.
function M.list(opts)
  local root = (opts and opts.root) or M.root()
  local entries, index = {}, {}
  for _, name in ipairs(files(root .. "/workers")) do
    local raw = maki.fs.read(root .. "/workers/" .. name)
    local ok, record = pcall(maki.json.decode, raw or "")
    if ok and type(record) == "table" then
      local entry = {
        id = name:match("^(.*)%.json$"),
        slug = M.slug(record),
        pane = record.pane and M.normalize(record.pane),
        tab = record.tab,
        -- A worker record is a dispatch, which is what the watch scopes to.
        dispatched = true,
      }
      entries[#entries + 1] = entry
      index[entry.id] = entry
    end
  end
  for _, record in ipairs(records(root .. "/sessions")) do
    if type(record.id) == "string" then
      local entry = index[record.id]
      if entry then
        if record.pane then entry.pane = M.normalize(record.pane) end
      else
        entries[#entries + 1] = {
          id = record.id,
          slug = nil,
          pane = record.pane and M.normalize(record.pane),
        }
      end
    end
  end
  table.sort(entries, function(a, b)
    local left, right = a.slug or a.id, b.slug or b.id
    if left ~= right then return left < right end
    return a.id < b.id
  end)
  return entries
end

function M.by_id(id, opts)
  for _, entry in ipairs(M.list(opts)) do
    if entry.id == id then return entry end
  end
  return nil
end

-- An id or a dispatch slug becomes {id, slug, pane}. A target with no record is
-- still an id if it has an id's shape; everything else is a slug that must name
-- exactly one dispatch.
function M.resolve(target, opts)
  if type(target) ~= "string" or target == "" then
    return nil, "no target session"
  end
  local entries = M.list(opts)
  -- An exact id match wins even when the target is not id-shaped: a dispatch
  -- slug is now its session id, and the orchestrator id may be a plain word.
  for _, entry in ipairs(entries) do
    if entry.id == target then return entry end
  end
  local matches = {}
  for _, entry in ipairs(entries) do
    if entry.slug == target then matches[#matches + 1] = entry end
  end
  if #matches == 1 then return matches[1] end
  if #matches > 1 then
    local named = {}
    for _, entry in ipairs(matches) do
      named[#named + 1] = label(entry) .. (entry.pane and (" pane " .. entry.pane) or "")
    end
    return nil, string.format('ambiguous slug "%s": %s', target, table.concat(named, ", "))
  end
  if M.looks_id(target) then return { id = target } end
  return nil, string.format('unknown session "%s"; candidates: %s', target, candidates(entries))
end

-- The one slug -> id map agents-dispatch writes. A missing or malformed file is
-- an empty map, so a bad write cannot break message delivery.
function M.sid_map(opts)
  local root = (opts and opts.root) or M.root()
  local raw = maki.fs.read(root .. "/sid-map.json")
  if not raw then return {} end
  local ok, decoded = pcall(maki.json.decode, raw)
  if not ok or type(decoded) ~= "table" then return {} end
  return decoded
end

-- The sender a queued message carries: the dispatch slug when the map records
-- one for this session, else the session's own id. Never empty for a real id,
-- so the inbox always has a name to render.
function M.sender(id, opts)
  if type(id) ~= "string" or id == "" then return nil end
  for slug, record in pairs(M.sid_map(opts)) do
    if type(slug) == "string" and slug ~= "" and type(record) == "table" and record.id == id then
      return slug
    end
  end
  local entry = M.by_id(id, opts)
  if entry and entry.slug then return entry.slug end
  return id
end

-- A dispatched worker's report is proven by the timestamp the orchestrator
-- accepted it, never by the body: <state>/agents/workers/<id>/reported holds
-- one epoch second. The directory sits beside the dispatcher's <id>.json and
-- is ignored by the JSON listing above.
function M.reported_path(root, id)
  return ((root and root ~= "") and root or M.root()) .. "/workers/" .. id .. "/reported"
end

-- A deliberate close is proven the same way a report is: a sidecar beside the
-- dispatch record, written by the tool that closes the pane. The watch consumes
-- it, so an id whose pane is resurrected is watched again.
function M.closed_path(root, id)
  return ((root and root ~= "") and root or M.root()) .. "/workers/" .. id .. "/closed"
end

local function mark(path, now)
  local ok, err = maki.fs.mkdir(maki.fs.dirname(path), { parents = true })
  if not ok then return nil, err end
  local wrote, werr = maki.fs.atomic_write(path, tostring(now or os.time()))
  if not wrote then return nil, werr end
  return path
end

function M.mark_closed(id, opts)
  opts = opts or {}
  return mark(M.closed_path(opts.root, id), opts.now)
end

function M.take_closed(root, id)
  local path = M.closed_path(root, id)
  if maki.fs.read(path) == nil then return false end
  maki.fs.rm(path, { force = true })
  return true
end

function M.record(id, opts)
  opts = opts or {}
  local path = M.reported_path(opts.root, id)
  local ok, err = maki.fs.mkdir(maki.fs.dirname(path), { parents = true })
  if not ok then return nil, err end
  local wrote, werr = maki.fs.atomic_write(path, tostring(opts.now or os.time()))
  if not wrote then return nil, werr end
  return path
end

-- Only a sender with a dispatch record is a worker, so the orchestrator and
-- the human's own sessions never leave a report marker.
function M.delivered(msg, opts)
  if type(msg) ~= "table" or msg.op ~= "prompt" then return nil end
  local from = msg.from
  if type(from) ~= "string" or from == "" then return nil end
  local entry = M.resolve(from, opts)
  if not entry or not entry.dispatched then return nil end
  return M.record(entry.id, opts)
end

-- init.lua loads the inbox before this module, and its watch calls the module
-- table's deliver, so wrapping here records a report without touching
-- inbox.lua. The marker stops a /reload from stacking wrappers.
local function hook_inbox()
  local ok, inbox = pcall(require, "inbox")
  if not ok or type(inbox) ~= "table" or type(inbox.deliver) ~= "function" then return end
  if inbox.sessions_reports_hooked then return end
  inbox.sessions_reports_hooked = true
  local deliver = inbox.deliver
  inbox.deliver = function(msg, id)
    local delivered, err = deliver(msg, id)
    if delivered then
      local rok, rerr = pcall(M.delivered, msg)
      if not rok and maki.log and maki.log.warn then
        maki.log.warn("sessions: report: " .. tostring(rerr))
      end
    end
    return delivered, err
  end
end

hook_inbox()

return M
