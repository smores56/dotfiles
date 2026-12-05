-- Housekeeping for the one orchestrator session this maki process runs: the
-- watches that push external changes into the chat, and the tab title.
--
-- Scoped deliberately. init.lua enables this only when agents-orchestrator
-- exported MAKI_ORCHESTRATOR_SESSION, so another maki picks up neither the
-- pushes nor the title. Every watch is a plugin job rather than a background
-- task: a producer that lives as long as the process costs no turns, and one
-- notify per burst wakes the session only when it is idle.
--
-- A change that lands during a turn rides along with the next run instead: it
-- was most likely this agent's own tool call, and waking on it would start a
-- turn that did nothing but read its own footprint.

local M = {}

local SUSHI = "🍣"
local MAX_SLUG = 32
-- A tool-heavy turn spends messages without saying anything, so read deep and
-- keep only the newest text that fits the budget.
local CONTEXT_MSGS = 60
local CONTEXT_CHARS = 2400
local DEBOUNCE_MS = 700
local RESTART_MS = 10000
local MAX_PENDING = 20

-- The title is one direct completion rather than a subagent, so naming costs no
-- session and leaves no task in the list. Flash is three times cheaper than the
-- weak tier for the same job, and reads better with thinking off.
local API_URL = "https://api.neuralwatt.com/v1/chat/completions"
local MODEL = "deepseek-v4.1-flash"
local TIMEOUT_S = 15

local session
local producers = {}
local running = false

-- One session, so the title state is scalars rather than per-id tables.
local first_prompt, latest_prompt, slug
local busy, dirty

-- Prompts that only nudge the agent along name nothing, and neither does a slug
-- built from the same words. A session resumed after a stall starts with one.
local NUDGE_WORDS = {
  ["continue"] = true, ["go"] = true, ["on"] = true, ["keep"] = true,
  ["going"] = true, ["carry"] = true, ["at"] = true, ["it"] = true,
  ["try"] = true, ["again"] = true, ["retry"] = true, ["one"] = true,
  ["more"] = true, ["resume"] = true, ["proceed"] = true, ["next"] = true,
  ["yes"] = true, ["ok"] = true, ["do"] = true, ["please"] = true,
}
-- Words that fill a name rather than name anything.
local VAGUE = { session = true, chat = true, conversation = true, task = true }
-- Clean-bare checkouts sit in <repo>/<branch>, where the branch says nothing
-- and the repo name says what the work is.
local BRANCH_DIRS = { main = true, master = true, dev = true, develop = true, trunk = true }

--- Watches ----------------------------------------------------------------

local function flush(p, wake)
  p.debounce = nil
  if #p.pending == 0 then return end
  local text = table.concat(p.pending, "\n")
  local first = text:match("[^\n]+") or text
  -- notify has no focused-session default, unlike prompt; name it every time.
  local ok, err = maki.session.notify(text, {
    session = session,
    wake = wake,
    display = p.prefix .. first,
  })
  if ok then
    p.pending = {}
    return
  end
  -- Keep the batch for the next flush, but never let a wedged notify grow it.
  while #p.pending > MAX_PENDING do
    table.remove(p.pending, 1)
  end
  maki.log.warn("orchestrator: notify: " .. tostring(err))
end

