# cbus-sysmon 0.1.0

Read-only system monitor app for the Clipsal C-Bus 5500AC2 / LogicMachine. It shows the load, memory and the processes using the most
CPU and memory, plus a one-line-per-minute history for the last two hours, so an intermittent high load can be traced after the fact.

## What it reads
`/proc/loadavg`, `/proc/meminfo`, `/proc/stat`, `/proc/uptime`, and each process's `stat` and `cmdline`. It runs no command, opens no
socket and writes no User Parameter. It stores only a snapshot and the history in two storage keys (`app:cbus-sysmon:snap`, `:hist`).

## Install
Apps page, Install from file, `dist/cbus-sysmon_0.1.0_all.ipk`, tick "Allow to install package without signature". Then open the
"System monitor" tile.

## Reading the page
- **CPU %** per process: 100 % is one core. The controller has more than one core, so a process can show above 100 %.
- **IO wait**: time the CPU spent waiting on disk or network. A high load with a low CPU % and a high IO wait points at storage (a busy
  log table, a flash write loop), not at a program.
- The name column labels a daemon with its app (for example `lua (cbus-sonos)`). Lua scripts that run inside one interpreter process
  share one line; the monitor cannot split them.

## Unproven on a controller
Whether an app daemon may read `/proc` on this firmware. The page says so on screen if it cannot, with the file and the error.

## Tests
`luajit test/run_tests.lua` runs the daemon against a fake `/proc` (6 checks). `python3 tools/build_ipk.py --test` builds the package.

## Changelog
- 0.1.0 (2026-12-29): initial release.
