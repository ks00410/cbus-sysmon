# Changelog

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
