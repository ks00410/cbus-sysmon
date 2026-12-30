--[[
================================================================================
  FILE:    cbusbus.lua   (cbus-sysmon store/libs/cbus_sysmon/cbusbus.lua)
  VERSION: 0.1.0 (2026-12-30), shipped with cbus-sysmon 0.5.0
  PURPOSE: C-Bus network health for cbus-sysmon: bus utilisation, link counters and MAC errors. This is the C-Bus counterpart of the
           LogicMachine forum's KNX bus-load script (knxlib.getstats, forum tid 2552 and 3527).

  SOURCE:  the controller's C-Bus daemon writes its statistics as JSON to a file, which the admin's Utilities page reads through
           POST /scada-main/general/usage (the "C-Bus status" button). A daemon cannot make that admin request without a login, so this
           module reads the file directly. Evidence:
             - 5500SHAC firmware (SD-card image, read-only): the usage handler reads "/tmp/cbusstats.txt" (`_GetCBusStatsFile`), and the
               C-Bus daemon takes a <cbusstatsfile> argument. "/var/run/cbusstate" holds the remote on/off state.
             - 5500AC firmware 2.3.0 (live, 2026-12-30): general/usage returns exactly the fields parsed here (avgcbusutilpct,
               recentcbusutilpct, cbus_metrics, link_metrics, state, ...). The file path on the 5500AC is NOT yet confirmed: the reader
               tries several paths and reports which one worked, and says plainly when none can be read.
  STATE:   no C-Bus network is wired to this controller yet (2026-12-30), so every counter reads 0 and state is "Offline". The module is
           built to show that clearly ("not connected") and to start reporting as soon as the network is wired in, with no change.
  OUTPUT:  { ok, path, state, online, util_avg_pct, util_recent_pct, tx = {attempts, success, nack, dropped, collisions},
             rx = {packets, errors, nack}, mac = {checksum, timeout, no_ack, overflow, overruns, no_clock, unknown, app_offline},
             ncc = {firmware, uptime_s, max_rx_queue, max_tx_queue}, unit_address, time_role, time_master, updated,
             rates = {tx_per_s, rx_per_s, errors_per_min} (from two samples), warnings = {...} }
  CHANGELOG:
    v0.1.0 (2026-12-30): Initial release (offline tests in test_cbusbus.lua).
================================================================================
]]

local M = {}

-- tried in order; the first that holds valid JSON wins. The 5500SHAC path is first; the others are guesses for the 5500AC and are
-- reported as such on the status page.
M.PATHS = { "/tmp/cbusstats.txt", "/var/run/cbusstats.txt", "/var/tmp/cbusstats.txt", "/tmp/cbus/cbusstats.txt" }

local function n(v) return tonumber(v) end
local function val(t, k) local e = t and t[k]; if type(e) == "table" then return e.value end return e end

-- text in, table out (pure)
function M.parse(text, decode)
    if type(text) ~= "string" or text == "" then return nil, "empty" end
    local ok, d = pcall(decode, text)
    if not ok or type(d) ~= "table" then return nil, "not JSON" end
    local cm = type(d.cbus_metrics) == "table" and d.cbus_metrics or {}
    local state = val(d, "state")
    local r = {
        state = state, online = type(state) == "string" and state:lower() == "online" or false,
        util_avg_pct = n(val(d, "avgcbusutilpct")), util_recent_pct = n(val(d, "recentcbusutilpct")),
        tx = { attempts = n(cm.tx_attempts), success = n(cm.tx_success), nack = n(cm.tx_nack), dropped = n(cm.tx_dropped),
               collisions = n(cm.tx_pcollisions) },
        rx = { packets = n(cm.rx_packets), errors = n(cm.rx_errors), nack = n(cm.rx_nack) },
        mac = { checksum = n(val(d, "bad_cksum")), timeout = n(val(d, "mac_timeout")), no_ack = n(val(d, "no_ack")),
                overflow = n(val(d, "buf_overflow")), overruns = n(val(d, "overrun")), no_clock = n(val(d, "no_clock")),
                unknown = n(val(d, "mac_unknown")), app_offline = n(val(d, "app_offline")) },
        ncc = { firmware = val(d, "cbus_ncc_ver"), uptime_s = n(val(d, "ncc_uptime")), max_rx_queue = n(val(d, "ncc_max_rx_depth")),
                max_tx_queue = n(val(d, "ncc_max_tx_depth")) },
        unit_address = n(val(d, "cbus_unit_addr")), time_role = val(d, "cbus_time_role"), time_master = val(d, "cbus_time_master"),
        updated = n(val(d, "updatetime")), offline_count = n(val(d, "offline")),
    }
    return r
end

local function sum_errors(r)
    local s = 0
    for _, k in ipairs({ "checksum", "timeout", "no_ack", "overflow", "overruns" }) do s = s + (r.mac[k] or 0) end
    s = s + (r.rx.errors or 0) + (r.tx.dropped or 0)
    return s
end

-- what the page should say, in plain words
function M.warnings(r)
    local w = {}
    if not r.online then
        if (r.ncc.firmware == "0.0.0" or r.ncc.firmware == nil) and (r.tx.attempts or 0) == 0 and (r.rx.packets or 0) == 0 then
            w[#w + 1] = "C-Bus is not connected: the controller's C-Bus interface reports no network (no traffic, no interface firmware)."
        else
            w[#w + 1] = "C-Bus is offline: the interface is present but reports no network."
        end
    end
    if (r.util_recent_pct or 0) >= 50 then w[#w + 1] = "Bus utilisation is high (" .. r.util_recent_pct .. " % recently)." end
    if (r.tx.attempts or 0) > 0 and (r.tx.nack or 0) / r.tx.attempts > 0.05 then w[#w + 1] = "More than 5 % of transmissions were not acknowledged." end
    if (r.tx.collisions or 0) > 0 then w[#w + 1] = "Bus collisions seen: " .. r.tx.collisions .. "." end
    return w
end

-- reader with an injected slurp(path) and JSON decoder; keeps the previous sample for rates
function M.new(slurp, decode)
    local self = { prev = nil, path = nil }
    function self:sample(dt)
        local text, path, tried = nil, nil, {}
        local order = self.path and { self.path } or M.PATHS
        for _, p in ipairs(order) do
            local s = slurp(p)
            tried[#tried + 1] = p
            if s and s ~= "" then text, path = s, p; break end
        end
        if not text and self.path then                      -- the known file vanished: search again next time
            self.path = nil
            return { ok = false, err = "the C-Bus statistics file can no longer be read (" .. tried[1] .. ")", tried = tried }
        end
        if not text then
            return { ok = false, err = "no C-Bus statistics file found (tried " .. table.concat(tried, ", ") .. ")", tried = tried }
        end
        local r, why = M.parse(text, decode)
        if not r then return { ok = false, err = path .. ": " .. why, path = path } end
        self.path = path
        r.ok, r.path = true, path
        r.warnings = M.warnings(r)
        local p = self.prev
        if p and dt and dt > 0 then
            local function rate(a, b, k) if a and b and a >= b then return math.floor((a - b) / dt * k * 10 + 0.5) / 10 end end
            r.rates = { tx_per_s = rate(r.tx.attempts, p.tx.attempts, 1), rx_per_s = rate(r.rx.packets, p.rx.packets, 1),
                        errors_per_min = rate(sum_errors(r), sum_errors(p), 60) }
        end
        self.prev = r
        return r
    end
    return self
end

return M
