-- Offline tests for extra.lua. Run from the repo root: luajit test/test_extra.lua
package.path = "ipk/data/store/libs/?.lua;" .. package.path
local X = require("cbus_sysmon.extra")
local fails = 0
local function check(c, m) print((c and "ok:   " or "FAIL: ") .. m); if not c then fails = fails + 1 end end

-- realistic /proc text (shapes from an ARM Linux 4.x controller)
local DISK1 = [[
 179       0 mmcblk0 1200 300 96000 4000 5000 800 400000 90000 0 50000 94000
 179       1 mmcblk0p1 10 0 80 10 0 0 0 0 0 10 10
   1       0 ram0 0 0 0 0 0 0 0 0 0 0 0
   7       0 loop0 0 0 0 0 0 0 0 0 0 0 0
]]
local DISK2 = DISK1:gsub("mmcblk0 1200 300 96000 4000 5000 800 400000 90000 0 50000 94000",
                         "mmcblk0 1210 300 96160 4010 5050 800 400800 90200 0 50500 94210")
local NET1 = [[
Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
    lo: 100 2 0 0 0 0 0 0 100 2 0 0 0 0 0 0
  eth0: 1048576 1000 0 0 0 0 0 0 2097152 1500 0 0 0 0 0 0
]]
local NET2 = NET1:gsub("eth0: 1048576 1000", "eth0: 1153024 1100"):gsub("2097152 1500", "2201600 1600")
local STAT1 = "cpu  1 2 3 4\ncpu0 1 2 3 4\nintr 500000 0 0\nctxt 1000000\nbtime 1\nprocesses 900\n"
local STAT2 = "cpu  1 2 3 4\ncpu0 1 2 3 4\nintr 505000 0 0\nctxt 1012500\nbtime 1\nprocesses 905\n"
local MEM = "MemTotal:  254944 kB\nMemFree:  33732 kB\nDirty:  148 kB\nWriteback:  0 kB\nMapped:  9012 kB\nSlab:  12000 kB\n"
local VM1 = "pgpgin 1000\npgpgout 2000\npswpin 0\npswpout 0\npgmajfault 50\n"
local VM2 = "pgpgin 1010\npgpgout 2250\npswpin 0\npswpout 0\npgmajfault 55\n"
local TCP = [[
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 00000000:0050 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 1
   1: 7801A8C0:0050 9A01A8C0:D431 01 00000000:00000000 00:00000000 00000000     0        0 2
   2: 7801A8C0:0050 9A01A8C0:D432 06 00000000:00000000 00:00000000 00000000     0        0 3
   3: 7801A8C0:0050 9A01A8C0:D433 06 00000000:00000000 00:00000000 00000000     0        0 4
   4: 7801A8C0:C350 DD01A8C0:01F6 01 00000000:00000000 00:00000000 00000000     0        0 5
   5: 7801A8C0:0050 9A01A8C0:D434 08 00000000:00000000 00:00000000 00000000     0        0 6
]]
local IO1 = "rchar: 100\nwchar: 2048\nsyscr: 1\nsyscw: 1\nread_bytes: 0\nwrite_bytes: 4096\ncancelled_write_bytes: 0\n"
local IO2 = "rchar: 100\nwchar: 12288\nsyscr: 1\nsyscw: 1\nread_bytes: 0\nwrite_bytes: 24576\ncancelled_write_bytes: 0\n"

-- parsers
local d = X.parse_diskstats(DISK1)
check(d.mmcblk0 and d.mmcblk0.sectors_written == 400000, "diskstats: whole device read")
check(d.mmcblk0p1 == nil and d.ram0 == nil and d.loop0 == nil, "diskstats: partitions, ram and loop devices are skipped")
local n = X.parse_netdev(NET1)
check(n.eth0 and n.eth0.rx_bytes == 1048576 and n.eth0.tx_packets == 1500, "net/dev: eth0 counters")
check(n.lo == nil, "net/dev: loopback skipped")
local t = X.parse_tcp_states(TCP)
check(t.established == 2 and t.time_wait == 2 and t.close_wait == 1 and t.listen == 1 and t.total == 6, "tcp: counts by state")
check(X.parse_temp("47250\n") == 47.3, "temperature: millidegrees to degrees")
check(X.parse_temp("47\n") == 47, "temperature: already degrees")
check(X.parse_temp("999999\n") == nil, "temperature: impossible value refused")
check(X.parse_freq_mhz("792000\n") == 792, "cpu clock: kHz to MHz")
check(X.parse_psi("some avg10=1.50 avg60=0.80 avg300=0.20 total=12345\nfull avg10=0.00") == 1.5, "pressure: some avg10")
check(X.parse_meminfo_extra(MEM).dirty_kb == 148, "meminfo: dirty")

