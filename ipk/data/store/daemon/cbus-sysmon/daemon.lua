--[[
================================================================================
  FILE:    daemon.lua   (package cbus-sysmon, store/daemon/cbus-sysmon/daemon.lua)
  VERSION: 0.3.0 (2026-12-29)
  PURPOSE: Read-only system monitor for the 5500AC2. Every 5 seconds it reads /proc (load average, memory, every process's own
           CPU time and memory) and writes a JSON snapshot to the storage key "app:cbus-sysmon:snap". Every 60 seconds it appends
           the busiest processes to a rolling history (storage key "app:cbus-sysmon:hist", the last 120 minutes).
           It runs no command, opens no socket and writes no User Parameter. The status page (index.lp) only reads the snapshot.
  CPU %:   per process, from two readings of utime+stime (clock ticks) taken a few seconds apart, divided by the elapsed ticks.
           100 % = one full CPU core. The controller has more than one core, so a process can show above 100 %.
  PROBES:  the first snapshot has a "probes" list: which /proc files could be read (ok / error text). If /proc is blocked for a
           daemon, the page says so instead of showing an empty table.
  LOG:     lines start with "CBUS-SYSMON". One line at start, one line if /proc cannot be read.
  CHANGELOG:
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

local function listdir_pids()
    -- no lfs guaranteed: use the shell-free trick of reading the numeric directory names through io.popen("ls") only if popen works;
    -- otherwise fall back to probing pids 1..PID_MAX with io.open (cheap: a failed open is a stat).
    local pids = {}
    local okl, lfs = pcall(require, "lfs")
    if okl and lfs and lfs.dir then
        for name in lfs.dir("/proc") do
            local n = tonumber(name); if n then pids[#pids + 1] = n end
        end
        return pids, "lfs"
    end
    for n = 1, 4000 do
        local f = io.open("/proc/" .. n .. "/stat", "r")
        if f then f:close(); pids[#pids + 1] = n end
    end
    return pids, "probe"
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
             ticks = (tonumber(f[12]) or 0) + (tonumber(f[13]) or 0), rss_pages = tonumber(f[22]) or 0 }
end

local function cmdline(pid)
    local s = slurp("/proc/" .. pid .. "/cmdline")
    if not s or s == "" then return nil end
    return (s:gsub("%z", " "):gsub("%s+$", ""))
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

-- ----- friendly names: which app or script a lua process belongs to ------------------------------------------------
local function label(p)
    local c = p.cmd or ""
    local app = c:match("/store/daemon/([%w_%-%.]+)/") or c:match("cbus%-[%w%-]+") or c:match("daemon/([%w_%-%.]+)")
    if app then return p.comm .. " (" .. app .. ")" end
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
for pid in pairs(prev.procs) do seen_pids[pid] = true end
local fast_until = 0
local next_web, last_reqs = 0, nil
local next_hist, hist = 0, {}
do
    local raw = get("hist")
    if raw and okj then local okd, v = pcall(json.decode, raw); if okd and type(v) == "table" then hist = v end end
end

while true do
    if socket.gettime() < fast_until then
        for _ = 1, SAMPLE_S do socket.sleep(1); note_new(read_all()) end      -- once a second while the fork rate is high
    else
        socket.sleep(SAMPLE_S)
    end
    local now = socket.gettime()
    local cur, cpu = read_all(), cpu_total()
    note_new(cur)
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
        rows[#rows + 1] = { pid = pid, name = label(p), comm = p.comm, cpu = math.floor(pct * 10 + 0.5) / 10,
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

    local cpu_pct
    if cpu and prev_cpu and (cpu.total - prev_cpu.total) > 0 then
        local d = cpu.total - prev_cpu.total
        cpu_pct = { busy = math.floor((1 - (cpu.idle - prev_cpu.idle) / d) * 1000 + 0.5) / 10,
                    iowait = math.floor((cpu.iowait - prev_cpu.iowait) / d * 1000 + 0.5) / 10,
                    user = math.floor((cpu.user - prev_cpu.user) / d * 1000 + 0.5) / 10,
                    system = math.floor((cpu.system - prev_cpu.system) / d * 1000 + 0.5) / 10, cores = cpu.cores }
    end

    local snap = { version = "0.3.0", time = os.date("%Y-%m-%d %H:%M:%S"), uptime = (slurp("/proc/uptime") or ""):match("^(%S+)"),
                   load = loadavg(), mem = meminfo(), cpu = cpu_pct, nproc = #rows, top = top, topmem = topmem,
                   pid_scan = cur.pid_scan, probes = first_probes, ok = ok_any,
                   forks_per_s = fork_rate, running = cpu and cpu.running, blocked = cpu and cpu.blocked, recent = recent }
    snap.web_clients, snap.web_clients_err = web_clients()
    if now >= (next_web or 0) then
        next_web = now + 60
        local reqs, why, path, total = web_requests()
        last_reqs = { list = reqs, err = why, path = path, total = total, at = os.date("%H:%M:%S") }
    end
    snap.web_requests = last_reqs
    if okj then put("snap", json.encode(snap)) end

    if now >= next_hist then
        next_hist = now + HIST_S
        local best = top[1]
        hist[#hist + 1] = { t = os.date("%H:%M"), load = snap.load and snap.load.l1, busy = cpu_pct and cpu_pct.busy,
                            top = best and (best.name .. " " .. best.cpu .. "%") or "", forks = fork_rate, free_mb = snap.mem and snap.mem.avail_kb and math.floor(snap.mem.avail_kb / 1024) }
        while #hist > HIST_KEEP do table.remove(hist, 1) end
        if okj then put("hist", json.encode(hist)) end
    end
    prev, prev_cpu, prev_t = cur, cpu, now
end
