--[[
================================================================================
  FILE:    extra.lua   (cbus-sysmon store/libs/cbus_sysmon/extra.lua)
  VERSION: 0.2.0 (2026-12-30), shipped with cbus-sysmon 0.5.1
  PURPOSE: Extra read-only datapoints for cbus-sysmon, to find what loads the controller. Every reader takes its text from an injected
           slurp(path) function (nil when a file cannot be read), so it can be tested offline and so a missing file never stops the daemon.
           Nothing here runs a command, opens a socket or writes anything.

  DATAPOINTS (each is nil when its source file is missing or unreadable; the probes list says which):
    sys    context switches and interrupts per second (/proc/stat): a busy kernel with a quiet CPU
    disk   per device KB/s read and written, requests per second, % of time busy (/proc/diskstats): flash write loops
    net    per interface KB/s and packets per second (/proc/net/dev)
    mem    Dirty, Writeback, Slab, Mapped in kB (/proc/meminfo): data waiting to be written to flash
    vm     major page faults, swap in/out, pages in/out per second (/proc/vmstat)
    tcp    connection counts by state (/proc/net/tcp): many TIME_WAIT is request churn, many CLOSE_WAIT is a leaking client
    psi    pressure stall (avg10) for cpu, io, memory (/proc/pressure/*), only on kernels that have it
    temp   CPU temperature in degrees C (/sys/class/thermal/thermal_zone*/temp)
    freq   CPU clock in MHz (/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq)
    procio per process KB/s read and written to storage, and written characters (/proc/<pid>/io), for the pids you pass in
  CHANGELOG:
    v0.2.0 (2026-12-30): NETWORK SOURCES. Multicast and broadcast received per second (/proc/net/dev field 8, /proc/net/netstat
                         InBcastPkts), connections opened by this controller vs by others (/proc/net/snmp ActiveOpens, PassiveOpens), resets
                         and retransmits, UDP datagrams in and receive errors, and the busiest local UDP ports (/proc/net/udp, which local
                         service the traffic is for). Tells a noisy network (broadcast, multicast: a VLAN or multicast filtering helps) apart
                         from load the controller makes itself (outbound connections: a VLAN does not help).
    v0.1.0 (2026-12-30): Initial release (offline tests in test_extra.lua).
================================================================================
]]

local M = {}

local function num(s) return tonumber(s) end
local function round(v, d) local m = 10 ^ (d or 1); return math.floor(v * m + 0.5) / m end

-- ----- parsers: text in, table out (pure functions) --------------------------------------------------------------------
-- /proc/diskstats: major minor name reads reads_merged sectors_read ms_read writes writes_merged sectors_written ms_write inflight ms_io weighted
function M.parse_diskstats(s)
    local out = {}
    if not s then return out end
    for line in s:gmatch("[^\n]+") do
        local name, rd, _, rs, _, wr, _, ws, _, _, ms = line:match("^%s*%d+%s+%d+%s+(%S+)%s+(%d+)%s+(%d+)%s+(%d+)%s+(%d+)%s+(%d+)%s+(%d+)%s+(%d+)%s+(%d+)%s+(%d+)%s+(%d+)")
        if name then
            -- whole devices only: no partitions (mmcblk0p1, sda1), no ram or loop devices
            local whole = name:match("^mmcblk%d+$") or name:match("^sd%a$") or name:match("^mtdblock%d+$") or name:match("^nvme%d+n%d+$") or name:match("^ubiblock%d+_%d+$")
            if whole then
                out[name] = { reads = num(rd), sectors_read = num(rs), writes = num(wr), sectors_written = num(ws), ms_io = num(ms) }
            end
        end
    end
    return out
end