-- collector: two samples 5 s apart
local files = { ["/proc/diskstats"] = DISK1, ["/proc/net/dev"] = NET1, ["/proc/stat"] = STAT1, ["/proc/meminfo"] = MEM,
                ["/proc/vmstat"] = VM1, ["/proc/net/tcp"] = TCP, ["/proc/1052/io"] = IO1,
                ["/sys/class/thermal/thermal_zone0/temp"] = "51000\n" }
local function slurp(p) local s = files[p]; if s then return s end return nil, "no such file" end
local col = X.new(slurp)
local first = col:sample({ 1052 }, nil)
check(first.sys == nil and first.disk == nil, "first sample: no rates yet")
check(first.temp_c == 51, "first sample: temperature")
check(first.freq_mhz == nil and first.psi == nil, "missing files give nil, not an error")
local probe_ok = {}
for _, p in ipairs(first.probes) do probe_ok[p.path] = p.ok end
check(probe_ok["/proc/diskstats"] == true and probe_ok["/proc/pressure/cpu"] == false, "probes say which files could be read")
files["/proc/diskstats"] = DISK2; files["/proc/net/dev"] = NET2; files["/proc/stat"] = STAT2; files["/proc/vmstat"] = VM2; files["/proc/1052/io"] = IO2
local s = col:sample({ 1052 }, 5)
check(s.sys.ctxt_per_s == 2500 and s.sys.intr_per_s == 1000, "context switches and interrupts per second")
check(s.disk.mmcblk0.write_kbs == 80, "disk: 800 sectors in 5 s = 80 KB/s written: " .. tostring(s.disk.mmcblk0.write_kbs))
check(s.disk.mmcblk0.writes_per_s == 10, "disk: write requests per second")
check(s.disk.mmcblk0.busy_pct == 10, "disk: 500 ms busy in 5 s = 10 %: " .. tostring(s.disk.mmcblk0.busy_pct))
check(s.net.eth0.rx_kbs == 20.4 and s.net.eth0.tx_pps == 20, "net: 104448 bytes in 5 s = 20.4 KB/s, 100 packets in 5 s = 20 pps: " .. tostring(s.net.eth0.rx_kbs) .. " / " .. tostring(s.net.eth0.tx_pps))
check(s.vm.majfault_per_s == 1 and s.vm.pgout_kbs == 50, "vm: major faults and page-out")
check(s.procio[1052].write_kbs == 4 and s.procio[1052].wchar_kbs == 2, "per process: 20 KB written in 5 s = 4 KB/s")
-- a counter that goes backwards (reboot or wrap) is skipped, not reported as a negative or huge number
files["/proc/stat"] = STAT1
local s3 = col:sample({ 1052 }, 5)
check(s3.sys.ctxt_per_s == nil, "a counter that went backwards is skipped")
-- nothing readable at all
local empty = X.new(function() return nil, "denied" end):sample({}, 5)
check(empty.mem == nil and empty.tcp == nil and empty.temp_c == nil, "no readable files: every datapoint nil, no error")

-- 0.2.0: network sources (real Linux layouts: /proc/net/snmp and /proc/net/netstat are header/value line pairs)
local SNMP1 = "Ip: Forwarding DefaultTTL InReceives InHdrErrors\nIp: 2 64 100000 0\n" ..
  "Tcp: RtoAlgorithm RtoMin RtoMax MaxConn ActiveOpens PassiveOpens AttemptFails EstabResets CurrEstab InSegs OutSegs RetransSegs InErrs OutRsts\n" ..
  "Tcp: 1 200 120000 -1 5000 3000 10 20 25 400000 380000 120 0 900\n" ..
  "Udp: InDatagrams NoPorts InErrors OutDatagrams RcvbufErrors SndbufErrors\nUdp: 60000 800 2 40000 0 0\n"
