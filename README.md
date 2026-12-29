# cbus-sysmon 0.3.0

Read-only system monitor app for the Clipsal C-Bus 5500AC2 / LogicMachine. It shows the load, memory and the processes using the most
CPU and memory, plus a one-line-per-minute history for the last two hours, so an intermittent high load can be traced after the fact.

## What it reads
`/proc/loadavg`, `/proc/meminfo`, `/proc/stat`, `/proc/uptime`, and each process's `stat` and `cmdline`. It runs no command, opens no
socket and writes no User Parameter. It stores only a snapshot and the history in two storage keys (`app:cbus-sysmon:snap`, `:hist`).

## Install
Apps page, Install from file, `dist/cbus-sysmon_0.3.0_all.ipk`, tick "Allow to install package without signature". Then open the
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
- 0.3.0 (2026-12-29): who is calling the web server. Counts connections to ports 80, 443 and 8080 by client address from `/proc/net/tcp` (open now, and just
  closed, which shows request churn) and reads the tail of the web access log when one exists, grouped by client and path. nginx is the front
  door for the dashboard, the admin pages and every app page, so its CPU is the cost of requests; this names whoever is making them. If no access
  log can be read the page says so.
- 0.2.0 (2026-12-29): new processes per second from the exact `/proc/stat` fork counter (also stored per minute in the history), a list of
  the newest processes with their command lines, and a once-a-second scan for 30 seconds whenever 5 or more start per second, to name
  processes that start and exit between the 5-second samples. A process that lives under a second can still be missed; the count cannot.
- 0.1.0 (2026-12-29): initial release. First run on a controller: /proc is readable from an app daemon.
