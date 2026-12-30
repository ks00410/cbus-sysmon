--[[
================================================================================
  FILE:    daemon.lua   (package cbus-sysmon, store/daemon/cbus-sysmon/daemon.lua)
  VERSION: 0.5.1 (2026-12-30)
  PURPOSE: Read-only system monitor for the Schneider SpaceLogic C-Bus Application Controller (LogicMachine platform). Every 5 seconds it reads /proc (load average, memory, every process's own
           CPU time and memory) and writes a JSON snapshot to the storage key "app:cbus-sysmon:snap". Every 60 seconds it appends
           the busiest processes to a rolling history (storage key "app:cbus-sysmon:hist", the last 120 minutes).
           It runs no command, opens no socket and writes no User Parameter. The status page (index.lp) only reads the snapshot.
  CPU %:   per process, from two readings of utime+stime (clock ticks) taken a few seconds apart, divided by the elapsed ticks.
           100 % = one full CPU core. The controller has more than one core, so a process can show above 100 %.
  PROBES:  the first snapshot has a "probes" list: which /proc files could be read (ok / error text). If /proc is blocked for a
           daemon, the page says so instead of showing an empty table.
  LOG:     lines start with "CBUS-SYSMON". One line at start, one line if /proc cannot be read.
  SCRIPTS: every controller script runs as its own process. The kind and number come from the process: the title ("resident 48", set by
           the controller, shown by /proc/<pid>/stat comm), or "{resident 48}" at the start of the command line, or the last argument of
           scripting-resident.lua. The name comes from the controller's own database file (table "scripting", read directly, read only,
           by a small SQLite page reader below; no SQL library and no command). Per script: processes, CPU %, memory, and how many
           processes it started in the last 5 minutes (event scripts run once per trigger).
  CHANGELOG:
    v0.5.1 (2026-12-30): NETWORK SOURCES. extra.lua 0.2.0 reads /proc/net/snmp, /proc/net/netstat and /proc/net/udp: broadcast and multicast per
                         second and as a share of incoming packets, connections this controller opens vs connections others open to it, resets and
                         retransmits, UDP in, out and for closed ports, and the listening UDP ports. The page says whether a VLAN would help.
    v0.5.0 (2026-12-30): EXTRA DATAPOINTS AND C-BUS NETWORK HEALTH. libs/cbus_sysmon/extra.lua adds context switches and interrupts, storage
                         read and write rates and % busy, network rates, write-back memory, page faults and swap, connections by state, pressure
                         stall, CPU temperature and clock, and storage written per controller script. libs/cbus_sysmon/cbusbus.lua reads the C-Bus
                         interface statistics (bus utilisation, transmit and receive counters, MAC errors) and says plainly when no C-Bus network is
                         connected. Both are optional: if a library cannot be loaded the daemon carries on without it and the page says why.
    v0.4.0 (2026-12-30): CPU AND MEMORY PER CONTROLLER SCRIPT. New "scripts" list in the snapshot (kind, number, name, pids, CPU %, RSS,
                         process starts in the last 5 minutes); processes of one script are grouped. Process labels read "resident 48: Weather station".
                         Names are read from the scripting table of the controller's database (guarded: a missing or unreadable file only
                         means names are not shown). New fields: stat start time (used to tell a new process from a reused pid).
    v0.3.0 (2026-12-29): WHO IS CALLING THE WEB SERVER. Reads /proc/net/tcp and counts connections to the controller's web ports (80, 443,
                         and 8080 when open) by remote address (established, and short-lived TIME_WAIT which shows request churn). Looks for a
                         web access log (several usual paths), reads the tail and groups the last requests by path, so the page can say
                         which dashboard page, API or script is behind an nginx spike. Says plainly when no log can be read.
    v0.2.0 (2026-12-29): forks per minute (the exact /proc/stat 'processes' counter, so short-lived processes are counted even when no
                         sample sees them); the busiest and the newest process names carry the full command line; a short fast scan (every
                         second) runs while the fork rate is high, to name processes that start and exit between the 5 s samples.
    v0.1.0 (2026-12-29): Initial release.
================================================================================
]]

local APP = "cbus-sysmon"
local STORE_PREFIX = "app:" .. APP .. ":"
local SAMPLE_S, HIST_S, HIST_KEEP, TOP_N = 5, 60, 120, 12

pcall(require, "apps")
local socket = require("socket")
local okj, json = pcall(require, "json")

