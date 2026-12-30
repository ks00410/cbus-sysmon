-- offline test: run the daemon's readers against a fake /proc (test/proc) by redirecting io.open, two samples, check CPU % and labels
local FAKE = (arg[0]:match("^(.*)/[^/]*$") or ".") .. "/proc"
local real_open = io.open
local t = 0
local ticks = { [1] = 100, [812] = 5000, [900] = 20 }
local function late_pid() return t >= 1 end
local function stat(pid, comm, tk, rss, start) return string.format("%d (%s) S 1 1 1 0 -1 4194560 0 0 0 0 %d 0 0 0 20 0 1 0 %d 1000 %d 18446744073709551615", pid, comm, tk, start or 100, rss) end
local FIXTURES = (arg[0]:match("^(.*)/[^/]*$") or ".") .. "/fixtures"
-- controller scripts: one process each for the four command-line shapes (cmdline is NUL separated, as in /proc), plus event 56 twice
--   resident 48: title in the command line: "{resident 48} lua .../scripting-resident.lua 48"   (comm is plain "lua")
--   resident 52: title in comm ("resident 52"), command "lua .../scripting-resident.lua 52"
--   resident 53: no title at all, the script number is only the last argument of scripting-resident.lua
--   event 56:    title in comm ("event 56"), command "lua .../groupmonitor.lua" (no number); 960 runs from the start, 961 and 962 start after it (two copies at once)
--   the parent monitor (comm "lua", groupmonitor.lua, no number) must NOT be counted as a script
local SCRIPTS = {
  [948] = { comm = "lua", cmd = "{resident 48}\0lua\0/lib/genohm-scada/core/scripting-resident.lua\0", ticks = 1000, per = 100, rss = 3000 },
  [952] = { comm = "resident 52", cmd = "lua\0/lib/genohm-scada/core/scripting-resident.lua\0" .. "52\0", ticks = 500, per = 50, rss = 2000 },
  [953] = { comm = "lua", cmd = "lua\0/lib/genohm-scada/core/scripting-resident.lua\0" .. "53\0", ticks = 10, per = 0, rss = 1500 },
  [960] = { comm = "event 56", cmd = "lua\0/lib/genohm-scada/core/groupmonitor.lua\0", ticks = 100, per = 10, rss = 1000, start = 100 },
  [961] = { comm = "event 56", cmd = "lua\0/lib/genohm-scada/core/groupmonitor.lua\0", ticks = 1, per = 20, rss = 1100, start = 200, from = 1 },
  [962] = { comm = "event 56", cmd = "lua\0/lib/genohm-scada/core/groupmonitor.lua\0", ticks = 1, per = 20, rss = 1200, start = 300, from = 1 },
  [940] = { comm = "lua", cmd = "lua\0/lib/genohm-scada/core/groupmonitor.lua\0", ticks = 7, per = 0, rss = 4000 },
}
io.open = function(path, mode)
  local function f(text) local s = text; return { read = function() return s end, close = function() end } end
  if path == "/lib/genohm-scada/storage/db/current.db" then return real_open(FIXTURES .. "/current.db", mode) end   -- synthetic scripting table (no real scripts)
  if path == "/proc/loadavg" then return f("3.20 3.21 3.13 2/140 " .. (t >= 1 and 962 or 953)) end   -- last field = the newest pid, as on Linux
  if path == "/proc/meminfo" then return f("MemTotal: 248000 kB\nMemFree: 60000 kB\nMemAvailable: 175000 kB\nBuffers: 1000 kB\nCached: 90000 kB\n") end
  if path == "/proc/stat" then return f(string.format("cpu  %d 0 %d %d %d 0 0\ncpu0 1 1 1 1\ncpu1 1 1 1 1\nctxt 5000\nprocesses %d\nprocs_running 3\nprocs_blocked 0\n", 1000 + t * 150, 200 + t * 20, 5000 + t * 30, 10, 900 + t * 60)) end
  if path == "/proc/net/tcp" then return f("  sl  local_address rem_address   st\n   0: 7801A8C0:0050 6401A8C0:C350 01 00000000:00000000\n   1: 7801A8C0:0050 6401A8C0:C351 01 00000000:00000000\n   2: 7801A8C0:0050 6401A8C0:C352 06 00000000:00000000\n   3: 7801A8C0:1F90 0501A8C0:C353 01 00000000:00000000\n") end
  if path == "/var/log/nginx/access.log" then return { read = function() return '192.168.1.100 - - [29/Dec/2026:20:00:00] "GET /scada-vis/trends/fetch HTTP/1.1" 200 5\n192.168.1.100 - - [29/Dec/2026:20:00:01] "POST /scada-vis/trends/fetch HTTP/1.1" 200 5\n192.168.1.5 - - [29/Dec/2026:20:00:02] "GET /apps/data/cbus-sysmon/api.lp HTTP/1.1" 200 5\n' end, seek = function() return 300 end, close = function() end } end
  if path == "/proc/uptime" then return f("12345.67 1000.0") end
  local pid, file = path:match("^/proc/(%d+)/(%a+)$")
  pid = tonumber(pid)
  if pid == 955 and late_pid() then
    if file == "stat" then return f(stat(955, "lua", 3, 100)) end
    if file == "cmdline" then return f("lua\0/lib/genohm-scada/core/event.lua\0") end
  end
  local sc = pid and SCRIPTS[pid]
  if sc and t >= (sc.from or 0) then
    if file == "stat" then return f(stat(pid, sc.comm, sc.ticks + t * sc.per, sc.rss, sc.start)) end
    if file == "cmdline" then return f(sc.cmd) end
  end
  if pid and ticks[pid] then
    if file == "stat" then
      local comm = pid == 812 and "lua" or (pid == 900 and "lua" or "init")
      return f(stat(pid, comm, ticks[pid] + (pid == 812 and t * 400 or 0), pid == 812 and 6000 or 500))
    end
    if file == "cmdline" then return f(pid == 812 and "lua\0/home/apps/store/daemon/my-app/daemon.lua\0" or (pid == 900 and "lua\0/lib/genohm-scada/core/resident.lua\0" or "init\0")) end
  end
  if path:match("^/proc/self/stat") then return f(stat(900, "lua", 20, 500)) end
  return nil, path .. ": No such file or directory"
