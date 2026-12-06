-- Housekeeping for the one orchestrator session this maki process runs: the
-- session and terminal title, and the fixed name of the agent tab. init.lua
-- enables this only when agents-orchestrator exported
-- MAKI_ORCHESTRATOR_SESSION, so another maki picks up nothing.
--
-- There is deliberately no event stream: the worker panel renders pane state,
-- and the model runs when the human talks to it.

local M = {}

local SUSHI = "🍣"
local MAX_SLUG = 32
-- A tool-heavy turn spends messages without saying anything, so read deep and
-- keep only the newest text that fits the budget.
local CONTEXT_MSGS = 60
local CONTEXT_CHARS = 2400

-- The title is one direct completion rather than a subagent, so naming costs no
-- session and leaves no task in the list. Flash is three times cheaper than the
-- weak tier for the same job, and reads better with thinking off.
local BASE_URL = "https://api.neuralwatt.com"
local API_URL = BASE_URL .. "/v1/chat/completions"
local MODEL = "deepseek-v4.1-flash"
local TIMEOUT_S = 15

-- Read-only account status. The rate-limit view is scoped to the model this
-- module already names for titles, so the summary stays one model wide.
local QUOTA_URL = BASE_URL .. "/v1/quota"
local RATE_LIMITS_URL = BASE_URL .. "/v1/rate_limits?model=" .. MODEL
local HEALTH_URL = BASE_URL .. "/health"

local session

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

--- Title ------------------------------------------------------------------

-- The agent tab is a fixed landmark: Zellij otherwise takes a tab name from
-- the focused pane's OSC title, which follows whichever maki session is active.
-- agents-tab opens this tab as "agents", so pin that same name once and never
-- touch it again.
local TAB_NAME = "agents"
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

local function pin_tab()
  maki.async.spawn(function()
    if not tab_id then tab_id = tab_of_this_pane() end
    if not tab_id then return end
    zellij({ "rename-tab", "-t", tostring(tab_id), TAB_NAME })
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
    if first_prompt then
      -- This process watched the session start, so its maki title is still
      -- only the first prompt's prefix. The checkout names it until the
      -- completion returns; the completion replaces the session title too.
      current = dir_slug(s.cwd)
    else
      -- A session this process did not see start (resumed, or after /reload)
      -- still carries maki's auto title. When that says nothing, the project
      -- directory is the hint at hand.
      local title = type(s.title) == "string" and s.title or ""
      if title ~= "New session" and not is_nudge(title) then current = slugify(title) end
      if not current or current == "" then current = dir_slug(s.cwd) end
    end
  end
  if not current or current == "" then current = "maki" end
  maki.ui.set_window_title(SUSHI .. ": " .. current)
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

-- One documented GET, decoded into a table. Errors name the endpoint and the
-- HTTP status; the key is never part of the message.
local function get_json(label, url, key)
  local res, err = maki.net.request(url, {
    method = "GET",
    headers = key and { ["Authorization"] = "Bearer " .. key } or nil,
    timeout = TIMEOUT_S,
  })
  if not res then return nil, label .. ": " .. tostring(err) end
  if res.status < 200 or res.status >= 300 then
    local reason = ""
    if res.status == 401 then
      reason = " (unauthorized; check the Neuralwatt key)"
    elseif res.status == 429 then
      reason = " (rate limited)"
    elseif res.status == 503 then
      reason = " (service unavailable)"
    end
    return nil, label .. ": HTTP " .. tostring(res.status) .. reason
  end
  if type(res.body) ~= "string" or res.body == "" then
    return nil, label .. ": empty response"
  end
  local ok, parsed = pcall(maki.json.decode, res.body,
    { luanil = { object = true, array = true } })
  if not ok or type(parsed) ~= "table" then
    return nil, label .. ": invalid JSON response"
  end
  return parsed
end

local function quota_summary(q)
  local sub = type(q.subscription) == "table" and q.subscription or nil
  local free = type(q.daily_free_energy) == "table" and q.daily_free_energy or nil
  local window = sub or free or {}
  local month = type(q.usage) == "table"
    and type(q.usage.current_month) == "table" and q.usage.current_month or {}
  return {
    used_kwh = window.kwh_used,
    limit_kwh = window.kwh_included,
    used_usd = month.cost_usd,
    reset_at = sub and (sub.current_period_end or sub.kwh_reset_date)
      or (free and free.reset_at),
    status = sub and sub.status or (free and "free" or "unknown"),
    in_overage = sub and sub.in_overage,
  }
end

local function rate_limit_summary(r)
  local model = type(r.models) == "table" and r.models[1] or {}
  return {
    tier = r.tier,
    model = model.model,
    floor = model.floor,
    burst_ceiling = model.burst_ceiling,
    effective_concurrency = model.effective_concurrency,
    burst_active = model.burst_active,
  }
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
    -- The title is cosmetic: keep the previous slug and log one line rather
    -- than raising inside the tail.
    maki.log.warn("orchestrator: title: " .. tostring(err))
    return
  end
  local name = slugify(reply)
  -- Keep the previous slug rather than let a nameless one through.
  if name == "" or names_nothing(name) then return end
  local changed = name ~= slug
  slug = name
  apply_title()
  if not changed then return end
  -- maki's own auto title is the first prompt's prefix. Replace it so the
  -- session list and every surface that shows the title read the slug.
  local ok, serr = maki.session.set_title({ id = session, title = name })
  if not ok then maki.log.warn("orchestrator: session title: " .. tostring(serr)) end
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
      -- A long brief is not a title. Slugifying it here made the raw prefix
      -- the "current slug", so the completion reused it instead of naming the
      -- work. Leave the title to the completion, which reads the transcript.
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

-- Read-only account status for the orchestrator session. Returns one encoded
-- summary, or nil plus a message naming the endpoint that failed.
function M.status()
  local key = neuralwatt_key()
  if not key or key == "" then
    return nil, "no Neuralwatt key; run `maki auth login neuralwatt` or set NEURALWATT_API_KEY"
  end
  local quota, qerr = get_json("quota", QUOTA_URL, key)
  if not quota then return nil, "neuralwatt " .. qerr end
  local rate, rerr = get_json("rate limits", RATE_LIMITS_URL, key)
  if not rate then return nil, "neuralwatt " .. rerr end
  local health, herr = get_json("health", HEALTH_URL)
  if not health then return nil, "neuralwatt " .. herr end
  local out = maki.json.encode({
    quota = quota_summary(quota),
    rate_limit = rate_limit_summary(rate),
    health = { status = health.status or "unknown" },
  })
  if not out then return nil, "neuralwatt: could not encode the status" end
  return out
end

-- {session} is the orchestrator session id.
function M.setup(opts)
  session = assert(opts and opts.session, "orchestrator.setup needs a session id")
  install_title()
  pin_tab()
  -- The title outlives a reload only as the terminal's OSC title, so put it
  -- back from the session now instead of waiting for the next turn.
  pcall(apply_title)
end

return M
