-- TinySearch's Lua tool, driven against a stubbed host: the URL and headers it
-- sends, the fields it keeps, and the key it must never print.
local script = (arg and arg[0]) or ""
local dir = script:match("^(.*)[/\\][^/\\]+$") or "."
package.path = dir .. "/../../common/.config/maki/lua/?.lua;" .. package.path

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

local SECRET = "tf-secret-value"
local host = {}

local function reset()
    host.requests = {}
    host.responses = {}
    host.encoded = {}
    host.key = SECRET

    maki = {
        uv = {
            os_getenv = function(name)
                if name == "TINYFISH_API_KEY" then return host.key end
                return nil
            end,
        },
        net = {
            request = function(url, opts)
                host.requests[#host.requests + 1] = { url = url, opts = opts }
                local reply = host.responses[#host.requests]
                if reply == nil then return nil, "connection refused" end
                return reply
            end,
        },
        json = {
            encode = function(value)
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
                if raw == "RESULTS" then
                    return {
                        query = "web automation tools",
                        total_results = 12,
                        page = 0,
                        results = {
                            { position = 1, site_name = "tinyfish.ai", title = "TinyFish",
                              snippet = "Automate any website", url = "https://tinyfish.ai" },
                            { position = 2, site_name = "example.com", title = "Example",
                              snippet = "Second result", url = "https://example.com/x" },
                        },
                    }
                end
                return nil
            end,
        },
        api = { register_tool = function(spec) host.tool = spec end },
        log = { warn = function() end },
    }
end

local function require_module()
    package.loaded["tinyfish"] = nil
    return require("tinyfish")
end

test("a search sends the query and key and keeps the useful fields", function()
    reset()
    host.responses[1] = { status = 200, body = "RESULTS" }
    local out, err = require_module().search({ query = "web automation tools" })
    if not out then error(tostring(err), 2) end
    eq(host.requests[1].url, "https://api.search.tinyfish.ai?query=web%20automation%20tools")
    eq(host.requests[1].opts.method, "GET")
    eq(host.requests[1].opts.headers["X-API-Key"], SECRET)
    truthy(out:find("title=TinyFish", 1, true), out)
    truthy(out:find("url=https://example.com/x", 1, true), out)
    truthy(out:find("snippet=Second result", 1, true), out)
    truthy(out:find("site_name=tinyfish.ai", 1, true), out)
    truthy(out:find("total_results=12", 1, true), out)
end)

test("the key never appears in the result", function()
    reset()
    host.responses[1] = { status = 200, body = "RESULTS" }
    local out, err = require_module().search({ query = "q" })
    if not out then error(tostring(err), 2) end
    eq(out:find(SECRET, 1, true), nil)
    eq(tostring(err):find(SECRET, 1, true), nil)
end)

test("documented filters are forwarded and unknown keys are dropped", function()
    reset()
    host.responses[1] = { status = 200, body = "RESULTS" }
    require_module().search({
        query = "q",
        include_domains = "github.com,arxiv.org",
        after_date = "2026-06-01",
        page = 2,
        bogus = "drop-me",
    })
    local url = host.requests[1].url
    truthy(url:find("include_domains=github.com%2Carxiv.org", 1, true), url)
    truthy(url:find("after_date=2026-06-01", 1, true), url)
    truthy(url:find("page=2", 1, true), url)
    eq(url:find("bogus", 1, true), nil)
end)

test("a missing key makes no request and says so", function()
    reset()
    host.key = nil
    local out, err = require_module().search({ query = "q" })
    eq(out, nil)
    truthy(tostring(err):find("no TinyFish key", 1, true), err)
    eq(#host.requests, 0)
end)

test("an empty query is refused", function()
    reset()
    local out, err = require_module().search({})
    eq(out, nil)
    truthy(tostring(err):find("needs a query", 1, true), err)
    eq(#host.requests, 0)
end)

test("rate limits and empty bodies are clear errors", function()
    reset()
    host.responses[1] = { status = 429, body = "" }
    local out, err = require_module().search({ query = "q" })
    eq(out, nil)
    truthy(tostring(err):find("HTTP 429 (rate limited)", 1, true), err)

    reset()
    host.responses[1] = { status = 200, body = "" }
    out, err = require_module().search({ query = "q" })
    eq(out, nil)
    truthy(tostring(err):find("empty response", 1, true), err)

    reset()
    host.responses[1] = { status = 500, body = "boom" }
    out, err = require_module().search({ query = "q" })
    eq(out, nil)
    truthy(tostring(err):find("HTTP 500", 1, true), err)
end)

test("setup registers one net-permission tool named search", function()
    reset()
    require_module().setup({})
    eq(host.tool.name, "search")
    eq(host.tool.permission, "net")
    truthy(host.tool.schema.required[1] == "query")
end)

io.stdout:write(string.format("tinyfish: %d passed, %d failed\n", passed, failed))
if failed > 0 then os.exit(1) end