-- 0.5.0 libraries (store/libs/cbus_sysmon/). The app installer's library prefix is not documented, so try the usual ones; a missing library
-- only removes its section from the page.
local function applib(name)
    for _, p in ipairs({ "applibs.cbus_sysmon.", "appslib.cbus_sysmon.", "custom.cbus_sysmon.", "cbus_sysmon." }) do
        local ok, m = pcall(require, p .. name)
        if ok and type(m) == "table" then return m, p end
    end
    return nil
end
local extra_mod, extra_prefix = applib("extra")
local bus_mod = applib("cbusbus")

local function say(msg) if type(log) == "function" then log("CBUS-SYSMON " .. msg) else print("CBUS-SYSMON " .. msg) end end

local function put(k, v)
    if type(storage) == "table" and type(storage.set) == "function" then pcall(storage.set, STORE_PREFIX .. k, v) end
end
local function get(k)
    if type(storage) == "table" and type(storage.get) == "function" then
        local ok, v = pcall(storage.get, STORE_PREFIX .. k); if ok then return v end
    end
end

-- ----- /proc readers ---------------------------------------------------------------------------------------------
local function slurp(path)
    local f, err = io.open(path, "r")
    if not f then return nil, tostring(err) end
    local s = f:read("*a"); f:close()
    return s
end

local PID_MAX = 32768                       -- replaced at start by /proc/sys/kernel/pid_max when it can be read
do
    local f = io.open("/proc/sys/kernel/pid_max", "r")
    if f then local v = tonumber(f:read("*l") or ""); f:close(); if v and v > 0 and v <= 4194304 then PID_MAX = v end end
end
local SWEEP_SLICES = 12                    -- the probe fallback visits every pid within this many calls
local probe_state = { known = {}, cursor = 1, last_newest = nil }

