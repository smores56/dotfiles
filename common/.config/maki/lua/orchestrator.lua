-- The one orchestrator maki process: a fixed identity and the agent tab.
-- init.lua enables this only for the pane agents-orchestrator recorded, because
-- agents-dispatch exports MAKI_ORCHESTRATOR_SESSION to workers too. The name is
-- static: unlike a worker, the orchestrator never lets a completion retitle it
-- on TurnStart/TurnEnd, so the tab is a stable landmark. A stacked pane's row
-- shows the pane name over the OSC title, so both carry the static name.

local M = {}

-- The wand distinguishes the one session that manages the others.
local NAME = "orchestrator"
local TITLE = "🪄 " .. NAME
-- agents-tab opens this tab as "agents", so pin that same name and never let
-- the focused pane's OSC title rename it.
local TAB_NAME = "agents"
local tab_id

-- Read-only account status. The rate-limit view is scoped to the model named
-- here, so the summary stays one model wide.
local BASE_URL = "https://api.neuralwatt.com"
local MODEL = "deepseek-v4.1-flash"
local QUOTA_URL = BASE_URL .. "/v1/quota"
local RATE_LIMITS_URL = BASE_URL .. "/v1/rate_limits?model=" .. MODEL
local HEALTH_URL = BASE_URL .. "/health"
local TIMEOUT_S = 15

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

--- API --------------------------------------------------------------------

-- Which session this process may act as. The pane the launcher recorded is the
-- only proof, because agents-dispatch exports MAKI_ORCHESTRATOR_SESSION to
-- workers too; the env var supplies just the id once the pane matches. A
-- missing file or pane id is a no-op rather than an env-var fallback.
local function recorded_id(read, path)
  local value = read(path)
  if type(value) ~= "string" then return nil end
  value = value:gsub("%s+$", "")
  return value ~= "" and value or nil
end

function M.identity(opts)
  local env = opts and opts.env or {}
  local pane = env.ZELLIJ_PANE_ID
  if type(pane) ~= "string" or pane == "" then return nil end
  local read = (opts and opts.read) or function() return nil end
  local state = (opts and opts.state) or ""
  local recorded = read(state .. "/agents-mcp/orchestrator.pane")
  if type(recorded) ~= "string" or recorded:gsub("%s+$", "") ~= pane then
    return nil
  end
  local from_env = env.MAKI_ORCHESTRATOR_SESSION
  if type(from_env) == "string" and from_env:gsub("%s+$", "") ~= "" then
    return from_env:gsub("%s+$", "")
  end
  return recorded_id(read, state .. "/maki/orchestrator.id")
    or recorded_id(read, state .. "/agents-mcp/orchestrator.session")
end

-- {session} is the orchestrator session id.
function M.setup(opts)
  local session = assert(opts and opts.session, "orchestrator.setup needs a session id")
  -- The name is static, so it is written once at setup and never regenerated
  -- on a turn. A stacked pane's row shows the pane name over the OSC title, so
  -- set both to the same string.
  maki.ui.set_window_title(TITLE)
  local pane = maki.uv.os_getenv("ZELLIJ_PANE_ID")
  if pane and pane ~= "" then zellij({ "rename-pane", "-p", pane, TITLE }) end
  local ok, err = maki.session.set_title({ id = session, title = TITLE })
  if not ok then maki.log.warn("orchestrator: session title: " .. tostring(err)) end
  pin_tab()
end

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

return M
