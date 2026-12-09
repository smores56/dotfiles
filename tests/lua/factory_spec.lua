-- The pause marker is pure enough to test against an in-memory filesystem:
-- existence is the authority, the write is idempotent, and resume is the only
-- remover. Drain is driven through fake host calls so the bounded TurnEnd wait,
-- the wip commit, pane ownership and process reaping run outside maki.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/common/.config/maki/lua/?.lua;"
    .. package.path
local factory = require("factory")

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
local function contains(haystack, needle)
    if not (type(haystack) == "string" and haystack:find(needle, 1, true)) then
        error(string.format("expected %q to contain %q", tostring(haystack), needle))
    end
end

local ROOT = "/state/agents"
local MARKER = ROOT .. "/paused.json"
local PARKED = ROOT .. "/parked"
-- The fake clock starts at zero, so the first drain's stamp is 0.
local DRAIN = ROOT .. "/drain/0.json"
local HOST = "host"
local WORKTREE = "/repo/.worktrees/alpha"

local function memory(files)
    local fs = { files = files or {}, dirs = {}, writes = 0, removes = 0 }
    function fs.read(path)
        local body = fs.files[path]
        if body == nil then return nil, path .. ": no such file" end
        return body
    end
    function fs.mkdir(path, opts)
        fs.dirs[path] = opts
        return true
    end
    function fs.write(path, text)
        fs.files[path] = text
        fs.writes = fs.writes + 1
        return true
    end
    function fs.rm(path)
        if fs.files[path] == nil then return nil, "missing " .. path end
        fs.files[path] = nil
        fs.removes = fs.removes + 1
        return true
    end
    function fs.dir(path)
        local prefix = path .. "/"
        local out = {}
        for file in pairs(fs.files) do
            if file:sub(1, #prefix) == prefix then
                local rest = file:sub(#prefix + 1)
                if not rest:find("/", 1, true) then out[#out + 1] = { rest, "file" } end
            end
        end
        table.sort(out, function(a, b) return a[1] < b[1] end)
        return out
    end
    return fs
end

local function pane(number, status)
    return { id = number, attention = { status = status } }
end

local function lane()
    return {
        id = "laneid",
        name = "alpha",
        pane = "terminal_3",
        presence_session = HOST,
        presence_pane = "terminal_3",
        worktree = WORKTREE,
        base = "basesha",
        gate = "mise run check",
        status = "running",
    }
end

local function fake_ops(state)
    state = state or {}
    state.now = state.now or 0
    state.polls = state.polls or 0
    state.calls = state.calls or {}
    state.kills = state.kills or {}
    state.cwds = state.cwds or {}
    state.pids = state.pids or {}
    state.panes = state.panes or {}
    local ops = {}
    ops.now = function() return state.now end
    ops.sleep = function(ms)
        state.sleeps = (state.sleeps or 0) + 1
        state.now = state.now + ms
    end
    ops.list_panes = function(host)
        state.polls = state.polls + 1
        state.host = host
        if type(state.panes) == "function" then return state.panes(host, state) end
        return state.panes
    end
    ops.run = function(argv)
        state.calls[#state.calls + 1] = argv
        if state.run then return state.run(argv) end
        return { stdout = "", stderr = "", exit_code = 0 }
    end
    ops.pids = function() return state.pids end
    ops.cwd = function(pid) return state.cwds[pid] end
    ops.self_pid = state.self_pid or 1000
    ops.ancestors = function() return state.ancestors or {} end
    ops.kill = function(pid, signal)
        state.kills[#state.kills + 1] = { pid = pid, sig = signal }
        if signal == "TERM" then state.cwds[pid] = nil end
    end
    return ops
end

local function fake_enqueue(state)
    state.messages = state.messages or {}
    return function(message)
        state.messages[#state.messages + 1] = message
        return "/state/agents/queue/" .. message.id .. "/inbox/1.json"
    end
end

local function git_run(state)
    return function(argv)
        if argv[1] == "git" then
            local sub = argv[4]
            if sub == "status" then
                return { stdout = state.dirty or "", stderr = "", exit_code = 0 }
            elseif sub == "rev-parse" then
                if argv[5] == "HEAD" then
                    return { stdout = (state.head or "headsha") .. "\n", stderr = "", exit_code = 0 }
                end
                return { stdout = (state.branch or "smores/alpha") .. "\n", stderr = "", exit_code = 0 }
            end
        end
        return { stdout = "", stderr = "", exit_code = 0 }
    end
end

local function called(state, needle)
    for _, argv in ipairs(state.calls) do
        if table.concat(argv, " "):find(needle, 1, true) then return true end
    end
    return false
end

test("the marker is <state>/agents/paused.json", function()
    eq(factory.marker(ROOT), MARKER)
end)

test("pause writes the marker atomically under the agents root", function()
    local fs = memory()
    local marker, changed = factory.pause({ root = ROOT, io = fs })
    eq(marker, MARKER)
    eq(changed, true)
    eq(fs.files[MARKER], "{}\n")
    eq(fs.writes, 1)
    eq(fs.dirs[ROOT].parents, true)
end)

test("pause is idempotent and leaves the existing marker whole", function()
    local fs = memory({ [MARKER] = '{"paused_at":1}\n' })
    local marker, changed = factory.pause({ root = ROOT, io = fs })
    eq(marker, MARKER)
    eq(changed, false)
    eq(fs.files[MARKER], '{"paused_at":1}\n')
    eq(fs.writes, 0)
end)

test("resume removes the marker and is idempotent", function()
    local fs = memory({ [MARKER] = "{}\n" })
    local marker, changed = factory.resume({ root = ROOT, io = fs })
    eq(marker, MARKER)
    eq(changed, true)
    eq(fs.files[MARKER], nil)
    eq(fs.removes, 1)

    marker, changed = factory.resume({ root = ROOT, io = fs })
    eq(marker, MARKER)
    eq(changed, false)
    eq(fs.removes, 1)
end)

test("paused is existence-authoritative", function()
    local fs = memory()
    eq(factory.paused({ root = ROOT, io = fs }), false)
    fs.files[MARKER] = ""
    eq(factory.paused({ root = ROOT, io = fs }), true)
    factory.resume({ root = ROOT, io = fs })
    eq(factory.paused({ root = ROOT, io = fs }), false)
end)

test("drain waits for TurnEnd but cuts a working lane at ten minutes", function()
    eq(factory.DRAIN_TIMEOUT_MS, 10 * 60 * 1000)
    local fs = memory()
    local state = {
        panes = { pane(3, "Working") },
        dirty = "",
        head = "headsha",
        branch = "smores/alpha",
    }
    state.run = git_run(state)
    local result = factory.drain({
        root = ROOT,
        io = fs,
        ops = fake_ops(state),
        enqueue = fake_enqueue(state),
        host = HOST,
        lanes = { lane() },
        poll_ms = 1000,
    })
    eq(result.ok, true)
    eq(state.now, factory.DRAIN_TIMEOUT_MS)
    eq(state.polls, factory.DRAIN_TIMEOUT_MS / 1000 + 1)
    eq(#result.parked, 1)
    eq(result.parked[1].name, "alpha")
    eq(fs.files[PARKED .. "/alpha.json"] ~= nil, true)
    eq(called(state, "close-pane"), true)
    local progress = fs.files[DRAIN]
    eq(progress ~= nil, true)
    contains(progress, '"ok":true')
    contains(progress, '"complete":true')
    contains(progress, '{"name":"alpha","id":"laneid","state":"parked","brief":"'
        .. PARKED .. '/alpha.json"}')
    contains(progress, '"still_working":[]')
    contains(progress, '"lines":["parked alpha (laneid) headsha"]')
end)

test("drain seeds a progress file listing every lane as working", function()
    local fs = memory()
    local alpha = lane()
    local beta = lane()
    beta.id = "betaid"
    beta.name = "beta"
    beta.pane = "terminal_4"
    beta.presence_pane = "terminal_4"
    beta.worktree = "/repo/.worktrees/beta"
    local state = { panes = { pane(3, "Idle"), pane(4, "Idle") } }
    state.run = git_run(state)
    local seed
    local listed = state.panes
    state.panes = function(host, st)
        if seed == nil then seed = fs.files[DRAIN] end
        return listed
    end
    local result = factory.drain({
        root = ROOT,
        io = fs,
        ops = fake_ops(state),
        enqueue = fake_enqueue(state),
        host = HOST,
        lanes = { alpha, beta },
    })
    eq(result.ok, true)
    eq(seed ~= nil, true)
    contains(seed, '{"name":"alpha","id":"laneid","state":"working"}')
    contains(seed, '{"name":"beta","id":"betaid","state":"working"}')
    contains(seed, '"complete":false')
    eq(seed:find('"still_working"', 1, true), nil)
end)

test("drain commits uncommitted work as wip and runs no gate", function()
    local fs = memory()
    local state = {
        panes = { pane(3, "Idle") },
        dirty = " M home/a.lua\n?? tests/b.lua\n",
        head = "head123",
        branch = "smores/alpha",
    }
    state.run = git_run(state)
    local result = factory.drain({
        root = ROOT,
        io = fs,
        ops = fake_ops(state),
        enqueue = fake_enqueue(state),
        host = HOST,
        lanes = { lane() },
    })
    eq(result.ok, true)
    eq(called(state, "add -A"), true)
    eq(called(state, "commit -m wip(alpha): parked at EOD"), true)
    eq(called(state, "mise run check"), false)
    eq(called(state, "close-pane"), true)
    local brief = fs.files[PARKED .. "/alpha.json"]
    eq(brief ~= nil, true)
    contains(brief, '"lane":"alpha"')
    contains(brief, '"session":"laneid"')
    contains(brief, '"worktree":"' .. WORKTREE .. '"')
    contains(brief, '"branch":"smores/alpha"')
    contains(brief, '"head":"head123"')
    contains(brief, '"uncommitted":2')
    contains(brief, '"touched":["home/a.lua","tests/b.lua"]')
    contains(brief, '"next":"commit or discard the 2 uncommitted paths in the worktree')
end)

test("drain refuses to close a pane its records do not own", function()
    local fs = memory()
    local owned = lane()
    owned.presence_session = "another-session"
    local state = { panes = { pane(3, "Idle") } }
    state.run = git_run(state)
    local result = factory.drain({
        root = ROOT,
        io = fs,
        ops = fake_ops(state),
        enqueue = fake_enqueue(state),
        host = HOST,
        lanes = { owned },
    })
    eq(result.ok, false)
    eq(#result.failed, 1)
    eq(result.failed[1].lane, "alpha")
    eq(called(state, "git"), false)
    eq(called(state, "close-pane"), false)
    eq(fs.files[PARKED .. "/alpha.json"], nil)
end)

test("a gone pane is reaped without a brief and never reaps the drain", function()
    local fs = memory()
    local state = {
        panes = {},
        self_pid = 1000,
        ancestors = { 999, 1 },
        pids = { 1000, 999, 20, 21 },
        cwds = {
            [1000] = WORKTREE,
            [999] = WORKTREE,
            [20] = WORKTREE .. "/sub",
            [21] = "/somewhere/else",
        },
    }
    local result = factory.drain({
        root = ROOT,
        io = fs,
        ops = fake_ops(state),
        enqueue = fake_enqueue(state),
        host = HOST,
        lanes = { lane() },
    })
    eq(result.ok, true)
    eq(#result.gone, 1)
    eq(result.gone[1], "alpha")
    eq(#result.reaped, 1)
    eq(result.reaped[1].count, 1)
    eq(fs.files[PARKED .. "/alpha.json"], nil)
    eq(called(state, "close-pane"), false)
    eq(called(state, "git"), false)
    eq(#state.kills, 1)
    eq(state.kills[1].pid, 20)
    eq(state.kills[1].sig, "TERM")
end)

test("drain queues a wrap-up message to every live lane before waiting", function()
    local fs = memory()
    local alpha = lane()
    local beta = lane()
    beta.id = "betaid"
    beta.name = "beta"
    beta.pane = "terminal_4"
    beta.presence_pane = "terminal_4"
    beta.worktree = "/repo/.worktrees/beta"
    local state = { panes = { pane(3, "Working"), pane(4, "Working") } }
    state.run = git_run(state)
    local result = factory.drain({
        root = ROOT,
        io = fs,
        ops = fake_ops(state),
        enqueue = fake_enqueue(state),
        host = HOST,
        lanes = { alpha, beta },
        timeout_ms = 1000,
    })
    eq(result.ok, true)
    eq(#state.messages, 2)
    eq(state.messages[1].id, "laneid")
    eq(state.messages[2].id, "betaid")
    contains(state.messages[1].text, "factory is pausing")
    contains(state.messages[1].text, "Do not start new work")
    contains(state.messages[2].text, "Do not start new work")
end)

test("a settled lane parks before another lane reaches the shared deadline", function()
    local fs = memory()
    local alpha = lane()
    local beta = lane()
    beta.id = "betaid"
    beta.name = "beta"
    beta.pane = "terminal_4"
    beta.presence_pane = "terminal_4"
    beta.worktree = "/repo/.worktrees/beta"
    local state = {
        head = "headsha",
        branch = "smores/alpha",
        panes = function(_, st)
            local out = {}
            if st.now < 1000 then out[#out + 1] = pane(3, "Working")
            else out[#out + 1] = pane(3, "Idle") end
            if st.now < 3000 then out[#out + 1] = pane(4, "Working")
            else out[#out + 1] = pane(4, "Idle") end
            return out
        end,
    }
    local git = git_run(state)
    state.run = function(argv)
        local key = table.concat(argv, " ")
        if key:find("close-pane", 1, true) then
            state.close_times = state.close_times or {}
            state.close_times[key] = state.now
        end
        return git(argv)
    end
    local result = factory.drain({
        root = ROOT,
        io = fs,
        ops = fake_ops(state),
        enqueue = fake_enqueue(state),
        host = HOST,
        lanes = { alpha, beta },
        timeout_ms = 3000,
        poll_ms = 1000,
    })
    eq(result.ok, true)
    eq(#result.parked, 2)
    eq(fs.files[PARKED .. "/alpha.json"] ~= nil, true)
    eq(fs.files[PARKED .. "/beta.json"] ~= nil, true)
    eq(state.close_times["zellij --session host action close-pane --pane-id terminal_3"], 1000)
    eq(state.close_times["zellij --session host action close-pane --pane-id terminal_4"], 3000)
    eq(state.now, 3000)
end)

test("one lane's failed commit does not stop the other lanes parking", function()
    local fs = memory()
    local alpha = lane()
    local beta = lane()
    beta.id = "betaid"
    beta.name = "beta"
    beta.pane = "terminal_4"
    beta.presence_pane = "terminal_4"
    beta.worktree = "/repo/.worktrees/beta"
    local state = {
        panes = { pane(3, "Idle"), pane(4, "Idle") },
        dirty = " M home/a.lua\n",
        head = "headsha",
        branch = "smores/alpha",
    }
    local git = git_run(state)
    state.run = function(argv)
        local key = table.concat(argv, " ")
        if key:find("commit", 1, true) and key:find("wip(alpha)", 1, true) then
            return { stdout = "", stderr = "commit exploded", exit_code = 1 }
        end
        return git(argv)
    end
    local result = factory.drain({
        root = ROOT,
        io = fs,
        ops = fake_ops(state),
        enqueue = fake_enqueue(state),
        host = HOST,
        lanes = { alpha, beta },
    })
    eq(result.ok, false)
    eq(#result.failed, 1)
    eq(result.failed[1].lane, "alpha")
    eq(#result.parked, 1)
    eq(result.parked[1].name, "beta")
    eq(fs.files[PARKED .. "/alpha.json"], nil)
    eq(fs.files[PARKED .. "/beta.json"] ~= nil, true)
end)

test("a cancelled drain reports parked and still-working lanes mid-way", function()
    local fs = memory()
    local alpha = lane()
    local beta = lane()
    beta.id = "betaid"
    beta.name = "beta"
    beta.pane = "terminal_4"
    beta.presence_pane = "terminal_4"
    beta.worktree = "/repo/.worktrees/beta"
    local partial
    local state = {
        head = "headsha",
        branch = "smores/alpha",
        panes = function(_, st)
            if st.polls > 1 then
                partial = fs.files[DRAIN]
                error("cancelled")
            end
            return { pane(3, "Idle"), pane(4, "Working") }
        end,
    }
    state.run = git_run(state)
    local result = factory.drain({
        root = ROOT,
        io = fs,
        ops = fake_ops(state),
        enqueue = fake_enqueue(state),
        host = HOST,
        lanes = { alpha, beta },
        timeout_ms = 60000,
        poll_ms = 1000,
    })
    eq(result.ok, false)
    contains(result.error, "cancelled")
    eq(#result.parked, 1)
    eq(result.parked[1].name, "alpha")
    eq(#result.still_working, 1)
    eq(result.still_working[1], "beta")
    eq(fs.files[PARKED .. "/alpha.json"] ~= nil, true)
    eq(fs.files[PARKED .. "/beta.json"], nil)
    contains(table.concat(result.lines, "\n"), "still working [beta]")
    eq(partial ~= nil, true)
    contains(partial, '{"name":"alpha","id":"laneid","state":"parked","brief":"'
        .. PARKED .. '/alpha.json"}')
    contains(partial, '{"name":"beta","id":"betaid","state":"working"}')
    contains(partial, '"complete":false')
    eq(partial:find('"still_working"', 1, true), nil)
    local progress = fs.files[DRAIN]
    contains(progress, '"ok":false')
    contains(progress, '"complete":true')
    contains(progress, '"still_working":["beta"]')
    contains(progress, '"failed":[]')
end)

test("wait treats a live pane the lane's records do not own as resting", function()
    local alpha = lane()
    local stale = lane()
    stale.id = "staleid"
    stale.name = "stale"
    stale.pane = "terminal_4"
    stale.presence_pane = "terminal_4"
    stale.presence_session = "another-session"
    local state = { panes = { pane(3, "Working"), pane(4, "Working") } }
    local rested = {}
    local panes = factory.wait({ alpha, stale }, {
        ops_resolved = fake_ops(state),
        host = HOST,
        panes = state.panes,
        timeout_ms = 1000,
        poll_ms = 1000,
        on_rest = function(rest) rested[rest.id] = state.now end,
    })
    eq(panes ~= nil, true)
    -- The unowned pane is not this lane's to wait on; the owned one gets the
    -- shared cut instead of settling when its neighbour does.
    eq(rested.staleid, 0)
    eq(rested.laneid, 1000)
end)

test("a failed progress write never aborts the drain or the park", function()
    local fs = memory()
    local write = fs.write
    fs.write = function(path, text)
        if path:find("/drain/", 1, true) then error("disk full") end
        return write(path, text)
    end
    local state = { panes = { pane(3, "Idle") }, head = "headsha", branch = "smores/alpha" }
    state.run = git_run(state)
    local result = factory.drain({
        root = ROOT,
        io = fs,
        ops = fake_ops(state),
        enqueue = fake_enqueue(state),
        host = HOST,
        lanes = { lane() },
    })
    eq(result.ok, true)
    eq(#result.parked, 1)
    eq(fs.files[PARKED .. "/alpha.json"] ~= nil, true)
    eq(fs.files[DRAIN], nil)
end)

-- The reader decodes with maki.json.decode in production; the drain fixtures
-- below are the drain's own JSON, so the spec needs a decoder for that shape.
-- Escapes are not exercised: lane names and paths the fixtures carry have none.
local function json_decode(raw)
    local pos = 1
    local value
    local function skip()
        pos = raw:find("[^ \t\r\n]", pos) or (#raw + 1)
    end
    local function read_string()
        pos = pos + 1
        local out = {}
        while pos <= #raw do
            local char = raw:sub(pos, pos)
            if char == '"' then
                pos = pos + 1
                return table.concat(out)
            end
            out[#out + 1] = char
            pos = pos + 1
        end
        error("unterminated string")
    end
    local function read_array()
        pos = pos + 1
        local out = {}
        skip()
        if raw:sub(pos, pos) == "]" then
            pos = pos + 1
            return out
        end
        while true do
            out[#out + 1] = value()
            skip()
            local sep = raw:sub(pos, pos)
            pos = pos + 1
            if sep == "]" then return out end
            if sep ~= "," then error("bad array") end
        end
    end
    local function read_object()
        pos = pos + 1
        local out = {}
        skip()
        if raw:sub(pos, pos) == "}" then
            pos = pos + 1
            return out
        end
        while true do
            skip()
            local key = read_string()
            skip()
            if raw:sub(pos, pos) ~= ":" then error("bad object") end
            pos = pos + 1
            out[key] = value()
            skip()
            local sep = raw:sub(pos, pos)
            pos = pos + 1
            if sep == "}" then return out end
            if sep ~= "," then error("bad object") end
        end
    end
    function value()
        skip()
        local char = raw:sub(pos, pos)
        if char == "{" then return read_object() end
        if char == "[" then return read_array() end
        if char == '"' then return read_string() end
        local rest = raw:sub(pos)
        if rest:sub(1, 4) == "true" then pos = pos + 4; return true end
        if rest:sub(1, 5) == "false" then pos = pos + 5; return false end
        if rest:sub(1, 4) == "null" then pos = pos + 4; return nil end
        local number = rest:match("^-?%d+%.?%d*")
        if number then
            pos = pos + #number
            return tonumber(number)
        end
        error("bad value")
    end
    return value()
end

local function report_fs(files)
    maki = { json = { decode = json_decode } }
    return memory(files)
end

test("drain reports a dead record as gone and refuses a foreign pane", function()
    local fs = report_fs({
        [ROOT .. "/workers/alpha.json"] = '{"name":"alpha","pane":"terminal_3"}',
        [ROOT .. "/sessions/alpha.json"] =
            '{"zellij_session":"host","pane":"terminal_3","cwd":"/repo/.worktrees/alpha"}',
        [ROOT .. "/workers/dead.json"] = '{"name":"dead","pane":"terminal_9"}',
        [ROOT .. "/sessions/dead.json"] =
            '{"zellij_session":"host","pane":"terminal_9","cwd":"/repo/.worktrees/dead"}',
        [ROOT .. "/workers/stale.json"] = '{"name":"stale","pane":"terminal_4"}',
        [ROOT .. "/sessions/stale.json"] =
            '{"zellij_session":"another-session","pane":"terminal_4","cwd":"/repo/.worktrees/stale"}',
    })
    local seeds = {}
    local write = fs.write
    fs.write = function(path, text)
        if path == DRAIN then seeds[#seeds + 1] = text end
        return write(path, text)
    end
    local state = {
        panes = { pane(3, "Working"), pane(4, "Working") },
        head = "headsha",
        branch = "smores/alpha",
    }
    state.run = git_run(state)
    local result = factory.drain({
        root = ROOT,
        io = fs,
        ops = fake_ops(state),
        enqueue = fake_enqueue(state),
        host = HOST,
        timeout_ms = 1000,
        poll_ms = 1000,
    })
    -- A dead record is gone; a live pane whose presence names another session
    -- is refused loudly rather than parked or silently dropped.
    eq(result.ok, false)
    eq(#result.parked, 1)
    eq(result.parked[1].name, "alpha")
    eq(#result.failed, 1)
    eq(result.failed[1].lane, "stale")
    eq(#result.gone, 1)
    eq(result.gone[1], "dead")
    eq(#result.still_working, 0)
    eq(fs.files[PARKED .. "/alpha.json"] ~= nil, true)
    eq(fs.files[PARKED .. "/dead.json"], nil)
    eq(fs.files[PARKED .. "/stale.json"], nil)
    -- The seed is the whole board: a dead record is reported, not hidden.
    eq(seeds[1] ~= nil, true)
    contains(seeds[1], '{"name":"alpha","id":"alpha","state":"working"}')
    eq(result.lines[1], "already gone dead")
end)

test("a live pane without a presence record is still the lane", function()
    -- Dispatch writes the worker record seconds before the presence record; a
    -- drain that starts in between must wait on the lane, not drop it.
    local fresh = lane()
    fresh.id = "freshid"
    fresh.name = "fresh"
    fresh.pane = "terminal_5"
    fresh.presence_session = nil
    fresh.presence_pane = nil
    local state = { panes = { pane(5, "Working") } }
    local rested = {}
    local panes = factory.wait({ fresh }, {
        ops_resolved = fake_ops(state),
        host = HOST,
        panes = state.panes,
        timeout_ms = 1000,
        poll_ms = 1000,
        on_rest = function(rest) rested[rest.id] = state.now end,
    })
    eq(panes ~= nil, true)
    eq(rested.freshid, 1000)
end)

-- The complete file the drain writes as its last act: every lane settled, the
-- still_working list and lines filled in.
local COMPLETE_DRAIN = table.concat({
    '{"ok":true,"complete":true,"start":1700000060,"updated":1700000100,',
    '"lanes":[{"name":"alpha","id":"a","state":"parked",',
    '"brief":"/state/agents/parked/alpha.json"},',
    '{"name":"beta","id":"b","state":"gone"},',
    '{"name":"gamma","id":"c","state":"failed","error":"boom"}],',
    '"still_working":["delta"],"failed":["gamma"],',
    '"lines":["parked alpha (a) sha"]}',
}, "") .. "\n"

test("drain_report names the newest complete drain's lanes", function()
    local fs = report_fs({
        [ROOT .. "/drain/1700000060.json"] = COMPLETE_DRAIN,
        [ROOT .. "/drain/1700000000.json"] = '{"ok":true,"complete":false,'
            .. '"start":1700000000,"updated":1700000000,'
            .. '"lanes":[{"name":"older","id":"o","state":"working"}]}\n',
    })
    local line, reason = factory.drain_report({ root = ROOT, io = fs })
    eq(reason, nil)
    contains(line, "started 1700000060")
    contains(line, "(complete)")
    contains(line, "parked [alpha]")
    contains(line, "gone [beta]")
    contains(line, "failed [gamma]")
    contains(line, "still working [delta]")
    eq(line:find("older", 1, true), nil)
end)

test("drain_report reports the incomplete file a cancel leaves behind", function()
    local fs = report_fs({
        [ROOT .. "/drain/1700000030.json"] = '{"ok":true,"complete":false,'
            .. '"start":1700000030,"updated":1700000040,'
            .. '"lanes":[{"name":"alpha","id":"a","state":"parked",'
            .. '"brief":"/state/agents/parked/alpha.json"},'
            .. '{"name":"beta","id":"b","state":"working"}]}\n',
    })
    local line, reason = factory.drain_report({ root = ROOT, io = fs })
    eq(reason, nil)
    contains(line, "started 1700000030")
    contains(line, "(incomplete)")
    contains(line, "parked [alpha]")
    contains(line, "still working [beta]")
end)

test("drain_report returns a reason for a corrupt drain file", function()
    local fs = report_fs({ [ROOT .. "/drain/1700000090.json"] = '{"ok":true,\n' })
    local line, reason = factory.drain_report({ root = ROOT, io = fs })
    eq(line, nil)
    contains(reason, "could not decode " .. ROOT .. "/drain/1700000090.json")
end)

test("drain_report returns a reason when the drain dir is missing or empty", function()
    local fs = report_fs({})
    local line, reason = factory.drain_report({ root = ROOT, io = fs })
    eq(line, nil)
    contains(reason, "no drain reports under " .. ROOT .. "/drain")

    fs.dir = function() error("permission denied") end
    line, reason = factory.drain_report({ root = ROOT, io = fs })
    eq(line, nil)
    contains(reason, "could not list " .. ROOT .. "/drain")
end)

test("factory_pause outlives the drain's ten-minute cut", function()
    local registered = {}
    maki = {
        api = {
            register_tool = function(tool)
                registered[#registered + 1] = tool
                return true
            end,
        },
    }
    eq(factory.setup(), true)
    local pause = registered[1]
    eq(pause.name, "factory_pause")
    -- 0 means "no deadline" and would fall back to the agent's cut, which is
    -- shorter than the drain; the tool deadline must outlive the ten-minute cut.
    eq(pause.timeout >= 600, true)
end)

test("setup registers the orchestrator tool pair", function()
    local registered = {}
    maki = {
        api = {
            register_tool = function(tool)
                registered[#registered + 1] = tool
                return true
            end,
        },
    }
    eq(factory.setup(), true)
    eq(#registered, 2)
    eq(registered[1].name, "factory_pause")
    eq(registered[2].name, "factory_resume")
    eq(type(registered[1].handler), "function")
    eq(type(registered[2].handler), "function")
end)

print(string.format("factory: %d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
