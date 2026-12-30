-- Regression: a controller that has run for weeks has process ids far above 4000. The 0.3.0 and 0.4.0 fallback probed pids 1..4000 only,
-- so every process started after pid 4000 was invisible. Run from the repo root: luajit test/test_high_pids.lua
local real_open = io.open
local NEWEST = 7421
local ALIVE = { [1] = true, [2] = true, [7000] = true, [7421] = true, [4301] = true }
local opens = 0
io.open = function(path, mode)
  opens = opens + 1
  if path == "/proc/sys/kernel/pid_max" then return { read = function() return "32768" end, close = function() end } end
  if path == "/proc/loadavg" then return { read = function() return "1.0 1.0 1.0 1/80 " .. NEWEST end, close = function() end } end
  local pid, file = path:match("^/proc/(%d+)/(%a+)$")
  if pid and file == "stat" and ALIVE[tonumber(pid)] then return { read = function() return "x" end, close = function() end } end
  return nil
end
package.loaded["lfs"] = nil; package.preload["lfs"] = function() error("no lfs") end
local src = io.open and real_open("ipk/data/store/daemon/cbus-sysmon/daemon.lua"):read("*a")
local body = src:match("(local PID_MAX.-\nend\n)\n%-%- %-%-%-%-%- ") or src:match("(local PID_MAX = .-return pids, \"probe[^\n]*\n)end\n")
assert(body, "could not cut listdir_pids out of the daemon")
local chunk = assert(load(body .. "\nreturn listdir_pids", "listdir"))
local listdir_pids = chunk()
local set, how = {}, nil
for call = 1, 12 do                                   -- one minute of samples: the sweep has covered every pid by then
  local pids; pids, how = listdir_pids()
  for _, p in ipairs(pids) do set[p] = true end
end
opens = 0
local pids2 = listdir_pids()                          -- cost of one steady-state call
local first_call_set = {}
for _, p in ipairs(pids2) do first_call_set[p] = true end
local fails = 0
local function check(c, m) print((c and "ok:   " or "FAIL: ") .. m); if not c then fails = fails + 1 end end
check(set[7421] and set[7000] and set[4301], "pids above 4000 are found within one minute of samples (7421, 7000, 4301) by: " .. tostring(how))
check(first_call_set[4301] and first_call_set[7421], "once found, a long-running pid is checked on every call (it is remembered)")
check(set[1] and set[2], "early system pids are found")
check(opens < 1200, "one steady-state call opens a bounded number of files (" .. opens .. "; the 0.3.0 loop opened 4000 every 5 s and missed everything above 4000)")
-- a process that starts after the first call, far above the old cap, is seen on the next call
ALIVE[9001] = true; NEWEST = 9001
local nxt = listdir_pids(); local hit = false
for _, p in ipairs(nxt) do if p == 9001 then hit = true end end
check(hit, "a new process (pid 9001) is seen on the very next call")
if fails > 0 then os.exit(1) end print("ALL PASSED")
