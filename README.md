# cbus-sysmon 0.5.1

Read-only system monitor app for the Schneider SpaceLogic C-Bus Application Controller (5500AC, 5500NAC) and other LogicMachine controllers. It shows the load, memory and the processes using the most
CPU and memory, plus a one-line-per-minute history for the last two hours, so an intermittent high load can be traced after the fact.

## What it reads
`/proc/loadavg`, `/proc/meminfo`, `/proc/stat`, `/proc/uptime`, `/proc/net/tcp`, each process's `stat` and `cmdline`, and (for script
names, every 5 minutes) the `scripting` table of the controller's database file, opened read only. It runs no command, opens no
socket and writes no User Parameter. It stores only a snapshot and the history in two storage keys (`app:cbus-sysmon:snap`, `:hist`).

## Install
Apps page, Install from file, `dist/cbus-sysmon_0.4.0_all.ipk`, tick "Allow to install package without signature". Then open the
"System monitor" tile.

## Reading the page
- **CPU %** per process: 100 % is one core. The controller has more than one core, so a process can show above 100 %.
- **IO wait**: time the CPU spent waiting on disk or network. A high load with a low CPU % and a high IO wait points at storage (a busy
  log table, a flash write loop), not at a program.
- The name column labels a daemon with its app (for example `lua (my-app)`) and a controller script with its kind, number and name
  (`resident 48: Weather station`).
- **Controller scripts** table (0.4.0): each script runs as its own process, so the table shows CPU %, memory and, for event scripts, how many
  processes were started in the last 5 minutes (an event script runs once per trigger, so a high count is the thing to look for). Several
  processes of one script are one line. `api.lp` returns the same list as `snap.scripts`.

## Unproven on a controller
- Whether an app daemon may read `/proc` on this firmware. The page says so on screen if it cannot, with the file and the error.
- Script names: the daemon reads the controller's database file `/lib/genohm-scada/storage/db/current.db` (path from the project snapshot's
  `current.md5`; `/lib/genohm-scada/storage/current.db` is tried second), read only, table `scripting`, with a small SQLite page reader. It matches
  `sqlite3` on a real 2.3.0 snapshot, but whether the daemon may open that file on the live controller is not yet seen. If it cannot, the page
  says why and still shows kind and number. Names refresh every 5 minutes, or every minute while an unnamed script is running.
- How the process title appears: the monitor accepts the title in `/proc/<pid>/stat` (comm), at the start of the command line as `{resident 48}`,
  or the number as the last argument of `scripting-resident.lua`. Which of these the live firmware uses is not yet confirmed.

## Tests
`luajit test/run_tests.lua` runs the daemon against a fake `/proc` (27 checks, including a fixture SQLite file for the script names). `python3 tools/build_ipk.py --test` builds the package.

## Changelog
- 0.4.0 (2026-12-30): CPU and memory per controller script. New Controller scripts table and `snap.scripts` in `api.lp` (kind, number, name, pids, CPU %,
  memory, starts in the last 5 minutes; processes of one script grouped). Process labels read `resident 48: Weather station`. Names come from the controller's
  own scripting table, read only.
- 0.3.0 (2026-12-29): who is calling the web server. Counts connections to ports 80, 443 and 8080 by client address from `/proc/net/tcp` (open now, and just
  closed, which shows request churn) and reads the tail of the web access log when one exists, grouped by client and path. nginx is the front
  door for the dashboard, the admin pages and every app page, so its CPU is the cost of requests; this names whoever is making them. If no access
  log can be read the page says so.
- 0.2.0 (2026-12-29): new processes per second from the exact `/proc/stat` fork counter (also stored per minute in the history), a list of
  the newest processes with their command lines, and a once-a-second scan for 30 seconds whenever 5 or more start per second, to name
  processes that start and exit between the 5-second samples. A process that lives under a second can still be missed; the count cannot.
- 0.1.0 (2026-12-29): initial release. First run on a controller: /proc is readable from an app daemon.

## System and C-Bus readings (0.5.0)
- **System card:** storage written and % busy, network in and out, context switches, memory waiting to be written, CPU temperature, and
  connections by state. A slow controller with a quiet CPU is usually storage writes (logs, trend logs, the project database): look here first.
- **C-Bus network card:** bus utilisation, sent and received per second, errors per minute and the share of messages not acknowledged. It reads
  the C-Bus interface statistics file, which the admin's "C-Bus status" view is built on. If no C-Bus network is connected it says so.
- **Scripts table:** a "Writes, KB/s" column shows how much each controller script writes to storage.
- **Network card (0.5.1):** broadcast and multicast as a share of incoming packets, connections the controller opens versus connections opened to
  it, UDP in and out, resets and retransmits, and the listening UDP ports. It says in words whether separating the network (a VLAN, or multicast
  filtering on the switch) would reduce the traffic, or whether the controller is making the traffic itself.

