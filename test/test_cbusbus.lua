-- Offline tests for cbusbus.lua. Run from the repo root: luajit test/test_cbusbus.lua. Needs a JSON decoder: the controller's "json" module is
-- replaced here by a minimal one built on LuaJIT's ffi-free pattern decoder, so the test reads the fixtures through python-made single-line JSON.
package.path = "ipk/data/store/libs/?.lua;" .. package.path
local B = require("cbus_sysmon.cbusbus")
local fails = 0
local function check(c, m) print((c and "ok:   " or "FAIL: ") .. m); if not c then fails = fails + 1 end end

-- minimal recursive JSON decoder (objects, strings, numbers): enough for these fixtures
local function decode(s)
  local i = 1
  local function ws() i = s:find("%S", i) or #s + 1 end
  local value
  local function str() local j = s:find('"', i + 1, true); while s:sub(j - 1, j - 1) == "\\" do j = s:find('"', j + 1, true) end
    local v = s:sub(i + 1, j - 1); i = j + 1; return v end
  function value()
    ws(); local c = s:sub(i, i)
    if c == "{" then i = i + 1; local t = {}; ws()
      if s:sub(i, i) == "}" then i = i + 1; return t end
      while true do ws(); local k = str(); ws(); i = i + 1; t[k] = value(); ws()
        local d = s:sub(i, i); i = i + 1; if d == "}" then return t end end
    elseif c == '"' then return str()
    else local num = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", i); if num and #num > 0 then i = i + #num; return tonumber(num) end
      local lit = s:match("^%a+", i); i = i + #lit; if lit == "true" then return true elseif lit == "false" then return false end return nil end
  end
  return value()
end
local function readfile(p) local f = assert(io.open(p)); local t = f:read("*a"); f:close(); return t end

local NOT_WIRED = readfile("test/fixtures/fixture_usage_not_wired.json")
local WIRED = readfile("test/fixtures/fixture_usage_wired_made_up.json")

-- the real reply from an unwired controller
local r = assert(B.parse(NOT_WIRED, decode))
check(r.state == "Offline" and r.online == false, "unwired controller: state Offline")
check(r.util_avg_pct == 0 and r.tx.attempts == 0 and r.rx.packets == 0, "unwired controller: no traffic")
check(r.mac.overruns == 4, "overruns counter read (4 on the real reply)")
local w = B.warnings(r)
check(#w == 1 and w[1]:find("not connected", 1, true), "unwired controller says plainly that C-Bus is not connected: " .. tostring(w[1]))

-- a made-up wired and busy network
local r2 = assert(B.parse(WIRED, decode))
check(r2.online == true and r2.util_recent_pct == 31 and r2.tx.attempts == 200, "wired: online, utilisation, transmit counters")
check(r2.ncc.firmware == "1.4.2" and r2.ncc.uptime_s == 86400 and r2.time_role == "Master", "wired: interface firmware, uptime, time role")
local w2 = B.warnings(r2)
local joined = table.concat(w2, " | ")
check(joined:find("not acknowledged", 1, true) ~= nil, "12 NACKs on 200 attempts (6 %) is above 5 % and is flagged")
local calm = assert(B.parse((WIRED:gsub('"tx_nack": "12"', '"tx_nack": "10"')), decode))
check(table.concat(B.warnings(calm), " "):find("not acknowledged", 1, true) == nil, "10 NACKs on 200 attempts (exactly 5 %) is not flagged")
check(joined:find("collisions", 1, true) ~= nil, "collisions are reported")
check(joined:find("not connected", 1, true) == nil, "a wired controller is not called unconnected")

-- the collector: path search, rates, vanishing file, garbage
local files = {}
local function slurp(p) return files[p] end
local col = B.new(slurp, decode)
local s0 = col:sample(5)
check(s0.ok == false and s0.err:find("no C-Bus statistics file found", 1, true), "no file at any path: a plain message, no error thrown")
files["/var/run/cbusstats.txt"] = NOT_WIRED
local s1 = col:sample(5)
check(s1.ok and s1.path == "/var/run/cbusstats.txt", "finds the file at the second path and remembers it")
files["/var/run/cbusstats.txt"] = WIRED
local s2 = col:sample(5)
files["/var/run/cbusstats.txt"] = (WIRED:gsub('"tx_attempts": "200"', '"tx_attempts": "300"'):gsub('"rx_packets": "900"', '"rx_packets": "1000"'))
local s3 = col:sample(10)
check(s3.rates and s3.rates.tx_per_s == 10 and s3.rates.rx_per_s == 10, "rates from two samples: 100 more in 10 s = 10 per second: " .. tostring(s3.rates and s3.rates.tx_per_s))
files["/var/run/cbusstats.txt"] = "this is not json"
local s4 = col:sample(5)
check(s4.ok == false and s4.err:find("not JSON", 1, true), "garbage in the file: reported, not thrown")
files["/var/run/cbusstats.txt"] = nil
local s5 = col:sample(5)
check(s5.ok == false and s5.err:find("can no longer be read", 1, true), "the file vanishing is reported")
files["/var/run/cbusstats.txt"] = (WIRED:gsub('"tx_attempts": "200"', '"tx_attempts": "10"'))
col:sample(5)
files["/var/run/cbusstats.txt"] = WIRED
local s6 = col:sample(5)
check(s6.rates and s6.rates.tx_per_s == 38, "counter rising across samples after a gap")
-- a counter that goes backwards (interface reset): no rate, no negative number
files["/var/run/cbusstats.txt"] = (WIRED:gsub('"tx_attempts": "200"', '"tx_attempts": "5"'))
local s7 = col:sample(5)
check(s7.rates and s7.rates.tx_per_s == nil, "a counter that went backwards gives no rate")

if fails > 0 then print(fails .. " FAILED"); os.exit(1) end
print("ALL PASSED")
