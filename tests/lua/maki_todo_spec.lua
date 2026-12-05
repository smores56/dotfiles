-- Pure state-machine tests for home/.config/maki/lua/todo_state.lua.
-- Run with: lua tests/lua/maki_todo_spec.lua
local script = (arg and arg[0]) or ""
local dir = script:match("^(.*)[/\\][^/\\]+$") or "."
package.path = dir .. "/../../home/.config/maki/lua/?.lua;" .. package.path

local M = require("todo_state")

local passed, failed = 0, 0

local function check(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
  else
    failed = failed + 1
    io.stderr:write("FAIL " .. name .. ": " .. tostring(err) .. "\n")
  end
end

local function eq(actual, expected, what)
  if actual ~= expected then
    error(string.format("%s: expected %q, got %q", what, tostring(expected), tostring(actual)), 2)
  end
end

local function truthy(value, what)
  if not value then
    error(what .. ": expected a truthy value", 2)
  end
end

local function apply(state, ops, now)
  local next_state, ack, err = M.apply(state, ops, now or 100)
  assert(not err, err)
  return next_state, ack
end

local function seeded()
  local state = M.new()
  state, _ = apply(state, {
    { op = "add", content = "read the failing test" },
    { op = "add", content = "write the fix" },
    { op = "add", content = "run the gate" },
  })
  return state
end

check("add assigns stable ids and names them in the ack", function()
  local state, ack = apply(M.new(), {
    { op = "add", content = "one" },
    { op = "add", content = "two" },
  })
  eq(#state.items, 2, "item count")
  eq(state.items[1].id, "t1", "first id")
  eq(state.items[2].id, "t2", "second id")
  truthy(ack:find("Added t1, t2", 1, true), "ack names the new ids")
end)

check("a second in_progress demotes the first", function()
  local state = seeded()
  state, _ = apply(state, { { op = "update", id = "t1", status = "in_progress" } })
  local ack
  state, ack = apply(state, { { op = "update", id = "t2", status = "in_progress" } })
  eq(state.items[1].status, "pending", "previous in_progress")
  eq(state.items[2].status, "in_progress", "new in_progress")
  truthy(ack:find("Demoted t1", 1, true), "ack names the demotion")
end)

check("an invalid op rejects the whole batch and leaves the input untouched", function()
  local state = seeded()
  local next_state, _, err = M.apply(state, {
    { op = "update", id = "t1", status = "completed" },
    { op = "update", id = "t9", status = "completed" },
  }, 100)
  eq(next_state, nil, "no new state")
  truthy(err:find("op 2", 1, true), "error names the op index")
  truthy(err:find("t9", 1, true), "error names the bad id")
  eq(state.items[1].status, "pending", "original state is untouched")
end)

check("empty content is rejected", function()
  local _, _, err = M.apply(M.new(), { { op = "add", content = "  " } }, 100)
  truthy(err and err:find("content", 1, true), "content error")
end)

check("remove deletes an item and keeps the rest in order", function()
  local state = seeded()
  state = apply(state, { { op = "remove", id = "t2" } })
  eq(#state.items, 2, "item count")
  eq(state.items[1].id, "t1", "first")
  eq(state.items[2].id, "t3", "second")
end)

check("move places an item before another", function()
  local state = seeded()
  state = apply(state, { { op = "move", id = "t3", before = "t1" } })
  eq(state.items[1].id, "t3", "moved first")
  eq(state.items[2].id, "t1", "shifted")
  eq(state.items[3].id, "t2", "last")
end)

check("move before itself is a no-op", function()
  local state = seeded()
  state = apply(state, { { op = "move", id = "t2", before = "t2" } })
  eq(state.items[1].id, "t1", "first")
  eq(state.items[2].id, "t2", "unchanged")
  eq(state.items[3].id, "t3", "last")
end)

check("clear empties the plan", function()
  local state = seeded()
  state = apply(state, { { op = "clear" } })
  eq(#state.items, 0, "item count")
end)

check("list returns ids, statuses and content", function()
  local state = seeded()
  local _, ack = apply(state, { { op = "list" } })
  truthy(ack:find("t1 [pending] read the failing test", 1, true), "first line")
  truthy(ack:find("t3 [pending] run the gate", 1, true), "last line")
end)

check("counts exclude cancelled items and current prefers in_progress", function()
  local state = seeded()
  state = apply(state, {
    { op = "update", id = "t1", status = "completed" },
    { op = "update", id = "t2", status = "cancelled" },
    { op = "update", id = "t3", status = "in_progress" },
  })
  local done, total = M.counts(state)
  eq(done, 1, "done")
  eq(total, 2, "total excludes cancelled")
  eq(M.current(state).id, "t3", "current")
end)

check("encode writes valid JSON and escapes strings", function()
  local state = M.new()
  state = apply(state, { { op = "add", content = 'say "hi"', detail = "line1\nline2" } })
  local json = M.encode(state)
  local out = os.getenv("MAKI_TODO_ENCODE_OUT")
  if out then
    local file = assert(io.open(out, "w"))
    file:write(json)
    file:close()
  end
  eq(json:sub(1, 1), "{", "object start")
  truthy(json:find('"version":1', 1, true), "version")
  truthy(json:find('\\"hi\\"', 1, true), "escaped content")
  truthy(json:find('line1\\nline2', 1, true), "escaped detail")
  truthy(json:find('"items":[', 1, true), "items array")
end)

check("load treats a nil decoder result as a corrupt file", function()
  local state, err = M.load("x", function()
    return nil, "bad json"
  end)
  eq(#state.items, 0, "empty plan")
  truthy(err, "error")
end)

check("load treats a decoder failure as a corrupt file", function()
  local state, err = M.load("{not json", function()
    error("bad json")
  end)
  eq(#state.items, 0, "empty plan")
  truthy(err, "error")
end)

check("load normalizes unknown statuses, rebuilds next_id and keeps one in_progress", function()
  local state, err = M.load("{}", function()
    return {
      version = 1,
      next_id = 1,
      items = {
        { id = "t4", content = "keep", status = "weird" },
        { id = "t9", content = "too", status = "in_progress" },
        { id = "t10", content = "third", status = "in_progress" },
      },
    }
  end)
  eq(err, nil, "no error")
  eq(state.items[1].status, "pending", "unknown status")
  eq(state.items[2].status, "in_progress", "first current kept")
  eq(state.items[3].status, "pending", "second current demoted")
  eq(state.next_id, 11, "next id")
end)

check("load rejects a newer plan version", function()
  local state, err = M.load("{}", function()
    return { version = 2, items = {} }
  end)
  eq(#state.items, 0, "empty plan")
  truthy(err and err:find("version", 1, true), "version error")
end)

check("the item cap rejects the batch", function()
  local state = M.new()
  local ops = {}
  for i = 1, M.MAX_ITEMS + 1 do
    ops[#ops + 1] = { op = "add", content = "step " .. i }
  end
  local _, _, err = M.apply(state, ops, 100)
  truthy(err and err:find("full", 1, true), "full error")
  eq(#state.items, 0, "state untouched")
end)


check("the pointer reports done/total and the next step", function()
  local state = seeded()
  state = apply(state, {
    { op = "update", id = "t1", status = "completed" },
    { op = "update", id = "t2", status = "in_progress" },
  })
  eq(M.pointer(state), "1/3 · write the fix", "pointer")
  eq(M.pointer(M.new()), nil, "no plan")
end)

check("the panel shows names, the current detail, and folded summaries", function()
  local state = M.new()
  local ops = {}
  for i = 1, 7 do
    ops[#ops + 1] = { op = "add", content = "step " .. i }
  end
  state = apply(state, ops)
  state = apply(state, {
    { op = "update", id = "t1", status = "completed" },
    { op = "update", id = "t2", status = "completed" },
    { op = "update", id = "t3", status = "in_progress", detail = "the current body" },
  })
  local lines = M.panel_lines(state, {})
  local text = {}
  for i, line in ipairs(lines) do
    text[i] = line.text
  end
  eq(text[1], "[>] step 3", "current first")
  eq(text[2], "    the current body", "current detail")
  eq(lines[2].style, "detail", "detail style")
  truthy(table.concat(text, "\n"):find("2 done", 1, true), "completed folded")
end)

check("the panel puts a later current step first", function()
  local state = M.new()
  local ops = {}
  for i = 1, 6 do
    ops[#ops + 1] = { op = "add", content = "step " .. i }
  end
  state = apply(state, ops)
  state = apply(state, { { op = "update", id = "t4", status = "in_progress" } })
  local lines = M.panel_lines(state, {})
  eq(lines[1].text, "[>] step 4", "current first")
end)

check("truncation stays valid UTF-8", function()
  local state = M.new()
  state = apply(state, { { op = "add", content = string.rep("汉", 20) } })
  state = apply(state, { { op = "update", id = "t1", status = "in_progress" } })
  truthy(utf8.len(M.pointer(state)), "valid utf8")
end)

check("the transcript diff names changes and a reorder", function()
  local before = seeded()
  local after = apply(before, {
    { op = "update", id = "t1", status = "completed" },
    { op = "add", content = "write the test" },
  })
  local text = table.concat(M.diff_lines(before, after), "\n")
  truthy(text:find("completed", 1, true), "status change")
  truthy(text:find("write the test", 1, true), "added item")
  truthy(not text:find("run the gate", 1, true), "unchanged items are omitted")
  local moved = apply(before, { { op = "move", id = "t3", before = "t1" } })
  truthy(table.concat(M.diff_lines(before, moved), "\n"):find("reordered", 1, true), "reorder")
end)

io.write(string.format("%d passed, %d failed\n", passed, failed))
if failed > 0 then
  os.exit(1)
end
