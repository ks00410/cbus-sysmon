# Changelog

## 0.5.1 (2026-12-30)
- **Network sources.** Answers "is the network noisy, or is this controller making its own traffic?" from the controller's own counters:
  broadcast and multicast per second and as a share of incoming IP packets; connections this controller opens vs connections others open to it
  (per minute); TCP resets and retransmits; UDP datagrams in and out, and for ports nobody listens on; the listening UDP ports with their drops
  (1900 SSDP, 5353 mDNS and so on). The page states in words whether separating the network would help: a high broadcast and multicast share
  points at a VLAN or multicast filtering; mostly outbound connections point at the controller's own polling.
- Reads `/proc/net/snmp`, `/proc/net/netstat`, `/proc/net/udp` and the multicast and drop columns of `/proc/net/dev`; each is optional and listed in the probes.
- The one-minute history adds the broadcast share and outbound connections per minute.
- Tests: 11 new checks in `test/test_extra.lua` (36 in all), 4 more end to end (42), written against real Linux layouts; the new checks fail on 0.5.0's library.

## 0.5.0 (2026-12-30)
- **System readings** (`libs/cbus_sysmon/extra.lua`): context switches and interrupts per second; storage read and write KB/s, requests per second
  and % busy per device; network KB/s and packets per second per interface; dirty and write-back memory, slab, mapped; page faults, swap
  and page-out per second; connections by state (open, closing, stuck); pressure stall where the kernel has it; CPU temperature and clock;
  and **storage written per controller script** (from `/proc/<pid>/io`), shown on the scripts table. A probe list says which files could be read.
- **C-Bus network** (`libs/cbus_sysmon/cbusbus.lua`): bus utilisation (recent and average), transmit and receive counters, NACK share, collisions
  and MAC errors, from the C-Bus interface statistics file the admin's "C-Bus status" view is built on. The file is looked for at the usual
  paths (`/tmp/cbusstats.txt` first); the page says which one was used, or that none could be read. With no C-Bus network connected, the page
  says so plainly instead of showing zeros. The C-Bus counterpart of the LogicMachine forum's KNX bus-load script.
- The one-minute history adds storage writes and bus utilisation.
- Both libraries are optional: if one cannot be loaded the daemon carries on without it and the page says why. Every reader is guarded, so a
  missing file gives an empty value, never an error.
- Tests: `test/test_extra.lua` (25), `test/test_cbusbus.lua` (16), and 11 new end-to-end checks in `test/run_tests.lua` (38 in all).

## 0.4.0 (2026-12-30)
- **Fix (affects every controller): processes with an id above 4000 were invisible.** Without `lfs`, the daemon probed `/proc/1..4000`, so on a
  controller that had run for a while every newer process (including every script restarted or triggered) was missed, and the probe cost up to
  800 file opens a second. The pid list now comes from `lfs`, then the kernel's process tree (`/proc/<pid>/task/<pid>/children`), then a
  probe that remembers live pids, checks above the newest pid (`/proc/loadavg`) on every sample and sweeps the whole range once a minute,
  up to `/proc/sys/kernel/pid_max`. About 660 opens per sample, with nothing ever out of reach. Regression test: `test/test_high_pids.lua`.
- Examples in the docs and the synthetic test database use neutral names; nothing in the package refers to a particular installation.
- CPU and memory per controller script. The daemon recognises a script process by its title (`resident 48`, `event 56`, `scheduled N`) in
  `/proc/<pid>/stat`, by `{resident 48}` at the start of the command line, or by the number as the last argument of `scripting-resident.lua`.
- New `snap.scripts` list (kind, number, name, pids, CPU %, RSS kB, process starts in the last 5 minutes) and `snap.scripts_src` (where the names came
  from, or why they are missing). Processes of one script are grouped (two copies of event 56 are one line).
- New Controller scripts table on the status page. Process labels read `resident 48: Weather station`; the parent `groupmonitor.lua` is labelled as the event script monitor.
- Script names come from the `scripting` table of the controller's database, read only by a small SQLite page reader in the daemon (no SQL library, no
  command, no socket). Every read is guarded: if the file cannot be read the page says why and shows kind and number only.
- Tests: 27 checks, including the four command-line shapes with NUL-separated cmdline, grouping of event 56 and the start counter.

## 0.3.0 (2026-12-29)
- Who is calling the web server: connections by client address from `/proc/net/tcp` and a web access log tail when one exists.

## 0.2.0 (2026-12-29)
- New processes per second from the `/proc/stat` fork counter, newest processes with command lines, fast scan on fork spikes.

## 0.1.0 (2026-12-29)
- Initial release: read-only `/proc` process monitor.
