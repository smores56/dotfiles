-- The orchestrator keeps one static name. Unlike the auto-titler it replaced,
-- it never calls the completion or registers TurnStart/TurnEnd handlers; only
-- the agent tab pin remains. A stubbed maki host keeps the spec offline.
local script = (arg and arg[0]) or ""
local dir = script:match("^(.*)[/\\][^/\\]+$") or "."
package.path = dir .. "/../../common/.config/maki/lua/?.lua;" .. package.path

local SECRET = "sk-test-never-print"
local QUOTA_URL = "https://api.neuralwatt.com/v1/quota"
local RATE_LIMITS_URL = "https://api.neuralwatt.com/v1/rate_limits?model=deepseek-v4.1-flash"
local HEALTH_URL = "https://api.neuralwatt.com/health"

local passed, failed = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        io.stderr:write("not ok: " .. name .. ": " .. tostring(err) .. "\n")
    end
end
local function eq(got, want)
    if got ~= want then
        error(string.format("expected %q, got %q", tostring(want), tostring(got)), 2)
    end
end
local function truthy(got, what)
    if not got then error("expected " .. (what or "a truthy value"), 2) end
end

local host = {}

local function reset()
    host.autocmds = {}
    host.window_title = nil
    host.session_title = nil
    host.session_title_id = nil
    host.zellij = {}
    host.bodies = {}
    host.messages_read = 0
    host.session_reads = 0
    host.net_calls = 0
    host.encoded = {}
    host.requests = {}
    host.responses = {}
    host.warnings = {}
    host.messages = nil
    host.cwd = "/srv/git/github.com/smores56/dotfiles"
    host.stored_title = "New session"
    host.stored_key = SECRET
    host.reply = "maki-agent-tab-title"
    host.net_error = nil
    host.pane = "45"

    maki = {
        api = {
            create_autocmd = function(event, opts)
                local events = type(event) == "table" and event or { event }
                for _, name in ipairs(events) do host.autocmds[name] = opts.callback end
            end,
        },
        async = {
            spawn = function(fn) fn() end,
        },
        uv = {
            os_getenv = function(name)
                if name == "ZELLIJ_SESSION_NAME" then return "smorespro" end
                if name == "ZELLIJ_PANE_ID" then return host.pane end
                if name == "XDG_STATE_HOME" then return "/state" end
                return nil
            end,
            os_homedir = function() return "/home/s" end,
        },
        fs = {
            read = function(path)
                if path == "/state/maki/auth/neuralwatt.json" then
                    return host.stored_key and "AUTH" or nil
                end
                return nil
            end,
            basename = function(path) return (path:gsub("/+$", ""):match("([^/]+)$")) end,
            dirname = function(path) return (path:gsub("/+$", ""):match("^(.*)/[^/]+$")) end,
        },
        json = {
            encode = function(value)
                if type(value) == "table" and value.messages then
                    host.bodies[#host.bodies + 1] = value
                    return "encoded"
                end
                host.encoded[#host.encoded + 1] = value
                local parts = {}
                local function walk(v, path)
                    if type(v) == "table" then
                        for k, item in pairs(v) do
                            walk(item, path == "" and tostring(k) or (path .. "." .. tostring(k)))
                        end
                    else
                        parts[#parts + 1] = path .. "=" .. tostring(v)
                    end
                end
                walk(value, "")
                return table.concat(parts, "\n")
            end,
            decode = function(raw)
                if raw == "AUTH" then return { api_key = SECRET } end
                if raw == "PANES" then return { { id = 45, tab_id = 3 } } end
                if raw == "REPLY" then
                    return { choices = { { message = { content = host.reply } } } }
                end
                if raw == "QUOTA" then
                    return {
                        snapshot_at = "2026-12-06T20:08:49Z",
                        balance = { credits_remaining_usd = 40.6302 },
                        usage = { current_month = { cost_usd = 48.9173 } },
                        limits = { rate_limit_tier = "pro" },
                        subscription = {
                            status = "active",
                            current_period_end = "2026-12-08T06:08:16Z",
                            kwh_included = 10,
                            kwh_used = 3.5,
                            in_overage = false,
                        },
                    }
                end
                if raw == "RATE_LIMITS" then
                    return {
                        tier = "pro",
                        models = { {
                            model = "deepseek-ai/DeepSeek-V4.1-Flash",
                            floor = 10,
                            burst_ceiling = 14,
                            effective_concurrency = 14,
                            burst_active = true,
                        } },
                    }
                end
                if raw == "HEALTH" then
                    return { status = "healthy", service = "api-gateway" }
                end
                return nil, "unexpected input"
            end,
        },
        fn = {
            jobstart = function(cmd)
                host.zellij[#host.zellij + 1] = cmd
                return #host.zellij
            end,
            jobwait = function() return { stdout = "PANES" } end,
        },
        net = {
            request = function(url, opts)
                host.net_calls = host.net_calls + 1
                host.requests[#host.requests + 1] = { url = url, headers = opts and opts.headers }
                if host.net_error then return nil, host.net_error end
                local canned = host.responses[url]
                if canned then
                    if canned.error then return nil, canned.error end
                    return { status = canned.status or 200, body = canned.body or "" }
                end
                return { status = 200, body = "REPLY" }
            end,
        },
        session = {
            read = function()
                host.session_reads = host.session_reads + 1
                return { id = "D8", title = "old title" }
            end,
            messages = function()
                host.messages_read = host.messages_read + 1
                return nil
            end,
            set_title = function(opts)
                host.session_title = opts.title
                host.session_title_id = opts.id
                return true
            end,
        },
        ui = {
            set_window_title = function(title) host.window_title = title end,
        },
        log = {
            warn = function(msg) host.warnings[#host.warnings + 1] = msg end,
        },
        text = { to_utf8 = function(s) return s end },
    }

    package.loaded["orchestrator"] = nil
    return require("orchestrator")
end

local function zellij_calls()
    local out = {}
    for _, cmd in ipairs(host.zellij) do out[#out + 1] = table.concat(cmd, " ") end
    return table.concat(out, "\n")
end

test("the tab is pinned once and the session keeps one static name", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "D8" })

    eq(zellij_calls(),
        "zellij --session smorespro action rename-pane -p 45 🪄 orchestrator\n" ..
        "zellij --session smorespro action list-panes -j\n" ..
        "zellij --session smorespro action rename-tab -t 3 agents")
    eq(host.window_title, "🪄 orchestrator")
    eq(host.session_title, "🪄 orchestrator")
    eq(host.session_title_id, "D8")
end)

test("no completion, transcript read, or autocmd is ever installed", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "D8" })

    eq(host.net_calls, 0)
    eq(host.messages_read, 0)
    eq(host.session_reads, 0)
    eq(#host.bodies, 0)
    eq(host.autocmds.TurnStart, nil)
    eq(host.autocmds.TurnEnd, nil)
    eq(host.autocmds.SessionFocusChanged, nil)
end)

test("a reload re-pins the same static name without regenerating it", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "D8" })
    local first = zellij_calls()
    orchestrator.setup({ session = "D8" })

    eq(host.window_title, "🪄 orchestrator")
    eq(host.session_title, "🪄 orchestrator")
    eq(zellij_calls(),
        first .. "\nzellij --session smorespro action rename-pane -p 45 🪄 orchestrator" ..
        "\nzellij --session smorespro action rename-tab -t 3 agents")
    eq(host.net_calls, 0)
end)

test("the orchestrator renames its pane to the same static title", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "D8" })
    local renames = {}
    for _, cmd in ipairs(host.zellij) do
        if cmd[5] == "rename-pane" then renames[#renames + 1] = cmd end
    end
    eq(#renames, 1)
    eq(renames[1][6], "-p")
    eq(renames[1][7], host.pane)
    eq(renames[1][8], host.window_title)
    eq(host.window_title, "🪄 orchestrator")
end)

test("the account status stays available without a key", function()
    local orchestrator = reset()
    host.stored_key = nil
    local out, err = orchestrator.status()
    eq(out, nil)
    truthy(err:find("no Neuralwatt key", 1, true), err)
end)

local function canned_status()
    host.responses[QUOTA_URL] = { body = "QUOTA" }
    host.responses[RATE_LIMITS_URL] = { body = "RATE_LIMITS" }
    host.responses[HEALTH_URL] = { body = "HEALTH" }
end

test("status reports quota, rate limits and health without the key", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    canned_status()
    local out, err = orchestrator.status()
    truthy(out, tostring(err))
    eq(err, nil)
    eq(#host.requests, 3)
    eq(host.requests[1].url, QUOTA_URL)
    eq(host.requests[2].url, RATE_LIMITS_URL)
    eq(host.requests[3].url, HEALTH_URL)
    eq(host.requests[1].headers.Authorization, "Bearer " .. SECRET)
    eq(host.requests[2].headers.Authorization, "Bearer " .. SECRET)
    eq(host.requests[3].headers, nil)
    local summary = host.encoded[#host.encoded]
    eq(summary.quota.used_kwh, 3.5)
    eq(summary.quota.limit_kwh, 10)
    eq(summary.quota.reset_at, "2026-12-08T06:08:16Z")
    eq(summary.quota.status, "active")
    eq(summary.rate_limit.tier, "pro")
    eq(summary.rate_limit.effective_concurrency, 14)
    eq(summary.health.status, "healthy")
    truthy(out:find("used_kwh", 1, true), "the summary carries used")
    truthy(out:find("limit_kwh", 1, true), "the summary carries limit")
    truthy(out:find("reset_at", 1, true), "the summary carries reset")
    truthy(out:find("healthy", 1, true), "the summary carries status")
    eq(out:find(SECRET, 1, true), nil)
end)

test("an empty quota body is a clear error without the key", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    canned_status()
    host.responses[QUOTA_URL] = { body = "" }
    local out, err = orchestrator.status()
    eq(out, nil)
    truthy(err:find("quota: empty response", 1, true), err)
    eq(err:find(SECRET, 1, true), nil)
end)

test("an auth failure is a clear error without the key", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    canned_status()
    host.responses[QUOTA_URL] = { status = 401, body = "denied" }
    local out, err = orchestrator.status()
    eq(out, nil)
    truthy(err:find("HTTP 401", 1, true), err)
    truthy(err:find("unauthorized", 1, true), err)
    eq(err:find(SECRET, 1, true), nil)
end)

test("a missing key is a clear error before any request", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    host.stored_key = nil
    local out, err = orchestrator.status()
    eq(out, nil)
    truthy(err:find("no Neuralwatt key", 1, true), err)
    eq(#host.requests, 0)
    eq(err:find(SECRET, 1, true), nil)
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