end
-- capture the daemon's first loop: replace socket.sleep to advance time, and stop after two samples
local samples = 0
package.preload["socket"] = function() return { gettime = function() return t * 5 end, sleep = function() t = t + 1; samples = samples + 1; if samples > 2 then error("STOP") end end } end
local stored = {}
storage = { set = function(k, v) stored[k] = v end, get = function(k) return stored[k] end }
package.preload["json"] = function()
  local function enc(v)
    local ty = type(v)
    if ty == "table" then
      if #v > 0 or next(v) == nil then local p = {} for _, x in ipairs(v) do p[#p+1] = enc(x) end return "[" .. table.concat(p, ",") .. "]" end
      local p = {} for k, x in pairs(v) do p[#p+1] = string.format("%q:%s", tostring(k), enc(x)) end table.sort(p) return "{" .. table.concat(p, ",") .. "}"
    elseif ty == "string" then return string.format("%q", v) elseif ty == "nil" then return "null" else return tostring(v) end
  end
  return { encode = enc, decode = function() return {} end }
end
log = function() end
local ok, err = pcall(dofile, "ipk/data/store/daemon/cbus-sysmon/daemon.lua")
io.open = real_open
assert(not ok and tostring(err):find("STOP"), "daemon stopped for another reason: " .. tostring(err))
local snap = stored["app:cbus-sysmon:snap"]
assert(snap, "no snapshot written")
local pass = 0
local function check(cond, what) if cond then pass = pass + 1; print("ok:   " .. what) else print("FAIL: " .. what); os.exit(1) end end
check(snap:find('"l1":3.2', 1, true), "load average parsed")
check(snap:find("my%-app"), "an app daemon is named by its app")
check(snap:find('"cpu":80', 1, true), "app daemon CPU = 400 ticks in 5 s = 80 %")
check(snap:find('"avail_kb":175000', 1, true), "memory available parsed")
check(snap:find('"cores":2', 1, true), "two cores counted")
check(stored["app:cbus-sysmon:hist"] ~= nil, "history written")
check(snap:find('"ip":"192.168.1.100"', 1, true) and snap:find('"est":2', 1, true), "web clients: 192.168.1.100 has 2 open connections to port 80 (address decoded from little-endian hex)")
check(snap:find('"wait":1', 1, true), "web clients: one TIME_WAIT counted as churn")
check(snap:find("scada-vis/trends/fetch", 1, true), "access log tail grouped by client and path")
check(snap:find('"forks_per_s":12', 1, true), "fork rate = 60 new processes in 5 s = 12 per second")
check(snap:find("event.lua", 1, true), "a process that appeared after the first sample is listed under new processes")
-- ---- per-script table (0.4.0) ----
local function script_obj(kind, num)       -- the encoded object for one script, or nil
  for obj in snap:gmatch('{[^{}]-"kind":"' .. kind .. '"[^{}]-}') do if obj:find('"num":' .. num .. ',', 1, true) then return obj end end
end
local r48, r52, r53, e56 = script_obj("resident", 48), script_obj("resident", 52), script_obj("resident", 53), script_obj("event", 56)
check(r48 and r48:find('"name":"Weather station"', 1, true), "resident 48 ('{resident 48}' title in the command line) is listed and named from the scripting table")
check(r48 and r48:find('"cpu":20,', 1, true), "resident 48 CPU = 100 ticks in 5 s = 20 %")
check(r48 and r48:find('"rss_kb":12000', 1, true), "resident 48 memory = 3000 pages x 4 kB")
check(r52 and r52:find('"name":"Heating poll"', 1, true), "resident 52 (title in comm) is listed and named")
check(r53 and r53:find('"num":53', 1, true), "resident 53 (number only as the last argument) is listed")
check(r53 and not r53:find('"name":', 1, true), "resident 53 has no row in the scripting table: shown without a name, no invented one")
check(e56 and e56:find('"procs":3', 1, true), "event 56: three processes grouped into one line")
check(e56 and e56:find('"pids":[960,961,962]', 1, true), "event 56: pids of the group listed")
check(e56 and e56:find('"starts":2', 1, true), "event 56: two processes started after the daemon began (the one already running is not counted)")
check(e56 and e56:find('"name":"Event for 0/56/175"', 1, true), "event 56 named from the scripting table (a name read from a database page tree with overflow pages)")
check(e56 and e56:find('"rss_kb":13200', 1, true), "event 56 memory = 1000 + 1100 + 1200 pages x 4 kB")
check(not snap:find('"num":940', 1, true), "the parent groupmonitor (no script number) is not a script line")
check(snap:find('"name":"resident 48: Weather station"', 1, true), "busiest-process label reads 'resident 48: Weather station'")
check(snap:find('"name":"event 56: Event for 0/56/175"', 1, true), "event process label carries the script name")
check(snap:find('lua (event script monitor)', 1, true), "the parent monitor has its own label, not plain 'lua'")
check(snap:find('"scripts_src":{"at":', 1, true) and snap:find('"ok":true', 1, true), "name source reported as read ok")
print(pass .. " passed, 0 failed")
