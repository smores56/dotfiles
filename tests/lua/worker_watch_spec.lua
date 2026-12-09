-- The worker watch is pure: records join panes by pane id, a status transition
-- decides the notification, and the next state is what a reload reads back.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/common/.config/maki/lua/?.lua;"
    .. package.path
local watch = require("worker_watch")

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

local function pane(id, status, text, tab)
    return {
        id = id,
        is_plugin = false,
        tab_id = tab,
        attention = { status = status, text = text or "" },
    }
end

test("session records join panes by their terminal id", function()
    local workers = watch.workers({
        { id = "a", title = "worker a", pane = "terminal_80", updated_at = 2 },
        { id = "b", title = "worker b", pane = "81", updated_at = 1 },
        { id = "c", title = "no pane" },
    }, { pane = "45", session = "D8" })
    eq(workers["80"].name, "worker a")
    eq(workers["81"].name, "worker b")
    eq(workers["c"], nil)
end)

test("the newest record wins when two sessions claim one pane", function()
    local workers = watch.workers({
        { id = "old", title = "old", pane = "terminal_80", updated_at = 1 },
        { id = "new", title = "new", pane = "80", updated_at = 2 },
    }, { pane = "45", session = "D8" })
    eq(workers["80"].id, "new")
end)

test("the orchestrator's own pane and session are never watched", function()
    local workers = watch.workers({
        { id = "D8", title = "orchestrator", pane = "terminal_45" },
        { id = "D8", title = "orchestrator", pane = "80" },
        { id = "w", title = "worker", pane = "81" },
    }, { pane = "45", session = "D8" })
    eq(workers["45"], nil)
    eq(workers["80"], nil)
    truthy(workers["81"], "the worker pane")
end)