-- /proc/net/dev: "  eth0: rx_bytes rx_packets errs drop fifo frame compressed multicast tx_bytes tx_packets ..."
function M.parse_netdev(s)
    local out = {}
    if not s then return out end
    for line in s:gmatch("[^\n]+") do
        local name, rest = line:match("^%s*([%w_%.%-]+):%s*(.*)$")
        if name and name ~= "lo" then
            local f = {}
            for v in rest:gmatch("%d+") do f[#f + 1] = num(v) end
            -- rx: bytes packets errs drop fifo frame compressed multicast | tx: bytes packets ...
            if #f >= 10 then out[name] = { rx_bytes = f[1], rx_packets = f[2], rx_drop = f[4], rx_multicast = f[8], tx_bytes = f[9], tx_packets = f[10] } end
        end
    end
    return out
end

-- /proc/net/snmp and /proc/net/netstat: pairs of lines "Tcp: Name1 Name2 ..." then "Tcp: v1 v2 ...". Returns { Tcp = {ActiveOpens=..}, Udp = {..}, IpExt = {..} }
function M.parse_snmp(s)
    if not s then return nil end
    local out, heads = {}, {}
    for line in s:gmatch("[^\n]+") do
        local sect, rest = line:match("^(%w+):%s*(.*)$")
        if sect then
            local first = rest:match("^(%S+)")
            if first and not tonumber(first) then
                local names = {}; for w in rest:gmatch("%S+") do names[#names + 1] = w end
                heads[sect] = names
            elseif heads[sect] then
                local t, i = {}, 0
                for v in rest:gmatch("%S+") do i = i + 1; local k = heads[sect][i]; if k then t[k] = tonumber(v) end end
                out[sect] = t
            end
        end
    end
    if not next(out) then return nil end
    return out
end

-- /proc/net/udp: "sl local_address rem_address st tx_queue rx_queue tr tm->when retrnsmt uid timeout inode ref pointer drops"
-- Returns the listening UDP ports with their receive queue and drop count (which local service the datagrams are for).
function M.parse_udp_ports(s)
    if not s then return nil end
    local ports = {}
    for line in s:gmatch("[^\n]+") do
        local lport, rq, drops = line:match("^%s*%d+:%s+%x+:(%x+)%s+%x+:%x+%s+%x%x%s+%x+:(%x+).-(%d+)%s*$")
        if lport then
            local p = tonumber(lport, 16)
            local e = ports[p] or { port = p, sockets = 0, rx_queue = 0, drops = 0 }
            e.sockets = e.sockets + 1; e.rx_queue = e.rx_queue + (tonumber(rq, 16) or 0); e.drops = e.drops + (tonumber(drops) or 0)
            ports[p] = e
        end
    end
    local list = {}
    for _, e in pairs(ports) do list[#list + 1] = e end
    table.sort(list, function(a, b) if a.drops ~= b.drops then return a.drops > b.drops end return a.port < b.port end)
    return list
end

-- /proc/stat: ctxt N, intr TOTAL ..., softirq TOTAL ...
function M.parse_stat_extra(s)
    if not s then return nil end
    local ctxt = s:match("\nctxt%s+(%d+)")
    local intr = s:match("\nintr%s+(%d+)")
    if not ctxt and not intr then return nil end
    return { ctxt = num(ctxt), intr = num(intr) }
end

function M.parse_meminfo_extra(s)
    if not s then return nil end
    local function kb(k) return num(s:match("\n?" .. k .. ":%s*(%d+)")) end
    local m = { dirty_kb = kb("Dirty"), writeback_kb = kb("Writeback"), slab_kb = kb("Slab"), mapped_kb = kb("Mapped") }
    if not (m.dirty_kb or m.writeback_kb or m.slab_kb) then return nil end
    return m
end

function M.parse_vmstat(s)
    if not s then return nil end
    local v = {}
    for _, k in ipairs({ "pgmajfault", "pswpin", "pswpout", "pgpgin", "pgpgout" }) do v[k] = num(s:match("\n?" .. k .. "%s+(%d+)")) end
    if not next(v) then return nil end
    return v
end

-- connection counts by state; 01 established, 06 time_wait, 08 close_wait, 0A listen
function M.parse_tcp_states(s)
    if not s then return nil end
    local c = { established = 0, time_wait = 0, close_wait = 0, listen = 0, other = 0, total = 0 }
    local map = { ["01"] = "established", ["06"] = "time_wait", ["08"] = "close_wait", ["0A"] = "listen" }
    for st in s:gmatch("%d+:%s+%x+:%x+%s+%x+:%x+%s+(%x%x)") do
        local k = map[st:upper()] or "other"
        c[k] = c[k] + 1; c.total = c.total + 1
    end
    return c
end

-- /proc/pressure/<cpu|io|memory>: "some avg10=0.00 avg60=0.00 avg300=0.00 total=0"
function M.parse_psi(s)
    if not s then return nil end
    local a = s:match("some%s+avg10=([%d%.]+)")
    return a and num(a) or nil
end

-- thermal zone files hold millidegrees on most kernels, degrees on a few
function M.parse_temp(s)
    local v = s and num(s:match("^%s*(%-?%d+)"))
    if not v then return nil end
    if v > 1000 or v < -1000 then v = v / 1000 end
    if v < -40 or v > 150 then return nil end
    return round(v, 1)
end

function M.parse_freq_mhz(s)
    local v = s and num(s:match("^%s*(%d+)"))
    if not v then return nil end
    return round(v / 1000, 0)
end

-- /proc/<pid>/io: "read_bytes: N", "write_bytes: N", "wchar: N" (needs the same user, or root)
function M.parse_procio(s)
    if not s then return nil end
    local rb, wb, wc = s:match("read_bytes:%s*(%d+)"), s:match("write_bytes:%s*(%d+)"), s:match("wchar:%s*(%d+)")
    if not rb and not wb then return nil end
    return { read_bytes = num(rb), write_bytes = num(wb), wchar = num(wc) }
end

-- ----- collector --------------------------------------------------------------------------------------------------------
local THERMAL = { "/sys/class/thermal/thermal_zone0/temp", "/sys/class/hwmon/hwmon0/temp1_input", "/sys/devices/virtual/thermal/thermal_zone0/temp" }
local FREQ = "/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq"

local function rate(new, old, dt, scale)
    if not new or not old or dt <= 0 then return nil end
    local d = new - old
    if d < 0 then return nil end                       -- a counter that went backwards (wrap or reset): skip this sample
    return round(d / dt * (scale or 1), 1)
end

-- M.new(slurp) returns a collector; collector:sample(pids, dt) returns the extra table. dt is seconds since the previous sample.
function M.new(slurp)
    local self = { prev = nil, probes = nil }

    local function probe_list()
        local paths = { "/proc/diskstats", "/proc/net/dev", "/proc/stat", "/proc/meminfo", "/proc/vmstat", "/proc/net/tcp",
                        "/proc/net/snmp", "/proc/net/netstat", "/proc/net/udp",
                        "/proc/pressure/cpu", FREQ, THERMAL[1] }
        local out = {}
        for _, p in ipairs(paths) do local s, err = slurp(p); out[#out + 1] = { path = p, ok = s ~= nil, err = (s == nil) and tostring(err or "unreadable") or nil } end
        return out
    end

    function self:sample(pids, dt)
        local cur = {
            disk = M.parse_diskstats(slurp("/proc/diskstats")), net = M.parse_netdev(slurp("/proc/net/dev")),
            stat = M.parse_stat_extra(slurp("/proc/stat")), vm = M.parse_vmstat(slurp("/proc/vmstat")), procio = {},
            snmp = M.parse_snmp(slurp("/proc/net/snmp")), netstat = M.parse_snmp(slurp("/proc/net/netstat")),
        }
        for _, pid in ipairs(pids or {}) do
            local io = M.parse_procio(slurp("/proc/" .. pid .. "/io"))
            if io then cur.procio[pid] = io end
        end
        local out = { mem = M.parse_meminfo_extra(slurp("/proc/meminfo")), tcp = M.parse_tcp_states(slurp("/proc/net/tcp")),
                      udp_ports = M.parse_udp_ports(slurp("/proc/net/udp")),
                      freq_mhz = M.parse_freq_mhz(slurp(FREQ)),
                      psi = { cpu = M.parse_psi(slurp("/proc/pressure/cpu")), io = M.parse_psi(slurp("/proc/pressure/io")),
                              memory = M.parse_psi(slurp("/proc/pressure/memory")) } }
        if not next(out.psi) then out.psi = nil end
        for _, p in ipairs(THERMAL) do local t = M.parse_temp(slurp(p)); if t then out.temp_c = t; break end end
        if not self.probes then self.probes = probe_list() end
        out.probes = self.probes
        local prev = self.prev
        if prev and dt and dt > 0 then
            if cur.stat and prev.stat then
                out.sys = { ctxt_per_s = rate(cur.stat.ctxt, prev.stat.ctxt, dt, 1), intr_per_s = rate(cur.stat.intr, prev.stat.intr, dt, 1) }
            end
            out.disk = {}
            for name, d in pairs(cur.disk) do
                local o = prev.disk[name]
                if o then
                    out.disk[name] = { read_kbs = rate(d.sectors_read, o.sectors_read, dt, 0.5), write_kbs = rate(d.sectors_written, o.sectors_written, dt, 0.5),
                                       reads_per_s = rate(d.reads, o.reads, dt), writes_per_s = rate(d.writes, o.writes, dt),
                                       busy_pct = (d.ms_io >= o.ms_io) and round((d.ms_io - o.ms_io) / (dt * 10), 1) or nil }   -- ms busy / (dt seconds * 1000 ms) * 100
                end
            end
            if not next(out.disk) then out.disk = nil end
            out.net = {}
            for name, n in pairs(cur.net) do
                local o = prev.net[name]
                if o then
                    out.net[name] = { rx_kbs = rate(n.rx_bytes, o.rx_bytes, dt, 1 / 1024), tx_kbs = rate(n.tx_bytes, o.tx_bytes, dt, 1 / 1024),
                                      rx_mcast_pps = rate(n.rx_multicast, o.rx_multicast, dt), rx_drop_pps = rate(n.rx_drop, o.rx_drop, dt),
                                      rx_pps = rate(n.rx_packets, o.rx_packets, dt), tx_pps = rate(n.tx_packets, o.tx_packets, dt) }
                end
            end
            if not next(out.net) then out.net = nil end
            -- where the traffic comes from: the network (broadcast, multicast) or this controller (connections it opens)
            local sn, ps = cur.snmp, prev.snmp
            local ns, pn = cur.netstat, prev.netstat
            if sn and ps then
                local t, pt = sn.Tcp or {}, ps.Tcp or {}
                local u, pu = sn.Udp or {}, ps.Udp or {}
                local ip, pip = sn.Ip or {}, ps.Ip or {}
                out.flows = {
                    tcp_out_per_min = rate(t.ActiveOpens, pt.ActiveOpens, dt, 60),       -- connections this controller opened
                    tcp_in_per_min = rate(t.PassiveOpens, pt.PassiveOpens, dt, 60),      -- connections others opened to it
                    tcp_resets_per_min = rate(t.OutRsts, pt.OutRsts, dt, 60),
                    tcp_retrans_per_min = rate(t.RetransSegs, pt.RetransSegs, dt, 60),
                    tcp_failed_per_min = rate(t.AttemptFails, pt.AttemptFails, dt, 60),
                    udp_in_pps = rate(u.InDatagrams, pu.InDatagrams, dt), udp_out_pps = rate(u.OutDatagrams, pu.OutDatagrams, dt),
                    udp_noport_pps = rate(u.NoPorts, pu.NoPorts, dt),                   -- datagrams for a port nobody listens on
                    udp_errors_per_min = rate(u.InErrors, pu.InErrors, dt, 60),
                    ip_in_pps = rate(ip.InReceives, pip.InReceives, dt),
                }
                if ns and pn then
                    local x, px = ns.IpExt or {}, pn.IpExt or {}
                    out.flows.bcast_in_pps = rate(x.InBcastPkts, px.InBcastPkts, dt)
                    out.flows.mcast_in_pps = rate(x.InMcastPkts, px.InMcastPkts, dt)
                end
                -- share of incoming IP packets that are broadcast or multicast: the part a VLAN or multicast filtering would remove
                local f = out.flows
                if f.ip_in_pps and f.ip_in_pps > 0 and (f.bcast_in_pps or f.mcast_in_pps) then
                    f.noise_pct = round(((f.bcast_in_pps or 0) + (f.mcast_in_pps or 0)) / f.ip_in_pps * 100, 0)
                end
            end
            if cur.vm and prev.vm then
                out.vm = { majfault_per_s = rate(cur.vm.pgmajfault, prev.vm.pgmajfault, dt), swapin_per_s = rate(cur.vm.pswpin, prev.vm.pswpin, dt),
                           swapout_per_s = rate(cur.vm.pswpout, prev.vm.pswpout, dt), pgin_kbs = rate(cur.vm.pgpgin, prev.vm.pgpgin, dt),
                           pgout_kbs = rate(cur.vm.pgpgout, prev.vm.pgpgout, dt) }
            end
            out.procio = {}
            for pid, io in pairs(cur.procio) do
                local o = prev.procio[pid]
                if o then
                    out.procio[pid] = { read_kbs = rate(io.read_bytes, o.read_bytes, dt, 1 / 1024), write_kbs = rate(io.write_bytes, o.write_bytes, dt, 1 / 1024),
                                        wchar_kbs = rate(io.wchar, o.wchar, dt, 1 / 1024) }
                end
            end
        end
        self.prev = cur
        return out
    end
    return self
end

return M