local SNMP2 = "Ip: Forwarding DefaultTTL InReceives InHdrErrors\nIp: 2 64 101000 0\n" ..
  "Tcp: RtoAlgorithm RtoMin RtoMax MaxConn ActiveOpens PassiveOpens AttemptFails EstabResets CurrEstab InSegs OutSegs RetransSegs InErrs OutRsts\n" ..
  "Tcp: 1 200 120000 -1 5010 3002 10 20 25 400500 380450 121 0 901\n" ..
  "Udp: InDatagrams NoPorts InErrors OutDatagrams RcvbufErrors SndbufErrors\nUdp: 60600 900 2 40100 0 0\n"
local NETSTAT1 = "TcpExt: SyncookiesSent\nTcpExt: 0\nIpExt: InNoRoutes InTruncatedPkts InMcastPkts OutMcastPkts InBcastPkts OutBcastPkts\nIpExt: 0 0 20000 100 30000 50\n"
local NETSTAT2 = "TcpExt: SyncookiesSent\nTcpExt: 0\nIpExt: InNoRoutes InTruncatedPkts InMcastPkts OutMcastPkts InBcastPkts OutBcastPkts\nIpExt: 0 0 20150 100 30250 50\n"
local UDP = [[
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode ref pointer drops
   7: 00000000:076C 00000000:0000 07 00000000:00000000 00:00000000 00000000     0        0 111 2 00000000 12
   8: 00000000:14E9 00000000:0000 07 00000000:00000100 00:00000000 00000000     0        0 112 2 00000000 0
   9: 00000000:0044 00000000:0000 07 00000000:00000000 00:00000000 00000000     0        0 113 2 00000000 0
]]
local sn = X.parse_snmp(SNMP1)
check(sn and sn.Tcp.ActiveOpens == 5000 and sn.Udp.NoPorts == 800 and sn.Ip.InReceives == 100000, "snmp: header/value pairs parsed by name")
check(X.parse_snmp(NETSTAT1).IpExt.InBcastPkts == 30000, "netstat: IpExt broadcast counter")
local up = X.parse_udp_ports(UDP)
check(up[1].port == 1900 and up[1].drops == 12, "udp: SSDP port 1900 (0x076C) listed first by drops")
check(#up == 3 and up[2].port == 68 or up[3].port == 68, "udp: every listening port listed (DHCP 68, mDNS 5353)")
local files2 = { ["/proc/net/dev"] = "  eth0: 1000 10 0 5 0 0 0 200 2000 20 0 0 0 0 0 0\n", ["/proc/net/snmp"] = SNMP1, ["/proc/net/netstat"] = NETSTAT1, ["/proc/net/udp"] = UDP }
local col2 = X.new(function(p) return files2[p] end)
col2:sample({}, nil)
files2["/proc/net/dev"] = "  eth0: 6000 1010 0 9 0 0 0 450 7000 520 0 0 0 0 0 0\n"; files2["/proc/net/snmp"] = SNMP2; files2["/proc/net/netstat"] = NETSTAT2
local s2 = col2:sample({}, 5)
local fl = s2.flows
check(fl and fl.tcp_out_per_min == 120 and fl.tcp_in_per_min == 24, "connections opened by the controller (10 in 5 s = 120/min) and by others (2 in 5 s = 24/min)")
check(fl.bcast_in_pps == 50 and fl.mcast_in_pps == 30, "broadcast in 250/5 s = 50/s, multicast 150/5 s = 30/s")
check(fl.ip_in_pps == 200 and fl.noise_pct == 40, "80 of 200 IP packets a second are broadcast or multicast = 40 %: " .. tostring(fl.noise_pct))
check(fl.udp_noport_pps == 20, "100 datagrams in 5 s for ports nobody listens on = 20/s")
check(s2.net.eth0.rx_mcast_pps == 50 and s2.net.eth0.rx_drop_pps == 0.8, "interface multicast (250 in 5 s) and drops (4 in 5 s)")
check(s2.udp_ports and s2.udp_ports[1].port == 1900, "busiest UDP ports in the sample")
local none = X.new(function() return nil end); none:sample({}, nil)
check(none:sample({}, 5).flows == nil, "no snmp file: no flows section, no error")

if fails > 0 then print(fails .. " FAILED"); os.exit(1) end
print("ALL PASSED")