local function enqueue(p, line)
  if not line or line == "" then return end
  if p.drop and p.drop(line) then return end
  p.pending[#p.pending + 1] = line
  if p.debounce then p.debounce:stop() end
  p.debounce = maki.defer_fn(function()
    flush(p, not running)
  end, DEBOUNCE_MS)
end

local function start(p)
  if p.job then return end
  local id, err = maki.fn.jobstart(p.cmd, {
    scope = "plugin",
    on_stdout = function(_, line)
      enqueue(p, line)
    end,
    on_exit = function(_, code)
      p.job = nil
      maki.log.warn("orchestrator: " .. p.prefix .. "producer exited " .. tostring(code))
      maki.defer_fn(function()
        start(p)
      end, RESTART_MS)
    end,
  })
  if id then
    p.job = id
  else
    maki.log.warn("orchestrator: " .. tostring(err))
    maki.defer_fn(function()
      start(p)
    end, RESTART_MS)
  end
end

--- Title ------------------------------------------------------------------

-- A tab names itself after the OSC title of its only pane. Once a second pane
-- is stacked in it, Zellij follows the active pane instead, so the orchestrator
-- has to rename its tab explicitly.
local tab_id

local function zellij(args)
  local name = maki.uv.os_getenv("ZELLIJ_SESSION_NAME")
  if not name then return nil end
  local cmd = { "zellij", "--session", name, "action" }
  for _, arg in ipairs(args) do cmd[#cmd + 1] = arg end
  return maki.fn.jobstart(cmd, { scope = "plugin" })
end

local function tab_of_this_pane()
  local pane = maki.uv.os_getenv("ZELLIJ_PANE_ID")
  local id = pane and zellij({ "list-panes", "-j" })
  if not id then return nil end
  local result = maki.fn.jobwait(id, 5000)
  if not result or not result.stdout then return nil end
  local raw = type(result.stdout) == "table" and table.concat(result.stdout, "\n") or result.stdout
  local panes = maki.json.decode(raw)
  if type(panes) ~= "table" then return nil end
  for _, p in ipairs(panes) do
    if tostring(p.id) == pane and p.tab_id then return p.tab_id end
  end
  return nil
end

local function rename_tab(title)
  maki.async.spawn(function()
    if not tab_id then tab_id = tab_of_this_pane() end
    if not tab_id then return end
    zellij({ "rename-tab", "-t", tostring(tab_id), title })
  end)
end


local function squeeze(text)
  return (text or ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
end

local function every_word_in(text, allowed)
  local seen = false
  for w in (text or ""):gmatch("%a+") do
    if not allowed[w] then return false end
    seen = true
  end
  return seen
end

local function is_nudge(text)
  local norm = squeeze((text or ""):lower():gsub("%p+", " "))
  return norm == "" or (#norm <= 24 and every_word_in(norm, NUDGE_WORDS))
end

local function slugify(text)
  -- The model is told to answer with just a slug, but drop a "Slug:" label or
  -- backticks and ignore anything past the first line in case it decorates it.
  local line = ((text or ""):lower():gsub("`", ""):match("[^\r\n]+") or "")
  line = line:gsub("^%s*slug:%s*", ""):gsub("^%s+", "")
  local words = {}
  for w in line:gmatch("%w+") do
    words[#words + 1] = w
    if #words == 4 then break end
  end
  local out = table.concat(words, "-")
  if #out > MAX_SLUG then
    out = out:sub(1, MAX_SLUG):gsub("%-%w*$", "")
  end
  return out
end

local function dir_slug(dir)
  if not dir or dir == "" then return "" end
  local base = maki.fs.basename(dir)
  if BRANCH_DIRS[base] then base = maki.fs.basename(maki.fs.dirname(dir)) end
  return slugify(base)
end

local function apply_title()
  local s = maki.session.read({ session = session })
  if not s then return end
  local current = slug
  if not current then
    -- A session this process did not see start (resumed, or after /reload)
    -- still carries maki's auto title, which is its first prompt. When that
    -- says nothing, the project directory is the hint at hand.
    local title = type(s.title) == "string" and s.title or ""
    if title ~= "New session" and not is_nudge(title) then current = slugify(title) end
    if not current or current == "" then current = dir_slug(s.cwd) end
  end
  if current == "" then current = "maki" end
  local name = SUSHI .. ": " .. current
  maki.ui.set_window_title(name)
  rename_tab(name)
end

local function reply_text(msg)
  local out = {}
  for _, block in ipairs(msg and msg.content or {}) do
    if block.type == "text" and type(block.text) == "string" then
      out[#out + 1] = block.text
    end
  end
  return table.concat(out, "\n")
end

-- True for a slug that says only what the person already typed.
local function names_nothing(text)
  for w in (text or ""):gmatch("%a+") do
    if not (NUDGE_WORDS[w] or VAGUE[w]) then return false end
  end
  return true
end

-- Cut to a byte budget without leaving half a UTF-8 character behind.
local function clip(text, max)
  if #text <= max then return text end
  return (maki.text.to_utf8(text:sub(1, max)):gsub("\239\191\189+$", ""))
end

-- What a session is about lives in its transcript, not in the newest message,
-- so read the recent turns. Tool traffic is noise for a title, and reply_text
-- drops it.
local function transcript()
  local msgs = maki.session.messages({ session = session, last = CONTEXT_MSGS })
  if not msgs then return nil end
  local lines, total = {}, 0
  -- Newest first: the work being done now is what must survive the budget.
  for i = #msgs, 1, -1 do
    local m = msgs[i]
    -- A plain turn leaves `kind` null, so name the two report kinds to skip.
    local kind = m.kind
    if kind ~= "observation" and kind ~= "context_update" and m.display_text ~= "" then
      -- The user's own words name the work; the assistant's prose is
      -- supporting detail, so it gets the shorter cut.
      local text = squeeze(clip(reply_text(m), m.role == "user" and 400 or 200))
      if text ~= "" then
        table.insert(lines, 1, (m.role == "user" and "User: " or "Assistant: ") .. text)
        total = total + #text
        if total >= CONTEXT_CHARS then break end
      end
    end
  end
  return #lines > 0 and table.concat(lines, "\n") or nil
end

local SYSTEM = "You title coding sessions. Reply with only a URL slug: 2 to 4 "
  .. "lowercase words joined by hyphens, at most " .. MAX_SLUG
  .. " characters, naming the project, files, or task the session "
  .. "works on. Take that subject from the transcript, even when the "
  .. "newest message only says \"continue\". Reuse the current slug "
  .. "when it already fits. No quotes, punctuation, or explanation."

-- The key `maki auth login neuralwatt` stored, or the env var for a machine
-- that has not logged in.
local function neuralwatt_key()
  local state = maki.uv.os_getenv("XDG_STATE_HOME")
    or (maki.uv.os_homedir() .. "/.local/state")
  local stored = maki.fs.read(state .. "/maki/auth/neuralwatt.json")
  if stored then
    local creds = maki.json.decode(stored)
    if type(creds) == "table" and type(creds.api_key) == "string"
        and creds.api_key ~= "" then
      return creds.api_key
    end
  end
  return maki.uv.os_getenv("NEURALWATT_API_KEY")
end

-- The completion text, or nil plus a reason the title could not be had.
local function name_it(request)
  local key = neuralwatt_key()
  if not key or key == "" then return nil, "no Neuralwatt key" end
  local body = maki.json.encode({
    model = MODEL,
    reasoning_effort = "none",
    temperature = 0,
    max_tokens = 40,
    messages = {
      { role = "system", content = SYSTEM },
      { role = "user", content = request },
    },
  })
  if not body then return nil, "could not encode the request" end
  local res, err = maki.net.request(API_URL, {
    method = "POST",
    headers = {
      ["Authorization"] = "Bearer " .. key,
      ["Content-Type"] = "application/json",
    },
    body = body,
    timeout = TIMEOUT_S,
  })
  if not res then return nil, err end
  if res.status < 200 or res.status >= 300 then
    return nil, "HTTP " .. res.status
  end
  local parsed, perr = maki.json.decode(res.body, { luanil = { object = true, array = true } })
  if not parsed then return nil, "bad JSON: " .. tostring(perr) end
  local choice = parsed.choices and parsed.choices[1]
  local text = choice and choice.message and choice.message.content
  if type(text) ~= "string" or text == "" then return nil, "no content in the reply" end
  return text
end

local function naming_request()
  local body = transcript()
  if not body then
    -- No transcript to read, so use what the autocmds saw.
    local parts = {}
    if first_prompt then parts[#parts + 1] = "Session started with: " .. first_prompt end
    if latest_prompt and latest_prompt ~= first_prompt then
      parts[#parts + 1] = "Latest request: " .. latest_prompt
    end
    body = #parts > 0 and table.concat(parts, "\n\n") or nil
  end
  if not body then return nil end
  local out = {}
  local s = maki.session.read({ session = session })
  if s and s.cwd then out[#out + 1] = "Working directory: " .. s.cwd end
  if slug then out[#out + 1] = "Current slug: " .. slug end
  out[#out + 1] = "Transcript:\n" .. body
  out[#out + 1] = "Slug:"
  return table.concat(out, "\n\n")
end

local function retitle()
  local text = naming_request()
  if not text then return end
  local reply, err = name_it(text)
  if not reply then
    -- The tab title is cosmetic: keep the previous slug and log one line rather
    -- than raising inside the tail.
    maki.log.warn("orchestrator: title: " .. tostring(err))
    return
  end
  local name = slugify(reply)
  -- Keep the previous slug rather than let a nameless one through.
  if name ~= "" and not names_nothing(name) then
    slug = name
    apply_title()
  end
end

local function generate()
  if busy then
    dirty = true
    return
  end
  busy = true
  maki.async.spawn(function()
    -- One tail, so a raise anywhere in naming cannot wedge the session.
    pcall(retitle)
    busy = false
    if dirty then
      dirty = false
      generate()
    end
  end)
end

local function forget()
  first_prompt, latest_prompt = nil, nil
  slug, busy, dirty = nil, nil, nil
end

local function install_title()
  maki.api.create_autocmd("SessionFocusChanged", {
    callback = function()
      local s = maki.session.read()
      if s and s.id == session then apply_title() end
    end,
  })

  maki.api.create_autocmd("TurnStart", {
    callback = function(ev)
      if ev.data.session_id ~= session then return end
      local text = ev.data.text
      if not text then return end
      latest_prompt = text
      if first_prompt then return end
      first_prompt = text
      -- A bare nudge must not become the tab title: apply_title falls back to
      -- the project directory until the transcript has been read for one.
      if not is_nudge(text) then
        slug = slugify(text)
        apply_title()
      end
      generate()
    end,
  })

  maki.api.create_autocmd("TurnEnd", {
    callback = function(ev)
      if ev.data.session_id == session and ev.data.reason ~= "dropped" then generate() end
    end,
  })

  maki.api.create_autocmd({ "SessionEnd", "SessionReset" }, {
    callback = function(ev)
      if ev.data.session_id ~= session then return end
      forget()
      apply_title()
    end,
  })
end

--- API --------------------------------------------------------------------

-- {session} is the orchestrator session id.
function M.setup(opts)
  session = assert(opts and opts.session, "orchestrator.setup needs a session id")
  maki.api.create_autocmd("TurnStart", {
    callback = function(ev)
      if ev.data.session_id ~= session then return end
      running = true
    end,
  })
  maki.api.create_autocmd({ "TurnEnd", "TurnError" }, {
    callback = function(ev)
      if ev.data.session_id ~= session then return end
      running = false
      -- Anything queued during the turn goes into the transcript now, so the
      -- next run starts with it and no extra turn is spent on it.
      for _, p in ipairs(producers) do
        if #p.pending > 0 then
          if p.debounce then p.debounce:stop() end
          p.debounce = maki.defer_fn(function()
            flush(p, false)
          end, 0)
        end
      end
    end,
  })
  install_title()
  -- The title outlives a reload only as the terminal's OSC title, so put it
  -- back from the session now instead of waiting for the next turn.
  pcall(apply_title)
end

-- Start a watch. {spec.cmd} is an argv table whose stdout lines are reported;
-- {spec.prefix} leads the transcript note and the log line, and {spec.drop} is
-- a predicate for lines the watch produced itself and must not report.
function M.watch(spec)
  assert(session, "orchestrator.setup must run before watch")
  local p = {
    cmd = spec.cmd,
    prefix = spec.prefix or "",
    drop = spec.drop,
    pending = {},
    debounce = nil,
    job = nil,
  }
  producers[#producers + 1] = p
  start(p)
  return p
end

return M
