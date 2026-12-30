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
  if path == "/proc/diskstats" then return f(string.format(" 179 0 mmcblk0 1200 300 96000 4000 %d 800 %d 90000 0 %d 94000\n", 5000 + t * 50, 400000 + t * 800, 50000 + t * 500)) end
  if path == "/proc/net/dev" then return f(string.format("  eth0: %d %d 0 0 0 0 0 0 %d %d 0 0 0 0 0 0\n", 1048576 + t * 102400, 1000 + t * 100, 2097152 + t * 51200, 1500 + t * 50)) end
  if path == "/proc/net/snmp" then return f("Ip: Forwarding InReceives\nIp: 2 " .. (100000 + t * 1000) .. "\nTcp: ActiveOpens PassiveOpens AttemptFails OutRsts RetransSegs\nTcp: " .. (5000 + t * 10) .. " " .. (3000 + t * 2) .. " 0 " .. (900 + t) .. " " .. (120 + t) .. "\nUdp: InDatagrams NoPorts InErrors OutDatagrams\nUdp: " .. (60000 + t * 600) .. " " .. (800 + t * 100) .. " 0 40000\n") end
  if path == "/proc/net/netstat" then return f("IpExt: InMcastPkts InBcastPkts\nIpExt: " .. (20000 + t * 150) .. " " .. (30000 + t * 250) .. "\n") end
  if path == "/proc/net/udp" then return f("  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode ref pointer drops\n   7: 00000000:076C 00000000:0000 07 00000000:00000000 00:00000000 00000000     0        0 111 2 00000000 12\n") end
  if path == "/proc/vmstat" then return f("pgpgin 1000\npgpgout " .. (2000 + t * 250) .. "\npswpin 0\npswpout 0\npgmajfault 50\n") end
  if path == "/sys/class/thermal/thermal_zone0/temp" then return f("51000\n") end
  if path == "/tmp/cbusstats.txt" then return f(CBUS_STATS) end
  local iopid = path:match("^/proc/(%d+)/io$")
  if iopid and tonumber(iopid) == 948 then return f("rchar: 0\nwchar: 0\nread_bytes: 0\nwrite_bytes: " .. (4096 + t * 20480) .. "\n") end
  return nil, path .. ": No such file or directory"
end
-- the 0.5.0 libraries load from the package tree, as the installer would put them under a libs prefix
package.path = "ipk/data/store/libs/?.lua;" .. package.path
CBUS_STATS = real_open("test/fixtures/fixture_usage_not_wired.json"):read("*a")   -- the real reply of a controller with no C-Bus network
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
  -- a real decoder is needed for the C-Bus statistics file: borrow the one from the C-Bus test
  local function decode(s)
    local i = 1
    local function ws() i = s:find("%S", i) or #s + 1 end
    local value
    local function str() local j = s:find('"', i + 1, true); local v = s:sub(i + 1, j - 1); i = j + 1; return v end
    function value()
      ws(); local c = s:sub(i, i)
      if c == "{" then i = i + 1; local tb = {}; ws(); if s:sub(i, i) == "}" then i = i + 1; return tb end
        while true do ws(); local k = str(); ws(); i = i + 1; tb[k] = value(); ws(); local d = s:sub(i, i); i = i + 1; if d == "}" then return tb end end
      elseif c == '"' then return str()
      else local num = s:match("^-?%d+%.?%d*", i); if num and #num > 0 then i = i + #num; return tonumber(num) end
        local lit = s:match("^%a+", i) or ""; i = i + #lit; if lit == "true" then return true elseif lit == "false" then return false end return nil end
    end
    return value()
  end
  return { encode = enc, decode = decode }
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
-- 0.5.0: the extra datapoints and the C-Bus network section
check(snap:find('"libs":{', 1, true) and snap:find('"extra":"loaded', 1, true) and snap:find('"cbus":"loaded"', 1, true), "both 0.5.0 libraries load from libs/cbus_sysmon")
check(snap:find('"write_kbs":80', 1, true), "storage: 800 sectors in 5 s = 80 KB/s written")
check(snap:find('"busy_pct":10', 1, true), "storage: 500 ms busy in 5 s = 10 %")
check(snap:find('"rx_kbs":20', 1, true), "network: 100 KB in 5 s = 20 KB/s received")
check(snap:find('"temp_c":51', 1, true), "CPU temperature read")
check(snap:find('"established":', 1, true), "connections counted by state")
check(snap:find('"pgout_kbs":50', 1, true), "page-out rate from vmstat")
local w48 = r48 and r48:match('"write_kbs":([%d%.]+)')
check(w48 and tonumber(w48) == 4, "resident 48 wrote 20 KB to storage in 5 s = 4 KB/s, shown on its script line: " .. tostring(w48))
check(snap:find('"cbus":{', 1, true) and snap:find('"state":"Offline"', 1, true), "C-Bus section read from the statistics file")
check(snap:find('C-Bus is not connected', 1, true), "an unwired controller says plainly that C-Bus is not connected")
local hist = stored["app:cbus-sysmon:hist"] or ""
check(hist:find('"disk_w_kbs":', 1, true) and hist:find('"ctxt":', 1, true), "the one-minute history carries storage writes and context switches")
check(snap:find('"flows":{', 1, true) and snap:find('"noise_pct":40', 1, true), "network sources: 40 % of incoming IP packets are broadcast or multicast")
check(snap:find('"tcp_out_per_min":120', 1, true) and snap:find('"tcp_in_per_min":24', 1, true), "network sources: connections this controller opens (120/min) and others open (24/min)")
check(snap:find('"udp_ports":[{', 1, true) and snap:find('"port":1900', 1, true), "network sources: the UDP port list carries SSDP")
check(stored["app:cbus-sysmon:hist"]:find('"noise_pct":40', 1, true) and stored["app:cbus-sysmon:hist"]:find('"conn_out":120', 1, true), "the one-minute history keeps the broadcast share and outbound connections")
print(pass .. " passed, 0 failed")