test("a tick never notifies for the orchestrator's own pane", function()
    local workers = watch.workers({
        { id = "D8", title = "orchestrator", pane = "38" },
    }, { pane = "38", session = "D8" })
    local sent = {}
    local n = watch.tick({
        prev = { D8 = "Working" },
        workers = workers,
        panes = { pane(38, "NeedsYou", "permission: bash") },
        session = "D8",
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(n, 0)
    eq(#sent, 0)
end)

test("a pane that vanished before the status read is reported once", function()
    local workers = watch.workers({
        { id = "w", title = "closed worker", pane = "88" },
    }, { pane = "38", session = "D8" })
    local sent = {}
    local n, prev = watch.tick({
        prev = { w = { status = "Working", active_at = 100, slug = "lang-fix" } },
        workers = workers,
        panes = {},
        dispatched = { w = "lang-fix" },
        session = "D8",
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(n, 1)
    eq(#sent, 1)
    eq(sent[1].kind, "vanished")
    truthy(watch.notice(sent[1]):find("(lang-fix) pane vanished", 1, true), "names the slug")
    eq(prev["w"], nil)

    local again = 0
    local n2 = watch.tick({
        prev = prev,
        workers = workers,
        panes = {},
        dispatched = { w = "lang-fix" },
        session = "D8",
        notify = function() again = again + 1; return true end,
    })
    eq(n2, 0)
    eq(again, 0)
end)

test("a deliberately closed pane leaves no vanished notice", function()
    local workers = watch.workers({
        { id = "w", title = "closed worker", pane = "88" },
    }, { pane = "38", session = "D8" })
    local sent = {}
    local n, prev = watch.tick({
        prev = { w = { status = "Done", active_at = 100, slug = "lang-fix" } },
        workers = workers,
        panes = {},
        dispatched = { w = "lang-fix" },
        closed = { w = true },
        session = "D8",
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(n, 0)
    eq(#sent, 0)
    eq(prev["w"], nil)
end)

test("a stored prefixed pane that is still open keeps its close marker", function()
    local consumed = 0
    local n, prev = watch.tick({
        prev = { w = { status = "Working", active_at = 0, slug = "lang-fix", pane = "terminal_88" } },
        workers = {},
        panes = { pane(88, "Working", "") },
        dispatched = { w = "lang-fix" },
        session = "D8",
        closed = function() consumed = consumed + 1; return true end,
        notify = function() error("an open pane must not notify") end,
    })
    eq(n, 0)
    eq(consumed, 0, "an open pane never consumes the marker")
    eq(prev["w"].pane, "88")
end)

test("a marked vanish is silent when the stored pane was prefixed", function()
    local workers = watch.workers({
        { id = "w", title = "worker", pane = "terminal_88" },
    }, { pane = "38", session = "D8" })
    local sent = {}
    local n = watch.tick({
        prev = { w = { status = "Working", active_at = 0, slug = "lang-fix", pane = "terminal_88" } },
        workers = workers,
        panes = {},
        dispatched = { w = "lang-fix" },
        session = "D8",
        closed = { w = true },
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(n, 0)
    eq(#sent, 0)
end)

test("the watch consumes a close marker through the writer's path and session id", function()
    local wrote = {}
    maki = {
        uv = {
            os_getenv = function(name)
                if name == "XDG_STATE_HOME" then return "/state" end
                return nil
            end,
            os_homedir = function() return "/home/s" end,
        },
        fs = {
            read = function(path) return wrote[path] end,
            rm = function(path) wrote[path] = nil; return true end,
            dirname = function(path) return path:match("^(.*)/[^/]+$") end,
            mkdir = function() return true end,
            atomic_write = function(path, body) wrote[path] = body; return true end,
        },
        log = { warn = function() end },
    }
    local sessions = require("sessions")
    local id = "F5da5eJQAx5wcRrS9eGdAY"
    local marker = sessions.mark_closed(id)
    eq(marker, "/state/agents/workers/" .. id .. "/closed")
    local root = watch.root("/state")
    local seen_id, seen_path
    local n = watch.tick({
        prev = { [id] = { status = "Working", active_at = 0, slug = "land-factory-core", pane = "232" } },
        workers = {},
        panes = {},
        dispatched = { [id] = "land-factory-core" },
        session = "D8",
        closed = function(name)
            seen_id = name
            seen_path = sessions.closed_path(root, name)
            return sessions.take_closed(root, name)
        end,
        notify = function() error("a marked vanish must be silent") end,
    })
    eq(n, 0)
    eq(seen_id, id)
    eq(seen_path, marker)
    eq(wrote[marker], nil, "the marker was consumed through the writer's path")
end)

test("only non-plugin panes owned by a session become observations", function()
    local workers = { ["80"] = { id = "w", name = "worker" } }
    local rows = watch.current({
        pane(80, "Done", "finished"),
        { id = 81, is_plugin = true, attention = { status = "Done" } },
        pane(82, "Done", "not ours"),
    }, workers)
    eq(rows["w"].status, "Done")
    eq(rows["w"].pane, "80")
    eq(rows["81"], nil)
    eq(rows["82"], nil)
end)

test("the first observation seeds state without notifying", function()
    local notes, next_prev = watch.diff({}, {
        w = { status = "Done", worker = { id = "w" } },
    })
    eq(#notes, 0)
    eq(next_prev["w"].status, "Done")
end)

test("only sessions the orchestrator dispatched are watched", function()
    local workers = watch.workers({
        { id = "human", title = "human", pane = "terminal_80" },
        { id = "worker", title = "worker", pane = "terminal_81" },
    }, { pane = "45", session = "D8", dispatched = { worker = true } })
    eq(workers["80"], nil)
    truthy(workers["81"], "the dispatched worker pane")
end)

test("a human session's NeedsYou does not wake the orchestrator", function()
    local workers = watch.workers({
        { id = "human", title = "human", pane = "terminal_80" },
    }, { pane = "45", session = "D8", dispatched = {} })
    local sent = {}
    local n = watch.tick({
        prev = { human = "Working" },
        workers = workers,
        panes = { pane(80, "NeedsYou", "permission: bash") },
        dispatched = {},
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(n, 0)
    eq(#sent, 0)
end)

test("one Working to Done transition is quiet", function()
    local workers = { ["80"] = { id = "w", name = "worker w" } }
    local panes = { pane(80, "Done", "finished") }
    local sent = {}
    local function notify(note) sent[#sent + 1] = note; return true end

    local n, prev = watch.tick({
        prev = { w = "Working" }, workers = workers, panes = panes, notify = notify,
    })
    eq(n, 0)
    eq(#sent, 0)
    eq(prev["w"].status, "Done")
end)

test("Failed and NeedsYou are watched; Done and Working are not", function()
    for _, status in ipairs({ "Failed", "NeedsYou" }) do
        local notes = watch.diff({ w = "Working" }, {
            w = { status = status, worker = { id = "w" } },
        })
        eq(#notes, 1, status)
    end
    for _, status in ipairs({ "Done", "Working" }) do
        local notes = watch.diff({ w = "NeedsYou" }, {
            w = { status = status, worker = { id = "w" } },
        })
        eq(#notes, 0, status)
    end
end)

test("a failed notification on a live pane is never retried", function()
    local workers = { ["80"] = { id = "w", name = "worker w" } }
    local n, prev = watch.tick({
        prev = { w = "Working" },
        workers = workers,
        panes = { pane(80, "Failed", "exit 1") },
        notify = function() return false, "session not live" end,
    })
    eq(n, 0)
    eq(prev["w"].status, "Failed", "the live pane's transition stands")
    eq(prev["w"].attempts, 0, "a listed pane is never retried")
end)

test("an undeliverable vanished note is abandoned after three attempts", function()
    local logs = {}
    local saved = maki
    maki = { log = { warn = function(line) logs[#logs + 1] = line end } }
    local workers = watch.workers({
        { id = "w", title = "worker", pane = "88" },
    }, { pane = "38", session = "D8" })
    local prev = { w = { status = "Working", active_at = 0, slug = "lang-fix", pane = "88" } }
    for attempt = 1, 3 do
        local n, next = watch.tick({
            prev = prev,
            workers = workers,
            panes = {},
            dispatched = { w = "lang-fix" },
            session = "D8",
            notify = function() return false, "session not live" end,
        })
        eq(n, 0)
        if attempt < 3 then
            truthy(next["w"], "the note is still pending after attempt " .. attempt)
            eq(next["w"].attempts, attempt)
            eq(next["w"].status, "Working", "the old status is kept for the retry")
        else
            eq(next["w"], nil, "the third failed attempt abandons the note")
        end
        prev = next
    end
    eq(#logs, 1, "one log line for the abandoned id")
    truthy(logs[1]:find("abandoned", 1, true), "the log says delivery was abandoned")
    truthy(logs[1]:find("w", 1, true), "the log names the id")

    local again = 0
    local n = watch.tick({
        prev = prev,
        workers = workers,
        panes = {},
        dispatched = { w = "lang-fix" },
        session = "D8",
        notify = function() again = again + 1; return true end,
    })
    eq(n, 0)
    eq(again, 0, "an abandoned id does not notify again")
    maki = saved
end)

test("a worker that leaves the pane table drops its state", function()
    local _, prev = watch.diff({ w1 = "Done", w2 = "Working" }, {
        w2 = { status = "Working", worker = { id = "w2" } },
    }, { dispatched = { w1 = "w1", w2 = "w2" } })
    eq(prev["w1"], nil)
    eq(prev["w2"].status, "Working")
end)

test("the notice is one line naming the worker, pane, and status", function()
    local note = watch.notice({
        pane = "80",
        status = "NeedsYou",
        text = "permission:\n  bash",
        worker = { id = "w", name = "Build #1425" },
    })
    eq(note, "[worker-watch] Build #1425 (80) NeedsYou: permission: bash")
    eq(note:find("\n", 1, true), nil)
end)

test("an idle without a report wakes once and names the slug", function()
    local workers = { ["80"] = { id = "w", name = "Build", slug = "lang-fix" } }
    local sent = {}
    local n, prev = watch.tick({
        prev = { w = { status = "Working", active_at = 100, slug = "lang-fix" } },
        workers = workers,
        panes = { pane(80, "Idle", "") },
        now = 200,
        dispatched = { w = "lang-fix" },
        reported = function() return 50 end,
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(n, 1)
    eq(#sent, 1)
    eq(sent[1].kind, "silent")
    eq(watch.notice(sent[1]), "(lang-fix) went idle without a report - open its pane")

    local again = 0
    local n2 = watch.tick({
        prev = prev,
        workers = workers,
        panes = { pane(80, "Idle", "") },
        now = 201,
        dispatched = { w = "lang-fix" },
        reported = function() return 50 end,
        notify = function() again = again + 1; return true end,
    })
    eq(n2, 0)
    eq(again, 0)
end)

test("an idle after a report stays quiet", function()
    local workers = { ["80"] = { id = "w", name = "Build", slug = "lang-fix" } }
    local sent = {}
    local n = watch.tick({
        prev = { w = { status = "Working", active_at = 100, slug = "lang-fix" } },
        workers = workers,
        panes = { pane(80, "Idle", "") },
        now = 200,
        dispatched = { w = "lang-fix" },
        reported = function() return 150 end,
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(n, 0)
    eq(#sent, 0)
end)

-- A resting lane's grace is five ticks. These cases seed a lane one tick short
-- of it where possible, so one tick shows the decision without four noise ticks.
local function seeded(id, status, slug, pane_id)
    return {
        [id] = {
            status = status or "Idle",
            active_at = 100,
            slug = slug,
            pane = pane_id or "80",
            idle_ticks = 4,
            settled = false,
        },
    }
end

test("a lane idle past the grace is closed once and messaged once", function()
    local workers = { ["80"] = { id = "w", name = "status pane", slug = "status-pane-data" } }
    local panes = { pane(45, "Working", "", 7), pane(80, "Idle", "", 7) }
    local events, messages, sent = {}, {}, {}
    local prev = {}
    for tick = 1, 7 do
        local _, next = watch.tick({
            prev = prev,
            workers = workers,
            panes = panes,
            pane = "45",
            dispatched = { w = "status-pane-data" },
            session = "D8",
            now = 100 + tick,
            reported = function() return nil end,
            mark = function(id) events[#events + 1] = "mark:" .. id; return "/s/closed" end,
            enqueue = function(msg)
                messages[#messages + 1] = msg
                events[#events + 1] = "message"
                return true
            end,
            close = function(worker) events[#events + 1] = "close:" .. worker.pane end,
            notify = function(note) sent[#sent + 1] = note; return true end,
        })
        prev = next
    end
    eq(#events, 3, "one marker, one message, one close")
    eq(events[1], "mark:w")
    eq(events[2], "message")
    eq(events[3], "close:80")
    eq(#messages, 1)
    eq(messages[1].id, "D8")
    truthy(messages[1].text:find("status-pane-data", 1, true), "names the lane")
    truthy(messages[1].text:find("without a report", 1, true), "says it did not report")
    truthy(messages[1].text:find("agents-session w", 1, true), "says how to resume")
    eq(#sent, 0, "a closed lane is not also called out")
    truthy(prev["w"].settled, "the episode is settled")
end)

test("a lane that has reported is left open, not closed", function()
    local workers = { ["80"] = { id = "w", name = "status pane", slug = "status-pane-render" } }
    local panes = { pane(45, "Working", "", 7), pane(80, "Idle", "", 7) }
    local events = {}
    local _, prev = watch.tick({
        prev = seeded("w", "Idle", "status-pane-render"),
        workers = workers,
        panes = panes,
        pane = "45",
        dispatched = { w = "status-pane-render" },
        session = "D8",
        now = 200,
        reported = function() return 150 end,
        mark = function() events[#events + 1] = "mark"; return "/s/closed" end,
        enqueue = function() events[#events + 1] = "message"; return true end,
        close = function() events[#events + 1] = "close" end,
        notify = function() events[#events + 1] = "notify"; return true end,
    })
    eq(#events, 0, "a reported lane is the orchestrator's to close")
    eq(prev["w"].settled, false, "the lane stays open for the next tick")
end)

test("a report that lands after the watch first looks is left open", function()
    local workers = { ["80"] = { id = "w", name = "status pane", slug = "status-pane-late" } }
    local panes = { pane(45, "Working", "", 7), pane(80, "Idle", "", 7) }
    local events = {}
    -- The watch sees no report on the idle transition, then the lane's report
    -- arrives during the grace; the close must read it at the decision.
    local calls = 0
    local function reported()
        calls = calls + 1
        if calls == 1 then return nil end
        return 150
    end
    local prev = { w = { status = "Working", active_at = 0, slug = "status-pane-late", pane = "80" } }
    for tick = 1, 5 do
        local _, next = watch.tick({
            prev = prev,
            workers = workers,
            panes = panes,
            pane = "45",
            dispatched = { w = "status-pane-late" },
            session = "D8",
            now = 100 + tick,
            reported = reported,
            mark = function() events[#events + 1] = "mark"; return "/s/closed" end,
            enqueue = function() events[#events + 1] = "message"; return true end,
            close = function() events[#events + 1] = "close" end,
            notify = function() return true end,
        })
        prev = next
    end
    truthy(calls >= 2, "the report was read again at the close decision")
    eq(#events, 0, "the late report keeps the pane open")
    eq(prev["w"].settled, false)
end)

test("two idle ticks do nothing", function()
    local workers = { ["80"] = { id = "w", name = "status pane", slug = "status-pane-data" } }
    local panes = { pane(45, "Working", "", 7), pane(80, "Idle", "", 7) }
    local events = {}
    local prev = {}
    for tick = 1, 2 do
        local _, next = watch.tick({
            prev = prev,
            workers = workers,
            panes = panes,
            pane = "45",
            dispatched = { w = "status-pane-data" },
            session = "D8",
            now = 100 + tick,
            reported = function() return nil end,
            mark = function() events[#events + 1] = "mark"; return "/s/closed" end,
            enqueue = function() events[#events + 1] = "message"; return true end,
            close = function() events[#events + 1] = "close" end,
            notify = function() return true end,
        })
        prev = next
    end
    eq(#events, 0)
end)

test("a lane waiting on the human stays open and gets a notice", function()
    local workers = { ["80"] = { id = "w", name = "status pane", slug = "status-pane-order" } }
    local panes = { pane(45, "Working", "", 7), pane(80, "NeedsYou", "permission: bash", 7) }
    local events, sent = {}, {}
    local prev = { w = { status = "Working", active_at = 50, slug = "status-pane-order", pane = "80" } }
    for tick = 1, 5 do
        local _, next = watch.tick({
            prev = prev,
            workers = workers,
            panes = panes,
            pane = "45",
            dispatched = { w = "status-pane-order" },
            session = "D8",
            now = 100 + tick,
            reported = function() return nil end,
            mark = function() events[#events + 1] = "mark"; return "/s/closed" end,
            enqueue = function() events[#events + 1] = "message"; return true end,
            close = function() events[#events + 1] = "close" end,
            notify = function(note) sent[#sent + 1] = note; return true end,
        })
        prev = next
    end
    eq(#events, 0, "a question is never closed")
    eq(#sent, 1)
    eq(sent[1].kind, "attention")
end)

test("a pane in another tab is never adopted, reported, or closed", function()
    local workers = { ["80"] = { id = "w", name = "status pane", slug = "status-pane-data" } }
    local panes = { pane(45, "Working", "", 7), pane(80, "Idle", "", 8) }
    local events, sent = {}, {}
    local prev = {}
    for tick = 1, 5 do
        local _, next = watch.tick({
            prev = prev,
            workers = workers,
            panes = panes,
            pane = "45",
            dispatched = { w = "status-pane-data" },
            session = "D8",
            now = 100 + tick,
            reported = function() return nil end,
            mark = function() events[#events + 1] = "mark"; return "/s/closed" end,
            enqueue = function() events[#events + 1] = "message"; return true end,
            close = function() events[#events + 1] = "close" end,
            notify = function(note) sent[#sent + 1] = note; return true end,
        })
        prev = next
    end
    eq(#events, 0, "another tab is untouched")
    eq(#sent, 0, "another tab is not reported")
    eq(prev["w"], nil, "the other tab's pane leaves no watch state")
end)

test("a watched pane that moves to another tab is forgotten without a notice", function()
    local workers = { ["80"] = { id = "w", name = "status pane", slug = "status-pane-data" } }
    local events, sent = {}, {}
    local _, prev = watch.tick({
        prev = seeded("w", "Idle", "status-pane-data"),
        workers = workers,
        panes = { pane(45, "Working", "", 7), pane(80, "Idle", "", 8) },
        pane = "45",
        dispatched = { w = "status-pane-data" },
        session = "D8",
        now = 200,
        reported = function() return nil end,
        mark = function() events[#events + 1] = "mark"; return "/s/closed" end,
        enqueue = function() events[#events + 1] = "message"; return true end,
        close = function() events[#events + 1] = "close" end,
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(#events, 0, "never closed or messaged")
    eq(#sent, 0, "never reported")
    eq(prev["w"], nil, "the out-of-tab state is dropped")
end)

test("a missing orchestrator presence closes nothing and logs", function()
    local workers = { ["80"] = { id = "w", name = "status pane", slug = "status-pane-recon" } }
    local panes = { pane(80, "Idle", "", 7) }
    local events, logs = {}, {}
    local _, prev = watch.tick({
        prev = seeded("w", "Idle", "status-pane-recon"),
        workers = workers,
        panes = panes,
        pane = "45",
        dispatched = { w = "status-pane-recon" },
        session = "D8",
        now = 200,
        reported = function() return nil end,
        log = function(line) logs[#logs + 1] = line end,
        mark = function() events[#events + 1] = "mark"; return "/s/closed" end,
        enqueue = function() events[#events + 1] = "message"; return true end,
        close = function() events[#events + 1] = "close" end,
        notify = function() return true end,
    })
    eq(#events, 0)
    eq(#logs, 1)
    truthy(logs[1]:find("no orchestrator tab", 1, true), "says it did not guess")
    truthy(logs[1]:find("not watching", 1, true), "says it watched nothing")
    eq(prev["w"].settled, false, "the lane is retried once the record appears")
end)

test("a lane with a close marker is never touched again", function()
    local workers = { ["80"] = { id = "w", name = "status pane", slug = "status-pane-order" } }
    local panes = { pane(45, "Working", "", 7), pane(80, "Idle", "", 7) }
    local events, sent = {}, {}
    local _, prev = watch.tick({
        prev = seeded("w", "Idle", "status-pane-order"),
        workers = workers,
        panes = panes,
        pane = "45",
        dispatched = { w = "status-pane-order" },
        session = "D8",
        now = 200,
        reported = function() return nil end,
        marked = function() return true end,
        closed = function() error("a live pane's marker must not be consumed") end,
        mark = function() events[#events + 1] = "mark"; return "/s/closed" end,
        enqueue = function() events[#events + 1] = "message"; return true end,
        close = function() events[#events + 1] = "close" end,
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(#events, 0)
    eq(#sent, 0)
    truthy(prev["w"].settled, "the episode is settled")
end)

test("leaving idle and idling again finishes the lane again", function()
    local workers = { ["80"] = { id = "w", name = "status pane", slug = "status-pane-data" } }
    local markers = {}
    local marks, messages, closes = 0, 0, 0
    local prev = {}
    local function step(status, now)
        local _, next = watch.tick({
            prev = prev,
            workers = workers,
            panes = status == "Working"
                and { pane(45, "Working", "", 7), pane(80, "Working", "", 7) }
                or { pane(45, "Working", "", 7), pane(80, "Idle", "", 7) },
            pane = "45",
            dispatched = { w = "status-pane-data" },
            session = "D8",
            now = now,
            reported = function() return nil end,
            marked = function(id) return markers[id] == true end,
            mark = function(id) marks = marks + 1; markers[id] = true; return "/s/closed" end,
            enqueue = function() messages = messages + 1; return true end,
            close = function() closes = closes + 1 end,
            notify = function() return true end,
        })
        prev = next
    end
    for tick = 1, 5 do step("Idle", 100 + tick) end
    eq(marks, 1)
    eq(messages, 1)
    eq(closes, 1)
    markers.w = nil
    step("Working", 110)
    for tick = 1, 5 do step("Idle", 110 + tick) end
    eq(marks, 2, "the second episode is finished too")
    eq(messages, 2)
    eq(closes, 2)
end)

test("a paused tick does not close and closes once resumed", function()
    local workers = { ["80"] = { id = "w", name = "status pane", slug = "status-pane-data" } }
    local panes = { pane(45, "Working", "", 7), pane(80, "Idle", "", 7) }
    local events = {}
    local opts = {
        workers = workers,
        panes = panes,
        pane = "45",
        dispatched = { w = "status-pane-data" },
        session = "D8",
        reported = function() return nil end,
        mark = function() events[#events + 1] = "mark"; return "/s/closed" end,
        enqueue = function() events[#events + 1] = "message"; return true end,
        close = function() events[#events + 1] = "close" end,
        notify = function() return true end,
    }
    local paused = {}
    for key, value in pairs(opts) do paused[key] = value end
    paused.prev = seeded("w", "Idle", "status-pane-data")
    paused.now = 200
    paused.paused = true
    local _, prev = watch.tick(paused)
    eq(#events, 0, "paused marks nothing")
    paused.prev = prev
    paused.now = 201
    paused.paused = false
    watch.tick(paused)
    eq(#events, 3, "the first unpaused tick finishes the lane")
end)

test("a parked brief keeps the lane open with a notice", function()
    local workers = { ["80"] = { id = "w", name = "status pane", slug = "status-pane-data" } }
    local panes = { pane(45, "Working", "", 7), pane(80, "Idle", "", 7) }
    local events, sent = {}, {}
    watch.tick({
        prev = seeded("w", "Idle", "status-pane-data"),
        workers = workers,
        panes = panes,
        pane = "45",
        dispatched = { w = "status-pane-data" },
        session = "D8",
        now = 200,
        reported = function() return nil end,
        parked = function() return true end,
        mark = function() events[#events + 1] = "mark"; return "/s/closed" end,
        enqueue = function() events[#events + 1] = "message"; return true end,
        close = function() events[#events + 1] = "close" end,
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(#events, 0)
    eq(#sent, 1)
    eq(sent[1].kind, "idle")
    truthy(watch.notice(sent[1]):find("with no report", 1, true), "names the miss")
end)

test("non-dispatched and orchestrator ids never produce a notice", function()
    local workers = watch.workers({
        { id = "D8", title = "orchestrator", pane = "terminal_38" },
        { id = "human", title = "human", pane = "terminal_80" },
    }, { pane = "45", session = "D8", dispatched = {} })
    local sent = {}
    local n = watch.tick({
        prev = {
            D8 = { status = "Working", active_at = 100 },
            human = { status = "Working", active_at = 100, slug = "human" },
        },
        workers = workers,
        panes = { pane(38, "Idle", ""), pane(80, "Idle", "") },
        now = 200,
        dispatched = {},
        session = "D8",
        reported = {},
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(n, 0)
    eq(#sent, 0)
end)

test("a consumed close marker settles the lane for good", function()
    local workers = watch.workers({
        { id = "w", title = "worker", pane = "88" },
    }, { pane = "38", session = "D8" })
    local markers = { w = true }
    local sent = 0
    local function closed(id)
        local had = markers[id] == true
        markers[id] = nil
        return had
    end
    local n, prev = watch.tick({
        prev = { w = { status = "NeedsYou", active_at = 0, slug = "digest-lane-count", pane = "88" } },
        workers = workers,
        panes = {},
        dispatched = { w = "digest-lane-count" },
        session = "D8",
        closed = closed,
        notify = function() sent = sent + 1; return true end,
    })
    eq(n, 0)
    eq(sent, 0, "the marker makes the vanish silent")
    eq(markers["w"], nil, "the marker was taken")
    eq(prev["w"], nil, "the settled id leaves no watch state")

    local n2, prev2 = watch.tick({
        prev = prev,
        workers = workers,
        panes = {},
        dispatched = { w = "digest-lane-count" },
        session = "D8",
        closed = closed,
        notify = function() sent = sent + 1; return true end,
    })
    eq(n2, 0)
    eq(sent, 0, "the next tick cannot re-notify")
    eq(prev2["w"], nil)
end)

test("the last-status map round-trips through disk", function()
    local files = {}
    maki = {
        fs = {
            dirname = function(path) return path:match("^(.*)/[^/]+$") end,
            mkdir = function() return true end,
            atomic_write = function(path, body) files[path] = body; return true end,
            read = function(path) return files[path] end,
        },
        json = {
            encode = function() return '{"w":"Done"}' end,
            decode = function(raw)
                if raw == '{"w":"Done"}' then return { w = "Done" } end
                return nil
            end,
        },
        log = { warn = function() end },
    }
    watch.save("/state/agents", "S", { w = "Done" })
    eq(files["/state/agents/watch/S.json"], '{"w":"Done"}')
    eq(watch.load("/state/agents", "S")["w"].status, "Done")

    files["/state/agents/watch/S.json"] = "not json"
    eq(watch.load("/state/agents", "S")["w"], nil)
end)

-- The worker's own watch: a dispatched lane runs one long turn, so Idle is the
-- end of the work and the pane has to close for agents-collect to see the exit.
-- NeedsYou is a question the orchestrator answers or closes, so it stays open.
local function worker_step(prev, status, opts)
    opts = opts or {}
    local closes, messages = {}, {}
    local n, next = watch.worker_tick({
        worker = "build-fix",
        pane = "80",
        status = status,
        text = opts.text,
        orchestrator = "D8",
        prev = prev,
        close = function(action) closes[#closes + 1] = action; return opts.close_ok ~= false end,
        enqueue = function(message)
            messages[#messages + 1] = message
            return opts.enqueue_ok ~= false
        end,
    })
    return n, next, closes, messages
end

test("a worker's idle closes its own pane exactly once", function()
    local _, working = worker_step(nil, "Working")
    local n, idle, closes, messages = worker_step(working, "Idle")
    eq(n, 1)
    eq(#closes, 1)
    eq(closes[1].pane, "80")
    eq(#messages, 0, "idle is not a question")
    local n2, next, closes2 = worker_step(idle, "Idle")
    eq(n2, 0)
    eq(#closes2, 0, "the next idle tick does not close again")
    truthy(next.closed, "the episode is settled")
end)

test("a worker's NeedsYou messages the orchestrator once and stays open", function()
    local _, working = worker_step(nil, "Working")
    local n, asking, closes, messages = worker_step(working, "NeedsYou", { text = "permission: bash" })
    eq(n, 1)
    eq(#closes, 0, "a question is never closed")
    eq(#messages, 1)
    eq(messages[1].id, "D8", "addressed to the orchestrator")
    eq(messages[1].from, "worker-watch")
    eq(messages[1].text, "[worker-watch] build-fix (80) NeedsYou: permission: bash")
    local n2, _, closes2, messages2 = worker_step(asking, "NeedsYou", { text = "permission: bash" })
    eq(n2, 0)
    eq(#messages2, 0, "one message per episode")
    eq(#closes2, 0)
end)

test("a session without MAKI_WORKER keeps the existing bell and closes nothing", function()
    local saved = maki
    maki = { uv = { os_getenv = function() return nil end } }
    eq(watch.worker_env(), nil)
    maki = saved

    local sent, events = {}, {}
    local n = watch.tick({
        prev = { w = { status = "Working", active_at = 100, slug = "lang-fix", pane = "80" } },
        workers = { ["80"] = { id = "w", name = "Build", slug = "lang-fix" } },
        panes = { pane(80, "NeedsYou", "permission: bash") },
        dispatched = { w = "lang-fix" },
        session = "D8",
        reported = function() return nil end,
        close = function() events[#events + 1] = "close" end,
        enqueue = function() events[#events + 1] = "enqueue"; return true end,
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(n, 1, "the orchestrator still hears NeedsYou")
    eq(#sent, 1)
    eq(sent[1].kind, "attention")
    eq(#events, 0, "no close and no worker message")
end)

test("a paused tick delivers its note without waking", function()
    local workers = { ["80"] = { id = "w", name = "Build" } }
    local got = {}
    local function notify(note, wake) got[#got + 1] = wake; return true end

    local n = watch.tick({
        prev = { w = "Working" },
        workers = workers,
        panes = { pane(80, "Failed", "exit 1") },
        paused = true,
        notify = notify,
    })
    eq(n, 1)
    eq(got[1], false, "paused delivery is an observation")

    local resumed = {}
    local n2 = watch.tick({
        prev = { w = "Working" },
        workers = workers,
        panes = { pane(80, "NeedsYou", "permission: bash") },
        paused = false,
        notify = function(_, wake) resumed[#resumed + 1] = wake; return true end,
    })
    eq(n2, 1)
    eq(resumed[1], true, "resume wakes again")
end)

test("a briefed lane's vanished note is consumed silently", function()
    local workers = watch.workers({
        { id = "w", title = "closed worker", pane = "88" },
    }, { pane = "38", session = "D8" })
    local sent = {}
    local n, prev = watch.tick({
        prev = { w = { status = "Working", active_at = 100, slug = "lang-fix" } },
        workers = workers,
        panes = {},
        dispatched = { w = "lang-fix" },
        session = "D8",
        briefed = function(id) return id == "w" end,
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(n, 0)
    eq(#sent, 0)
    eq(prev["w"], nil, "the consumed note still advances the state")
end)

test("a briefed lane's idle note is consumed silently", function()
    local workers = { ["80"] = { id = "w", name = "Build", slug = "lang-fix" } }
    local sent = {}
    local n = watch.tick({
        prev = { w = { status = "Working", active_at = 100, slug = "lang-fix" } },
        workers = workers,
        panes = { pane(80, "Idle", "") },
        now = 200,
        dispatched = { w = "lang-fix" },
        reported = function() return 50 end,
        briefed = function(id) return id == "w" end,
        notify = function(note) sent[#sent + 1] = note; return true end,
    })
    eq(n, 0)
    eq(#sent, 0)
end)

test("a lane is briefed when its dispatch name has a park file", function()
    local files = {
        ["/state/agents/workers/w.json"] = '{"name":"lang-fix"}',
        ["/state/agents/parked/lang-fix.json"] = "{}",
    }
    local opts = {
        read = function(path) return files[path] end,
        decode = function(raw) return { name = raw:match('"name":"(.-)"') } end,
    }
    eq(watch.briefed("/state/agents", "w", opts), true)
    files["/state/agents/parked/lang-fix.json"] = nil
    eq(watch.briefed("/state/agents", "w", opts), false)
end)

test("a finished lane's close marker keeps the vanish silent", function()
    local workers = { ["80"] = { id = "w", name = "worker", slug = "lang-fix" } }
    local _, prev = watch.tick({
        prev = seeded("w", "Idle", "lang-fix"),
        workers = workers,
        panes = { pane(45, "Working", "", 7), pane(80, "Idle", "", 7) },
        pane = "45",
        dispatched = { w = "lang-fix" },
        session = "D8",
        now = 200,
        reported = function() return nil end,
        mark = function() return "/s/closed" end,
        enqueue = function() return true end,
        close = function() end,
        notify = function() return true end,
    })
    eq(prev["w"].settled, true)

    local markers = { w = true }
    local n, next = watch.tick({
        prev = prev,
        workers = workers,
        panes = {},
        dispatched = { w = "lang-fix" },
        session = "D8",
        closed = function(id)
            local had = markers[id] == true
            markers[id] = nil
            return had
        end,
        notify = function() error("a finished close must stay quiet") end,
    })
    eq(n, 0)
    eq(next["w"], nil)
    eq(markers["w"], nil, "the marker was consumed")
end)

-- setup's loop needs a host: these stubs record what it did so the spec can
-- step one tick. Documents map the sentinel bytes a read returns to the table
-- the decoder should produce.
local function host_stub(opts)
    opts = opts or {}
    local files = opts.files or {}
    local listings = opts.listings or {}
    local documents = opts.documents or {}
    local writes, jobs, logs = {}, {}, {}
    maki = {
        uv = {
            os_getenv = function(name) return (opts.env or {})[name] end,
            os_homedir = function() return "/home/u" end,
        },
        fs = {
            read = function(path) return files[path] end,
            dir = function(path) return listings[path] or {} end,
            mkdir = function() return true end,
            atomic_write = function(path, body) writes[path] = body; return true end,
            dirname = function(path) return path:match("^(.*)/[^/]*$") or "." end,
            rm = function() return true end,
        },
        json = {
            encode = function() return "{}" end,
            decode = function(raw) return documents[raw] end,
        },
        fn = {
            jobstart = function(cmd) jobs[#jobs + 1] = cmd; return 1 end,
            jobwait = function() return { exit_code = 0, stdout = opts.panes or "" } end,
        },
        log = { warn = function(line) logs[#logs + 1] = line end },
        async = { spawn = function() end, sleep = function() end },
        session = { notify = function() return true end },
        api = { create_autocmd = function() end },
    }
    return { writes = writes, jobs = jobs, logs = logs }
end

-- One dispatched lane that is live in pane 80, so a tick has a row to persist.
local function live_lane(root, files, documents, listings)
    local dispatch, presence = "dispatch:w", "presence:w"
    files[root .. "/workers/w.json"] = dispatch
    documents[dispatch] = { name = "lane", pane = "80" }
    files[root .. "/sessions/w.json"] = presence
    documents[presence] = { id = "w", pane = "80", status = "Idle", updated_at = 4 }
    listings[root .. "/workers"] = { { "w.json", "file" } }
    listings[root .. "/sessions"] = { { "w.json", "file" } }
end

test("setup starts from the presence record when ZELLIJ_PANE_ID is gone", function()
    local root, files, documents, listings = "/state/agents", {}, {}, {}
    local record = "presence:D8"
    files[root .. "/sessions/D8.json"] = record
    documents[record] = { id = "D8", pane = "45", zellij_session = "work" }
    live_lane(root, files, documents, listings)
    listings[root .. "/sessions"][2] = { "D8.json", "file" }
    local panes = "panes"
    documents[panes] = {
        { id = "terminal_45", is_plugin = false, tab_id = 7 },
        { id = "80", is_plugin = false, tab_id = 7, attention = { status = "Idle" } },
    }
    local host = host_stub({
        files = files,
        documents = documents,
        listings = listings,
        panes = panes,
    })
    local ok, tick = watch.setup({ session = "D8", state = "/state" })
    eq(ok, true)
    truthy(type(tick) == "function", "a tick to step")
    tick()
    eq(#host.logs, 0, "no warning when the record resolves")
    eq(host.jobs[1][3], "work", "the record's zellij session names the pane listing")
    truthy(host.writes[root .. "/watch/D8.json"], "the live lane persists watch state")
end)

test("setup still starts from ZELLIJ_PANE_ID when the record is missing", function()
    local root, files, documents, listings = "/state/agents", {}, {}, {}
    live_lane(root, files, documents, listings)
    local panes = "panes"
    documents[panes] = {
        { id = "terminal_45", is_plugin = false, tab_id = 7 },
        { id = "80", is_plugin = false, tab_id = 7, attention = { status = "Idle" } },
    }
    local host = host_stub({
        env = { ZELLIJ_SESSION_NAME = "work", ZELLIJ_PANE_ID = "45" },
        files = files,
        documents = documents,
        listings = listings,
        panes = panes,
    })
    local ok, tick = watch.setup({ session = "D8", state = "/state" })
    eq(ok, true)
    tick()
    eq(#host.logs, 0, "no warning when the environment resolves")
    eq(host.jobs[1][3], "work", "the env session names the pane listing")
    truthy(host.writes[root .. "/watch/D8.json"], "the live lane persists watch state")
end)

test("setup with no record and no pane logs once and watches nothing", function()
    local host = host_stub({})
    local ok, tick = watch.setup({ session = "D8", state = "/state" })
    eq(ok, true)
    truthy(type(tick) == "function", "the loop keeps its tick")
    tick()
    tick()
    eq(#host.logs, 1, "one warning across ticks")
    eq(#host.jobs, 0, "no pane listing")
    eq(next(host.writes), nil, "no state written")
end)

test("orchestrator_tab uses the pane resolved from the presence record", function()
    local panes = { pane(45, "Working", "", 7), pane(80, "Idle", "", 8) }
    local read = function(path)
        if path == "/state/agents/sessions/D8.json" then return "record" end
    end
    local decode = function() return { id = "D8", pane = "terminal_45", zellij_session = "work" } end
    local host, resolved = watch.locate("/state/agents", "D8", {}, { read = read, decode = decode })
    eq(host, "work")
    eq(resolved, "45")
    eq(watch.orchestrator_tab(panes, resolved), 7)
end)

test("a report marker decodes even though fs.read returns an error slot", function()
    local saved = maki
    maki = { fs = { read = function() return "1796620000", nil end } }
    eq(watch.reported("/state/agents", "w"), 1796620000)
    maki = { fs = { read = function() return nil, "not found" end } }
    eq(watch.reported("/state/agents", "w"), nil)
    maki = { fs = { read = function() return "", nil end } }
    eq(watch.reported("/state/agents", "w"), nil)
    maki = saved
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
