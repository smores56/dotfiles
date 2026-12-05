-- Plan state machine for the maki todo plugin. No maki.* calls: plain Lua
-- tests drive this, and the plugin supplies JSON and file I/O.
local M = {}

M.MAX_ITEMS = 50
M.MAX_CONTENT = 200
M.MAX_DETAIL = 4000

local STATUSES = { pending = true, in_progress = true, completed = true, cancelled = true }
local PRIORITIES = { high = true, medium = true, low = true }

function M.new()
  return { version = 1, next_id = 1, items = {} }
end

local function clone(state)
  local out = { version = 1, next_id = state.next_id, items = {} }
  for i, item in ipairs(state.items) do
    out.items[i] = {
      id = item.id,
      content = item.content,
      status = item.status,
      priority = item.priority,
      detail = item.detail,
      created_at = item.created_at,
      updated_at = item.updated_at,
    }
  end
  return out
end

local function find(state, id)
  for index, item in ipairs(state.items) do
    if item.id == id then
      return item, index
    end
  end
  return nil, nil
end

local function truncate(text, width)
  if #text <= width then
    return text
  end
  return text:sub(1, width - 3) .. "..."
end

local function valid_ids(state)
  local ids = {}
  for _, item in ipairs(state.items) do
    ids[#ids + 1] = item.id
  end
  if #ids == 0 then
    return "none"
  end
  return table.concat(ids, ", ")
end

local function valid_content(value)
  return type(value) == "string" and value:match("%S") ~= nil and #value <= M.MAX_CONTENT
end

local function valid_detail(value)
  return type(value) == "string" and #value <= M.MAX_DETAIL
end

local function valid_priority(value)
  return type(value) == "string" and PRIORITIES[value] ~= nil
end

local function op_error(index, message)
  return string.format("op %d: %s", index, message)
end

-- Cancelled items are not work left to do, so they stay out of the denominator.
function M.counts(state)
  local done, total = 0, 0
  for _, item in ipairs(state.items) do
    if item.status ~= "cancelled" then
      total = total + 1
    end
    if item.status == "completed" then
      done = done + 1
    end
  end
  return done, total
end

function M.current(state)
  for _, item in ipairs(state.items) do
    if item.status == "in_progress" then
      return item
    end
  end
  for _, item in ipairs(state.items) do
    if item.status == "pending" then
      return item
    end
  end
  return nil
end

function M.list_text(state)
  if #state.items == 0 then
    return "Plan is empty."
  end
  local lines = {}
  for _, item in ipairs(state.items) do
    lines[#lines + 1] = string.format("%s [%s] %s", item.id, item.status, item.content)
  end
  return table.concat(lines, "\n")
end

-- Returns new_state, ack, err. A failed op yields nil, nil, err and the input
-- state is never touched.
function M.apply(state, ops, now)
  now = now or os.time()
  if type(ops) ~= "table" or #ops == 0 then
    return nil, nil, "ops must be a non-empty array"
  end

  local out = clone(state)
  local added = {}
  local demoted = nil
  local list = false
  local applied = 0

  for index, op in ipairs(ops) do
    if type(op) ~= "table" then
      return nil, nil, op_error(index, "op must be a table")
    end

    local name = op.op
    if name == "list" then
      list = true
    elseif name == "add" then
      if #out.items >= M.MAX_ITEMS then
        return nil, nil, op_error(index, string.format("plan is full (%d items)", M.MAX_ITEMS))
      end
      if not valid_content(op.content) then
        return nil, nil, op_error(
          index,
          string.format("content must be a non-blank string of at most %d characters", M.MAX_CONTENT)
        )
      end
      if op.priority ~= nil and not valid_priority(op.priority) then
        return nil, nil, op_error(index, "priority must be high, medium or low")
      end
      if op.detail ~= nil and not valid_detail(op.detail) then
        return nil, nil, op_error(index, string.format("detail is longer than %d characters", M.MAX_DETAIL))
      end
      local id = "t" .. out.next_id
      out.next_id = out.next_id + 1
      out.items[#out.items + 1] = {
        id = id,
        content = op.content,
        status = "pending",
        priority = op.priority,
        detail = op.detail,
        created_at = now,
        updated_at = now,
      }
      added[#added + 1] = id
      applied = applied + 1
    elseif name == "update" then
      local item = find(out, op.id)
      if not item then
        return nil, nil, op_error(
          index,
          string.format("unknown id %q (valid: %s)", tostring(op.id), valid_ids(out))
        )
      end
      if op.priority ~= nil and op.priority ~= "" and not valid_priority(op.priority) then
        return nil, nil, op_error(index, "priority must be high, medium, low or \"\"")
      end
      if op.detail ~= nil and op.detail ~= "" and not valid_detail(op.detail) then
        return nil, nil, op_error(index, string.format("detail is longer than %d characters", M.MAX_DETAIL))
      end
      if op.status ~= nil and not STATUSES[op.status] then
        return nil, nil, op_error(index, "status must be pending, in_progress, completed or cancelled")
      end
      if op.content ~= nil and not valid_content(op.content) then
        return nil, nil, op_error(
          index,
          string.format("content must be a non-blank string of at most %d characters", M.MAX_CONTENT)
        )
      end

      local changed = false
      if op.content ~= nil then
        item.content = op.content
        changed = true
      end
      if op.priority ~= nil then
        item.priority = op.priority == "" and nil or op.priority
        changed = true
      end
      if op.detail ~= nil then
        item.detail = op.detail == "" and nil or op.detail
        changed = true
      end
      if op.status ~= nil then
        if op.status == "in_progress" then
          for _, other in ipairs(out.items) do
            if other.id ~= item.id and other.status == "in_progress" then
              other.status = "pending"
              other.updated_at = now
              demoted = other.id
            end
          end
        end
        item.status = op.status
        changed = true
      end
      if not changed then
        return nil, nil, op_error(index, "update has no fields")
      end
      item.updated_at = now
      applied = applied + 1
    elseif name == "remove" then
      local _, index_in_state = find(out, op.id)
      if not index_in_state then
        return nil, nil, op_error(
          index,
          string.format("unknown id %q (valid: %s)", tostring(op.id), valid_ids(out))
        )
      end
      table.remove(out.items, index_in_state)
      applied = applied + 1
    elseif name == "move" then
      local item, index_in_state = find(out, op.id)
      if not item then
        return nil, nil, op_error(
          index,
          string.format("unknown id %q (valid: %s)", tostring(op.id), valid_ids(out))
        )
      end
      if op.before == op.id then
        applied = applied + 1
      else
        table.remove(out.items, index_in_state)
        local target = #out.items + 1
        if op.before ~= nil then
          local _, before_index = find(out, op.before)
          if not before_index then
            return nil, nil, op_error(
              index,
              string.format("unknown before id %q (valid: %s)", tostring(op.before), valid_ids(out))
            )
          end
          target = before_index
        end
        table.insert(out.items, target, item)
        applied = applied + 1
      end
    elseif name == "clear" then
      out.items = {}
      applied = applied + 1
    else
      return nil, nil, op_error(index, string.format("unknown op %q", tostring(name)))
    end
  end

  if list then
    return out, M.list_text(out), nil
  end

  local done, total = M.counts(out)
  local ack = {
    string.format("Applied %d op%s. %d/%d done.", applied, applied == 1 and "" or "s", done, total),
  }
  if #added > 0 then
    ack[#ack + 1] = "Added " .. table.concat(added, ", ") .. "."
  end
  if demoted then
    ack[#ack + 1] = "Demoted " .. demoted .. " to pending."
  end
  local current = M.current(out)
  if current then
    ack[#ack + 1] = string.format('Current: %s "%s".', current.id, truncate(current.content, 60))
  end
  return out, table.concat(ack, " "), nil
end

local function json_escape(text)
  local out = { '"' }
  for index = 1, #text do
    local char = text:sub(index, index)
    local byte = text:byte(index)
    if char == '"' then
      out[#out + 1] = '\\"'
    elseif char == "\\" then
      out[#out + 1] = "\\\\"
    elseif char == "\n" then
      out[#out + 1] = "\\n"
    elseif char == "\r" then
      out[#out + 1] = "\\r"
    elseif char == "\t" then
      out[#out + 1] = "\\t"
    elseif byte < 32 then
      out[#out + 1] = string.format("\\u%04x", byte)
    else
      out[#out + 1] = char
    end
  end
  out[#out + 1] = '"'
  return table.concat(out)
end

local function encode_item(item)
  local parts = {
    '"id":' .. json_escape(item.id),
    '"content":' .. json_escape(item.content),
    '"status":' .. json_escape(item.status),
  }
  if item.priority then
    parts[#parts + 1] = '"priority":' .. json_escape(item.priority)
  end
  if item.detail then
    parts[#parts + 1] = '"detail":' .. json_escape(item.detail)
  end
  parts[#parts + 1] = '"created_at":' .. tostring(math.floor(item.created_at or 0))
  parts[#parts + 1] = '"updated_at":' .. tostring(math.floor(item.updated_at or 0))
  return "{" .. table.concat(parts, ",") .. "}"
end

function M.encode(state)
  local items = {}
  for index, item in ipairs(state.items) do
    items[index] = encode_item(item)
  end
  return '{"version":1,"next_id":'
    .. tostring(state.next_id)
    .. ',"items":['
    .. table.concat(items, ",")
    .. "]}"
end

local function normalize(data)
  if type(data.version) == "number" and data.version > 1 then
    return M.new(), string.format("unsupported plan version %d", data.version)
  end

  local out = M.new()
  local seen = {}
  local max_id = 0
  for _, raw in ipairs(type(data.items) == "table" and data.items or {}) do
    if type(raw) == "table" and #out.items < M.MAX_ITEMS then
      local id = tostring(raw.id or "")
      if id ~= "" and not seen[id] then
        local content = type(raw.content) == "string" and raw.content or ""
        if content ~= "" then
          seen[id] = true
          local detail = type(raw.detail) == "string" and raw.detail:sub(1, M.MAX_DETAIL) or nil
          out.items[#out.items + 1] = {
            id = id,
            content = content:sub(1, M.MAX_CONTENT),
            status = STATUSES[raw.status] and raw.status or "pending",
            priority = PRIORITIES[raw.priority] and raw.priority or nil,
            detail = detail,
            created_at = tonumber(raw.created_at) or 0,
            updated_at = tonumber(raw.updated_at) or 0,
          }
          local number = tonumber(id:match("^t(%d+)$"))
          if number and number > max_id then
            max_id = number
          end
        end
      end
    end
  end
  out.next_id = math.max(tonumber(data.next_id) or 1, max_id + 1)

  local saw_current = false
  for _, item in ipairs(out.items) do
    if item.status == "in_progress" then
      if saw_current then
        item.status = "pending"
      else
        saw_current = true
      end
    end
  end

  return out, nil
end

function M.load(text, decode)
  if text == nil or text == "" then
    return M.new(), nil
  end
  if type(decode) ~= "function" then
    return M.new(), "no JSON decoder"
  end
  local ok, data = pcall(decode, text)
  if not ok or type(data) ~= "table" then
    return M.new(), "corrupt plan file"
  end
  return normalize(data)
end

return M
