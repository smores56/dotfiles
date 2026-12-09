-- The end of the deliberate-close path: the RPC helper wrote the marker and the
-- watch must consume it instead of reporting a vanished worker. The test runs
-- this against the real filesystem, so one test spans both processes.
package.path = (os.getenv("DOTFILES_ROOT") or ".") .. "/common/.config/maki/lua/?.lua;" .. package.path

local function read(path)
    local handle = io.open(path, "r")
    if not handle then return nil end
    local body = handle:read("a")
    handle:close()
    return body
end

maki = {
    fs = {
        read = read,
        rm = function(path) os.remove(path); return true end,
    },
}

local sessions = require("sessions")
local watch = require("worker_watch")

local state = assert(os.getenv("XDG_STATE_HOME"), "XDG_STATE_HOME")
local id = assert(os.getenv("CLOSED_WORKER"), "CLOSED_WORKER")
local root = state .. "/agents"

local sent = {}
local n = watch.tick({
    prev = { [id] = { status = "Done", active_at = 100, slug = "gap", pane = "7" } },
    workers = {},
    panes = {},
    dispatched = { [id] = "gap" },
    closed = function(target) return sessions.take_closed(root, target) end,
    session = "orchestrator",
    notify = function(note) sent[#sent + 1] = note; return true end,
})

io.write(string.format("watch: sent=%d notes=%d\n", n, #sent))
if n ~= 0 or #sent ~= 0 then
    io.stderr:write("expected the deliberate close to stay silent\n")
    os.exit(1)
end
if read(root .. "/workers/" .. id .. "/closed") ~= nil then
    io.stderr:write("the watch left the close marker behind\n")
    os.exit(1)
end
