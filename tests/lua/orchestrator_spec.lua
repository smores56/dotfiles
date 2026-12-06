-- The orchestrator's title path, driven through the autocmds it installs: the
-- agent tab is pinned once to a fixed name, while the completion names the
-- session and terminal window from the transcript rather than from the first
-- prompt's prefix. A stubbed maki host keeps the spec offline.
local script = (arg and arg[0]) or ""
local dir = script:match("^(.*)[/\\][^/\\]+$") or "."
package.path = dir .. "/../../home/.config/maki/lua/?.lua;" .. package.path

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

-- A maki host shaped like the one the plugin runs against. Everything the
-- orchestrator touches is observed: the zellij argv, the completion request,
-- the two titles, and the autocmds setup installs.
local function reset()
    host.autocmds = {}
    host.window_title = nil
    host.session_title = nil
    host.session_title_id = nil
    host.zellij = {}
    host.bodies = {}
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
    host.pane = "80"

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
                if raw == "PANES" then return { { id = 80, tab_id = 3 } } end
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
            read = function() return { id = "S", cwd = host.cwd, title = host.stored_title } end,
            messages = function() return host.messages end,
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
        text = {
            to_utf8 = function(s) return s end,
        },
    }

    -- The module keeps one session's state in locals, so a fresh require is
    -- what isolates one test from the next.
    package.loaded["orchestrator"] = nil
    return require("orchestrator")
end

local function turn_start(text)
    host.autocmds.TurnStart({ data = { session_id = "S", text = text } })
end
local function turn_end()
    host.autocmds.TurnEnd({ data = { session_id = "S", reason = "finished" } })
end
local function focus()
    host.autocmds.SessionFocusChanged({ data = { session_id = "S" } })
end
local function user_message(text)
    return { id = "m1", role = "user", kind = "turn", content = { { type = "text", text = text } } }
end
local function zellij_calls()
    local out = {}
    for _, cmd in ipairs(host.zellij) do out[#out + 1] = table.concat(cmd, " ") end
    return table.concat(out, "\n")
end

local brief = "Goal: Build #1420 (Auto-title and static agent tab in the Lua plugin, " ..
    "not the maki core). Everything is in home/.config/maki/lua/orchestrator.lua: " ..
    "it derives a session title today by slugifying the maki session title."
local prose = "Could you please take a look at why the flaky exporter test fails " ..
    "on the second run and then make it stop depending on wall-clock time?"

test("the agent tab is pinned once to a fixed name", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    eq(zellij_calls(),
        "zellij --session smorespro action list-panes -j\n" ..
        "zellij --session smorespro action rename-tab -t 3 agents")

    -- Neither the first turn nor a focus change renames the tab from the
    -- session's title: the pinned name is the whole behavior.
    host.messages = { user_message(brief) }
    turn_start(brief)
    turn_end()
    focus()
    eq(zellij_calls(),
        "zellij --session smorespro action list-panes -j\n" ..
        "zellij --session smorespro action rename-tab -t 3 agents")
end)

test("the first completion never offers the prompt prefix as the current slug", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    host.messages = { user_message(brief) }
    turn_start(brief)

    eq(#host.bodies, 1)
    local request = host.bodies[1].messages[2].content
    eq(request:find("Current slug", 1, true), nil)
    truthy(request:find(brief, 1, true), "the transcript reaches the model")
    eq(host.window_title, "🍣: maki-agent-tab-title")
    eq(host.session_title, "maki-agent-tab-title")
    eq(host.session_title_id, "S")
end)

test("a brief and a prose first prompt are both named by the completion", function()
    for _, prompt in ipairs({ brief, prose }) do
        local orchestrator = reset()
        orchestrator.setup({ session = "S" })
        host.messages = { user_message(prompt) }
        turn_start(prompt)
        eq(host.session_title, "maki-agent-tab-title")
        eq(host.window_title, "🍣: maki-agent-tab-title")
    end
end)

test("a bare nudge is still named from the transcript", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    host.messages = { user_message(brief) }
    turn_start("continue")
    eq(host.session_title, "maki-agent-tab-title")
end)

test("a failed completion leaves the checkout name, never the prompt prefix", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    host.net_error = "offline"
    host.messages = { user_message(brief) }
    turn_start(brief)
    eq(host.window_title, "🍣: dotfiles")
    eq(host.session_title, nil)
    eq(#host.warnings, 1)
    truthy(host.warnings[1]:find("offline", 1, true), "the failure is logged")
end)

test("a reloaded session keeps its stored slug in the window title", function()
    local orchestrator = reset()
    host.stored_title = "maki-agent-tab-title"
    orchestrator.setup({ session = "S" })
    eq(host.window_title, "🍣: maki-agent-tab-title")
end)

test("later completions reuse the generated slug", function()
    local orchestrator = reset()
    orchestrator.setup({ session = "S" })
    host.messages = { user_message(brief) }
    turn_start(brief)
    turn_end()
    eq(#host.bodies, 2)
    truthy(host.bodies[2].messages[2].content:find(
        "Current slug: maki-agent-tab-title", 1, true), "the good slug is offered back")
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
