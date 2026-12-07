-- The housekeeping digest is pure: live dispatch records become lane counts,
-- a report newer than the idle transition becomes a pane to close, and the
-- state tree scan becomes the queue depth. The stall notice and its persisted
-- clock are pure too.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/home/.config/maki/lua/?.lua;"
    .. package.path
local house = require("housekeeping")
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
local function contains(haystack, needle)
    if not (type(haystack) == "string" and haystack:find(needle, 1, true)) then
        error(string.format("expected %q to contain %q", tostring(haystack), needle), 2)
    end
end
local function truthy(got, what)
    if not got then error("expected " .. (what or "a truthy value"), 2) end
end

local function worker(id, slug, status, active_at, pane)
    return { id = id, slug = slug, status = status, active_at = active_at, pane = pane or "80" }
end

test("lanes count live dispatch-recorded workers only", function()
    local live = house.live({
        a = { status = "Working", active_at = 0, pane = "80", slug = "alpha" },
        b = { status = "Working", active_at = 0, pane = "81" },
        c = { status = "Idle", active_at = 10, pane = "82", slug = "gamma" },
        -- The human's own session and the orchestrator are never lanes.
        human = { status = "Working", active_at = 0, pane = "83", slug = "human" },
        D8 = { status = "Working", active_at = 0, pane = "84", slug = "orchestrator" },
        -- A watch entry with no pane is not a live lane.
        gone = { status = "Working", active_at = 0, slug = "gone" },
    }, { a = "alpha", b = "beta", c = "gamma", D8 = "orchestrator" }, "D8")
    eq(#live, 3, "live workers")

    local lanes = house.lanes(live, 5)
    eq(lanes.count, 3)
    eq(lanes.cap, 5)
    eq(table.concat(lanes.names, ","), "alpha,beta,gamma")

    local digest = house.board({
        workers = live,
        reported = {},
        cap = 5,
        queue_output = "",
    })
    contains(digest, "3/5 lanes: alpha, beta, gamma")
    contains(digest, "free 2 of 5 lanes: dispatch ready work in parallel")
    contains(digest, "finished but open: none")
    contains(digest, "queue: 0 proposed")
end)

-- The digest and the status document read the same lane list. A pane the human
-- opened in another tab is not a lane even when a stale dispatch record still
-- carries its number, so the listing is scoped to the orchestrator's tab first.
test("a pane outside the orchestrator tab is never a lane", function()
    local panes = {
        { id = "terminal_45", is_plugin = false, tab_id = 7 },
        { id = "80", is_plugin = false, tab_id = 7 },
        { id = "81", is_plugin = false, tab_id = 8 },
    }
    local scoped = house.scope(panes, 7)
    eq(scoped["45"], true)
    eq(scoped["80"], true)
    eq(scoped["81"], nil, "the mail tab is out of scope")

    local live = house.live({
        a = { status = "Working", active_at = 0, pane = "80", slug = "alpha" },
        b = { status = "Working", active_at = 0, pane = "81", slug = "mail" },
    }, {
        a = { slug = "alpha", pane = "terminal_80" },
        b = { slug = "mail", pane = "terminal_81" },
        stale = { slug = "mail-pane", pane = "terminal_81" },
    }, "D8", scoped)
    eq(#live, 1, "only the orchestrator tab's lane")
    eq(live[1].slug, "alpha")
    eq(live[1].pane, "80")

    local digest = house.board({
        workers = live, reported = {}, cap = 5, queue_output = "",
    })
    contains(digest, "1/5 lanes: alpha")
    eq(digest:find("mail-pane", 1, true), nil, "the stray pane is not named")
    eq(digest:find("mail", 1, true), nil, "the other-tab watch row is not named")
end)

-- The orchestrator pane missing from the listing leaves no tab to scope by.
-- The chosen safe behavior: a missing tab, a missing listing, or a tab that
-- places no row all return nil (filter nothing), never an empty set. An empty
-- set would drop every adopted lane and publish a false zero while a lane
-- works. A dispatch record still never seeds a lane from a guessed tab.
test("an unresolved or empty tab filters nothing instead of emptying the board", function()
    local panes = {
        { id = "80", is_plugin = false, tab_id = 7 },
    }
    eq(house.scope(panes, nil), nil, "no tab means no guess")
    eq(house.scope(nil, 7), nil, "a missing listing is no filter, not an empty set")
    eq(house.scope(panes, 6), nil, "a tab with no rows is unresolved, not an empty board")
    eq(house.scope_for(panes, "99"), nil, "a pane absent from the listing means no filter")

    local live = house.live({}, {
        stale = { slug = "stray", pane = "terminal_80" },
    }, "D8", house.scope(panes, nil))
    eq(#live, 0, "no record seeds without a tab")

    local adopted = house.live({
        w = { status = "Working", active_at = 0, pane = "80", slug = "lane" },
    }, { w = { slug = "lane", pane = "terminal_80" } }, "D8",
        house.scope(panes, nil))
    eq(#adopted, 1, "the watch's adopted lane still counts")
    eq(adopted[1].slug, "lane")

    local missing_listing = house.live({
        w = { status = "Working", active_at = 0, pane = "80", slug = "lane" },
    }, { w = { slug = "lane", pane = "terminal_80" } }, "D8",
        house.scope(nil, 7))
    eq(#missing_listing, 1, "a missing listing never empties the board")
end)

-- The tab comes from the presence record's pane plus the listing, exactly as
-- the watch derives it. The record spells the pane `terminal_286` while the
-- listing spells the row `286`, so both sides are normalized before the tab
-- comparison; a lane in that tab is a lane, one in another tab is not.
test("a lane in the orchestrator tab is counted from the presence-derived tab", function()
    local panes = {
        { id = 286, is_plugin = false, tab_id = 6 },
        { id = "terminal_330", is_plugin = false, tab_id = 6 },
        { id = 331, is_plugin = false, tab_id = 7 },
    }
    local read = function(path)
        if path == "/state/agents/sessions/D8.json" then return "record" end
    end
    local decode = function()
        return { id = "D8", pane = "terminal_286", zellij_session = "work" }
    end
    local _, pane = watch.locate("/state/agents", "D8", {}, { read = read, decode = decode })
    eq(pane, "286", "the presence pane is normalized")
    eq(watch.orchestrator_tab(panes, pane), 6)

    local scoped = house.scope_for(panes, pane)
    eq(scoped["286"], true)
    eq(scoped["330"], true)
    eq(scoped["331"], nil, "the other tab stays out")

    local live = house.live({
        lane = { status = "Working", active_at = 0, pane = "330", slug = "lane" },
    }, {
        lane = { slug = "lane", pane = "terminal_330" },
    }, "D8", scoped)
    eq(#live, 1, "the in-tab lane is counted")
    eq(live[1].pane, "330")
    contains(house.board({
        workers = live, reported = {}, cap = 5, queue_output = "",
    }), "1/5 lanes: lane")
end)

-- The digest must count exactly the lanes the watch adopts from one listing.
-- Both split the same rows with the same function, so an in-tab dispatched
-- pane is in both sets and an out-of-tab one is in neither.
test("housekeeping and worker_watch agree on the lane set for one listing", function()
    local panes = {
        { id = 286, is_plugin = false, tab_id = 6 },
        { id = "terminal_327", is_plugin = false, tab_id = 6 },
        { id = 80, is_plugin = false, tab_id = 6 },
        { id = "81", is_plugin = false, tab_id = 7 },
        { id = 0, is_plugin = true, tab_id = 6 },
    }
    local inside = watch.split(panes, 6)
    local scoped = house.scope(panes, 6)
    for _, row in ipairs(inside) do
        eq(scoped[watch.normalize(row.id)], true, "in-tab pane " .. tostring(row.id))
    end
    local live = house.live({
        a = { status = "Working", active_at = 0, pane = "80", slug = "a" },
        b = { status = "Working", active_at = 0, pane = "81", slug = "b" },
    }, {
        a = { slug = "a", pane = "terminal_80" },
        b = { slug = "b", pane = "terminal_81" },
    }, "D8", scoped)
    eq(#live, 1, "only the pane worker_watch places in the tab")
    eq(live[1].slug, "a")
end)

-- worker_watch writes its row a tick after the dispatch record, so the lane
-- must count from the record in between. The record has no idle transition, so
-- it can never be resting: a reported lane here is still live and unreported.
test("a dispatched lane counts before the watch adopts its pane", function()
    local live = house.live({
        -- A watch row the dispatcher never recorded is still not a lane.
        orphan = { status = "Working", active_at = 0, pane = "99", slug = "orphan" },
    }, {
        fresh = { slug = "fresh", tab = 2, pane = "terminal_281" },
    }, "D8", { ["281"] = true })
    eq(#live, 1, "only the dispatched lane")
    eq(live[1].id, "fresh")
    eq(live[1].slug, "fresh")
    eq(live[1].status, "Working")
    eq(live[1].active_at, 0)
    eq(live[1].pane, "terminal_281")

    local digest = house.board({
        workers = live,
        reported = { fresh = 999 },
        cap = 5,
        queue_output = "",
    })
    contains(digest, "1/5 lanes: fresh")
    contains(digest, "free 4 of 5 lanes: dispatch ready work in parallel")
    contains(digest, "finished but open: none")
    eq(#house.finished(live, { fresh = 999 }), 0, "a pre-watch lane is never finished")
end)

-- agents-collect never retires a parked lane's mapping, so the workers
-- directory can outnumber the watch by two orders of magnitude. Only a record
-- whose pane is in this render's live listing may seed a lane.
test("a parked dispatch record with no watch row never counts", function()
    local dispatched = {
        fresh = { slug = "fresh", pane = "terminal_281" },
    }
    for i = 1, 131 do
        dispatched["parked-" .. i] = {
            slug = "parked-" .. i,
            pane = "terminal_" .. tostring(1000 + i),
        }
    end
    -- 132 dispatch records and one watch row: still one lane.
    local live = house.live({
        human = { status = "Idle", active_at = 100, pane = "5", slug = "human" },
    }, dispatched, "D8", { ["281"] = true })
    eq(#live, 1, "only the record whose pane is live")
    eq(live[1].slug, "fresh")
    eq(#house.finished(live, {}), 0, "a parked lane is neither live nor finished")
    eq(#house.live({}, dispatched, "D8", nil), 0, "an unread listing seeds no record")

    local digest = house.board({ workers = live, reported = {}, cap = 5, queue_output = "" })
    contains(digest, "1/5 lanes: fresh")
    contains(digest, "free 4 of 5 lanes: dispatch ready work in parallel")
    eq(digest:find("parked-", 1, true), nil, "no phantom name")
end)

-- The status board always carries the lanes, whatever the digest decides to
-- say. Only the spoken notice narrows to a stall or park.
test("a board of idle lanes at the cap still renders", function()
    local full = {
        worker("a", "alpha", "Idle", 100),
        worker("b", "beta", "Idle", 100),
        worker("c", "gamma", "Idle", 100),
    }
    local digest = house.board({
        workers = full,
        reported = {},
        cap = 3,
        queue_output = "",
    })
    contains(digest, "3/3 lanes: alpha, beta, gamma")
    contains(digest, "finished but open: none")
    eq(digest:find("free ", 1, true), nil, "no free-lane line at the cap")
end)

test("cap working lanes plus one finished lane digests", function()
    local full = {
        worker("a", "alpha", "Working", 0),
        worker("b", "beta", "Working", 0),
        worker("c", "gamma", "Idle", 100),
    }
    local digest = house.board({
        workers = full,
        reported = { c = 200 },
        cap = 3,
        queue_output = "",
    })
    contains(digest, "3/3 lanes")
    contains(digest, "finished but open: gamma")
    eq(digest:find("free ", 1, true), nil, "no free-lane line at the cap")
end)

test("a report newer than the idle transition is a pane to close", function()
    local names = house.finished({
        worker("a", "alpha", "Idle", 100),
        worker("b", "beta", "Done", 100),
        worker("c", "gamma", "Idle", 100),
        worker("d", "delta", "Working", 0),
        worker("e", "epsilon", "Done", 0),
    }, {
        a = 150, -- reported after it went idle: owed a close
        b = 50, -- reported before it went idle: it is working again
        c = 100, -- equal is not newer
        d = 999, -- still working
        e = 999, -- no recorded transition
    })
    eq(table.concat(names, ","), "alpha")
end)

test("the state scan counts proposed features only", function()
    local output = table.concat({
        "features/housekeeping/feature.md",
        "features/one-map/feature.md",
        "",
    }, "\n")
    eq(house.queue(output), 2)
    eq(house.queue(""), 0)
    eq(house.queue(nil), nil)
end)

test("the approval scan parses the approved count", function()
    eq(house.registry("0\n"), 0)
    eq(house.registry("11\n"), 11)
    eq(house.registry(" 7 "), 7)
    eq(house.registry(nil), nil)
    eq(house.registry(""), nil)
    eq(house.registry("rate limited"), nil)
end)

test("the board names approved features beside proposed features", function()
    local digest = house.board({
        workers = {},
        reported = {},
        cap = 5,
        queue_output = "features/one/feature.md\n",
        approved = 11,
        approved_ok = true,
    })
    contains(digest, "queue: 1 proposed, 11 approved feature")

    -- Approved work with no proposed feature still renders as work.
    local approved = house.board({
        workers = {},
        reported = {},
        cap = 5,
        queue_output = "",
        approved = 11,
        approved_ok = true,
    })
    contains(approved, "queue: 0 proposed, 11 approved feature")

    -- A failed approval scan never reads as zero approved work.
    local failed = house.board({
        workers = {},
        reported = {},
        cap = 5,
        queue_output = "",
        approved_ok = false,
    })
    contains(failed, "queue: 0 proposed, approvals: unavailable")

    -- A failed state tree scan still names the approved work that is known.
    local ledger_failed = house.board({
        workers = {},
        reported = {},
        cap = 5,
        queue_ok = false,
        approved = 11,
        approved_ok = true,
    })
    contains(ledger_failed, "ledger: unavailable")
    contains(ledger_failed, "11 approved feature")
end)

test("a failed ledger scan renders unavailable instead of guessing", function()
    local digest = house.board({
        workers = {},
        reported = {},
        cap = 5,
        queue_output = nil,
        queue_ok = false,
    })
    contains(digest, "0/5 lanes")
    contains(digest, "free 5 of 5 lanes: dispatch ready work in parallel")
    contains(digest, "ledger: unavailable")
    eq(digest:find("queue:", 1, true), nil, "no guessed queue line")

    local ok = house.board({
        workers = {},
        reported = {},
        cap = 5,
        queue_output = "#1 [todo+approved] dotfiles One",
    })
    contains(ok, "queue: 1 proposed")
end)

test("the pause marker suppresses the digest by existence", function()
    local files = {}
    local function read(path) return files[path] end
    eq(house.paused("/state/agents", read), false)
    files["/state/agents/paused.json"] = ""
    eq(house.paused("/state/agents", read), true)
    files["/state/agents/paused.json"] = nil
    eq(house.paused("/state/agents", read), false)
end)

-- The ledger job can finish after the tick that started it, so a pause that
-- lands mid-job has to be seen again in the callback.
test("a pause between the tick and the ledger callback suppresses the digest", function()
    local files = {}
    local notifies, autocmd, job = {}, nil, nil
    maki = {
        uv = {
            os_getenv = function(name)
                if name == "AI_SDLC_STATE" then return "/state/tree" end
                return nil
            end,
            os_homedir = function() return "/home/u" end,
        },
        fs = {
            read = function(path) return files[path] end,
            dir = function() return {} end,
            mkdir = function() return true end,
            atomic_write = function(path, body) files[path] = body; return true end,
        },
        json = {
            encode = function() return "{}" end,
            decode = function() return {} end,
        },
        fn = {
            jobstart = function(_, spec) job = spec; return 1 end,
            jobstop = function() end,
        },
        defer_fn = function() end,
        log = { warn = function() end },
        session = {
            notify = function(_, opts)
                notifies[#notifies + 1] = { wake = opts.wake }
                return true
            end,
        },
        api = { create_autocmd = function(_, spec) autocmd = spec.callback; return true end },
        async = { spawn = function() end, sleep = function() end },
    }
    eq(house.setup({ session = "D8", state = "/state" }), true)

    -- Paused at the tick: no ledger job is started.
    files["/state/agents/paused.json"] = "{}"
    autocmd({ data = { session_id = "D8" } })
    eq(job, nil, "a paused tick starts no ledger job")

    -- Resume, start the job, then pause while it runs.
    files["/state/agents/paused.json"] = nil
    autocmd({ data = { session_id = "D8" } })
    truthy(job, "the ledger job")
    local queue_job = job
    eq(queue_job.cwd, "/state/tree", "the scan runs in the state tree")
    files["/state/agents/paused.json"] = "{}"
    queue_job.on_exit(1, 0)
    eq(#notifies, 0, "the callback must re-check the marker")
    eq(job, queue_job, "a paused callback starts no approval job")

    -- Resume again: the ledger job, then the approval job, emits the digest.
    files["/state/agents/paused.json"] = nil
    autocmd({ data = { session_id = "D8" } })
    local resumed_queue = job
    resumed_queue.on_exit(1, 0)
    local approval_job = job
    truthy(approval_job, "the approval job")
    eq(#notifies, 0, "the digest waits for the approval scan")
    approval_job.on_exit(2, 1)
    eq(#notifies, 1, "the digest returns after resume")
    eq(notifies[1].wake, true)
end)

-- The notice is a dead-man's switch: it speaks when no lane has been Working
-- for fifteen minutes while queued work awaits a worker, at most every thirty
-- minutes. An empty queue parks once per transition. Times are seconds.
local STALL = 15 * 60
local SPACING = 30 * 60

local function idle(now)
    return {
        workers = { worker("a", "alpha", "Idle", now - 60) },
        queue = 2,
        queue_ok = true,
        now = now,
    }
end

test("a working lane keeps the digest silent", function()
    local now = 1000 + STALL
    local notice, next = house.observe({ last_working_at = 1000 }, {
        workers = { worker("a", "alpha", "Working", 0) },
        queue = 2,
        queue_ok = true,
        now = now,
    })
    eq(notice, nil, "busy is not a stall")
    eq(next.last_working_at, now, "the working clock follows the lane")
end)

test("no lane Working for fifteen minutes with queued work stalls", function()
    local base = 1000
    eq(house.observe({ last_working_at = base }, idle(base + STALL - 1)), nil,
        "one second early is still busy")
    local notice = house.observe({ last_working_at = base }, idle(base + STALL))
    contains(notice, "stalled")
    contains(notice, "15 minutes")
    contains(notice, "2 proposed features")
end)

test("a stall repeats at most every thirty minutes", function()
    local base = 1000
    local notice, state = house.observe({ last_working_at = base }, idle(base + STALL))
    truthy(notice, "the first stall")
    eq(house.observe(state, idle(base + STALL + SPACING - 1)), nil,
        "inside the throttle window")
    truthy(house.observe(state, idle(base + STALL + SPACING)),
        "the next stall after the window")
end)

test("an empty queue parks once per transition", function()
    local state = { last_working_at = 1000 }
    local first, parked = house.observe(state, {
        workers = {}, queue = 0, queue_ok = true,
        approved = 0, approved_ok = true, now = 2000,
    })
    eq(first, "parked: nothing queued")
    eq(parked.parked, true)
    eq(parked.approved, 0, "the approved count is recorded")
    eq(house.observe(parked, {
        workers = {}, queue = 0, queue_ok = true,
        approved = 0, approved_ok = true, now = 3000,
    }), nil, "still parked")
    local _, queued = house.observe(parked, {
        workers = {}, queue = 1, queue_ok = true,
        approved = 0, approved_ok = true, now = 2100,
    })
    eq(queued.parked, false, "queued work leaves the park")
    eq(house.observe(queued, {
        workers = {}, queue = 0, queue_ok = true,
        approved = 0, approved_ok = true, now = 2200,
    }), "parked: nothing queued", "a new transition parks again")
end)

-- Approved feature work is waiting work even when the tree has no proposed
-- feature, and the notice says which count it named.
test("approved feature work alone stalls and is named", function()
    local notice = house.observe({ last_working_at = 1000 }, {
        workers = { worker("a", "alpha", "Idle", 940) },
        queue = 0, queue_ok = true,
        approved = 11, approved_ok = true,
        now = 1000 + STALL,
    })
    contains(notice, "stalled")
    contains(notice, "11 approved features")
    eq(notice:find("proposed", 1, true), nil, "no proposed feature is named")
end)

test("a stall names both counts when both wait", function()
    local notice = house.observe({ last_working_at = 1000 }, {
        workers = { worker("a", "alpha", "Idle", 940) },
        queue = 2, queue_ok = true,
        approved = 1, approved_ok = true,
        now = 1000 + STALL,
    })
    contains(notice, "2 proposed features and 1 approved feature")
end)

-- A failed approval scan uses the count saved by the last good scan, so a
-- known approved queue still breaks silence instead of going quiet.
test("a failed approval scan does not silence a known approved queue", function()
    local notice = house.observe({ last_working_at = 1000, approved = 11 }, {
        workers = { worker("a", "alpha", "Idle", 940) },
        queue = 0, queue_ok = true,
        approved_ok = false,
        now = 1000 + STALL,
    })
    contains(notice, "11 approved features")
end)

-- With no last known count, a failed approval scan cannot prove the factory
-- is parked, so it says nothing rather than "nothing queued".
test("a failed approval scan cannot claim nothing is queued", function()
    local notice, state = house.observe({ last_working_at = 1000 }, {
        workers = {}, queue = 0, queue_ok = true,
        approved_ok = false, now = 2000,
    })
    eq(notice, nil)
    eq(state.parked, false)
end)

-- The proposed and approval scans are separate jobs: a failed proposed scan
-- must not hide approved work that is still waiting.
test("approved work stalls even when the proposed scan failed", function()
    local notice = house.observe({ last_working_at = 1000 }, {
        workers = { worker("a", "alpha", "Idle", 940) },
        queue_ok = false,
        approved = 11, approved_ok = true,
        now = 1000 + STALL,
    })
    contains(notice, "11 approved features")
end)

-- A fresh zero is authoritative: the last known count is a fallback for a
-- failed scan, not a number that outlives the work it counted.
test("a fresh zero replaces a stale approved count", function()
    local notice, state = house.observe({ last_working_at = 1000, approved = 11 }, {
        workers = {}, queue = 0, queue_ok = true,
        approved = 0, approved_ok = true, now = 2000,
    })
    eq(notice, "parked: nothing queued")
    eq(state.approved, 0)
end)

-- The approval count comes from the state tree, not GitHub: git grep lists the
-- feature files whose headmatter records `approval`, and the job counts them.
-- A landed feature is deleted when it lands its claims, so a feature without
-- the record is out of the command's own output. A failed scan is reported
-- unavailable rather than guessed as zero.
test("a tick counts approved features from the state tree", function()
    local files, jobs, encoded, doc = {}, {}, nil, nil
    maki = {
        uv = {
            os_getenv = function(name)
                if name == "AI_SDLC_STATE" then return "/state/tree" end
                return nil
            end,
            os_homedir = function() return "/home/u" end,
        },
        fs = {
            read = function(path) return files[path] end,
            dir = function() return {} end,
            mkdir = function() return true end,
            atomic_write = function(path, body) files[path] = body; return true end,
        },
        json = {
            encode = function(value)
                encoded = value
                if value.lines then doc = value end
                return "{}"
            end,
            decode = function() return {} end,
        },
        fn = {
            jobstart = function(cmd, spec)
                jobs[#jobs + 1] = { cmd = cmd, spec = spec }
                return #jobs
            end,
            jobstop = function() end,
        },
        defer_fn = function() end,
        log = { warn = function() end },
        session = { notify = function() return true end },
        api = { create_autocmd = function(_, spec) autocmd = spec.callback; return true end },
        async = { spawn = function() end, sleep = function() end },
    }
    eq(house.setup({ session = "D8", state = "/state" }), true)

    -- Two approved features and one without: git grep emits only the two.
    autocmd({ data = { session_id = "D8" } })
    jobs[1].spec.on_exit(1, 0)
    local approval = jobs[2]
    truthy(approval, "the approval scan")
    eq(approval.cmd[1], "git", "the scan never calls gh")
    eq(approval.spec.cwd, "/state/tree", "the scan runs in the state tree")
    contains(table.concat(approval.cmd, " "), "^approval[[:space:]]*=")
    contains(table.concat(approval.cmd, " "), "features/*/feature.md")
    approval.spec.on_stdout(2, "features/approved/feature.md")
    approval.spec.on_stdout(2, "features/also-approved/feature.md")
    approval.spec.on_exit(2, 0)
    eq(encoded.approved, 2, "two approved features count")

    -- An empty tree exits 1 with no match: zero, not a failed scan.
    autocmd({ data = { session_id = "D8" } })
    jobs[3].spec.on_exit(3, 0)
    jobs[4].spec.on_exit(4, 1)
    eq(encoded.approved, 0, "an empty tree counts zero")

    -- A failed scan leaves no approved count and says unavailable.
    autocmd({ data = { session_id = "D8" } })
    jobs[5].spec.on_exit(5, 0)
    jobs[6].spec.on_exit(6, 128)
    eq(doc.queue.approved, nil, "a failed scan publishes no count")
    contains(table.concat(doc.lines, "\n"), "approvals: unavailable")
end)

-- A fresh setup is a reload: load_state reads the persisted clock, so a stall
-- that began before the reload still fires once the fifteen minutes pass.
test("the working clock survives a reload", function()
    local now = os.time()
    local persisted = {
        last_working_at = now - (STALL + 60),
        parked = false,
        approved = 11,
    }
    local notifies, autocmd, job = {}, nil, nil
    local encoded
    maki = {
        uv = {
            os_getenv = function(name)
                if name == "AI_SDLC_STATE" then return "/state/tree" end
                if name == "MAKI_HOUSEKEEPING_INTERVAL" then return "60" end
                return nil
            end,
            os_homedir = function() return "/home/u" end,
        },
        fs = {
            read = function(path)
                if path == "/state/agents/housekeeping.json" then return "persisted" end
                return nil
            end,
            dir = function() return {} end,
            mkdir = function() return true end,
            atomic_write = function() return true end,
        },
        json = {
            encode = function(value) encoded = value; return "{}" end,
            decode = function(raw) return raw == "persisted" and persisted or nil end,
        },
        fn = {
            jobstart = function(_, spec) job = spec; return 1 end,
            jobstop = function() end,
        },
        defer_fn = function() end,
        log = { warn = function() end },
        session = {
            notify = function(_, opts)
                notifies[#notifies + 1] = opts
                return true
            end,
        },
        api = { create_autocmd = function(_, spec) autocmd = spec.callback; return true end },
        async = { spawn = function() end, sleep = function() end },
    }
    eq(house.setup({ session = "D8", state = "/state" }), true)
    autocmd({ data = { session_id = "D8" } })
    truthy(job, "the ledger job")
    local queue_job = job
    queue_job.on_stdout(1, "features/one/feature.md")
    queue_job.on_exit(1, 0)
    truthy(job, "the approval job")
    job.on_exit(1, 128)
    eq(#notifies, 1, "the persisted clock still stalls after a reload")
    contains(notifies[1].display or "", "stalled")
    contains(notifies[1].display or "", "11 approved features")
    eq(encoded.last_working_at, persisted.last_working_at,
        "the clock is carried forward")
    truthy(encoded.last_notice_at, "the notice is stamped")
end)

-- The status pane reads <root>/status.json. The tick that renders the digest
-- publishes it too, so the two never disagree.
local function stub_maki()
    maki = {
        fs = { mkdir = function() return true end },
        log = { warn = function() end },
    }
end

local function publish_opts(overrides)
    local opts = {
        workers = {
            worker("a", "alpha", "Working", 0, "terminal_283"),
            worker("b", "beta", "Idle", 100, "80"),
            worker("c", "gamma", "Working", 0, "81"),
        },
        reported = { b = 200 },
        cap = 5,
        queue_output = "features/one/feature.md\n",
        root = "/state/agents",
        session = "zellij-host",
        now = 1234,
        encode = function(doc) return "encoded:" .. tostring(doc.updated) end,
        write = function() return true end,
    }
    for key, value in pairs(overrides or {}) do opts[key] = value end
    return opts
end

test("a tick writes the status file it rendered", function()
    stub_maki()
    local written, body
    local notice, doc = house.publish(publish_opts({
        encode = function(d) body = d; return "encoded" end,
        write = function(path) written = path; return true end,
    }))

    eq(written, "/state/agents/status.json")
    eq(notice, nil, "working lanes keep the spoken digest silent")
    eq(body.updated, 1234)
    eq(body.session, "zellij-host")
    eq(body.cap, 5)
    eq(#body.lanes, 3)
    eq(body.lanes[1].name, "alpha")
    eq(body.lanes[1].status, "Working")
    eq(body.lanes[1].pane, "283")
    eq(body.lanes[2].name, "beta")
    eq(table.concat(body.resting, ","), "beta")
    eq(body.queue.proposed, 1)
    -- The status board is the full lane board, not the narrower notice.
    eq(table.concat(body.lines, "\n"), house.board({
        workers = publish_opts().workers,
        reported = publish_opts().reported,
        cap = 5,
        queue_output = publish_opts().queue_output,
    }))
    eq(doc, body)
end)

test("two ticks leave exactly one status file", function()
    stub_maki()
    local files = {}
    local opts = publish_opts({
        workers = {},
        reported = {},
        queue_output = "",
        encode = function() return "{}" end,
        write = function(path, data) files[path] = data; return true end,
    })
    house.publish(opts)
    house.publish(opts)
    local names = {}
    for name in pairs(files) do names[#names + 1] = name end
    eq(#names, 1)
    eq(names[1], "/state/agents/status.json")
end)

test("a failed status write leaves the previous file and the board alone", function()
    stub_maki()
    local path = "/state/agents/status.json"
    local files = { [path] = "previous" }
    local failing = publish_opts({
        encode = function() return "next" end,
        write = function() return false, "disk full" end,
    })
    local notice, doc = house.publish(failing)
    eq(files[path], "previous", "the previous document survives")
    eq(notice, nil, "the spoken digest is unchanged")
    contains(table.concat(doc.lines, "\n"), "3/5 lanes: alpha, beta, gamma")

    -- The next good tick replaces it in place.
    local good = publish_opts({
        encode = function() return "next" end,
        write = function(p, data) files[p] = data; return true end,
    })
    house.publish(good)
    eq(files[path], "next")
end)

test("a failed ledger scan omits the queue instead of guessing", function()
    stub_maki()
    local body
    house.publish(publish_opts({
        queue_output = nil,
        queue_ok = false,
        encode = function(d) body = d; return "{}" end,
    }))
    eq(body.queue, nil)
end)

test("the status document records the approved feature count", function()
    stub_maki()
    local body
    house.publish(publish_opts({
        approved = 11,
        approved_ok = true,
        encode = function(d) body = d; return "{}" end,
    }))
    eq(body.queue.proposed, 1)
    eq(body.queue.approved, 11)
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
