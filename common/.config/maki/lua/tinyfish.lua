-- TinySearch over HTTP: the one TinyFish capability this machine uses.
--
-- The MCP server exposed wallet, monitor, browser, and research tools beside
-- search, and an MCP server only picks up new code on a maki restart. A direct
-- GET keeps the surface to search and makes /reload enough.

local M = {}

local SEARCH_URL = "https://api.search.tinyfish.ai"
local TIMEOUT_S = 20
local LIMIT = 10

-- Percent-encoding for query-string values; everything but RFC 3986
-- unreserved characters is escaped, so a space never splits a value.
local function quote(text)
  return (tostring(text):gsub("[^%w%-%._~]", function(char)
    return string.format("%%%02X", char:byte())
  end))
end

local function key()
  local value = maki.uv.os_getenv("TINYFISH_API_KEY")
  if value and value ~= "" then return value end
  return nil
end

-- Query-string parameters in the order TinySearch documents them. Only the
-- documented names are forwarded, so a model cannot smuggle an unknown key.
local PARAMS = {
  "query", "purpose", "location", "language", "include_domains",
  "exclude_domains", "recency_minutes", "after_date", "before_date",
  "domain_type", "page",
}

local function url_for(input)
  local parts = {}
  for _, name in ipairs(PARAMS) do
    local value = input[name]
    if value ~= nil and value ~= "" then
      parts[#parts + 1] = name .. "=" .. quote(value)
    end
  end
  return SEARCH_URL .. "?" .. table.concat(parts, "&")
end

local function reason(status)
  if status == 400 then return " (invalid request)" end
  if status == 401 then return " (unauthorized; check the TinyFish key)" end
  if status == 402 then return " (daily allowance spent and the wallet is empty)" end
  if status == 429 then return " (rate limited)" end
  if status == 503 then return " (search unavailable; retry with backoff)" end
  return ""
end

-- The response carries more than a model needs (positions, publishers,
-- authors), so keep the fields that make a result useful and cap the count.
local function summarize(body)
  local results = type(body.results) == "table" and body.results or {}
  local out = {}
  for _, result in ipairs(results) do
    if #out >= LIMIT then break end
    if type(result) == "table" then
      out[#out + 1] = {
        title = result.title,
        url = result.url,
        snippet = result.snippet,
        site_name = result.site_name,
        date = result.date,
      }
    end
  end
  return {
    query = body.query,
    total_results = body.total_results,
    page = body.page,
    results = out,
  }
end

function M.search(input)
  local secret = key()
  if not secret then
    return nil, "no TinyFish key; set TINYFISH_API_KEY"
  end
  if type(input) ~= "table" or type(input.query) ~= "string" or input.query == "" then
    return nil, "search needs a query"
  end
  local res, err = maki.net.request(url_for(input), {
    method = "GET",
    headers = { ["X-API-Key"] = secret },
    timeout = TIMEOUT_S,
  })
  if not res then return nil, "tinysearch: " .. tostring(err) end
  if res.status < 200 or res.status >= 300 then
    return nil, "tinysearch: HTTP " .. tostring(res.status) .. reason(res.status)
  end
  if type(res.body) ~= "string" or res.body == "" then
    return nil, "tinysearch: empty response"
  end
  local ok, decoded = pcall(maki.json.decode, res.body, { luanil = { object = true, array = true } })
  if not ok or type(decoded) ~= "table" then
    return nil, "tinysearch: invalid JSON response"
  end
  local encoded, eerr = maki.json.encode(summarize(decoded))
  if not encoded then
    return nil, "tinysearch: could not encode the results: " .. tostring(eerr)
  end
  return encoded
end

function M.setup(_)
  maki.api.register_tool({
    name = "search",
    description = "Search the web through TinySearch and return the top results with title, URL, snippet, and site. Read-only; the API key is never returned.",
    schema = {
      type = "object",
      properties = {
        query = { type = "string", description = "The search query." },
        purpose = { type = "string", description = "Why the results are needed; improves ranking." },
        location = { type = "string", description = "Country code, e.g. US." },
        language = { type = "string", description = "Language code, e.g. en." },
        include_domains = { type = "string", description = "Comma-separated domains to keep." },
        exclude_domains = { type = "string", description = "Comma-separated domains to drop." },
        recency_minutes = { type = "integer", description = "Freshness window in minutes (1-5256000)." },
        after_date = { type = "string", description = "YYYY-MM-DD lower bound." },
        before_date = { type = "string", description = "YYYY-MM-DD upper bound." },
        domain_type = { type = "string", description = "web (default), news, or research_paper." },
        page = { type = "integer", description = "Page number from 0 to 10." },
      },
      required = { "query" },
    },
    permission = "net",
    handler = function(input)
      local out, err = M.search(input)
      if not out then return { is_error = true, llm_output = err } end
      return out
    end,
  })
end

return M
