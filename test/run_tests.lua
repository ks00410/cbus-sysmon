-- offline test: run the daemon's readers against a fake /proc (test/proc) by redirecting io.open, two samples, check CPU % and labels
local FAKE = (arg[0]:match("^(.*)/[^/]*$") or ".") .. "/proc"
local real_open = io.open
local t = 0
local ticks = { [1] = 100, [812] = 5000, [900] = 20 }
local function late_pid() return t >= 1 end
local function stat(pid, comm, tk, rss) return string.format("%d (%s) S 1 1 1 0 -1 4194560 0 0 0 0 %d 0 0 0 20 0 1 0 100 1000 %d 18446744073709551615", pid, comm, tk, rss) end
io.open = function(path, mode)
  local function f(text) local s = text; return { read = function() return s end, close = function() end } end
  if path == "/proc/loadavg" then return f("3.20 3.21 3.13 2/140 900") end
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
  if pid and ticks[pid] then
    if file == "stat" then
      local comm = pid == 812 and "lua" or (pid == 900 and "lua" or "init")
      return f(stat(pid, comm, ticks[pid] + (pid == 812 and t * 400 or 0), pid == 812 and 6000 or 500))
    end
    if file == "cmdline" then return f(pid == 812 and "lua\0/home/apps/store/daemon/cbus-sonos/daemon.lua\0" or (pid == 900 and "lua\0/lib/genohm-scada/core/resident.lua\0" or "init\0")) end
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
check(snap:find("cbus%-sonos"), "the Sonos daemon is named by its app")
check(snap:find('"cpu":80', 1, true), "Sonos daemon CPU = 400 ticks in 5 s = 80 %")
check(snap:find('"avail_kb":175000', 1, true), "memory available parsed")
check(snap:find('"cores":2', 1, true), "two cores counted")
check(stored["app:cbus-sysmon:hist"] ~= nil, "history written")
check(snap:find('"ip":"192.168.1.100"', 1, true) and snap:find('"est":2', 1, true), "web clients: 192.168.1.100 has 2 open connections to port 80 (address decoded from little-endian hex)")
check(snap:find('"wait":1', 1, true), "web clients: one TIME_WAIT counted as churn")
check(snap:find("scada-vis/trends/fetch", 1, true), "access log tail grouped by client and path")
check(snap:find('"forks_per_s":12', 1, true), "fork rate = 60 new processes in 5 s = 12 per second")
check(snap:find("event.lua", 1, true), "a process that appeared after the first sample is listed under new processes")
print(pass .. " passed, 0 failed")