local function listdir_pids()
    -- 1. lfs, if the firmware has it: the real directory list.
    local pids = {}
    local okl, lfs = pcall(require, "lfs")
    if okl and lfs and lfs.dir then
        for name in lfs.dir("/proc") do
            local n = tonumber(name); if n then pids[#pids + 1] = n end
        end
        return pids, "lfs"
    end
    -- 2. The process tree, from /proc/<pid>/task/<pid>/children (Linux 3.5+): every live pid, with no probing and no pid ceiling.
    local seen, queue, ok_tree = {}, { 1 }, false
    while #queue > 0 do
        local pid = table.remove(queue)
        if not seen[pid] then
            seen[pid] = true; pids[#pids + 1] = pid
            local f = io.open("/proc/" .. pid .. "/task/" .. pid .. "/children", "r")
            if f then
                ok_tree = true
                local s = f:read("*a") or ""; f:close()
                for c in s:gmatch("%d+") do queue[#queue + 1] = tonumber(c) end
            end
        end
    end
    -- kernel threads hang off pid 2, not pid 1: add that tree too
    if ok_tree then
        local q2 = { 2 }
        while #q2 > 0 do
            local pid = table.remove(q2)
            if not seen[pid] then
                local f = io.open("/proc/" .. pid .. "/task/" .. pid .. "/children", "r")
                if f or pid == 2 then seen[pid] = true; pids[#pids + 1] = pid end
                if f then local s = f:read("*a") or ""; f:close(); for c in s:gmatch("%d+") do q2[#q2 + 1] = tonumber(c) end end
            end
        end
        return pids, "tree"
    end
    -- 3. Last resort: probe, cheaply but completely. Each call re-checks the pids already known, probes just above the newest pid
    --    (from /proc/loadavg's last field) for new processes, and sweeps one slice of 1..newest, so every pid is visited within
    --    SWEEP_SLICES calls (one minute at the 5 s sample). Nothing is ever capped at a fixed pid.
    pids = {}
    local newest
    do local f = io.open("/proc/loadavg", "r"); if f then newest = tonumber((f:read("*l") or ""):match("(%d+)%s*$")); f:close() end end
    local hi = math.min(newest or PID_MAX, PID_MAX)
    local live, done = {}, {}
    local function try(n)
        if n < 1 or n > PID_MAX or done[n] then return end
        done[n] = true
        local f = io.open("/proc/" .. n .. "/stat", "r")
        if f then f:close(); live[n] = true; pids[#pids + 1] = n end
    end
    for n in pairs(probe_state.known) do try(n) end                                   -- still alive?
    local from = probe_state.last_newest and (probe_state.last_newest - 20) or 1      -- new since last time (and pid wrap)
    if probe_state.last_newest and newest and newest < probe_state.last_newest then from = 1 end
    for n = math.max(1, from), math.min(hi + 20, PID_MAX) do try(n) end
    local slice = math.ceil(hi / SWEEP_SLICES)                                         -- one slice of the whole range
    local a = probe_state.cursor
    for n = a, math.min(a + slice - 1, hi) do try(n) end
    probe_state.cursor = (a + slice > hi) and 1 or (a + slice)
    probe_state.known, probe_state.last_newest = live, newest or probe_state.last_newest
    return pids, "probe (no lfs, no process tree)"
end

local function parse_stat(s)
    if not s then return nil end
    -- pid (comm) state ppid ... utime(14) stime(15) ... rss(24); the name can hold spaces and brackets, so cut at the last ")"
    local pid, comm, rest = s:match("^(%d+) %((.*)%) (.*)$")
    if not pid then return nil end
    local f = {}
    for w in rest:gmatch("%S+") do f[#f + 1] = w end
    -- rest starts at field 3 (state)
    return { pid = tonumber(pid), comm = comm, state = f[1], ppid = tonumber(f[2]),
             ticks = (tonumber(f[12]) or 0) + (tonumber(f[13]) or 0), start = tonumber(f[20]) or 0, rss_pages = tonumber(f[22]) or 0 }
end

local function cmdline(pid)
    local s = slurp("/proc/" .. pid .. "/cmdline")
    if not s or s == "" then return nil end
    return (s:gsub("%z", " "):gsub("%s+$", ""))
end

-- ----- which controller script a process is -----------------------------------------------------------------------
-- Shapes seen on the controller (busybox ps prints "{title} command line" when the title differs from the command):
--   title "resident 48" in /proc/<pid>/stat comm, command "lua /lib/genohm-scada/core/scripting-resident.lua 48"
--   title "event 56" in comm, command "lua /lib/genohm-scada/core/groupmonitor.lua" (no number in the command)
--   the same title at the start of the command line: "{resident 52} lua ..."
--   resident only by the last argument: "lua .../scripting-resident.lua 53"
-- The parent monitor ("lua .../groupmonitor.lua", comm "lua") and the app daemons are not scripts and return nil.
local SCRIPT_KINDS = { resident = true, event = true, scheduled = true }
local function script_of(comm, cmd)
    local k, n = tostring(comm or ""):match("^(%a+) (%d+)$")
    if k and SCRIPT_KINDS[k] then return k, tonumber(n) end
    cmd = tostring(cmd or "")
    k, n = cmd:match("^{(%a+) (%d+)}")
    if k and SCRIPT_KINDS[k] then return k, tonumber(n) end
    k, n = cmd:match("^(%a+) (%d+)$")                      -- the whole command line was replaced by the title
    if k and SCRIPT_KINDS[k] then return k, tonumber(n) end
    k, n = cmd:match("scripting%-(%a+)%.lua%s+(%d+)%s*$")
    if k and SCRIPT_KINDS[k] then return k, tonumber(n) end
    return nil
end

local function read_all()
    local snap = { procs = {} }
    local pids, how = listdir_pids()
    snap.pid_scan = how
    for _, pid in ipairs(pids) do
        local st = parse_stat(slurp("/proc/" .. pid .. "/stat"))
        if st then
            local c = cmdline(pid)
            st.cmd = c
            st.skind, st.snum = script_of(st.comm, c)
            snap.procs[pid] = st
        end
    end
    return snap
end

local function meminfo()
    local s = slurp("/proc/meminfo"); if not s then return nil end
    local m = {}
    for k, v in s:gmatch("(%w+):%s+(%d+)") do m[k] = tonumber(v) end
    return { total_kb = m.MemTotal, free_kb = m.MemFree, avail_kb = m.MemAvailable or ((m.MemFree or 0) + (m.Buffers or 0) + (m.Cached or 0)),
             buffers_kb = m.Buffers, cached_kb = m.Cached, swap_total_kb = m.SwapTotal, swap_free_kb = m.SwapFree }
end

local function loadavg()
    local s = slurp("/proc/loadavg"); if not s then return nil end
    local a, b, c, run, last = s:match("^(%S+) (%S+) (%S+) (%S+) (%S+)")
    return { l1 = tonumber(a), l5 = tonumber(b), l15 = tonumber(c), running = run }
end

local function cpu_total()
    local s = slurp("/proc/stat"); if not s then return nil end
    local line = s:match("^cpu%s+([^\n]+)")
    if not line then return nil end
    local t, n = 0, 0
    local f = {}
    for w in line:gmatch("%d+") do f[#f + 1] = tonumber(w); t = t + tonumber(w) end
    local cores = 0
    for _ in s:gmatch("\ncpu%d+") do cores = cores + 1 end
    return { total = t, idle = f[4] or 0, iowait = f[5] or 0, user = f[1] or 0, system = f[3] or 0, cores = cores,
             forks = tonumber(s:match("\nprocesses%s+(%d+)")), ctxt = tonumber(s:match("\nctxt%s+(%d+)")),
             running = tonumber(s:match("\nprocs_running%s+(%d+)")), blocked = tonumber(s:match("\nprocs_blocked%s+(%d+)")) }
end

local function probes()
    local out = {}
    for _, p in ipairs({ "/proc/loadavg", "/proc/meminfo", "/proc/stat", "/proc/1/stat", "/proc/self/stat", "/proc/uptime" }) do
        local s, err = slurp(p)
        out[#out + 1] = { path = p, ok = s ~= nil, err = err }
    end
    return out
end

-- ----- script names from the controller's database file (read only) ---------------------------------------------------
-- The controller keeps its scripts in an SQLite file. The path comes from the project snapshot's current.md5 ("/lib/genohm-scada/storage/db/
-- current.db"); an older layout without "db/" is tried second. Only the table "scripting" is read: its b-tree pages are walked here in
-- plain Lua (no SQL library, no command, no write). The columns before the script text always sit in the first part of a row, so
-- rows with a long script need no overflow pages. Anything unexpected (file missing, other text encoding, a page that is not a table
-- page) stops the read with an error text that is shown on the page; the daemon carries on and keeps the previous names.
local DB_PATHS = { "/lib/genohm-scada/storage/db/current.db", "/lib/genohm-scada/storage/current.db" }

local function be(s, pos, n)
    local v = 0
    for i = pos, pos + n - 1 do v = v * 256 + (s:byte(i) or 0) end
    return v
end

local function varint(s, pos)                       -- SQLite varint: up to 8 bytes of 7 bits, then a 9th byte of 8 bits
    local v = 0
    for _ = 1, 8 do
        local b = s:byte(pos); if not b then return nil end
        pos = pos + 1
        if b < 128 then return v * 128 + b, pos end
        v = v * 128 + (b - 128)
    end
    local b = s:byte(pos); if not b then return nil end
    return v * 256 + b, pos + 1
end

local SERIAL_BYTES = { [1] = 1, [2] = 2, [3] = 3, [4] = 4, [5] = 6, [6] = 8, [7] = 8 }
local function decode_record(s, want)               -- the first `want` columns of a row (text and ints; nil where not readable)
    local hsize, pos = varint(s, 1)
    if not hsize or hsize > #s then return nil end
    local types = {}
    while pos <= hsize and #types < want do
        local t; t, pos = varint(s, pos)
        if not t then return nil end
        types[#types + 1] = t
    end
    local vals, p = {}, hsize + 1
    for i, t in ipairs(types) do
        local size, v = 0, nil
        if t == 8 then v = 0 elseif t == 9 then v = 1
        elseif SERIAL_BYTES[t] then
            size = SERIAL_BYTES[t]
            if t ~= 7 and p + size - 1 <= #s then
                v = be(s, p, size)
                if v >= 2 ^ (8 * size - 1) then v = v - 2 ^ (8 * size) end
            end
        elseif t >= 12 then
            size = math.floor((t - (t % 2 == 0 and 12 or 13)) / 2)
            if t % 2 == 1 and p + size - 1 <= #s then v = s:sub(p, p + size - 1) end
        end
        vals[i] = v
        p = p + size
    end
    return vals
end

local function table_rows(f, psize, usable, root, want, cb)   -- calls cb(rowid, first `want` column values) for every row of a table b-tree
    local visited = 0
    local function walk(n, depth)
        visited = visited + 1
        if depth > 8 or visited > 3000 then error("table tree too deep or too large") end
        if not f:seek("set", (n - 1) * psize) then error("cannot seek to page " .. n) end
        local page = f:read(psize)
        if not page or #page < psize then error("short read of page " .. n) end
        local hdr = (n == 1) and 101 or 1
        local ptype, ncell = page:byte(hdr), be(page, hdr + 3, 2)
        if ptype == 5 then                              -- interior table page: children, then the right-most child
            for i = 0, ncell - 1 do
                local off = be(page, hdr + 12 + 2 * i, 2)
                walk(be(page, off + 1, 4), depth + 1)
            end
            walk(be(page, hdr + 8, 4), depth + 1)
        elseif ptype == 13 then                         -- leaf table page
            for i = 0, ncell - 1 do
                local off = be(page, hdr + 8 + 2 * i, 2) + 1
                local total, pos = varint(page, off)
                local rowid; rowid, pos = varint(page, pos or off)
                if total and rowid and pos then
                    local x, len = usable - 35, total
                    if total > x then
                        local m = math.floor((usable - 12) * 32 / 255) - 23
                        local k = m + (total - m) % (usable - 4)
                        len = (k <= x) and k or m
                    end
                    local vals = decode_record(page:sub(pos, pos + len - 1), want)
                    if vals then cb(rowid, vals) end
                end
            end
        else
            error("page " .. n .. " is not a table page (type " .. tostring(ptype) .. ")")
        end
    end
    walk(root, 0)
end

local function read_script_names(path)                 -- returns names[number] = { kind=, name= }, info ; or nil, error text
    local f, err = io.open(path, "rb")
    if not f then return nil, tostring(err) end
    local ok, names, info = pcall(function()
        local h = f:read(100)
        if not h or #h < 100 or h:sub(1, 15) ~= "SQLite format 3" then error("not an SQLite file") end
        local psize = be(h, 17, 2); if psize == 1 then psize = 65536 end
        local usable = psize - (h:byte(21) or 0)
        local enc = be(h, 57, 4)
        if enc ~= 0 and enc ~= 1 then error("text encoding " .. enc .. " is not UTF-8") end
        local root, sql
        table_rows(f, psize, usable, 1, 5, function(_, v)
            if v[1] == "table" and v[2] == "scripting" then root, sql = v[4], v[5] end
        end)
        if not root or not sql then error("no scripting table in the file") end
        local cols, idx = {}, {}
        for part in (sql:match("%((.*)%)") or ""):gmatch("[^,]+") do
            local nm = part:match("^%s*[\"'`%[]?([%w_]+)")
            if nm then cols[#cols + 1] = nm:lower(); idx[nm:lower()] = #cols end
        end
        if not idx.name or not idx.type then error("scripting table has no name/type column") end
        local out, n = {}, 0
        table_rows(f, psize, usable, root, math.max(idx.name, idx.type), function(rowid, v)
            local nm, kind = v[idx.name], v[idx.type]
            if type(nm) == "string" and SCRIPT_KINDS[kind] then
                out[rowid] = { kind = kind, name = (nm:gsub("[%c]", " "):sub(1, 60)) }; n = n + 1
            end
        end)
        return out, { count = n, wal = (h:byte(19) == 2) }
    end)
    f:close()
    if not ok then return nil, tostring(names) end
    return names, info
end

local script_names, names_src = {}, { ok = false, err = "not read yet" }
local next_names, next_unknown = 0, 0
local function refresh_names(now, unknown_seen)
    if now < next_names and not (unknown_seen and now >= next_unknown) then return end
    next_names = now + 300
    next_unknown = now + 60
    local last_err
    for _, path in ipairs(DB_PATHS) do
        local names, info = read_script_names(path)
        if names then
            script_names = names
            names_src = { ok = true, path = path, count = info.count, wal = info.wal, at = os.date("%H:%M:%S") }
            return
        end
        last_err = path .. ": " .. tostring(info)
    end
    names_src = { ok = false, err = last_err, at = os.date("%H:%M:%S"), kept = names_src.ok or names_src.kept or nil }
end

-- ----- friendly names: which app or script a lua process belongs to ------------------------------------------------
local function script_label(kind, num)
    local e = script_names[num]
    return kind .. " " .. num .. ((e and e.name ~= "") and (": " .. e.name) or "")
end
local function label(p)
    local c = p.cmd or ""
    if p.skind then return script_label(p.skind, p.snum) end
    local app = c:match("/store/daemon/([%w_%-%.]+)/") or c:match("cbus%-[%w%-]+") or c:match("daemon/([%w_%-%.]+)")
    if app then return p.comm .. " (" .. app .. ")" end
    if c:match("/core/groupmonitor%.lua") then return p.comm .. " (event script monitor)" end
    if c ~= "" then return p.comm .. ": " .. c:sub(1, 70) end
    return p.comm
end

-- ----- names of processes that start and exit between samples ----------------------------------------------------
-- While the fork rate is high, scan /proc once a second for a few seconds and remember every pid never seen before, with its command
-- line. A process that lives under a second can still be missed; the fork COUNT is exact either way.
local seen_pids, recent = {}, {}
local function note_new(snapshot)
    for pid, p in pairs(snapshot.procs) do
        if not seen_pids[pid .. ":" .. p.ticks] and not seen_pids[pid] then
            seen_pids[pid] = true
            recent[#recent + 1] = { t = os.date("%H:%M:%S"), pid = pid, name = label(p), cmd = (p.cmd or ""):sub(1, 120) }
            while #recent > 40 do table.remove(recent, 1) end
        end
    end
end

-- ----- how often each script starts a process ----------------------------------------------------------------------
-- A process is new when its pid and start time were not seen before. Event scripts run once per trigger, so this is the rate to watch.
-- Processes that were already running when the daemon started are not counted. A process that starts and ends between two looks
-- (5 s, or 1 s during a fork spike) is missed here; the fork count in the header is exact.
local START_WIN_S = 300
local seen_proc, start_log = {}, {}
local function track_starts(snapshot, now, count)
    for pid, p in pairs(snapshot.procs) do
        if p.skind then
            local key = pid .. ":" .. p.start
            if not seen_proc[key] then
                seen_proc[key] = { pid = pid, start = p.start }
                if count then
                    local k = p.skind .. " " .. p.snum
                    local l = start_log[k]; if not l then l = {}; start_log[k] = l end
                    l[#l + 1] = now
                end
            end
        end
    end
    for key, v in pairs(seen_proc) do
        local q = snapshot.procs[v.pid]
        if not q or q.start ~= v.start then seen_proc[key] = nil end
    end
end
local function starts_in_window(k, now)
    local l = start_log[k]; if not l then return 0 end
    while #l > 0 and l[1] < now - START_WIN_S do table.remove(l, 1) end
    return #l
end

-- ----- who is calling the web server -------------------------------------------------------------------------------
local WEB_PORTS = { [80] = true, [443] = true, [8080] = true }
local function hex_ip(h)            -- /proc/net/tcp stores the address as little-endian hex
    local a, b, c, d = h:match("^(%x%x)(%x%x)(%x%x)(%x%x)$")
    if not a then return h end
    return tonumber(d, 16) .. "." .. tonumber(c, 16) .. "." .. tonumber(b, 16) .. "." .. tonumber(a, 16)
end
local function web_clients()
    local s = slurp("/proc/net/tcp")
    if not s then return nil, "cannot read /proc/net/tcp" end
    local by = {}
    for lip, lport, rip, st in s:gmatch("%d+: (%x+):(%x+) (%x+):%x+ (%x%x)") do
        local port = tonumber(lport, 16)
        if WEB_PORTS[port] then
            local ip = hex_ip(rip:sub(1, 8))
            if ip ~= "0.0.0.0" then
                local e = by[ip]; if not e then e = { ip = ip, est = 0, wait = 0 }; by[ip] = e end
                if st == "01" then e.est = e.est + 1 elseif st == "06" then e.wait = e.wait + 1 end
            end
        end
    end
    local out = {}
    for _, e in pairs(by) do out[#out + 1] = e end
    table.sort(out, function(a, b) if a.est + a.wait ~= b.est + b.wait then return a.est + a.wait > b.est + b.wait end return a.ip < b.ip end)
    while #out > 10 do table.remove(out) end
    return out
end

local LOG_PATHS = { "/var/log/nginx/access.log", "/var/log/nginx/access_log", "/tmp/nginx/access.log", "/var/log/access.log",
                    "/var/log/lighttpd/access.log", "/tmp/access.log", "/www/logs/access.log", "/var/log/nginx.log" }
local access_path, access_probe
local function find_access_log()
    local tried = {}
    for _, p in ipairs(LOG_PATHS) do
        local f = io.open(p, "r")
        if f then f:close(); return p, tried end
        tried[#tried + 1] = p
    end
    return nil, tried
end
local function web_requests()
    if access_path == nil and access_probe == nil then
        access_path, access_probe = find_access_log()
    end
    if not access_path then return nil, "no web access log found (tried " .. #access_probe .. " usual paths)" end
    local f = io.open(access_path, "r")
    if not f then return nil, "cannot open " .. access_path end
    local size = f:seek("end") or 0
    f:seek("set", math.max(0, size - 65536))
    local text = f:read("*a") or ""; f:close()
    local by, total = {}, 0
    for ip, req in text:gmatch('([%d%.]+) %- [^\n]-"%u+ ([^ "]+)') do
        local path = req:gsub("%?.*$", ""):gsub("/%d+", "/#")
        local key = ip .. "  " .. path:sub(1, 60)
        by[key] = (by[key] or 0) + 1; total = total + 1
    end
    local out = {}
    for k, n in pairs(by) do out[#out + 1] = { who = k, n = n } end
    table.sort(out, function(a, b) return a.n > b.n end)
    while #out > 12 do table.remove(out) end
    return out, nil, access_path, total
end

-- ----- main loop -------------------------------------------------------------------------------------------------
local PAGE_KB = 4
local first_probes = probes()
local ok_any = false
for _, p in ipairs(first_probes) do if p.ok then ok_any = true end end
say("started: /proc readable=" .. tostring(ok_any) .. ", json=" .. tostring(okj))
if not ok_any then say("WARN: /proc cannot be read from a daemon on this firmware; the status page will say so") end

local prev, prev_cpu, prev_t = read_all(), cpu_total(), socket.gettime()
local extra_col = extra_mod and extra_mod.new(slurp) or nil
local function json_decode(s) if okj and json and json.decode then return json.decode(s) end error("no json module") end
local bus_col = bus_mod and bus_mod.new(slurp, json_decode) or nil
-- take the first readings now, with the other baselines, so the first snapshot already has rates
if extra_col then
    local pids0 = {}
    for pid, p in pairs(prev.procs) do if p.skind then pids0[#pids0 + 1] = pid end end   -- script processes already running
    pcall(extra_col.sample, extra_col, pids0, nil)
end
if bus_col then pcall(bus_col.sample, bus_col, nil) end
local libs_src = { extra = extra_mod and ("loaded (" .. tostring(extra_prefix) .. ")") or "not loaded: the library was not found",
                   cbus = bus_mod and "loaded" or "not loaded: the library was not found" }
for pid in pairs(prev.procs) do seen_pids[pid] = true end
track_starts(prev, prev_t, false)
refresh_names(prev_t, false)
local fast_until = 0
local next_web, last_reqs = 0, nil
local next_hist, hist = 0, {}
do
    local raw = get("hist")
    if raw and okj then local okd, v = pcall(json.decode, raw); if okd and type(v) == "table" then hist = v end end
end

while true do
    if socket.gettime() < fast_until then
        for _ = 1, SAMPLE_S do socket.sleep(1); local fast = read_all(); note_new(fast); track_starts(fast, socket.gettime(), true) end      -- once a second while the fork rate is high
    else
        socket.sleep(SAMPLE_S)
    end
    local now = socket.gettime()
    local cur, cpu = read_all(), cpu_total()
    note_new(cur)
    track_starts(cur, now, true)
    local fork_rate
    if cpu and prev_cpu and cpu.forks and prev_cpu.forks and (now - prev_t) > 0 then
        fork_rate = math.floor((cpu.forks - prev_cpu.forks) / (now - prev_t) * 10 + 0.5) / 10
        if fork_rate >= 5 then fast_until = now + 30 end                       -- 5 or more new processes a second: look closely
    end
    local dt = now - prev_t
    local hz = 100                                     -- clock ticks per second: 100 on Linux/ARM and x86
    local rows, cpu_sum = {}, 0
    for pid, p in pairs(cur.procs) do
        local o = prev.procs[pid]
        local pct = 0
        if o and o.comm == p.comm and dt > 0 then pct = (p.ticks - o.ticks) / hz / dt * 100 end
        if pct < 0 then pct = 0 end
        cpu_sum = cpu_sum + pct
        rows[#rows + 1] = { pid = pid, skind = p.skind, snum = p.snum, name = label(p), comm = p.comm, cpu = math.floor(pct * 10 + 0.5) / 10,
                            rss_kb = p.rss_pages * PAGE_KB, state = p.state, ppid = p.ppid }
    end
    table.sort(rows, function(a, b) if a.cpu ~= b.cpu then return a.cpu > b.cpu end return a.rss_kb > b.rss_kb end)
    local top = {}
    for i = 1, math.min(TOP_N, #rows) do top[i] = rows[i] end
    local byMem = {}
    for _, r in ipairs(rows) do byMem[#byMem + 1] = r end
    table.sort(byMem, function(a, b) return a.rss_kb > b.rss_kb end)
    local topmem = {}
    for i = 1, math.min(6, #byMem) do topmem[i] = byMem[i] end

    -- one line per controller script: its processes added together, plus the starts in the last 5 minutes
    local unknown_seen, by_script = false, {}
    for _, r in ipairs(rows) do
        if r.skind then
            local k = r.skind .. " " .. r.snum
            local e = by_script[k]
            if not e then e = { kind = r.skind, num = r.snum, pids = {}, cpu = 0, rss_kb = 0, procs = 0 }; by_script[k] = e end
            e.pids[#e.pids + 1] = r.pid; e.cpu = e.cpu + r.cpu; e.rss_kb = e.rss_kb + r.rss_kb; e.procs = e.procs + 1
        end
    end
    for k in pairs(start_log) do if not by_script[k] then by_script[k] = { kind = k:match("^(%a+)"), num = tonumber(k:match("(%d+)$")), pids = {}, cpu = 0, rss_kb = 0, procs = 0 } end end
    local scripts = {}
    for k, e in pairs(by_script) do
        e.starts = starts_in_window(k, now)
        if e.procs == 0 and e.starts == 0 then by_script[k] = nil
        else
            table.sort(e.pids)
            e.cpu = math.floor(e.cpu * 10 + 0.5) / 10
            local nm = script_names[e.num]
            e.name = nm and nm.name or nil
            if not nm then unknown_seen = true end
            scripts[#scripts + 1] = e
        end
    end
    table.sort(scripts, function(a, b)
        if a.cpu ~= b.cpu then return a.cpu > b.cpu end
        if a.starts ~= b.starts then return a.starts > b.starts end
        if a.kind ~= b.kind then return a.kind < b.kind end
        return a.num < b.num
    end)
    while #scripts > 40 do table.remove(scripts) end
    refresh_names(now, unknown_seen)

    local cpu_pct
    if cpu and prev_cpu and (cpu.total - prev_cpu.total) > 0 then
        local d = cpu.total - prev_cpu.total
        cpu_pct = { busy = math.floor((1 - (cpu.idle - prev_cpu.idle) / d) * 1000 + 0.5) / 10,
                    iowait = math.floor((cpu.iowait - prev_cpu.iowait) / d * 1000 + 0.5) / 10,
                    user = math.floor((cpu.user - prev_cpu.user) / d * 1000 + 0.5) / 10,
                    system = math.floor((cpu.system - prev_cpu.system) / d * 1000 + 0.5) / 10, cores = cpu.cores }
    end

    local snap = { version = "0.5.1", time = os.date("%Y-%m-%d %H:%M:%S"), uptime = (slurp("/proc/uptime") or ""):match("^(%S+)"),
                   load = loadavg(), mem = meminfo(), cpu = cpu_pct, nproc = #rows, top = top, topmem = topmem,
                   pid_scan = cur.pid_scan, probes = first_probes, ok = ok_any,
                   forks_per_s = fork_rate, running = cpu and cpu.running, blocked = cpu and cpu.blocked, recent = recent,
                   scripts = scripts, scripts_src = names_src, starts_window_s = START_WIN_S }
    snap.web_clients, snap.web_clients_err = web_clients()
    if now >= (next_web or 0) then
        next_web = now + 60
        local reqs, why, path, total = web_requests()
        last_reqs = { list = reqs, err = why, path = path, total = total, at = os.date("%H:%M:%S") }
    end
    snap.web_requests = last_reqs

    -- 0.5.0: extra datapoints and the C-Bus network. Each runs inside pcall: a failure removes its section, never the daemon.
    snap.libs = libs_src
    if extra_col then
        local script_pids, by_pid = {}, {}
        for _, e in ipairs(scripts) do for _, pid in ipairs(e.pids) do script_pids[#script_pids + 1] = pid; by_pid[pid] = e end end
        -- read /proc/<pid>/io for every script process this sample; a pid seen for the first time gets its rate on the next sample
        local okx, x = pcall(extra_col.sample, extra_col, script_pids, dt)
        if okx and type(x) == "table" then
            for pid, io_r in pairs(x.procio or {}) do         -- storage written per script, added onto the script lines
                local e = by_pid[pid]
                if e and io_r.write_kbs then e.write_kbs = (e.write_kbs or 0) + io_r.write_kbs end
            end
            x.procio = nil
            snap.extra = x
        else
            snap.extra = { err = tostring(x) }
        end
    end
    if bus_col then
        local okb, b = pcall(bus_col.sample, bus_col, dt)
        snap.cbus = okb and b or { ok = false, err = tostring(b) }
    end

    if okj then put("snap", json.encode(snap)) end

    if now >= next_hist then
        next_hist = now + HIST_S
        local best = top[1]
        local disk_w
        if snap.extra and snap.extra.disk then disk_w = 0; for _, d in pairs(snap.extra.disk) do disk_w = disk_w + (d.write_kbs or 0) end end
        hist[#hist + 1] = { t = os.date("%H:%M"), load = snap.load and snap.load.l1, busy = cpu_pct and cpu_pct.busy,
                            top = best and (best.name .. " " .. best.cpu .. "%") or "", forks = fork_rate, free_mb = snap.mem and snap.mem.avail_kb and math.floor(snap.mem.avail_kb / 1024),
                            disk_w_kbs = disk_w, ctxt = snap.extra and snap.extra.sys and snap.extra.sys.ctxt_per_s,
                            bus_pct = snap.cbus and snap.cbus.ok and snap.cbus.util_recent_pct or nil,
                            noise_pct = snap.extra and snap.extra.flows and snap.extra.flows.noise_pct or nil,
                            conn_out = snap.extra and snap.extra.flows and snap.extra.flows.tcp_out_per_min or nil }
        while #hist > HIST_KEEP do table.remove(hist, 1) end
        if okj then put("hist", json.encode(hist)) end
    end
    prev, prev_cpu, prev_t = cur, cpu, now
end
