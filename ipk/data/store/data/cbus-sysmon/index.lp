<!doctype html>
<html>
<head>
<!-- cbus-sysmon index.lp VERSION 0.5.1 (2026-12-30): adds the Network sources card -->
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>System monitor</title>
  <style>
    body { font-family: -apple-system, "Segoe UI", sans-serif; background: #f3f4f8; color: #1a1e2e; margin: 0; }
    .wrap { max-width: 980px; margin: 0 auto; padding: 16px; }
    header { display: flex; align-items: center; gap: 14px; margin-bottom: 12px; }
    header a { color: #2563eb; text-decoration: none; }
    h1 { font-size: 22px; margin: 0; }
    h2 { font-size: 13px; letter-spacing: .08em; text-transform: uppercase; color: #5b6480; margin: 0 0 8px; }
    .card { background: #fff; border-radius: 12px; padding: 14px 16px; margin-bottom: 12px; box-shadow: 0 1px 3px rgba(0,0,0,.08); }
    .tiles { display: flex; gap: 10px; flex-wrap: wrap; }
    .tile { flex: 1 1 150px; background: #f3f4f8; border-radius: 10px; padding: 10px 12px; }
    .tile b { display: block; font-size: 24px; }
    .tile span { font-size: 12px; color: #5b6480; }
    table { border-collapse: collapse; width: 100%; font-size: 14px; }
    th { text-align: left; font-size: 11px; letter-spacing: .06em; text-transform: uppercase; color: #5b6480; padding: 4px 8px 4px 0; }
    td { padding: 5px 8px 5px 0; border-top: 1px solid #eceef5; }
    td.n { text-align: right; font-variant-numeric: tabular-nums; }
    .bar { height: 6px; background: #e4e7f0; border-radius: 3px; width: 90px; display: inline-block; vertical-align: middle; }
    .bar i { display: block; height: 6px; border-radius: 3px; background: #2563eb; }
    .hot { color: #b91c1c; font-weight: 600; }
    .warn { background: #fff4e5; border: 1px solid #f3c27a; padding: 10px 12px; border-radius: 8px; margin-bottom: 12px; }
    .dim { color: #8a93a8; font-size: 12px; }
  </style>
</head>
<body>
<div class="wrap">
  <header><a href="/apps/">&larr; Back</a><h1>System monitor</h1><span class="dim" id="when"></span></header>
  <div class="warn" id="warn" style="display:none"></div>
  <section class="card"><div class="tiles">
    <div class="tile"><b id="t-load">-</b><span>load (1 / 5 / 15 min)</span></div>
    <div class="tile"><b id="t-cpu">-</b><span>CPU busy now (all cores)</span></div>
    <div class="tile"><b id="t-iow">-</b><span>waiting on disk / network (IO wait)</span></div>
    <div class="tile"><b id="t-mem">-</b><span>memory available</span></div>
    <div class="tile"><b id="t-proc">-</b><span>processes</span></div>
    <div class="tile"><b id="t-fork">-</b><span>new processes per second</span></div>
  </div></section>
  <section class="card">
    <h2>System: storage, network, kernel</h2>
    <div class="tiles">
      <div class="tile"><b id="x-dw">-</b><span>Storage written, KB/s</span></div>
      <div class="tile"><b id="x-db">-</b><span>Storage busy</span></div>
      <div class="tile"><b id="x-net">-</b><span>Network in / out, KB/s</span></div>
      <div class="tile"><b id="x-ctx">-</b><span>Context switches /s</span></div>
      <div class="tile"><b id="x-dirty">-</b><span>Waiting to be written</span></div>
      <div class="tile"><b id="x-temp">-</b><span>CPU temperature</span></div>
      <div class="tile"><b id="x-tcp">-</b><span>Connections: open / closing / stuck</span></div>
    </div>
    <p class="dim" id="x-note"></p>
  </section>
  <section class="card">
    <h2>Network: where the traffic comes from</h2>
    <div class="tiles">
      <div class="tile"><b id="n-noise">-</b><span>Broadcast and multicast, share of incoming packets</span></div>
      <div class="tile"><b id="n-bm">-</b><span>Broadcast / multicast per second</span></div>
      <div class="tile"><b id="n-out">-</b><span>Connections this controller opens, per minute</span></div>
      <div class="tile"><b id="n-in">-</b><span>Connections others open to it, per minute</span></div>
      <div class="tile"><b id="n-udp">-</b><span>UDP in / out per second</span></div>
      <div class="tile"><b id="n-noport">-</b><span>UDP for a port nobody uses, per second</span></div>
      <div class="tile"><b id="n-rst">-</b><span>TCP resets / retransmits per minute</span></div>
    </div>
    <p id="n-verdict"></p>
    <table id="udpp"><thead><tr><th>UDP port</th><th class="n">Sockets</th><th class="n">Waiting</th><th class="n">Dropped</th><th>Usually</th></tr></thead><tbody></tbody></table>
    <p class="dim" id="n-note"></p>
  </section>
  <section class="card">
    <h2>C-Bus network</h2>
    <div class="warn" id="bus-warn" style="display:none"></div>
    <div class="tiles" id="bus-tiles">
      <div class="tile"><b id="b-util">-</b><span>Bus utilisation, recent / average</span></div>
      <div class="tile"><b id="b-tx">-</b><span>Sent /s (attempts)</span></div>
      <div class="tile"><b id="b-rx">-</b><span>Received /s</span></div>
      <div class="tile"><b id="b-err">-</b><span>Errors /min</span></div>
      <div class="tile"><b id="b-nack">-</b><span>Not acknowledged</span></div>
    </div>
    <p class="dim" id="b-note"></p>
  </section>
  <section class="card">
    <h2>Controller scripts (each script is its own process; 100 % = one core)</h2>
    <table id="scr"><thead><tr><th>Kind</th><th class="n">No.</th><th>Script</th><th>PID(s)</th><th class="n">CPU %</th><th class="n">Memory</th><th class="n">Starts, last 5 min</th><th class="n">Writes, KB/s</th></tr></thead><tbody></tbody></table>
    <p class="dim" id="scr-note"></p>
  </section>
  <section class="card">
    <h2>Busiest processes (100 % = one core)</h2>
    <table id="top"><thead><tr><th>Process</th><th>PID</th><th class="n">CPU %</th><th></th><th class="n">Memory</th></tr></thead><tbody></tbody></table>
  </section>
  <section class="card">
    <h2>Largest in memory</h2>
    <table id="mem"><thead><tr><th>Process</th><th>PID</th><th class="n">Memory</th></tr></thead><tbody></tbody></table>
  </section>
  <section class="card">
    <h2>Who is calling the web server (connections by client address)</h2>
    <table id="webc"><thead><tr><th>Client</th><th class="n">Open now</th><th class="n">Just closed (churn)</th></tr></thead><tbody></tbody></table>
    <p class="dim" id="webc-note"></p>
  </section>
  <section class="card">
    <h2>Busiest requests in the web access log (last minute of log, grouped by client and path)</h2>
    <table id="webr"><thead><tr><th>Client and path</th><th class="n">Requests</th></tr></thead><tbody></tbody></table>
    <p class="dim" id="webr-note"></p>
  </section>
  <section class="card">
    <h2>New processes seen (newest last; a fast scan runs when 5 or more start per second)</h2>
    <table id="recent"><thead><tr><th>Time</th><th>PID</th><th>Process</th></tr></thead><tbody></tbody></table>
  </section>
  <section class="card">
    <h2>Last two hours, one line per minute</h2>
    <table id="hist"><thead><tr><th>Time</th><th class="n">Load</th><th class="n">CPU %</th><th class="n">New/s</th><th>Busiest process</th><th class="n">Free MB</th><th class="n">Writes KB/s</th><th class="n">Bus %</th></tr></thead><tbody></tbody></table>
  </section>
  <p class="dim">cbus-sysmon 0.4.0. Read only. The page reads what the monitor wrote from /proc every 5 seconds; it runs nothing on the controller. Each controller script runs as its own process, so the Controller scripts table can name it; app daemons and other Lua processes are listed by what they run.</p>
</div>
<script src="/apps/js/jquery.js.gz"></script>
<script>
(function ($) {
  'use strict';
  function esc(s) { return $('<div>').text(s == null ? '' : String(s)).html(); }
  function mb(kb) { return kb == null ? '-' : (kb >= 10240 ? Math.round(kb / 1024) + ' MB' : (kb / 1024).toFixed(1) + ' MB'); }
  function render(r) {
    if (r.error) { $('#warn').text(r.error).show(); return; }
    var s = r.snap || {};
    $('#when').text(s.time || '');
    var bad = (s.probes || []).filter(function (p) { return !p.ok; });
    if (s.ok === false) { $('#warn').text('The daemon cannot read /proc on this firmware: ' + bad.map(function (p) { return p.path + ' (' + p.err + ')'; }).join('; ')).show(); }
    else { $('#warn').hide(); }
    var l = s.load || {};
    $('#t-load').text([l.l1, l.l5, l.l15].map(function (x) { return x == null ? '-' : x; }).join(' / '));
    var c = s.cpu;
    $('#t-cpu').text(c ? c.busy + ' %' : '-');
    $('#t-iow').text(c ? c.iowait + ' %' : '-');
    var m = s.mem || {};
    $('#t-mem').text(m.avail_kb != null ? mb(m.avail_kb) + ' of ' + mb(m.total_kb) : '-');
    $('#t-proc').text(s.nproc != null ? s.nproc : '-');
    $('#t-fork').text(s.forks_per_s != null ? s.forks_per_s : '-');
    var sr = '';
    (s.scripts || []).forEach(function (e) {
      sr += '<tr><td>' + esc(e.kind) + '</td><td class="n">' + e.num + '</td><td>' + (e.name ? esc(e.name) : '<span class="dim">(name not available)</span>') + '</td><td>' + esc((e.pids || []).join(', ') || 'not running') +
        '</td><td class="n ' + (e.cpu >= 50 ? 'hot' : '') + '">' + e.cpu + '</td><td class="n">' + (e.procs ? mb(e.rss_kb) : '-') + '</td><td class="n ' + (e.starts >= 30 ? 'hot' : '') + '">' + e.starts + '</td><td class="n">' + (e.write_kbs == null ? '-' : e.write_kbs) + '</td></tr>';
    });
    $('#scr tbody').html(sr || '<tr><td colspan="8" class="dim">no script processes seen</td></tr>');
    var ss = s.scripts_src || {};
    $('#scr-note').text(ss.ok ? ('Names read from ' + ss.path + ' at ' + ss.at + ' (' + ss.count + ' scripts). Starts count new processes the monitor saw, so an event script that runs and ends within one 5 second look can be missed.')
      : ('Script names are not available: ' + (ss.err || 'not read yet') + '. Kind and number still show.'));
    // 0.5.0: system card
    var x = s.extra || null, libs = s.libs || {};
    function sum(o, k) { var t = null; if (o) { Object.keys(o).forEach(function (n) { var v = o[n][k]; if (v != null) { t = (t || 0) + v; } }); } return t; }
    function max(o, k) { var t = null; if (o) { Object.keys(o).forEach(function (n) { var v = o[n][k]; if (v != null && (t == null || v > t)) { t = v; } }); } return t; }
    if (x && !x.err) {
      var dw = sum(x.disk, 'write_kbs'), db = max(x.disk, 'busy_pct'), ni = sum(x.net, 'rx_kbs'), no = sum(x.net, 'tx_kbs');
      $('#x-dw').text(dw == null ? '-' : Math.round(dw * 10) / 10).toggleClass('hot', dw != null && dw >= 200);
      $('#x-db').text(db == null ? '-' : db + ' %').toggleClass('hot', db != null && db >= 50);
      $('#x-net').text(ni == null ? '-' : (Math.round(ni * 10) / 10) + ' / ' + (Math.round(no * 10) / 10));
      $('#x-ctx').text(x.sys && x.sys.ctxt_per_s != null ? Math.round(x.sys.ctxt_per_s) : '-');
      $('#x-dirty').text(x.mem && x.mem.dirty_kb != null ? mb((x.mem.dirty_kb || 0) + (x.mem.writeback_kb || 0)) : '-');
      $('#x-temp').text(x.temp_c != null ? x.temp_c + ' °C' + (x.freq_mhz ? ', ' + x.freq_mhz + ' MHz' : '') : '-');
      $('#x-tcp').text(x.tcp ? x.tcp.established + ' / ' + x.tcp.time_wait + ' / ' + x.tcp.close_wait : '-');
      var miss = (x.probes || []).filter(function (p) { return !p.ok; }).map(function (p) { return p.path; });
      $('#x-note').text((miss.length ? 'Not readable on this controller: ' + miss.join(', ') + '. ' : '') + 'Storage writes are the usual cause of a slow controller with a quiet CPU (logs, trend logs, the project database).');
    } else {
      $('#x-note').text(x && x.err ? 'The system readings failed: ' + x.err : 'The system readings are not available: ' + (libs.extra || 'library not loaded') + '.');
    }
    // 0.5.1: network sources card
    var f = x && x.flows ? x.flows : null;
    function r1(v) { return v == null ? '-' : (Math.round(v * 10) / 10); }
    if (f) {
      $('#n-noise').text(f.noise_pct == null ? '-' : f.noise_pct + ' %').toggleClass('hot', f.noise_pct != null && f.noise_pct >= 30);
      $('#n-bm').text(r1(f.bcast_in_pps) + ' / ' + r1(f.mcast_in_pps));
      $('#n-out').text(r1(f.tcp_out_per_min));
      $('#n-in').text(r1(f.tcp_in_per_min));
      $('#n-udp').text(r1(f.udp_in_pps) + ' / ' + r1(f.udp_out_pps));
      $('#n-noport').text(r1(f.udp_noport_pps));
      $('#n-rst').text(r1(f.tcp_resets_per_min) + ' / ' + r1(f.tcp_retrans_per_min));
      var v = [];
      if (f.noise_pct != null && f.noise_pct >= 30) { v.push('A large share of what arrives is broadcast or multicast sent to every device. A separate VLAN, or multicast filtering (IGMP snooping) on the switch, would remove it.'); }
      else if (f.noise_pct != null) { v.push('Broadcast and multicast are a small part of the traffic (' + f.noise_pct + ' %): a VLAN would not change the load.'); }
      if (f.tcp_out_per_min != null && f.tcp_in_per_min != null) {
        if (f.tcp_out_per_min > 3 * Math.max(1, f.tcp_in_per_min)) { v.push('Most connections are opened by this controller (its own scripts and apps polling devices), so network separation would not reduce them.'); }
        else if (f.tcp_in_per_min > 3 * Math.max(1, f.tcp_out_per_min)) { v.push('Most connections are opened by other devices to this controller (browsers, dashboards, other systems).'); }
      }
      $('#n-verdict').text(v.join(' ')).css({ 'font-size': '14px', 'margin': '8px 0' });
    } else {
      $('#n-verdict').text('');
    }
    var ud = (x && x.udp_ports) || [], known = { 1900: 'SSDP (device discovery, Sonos, UPnP)', 5353: 'mDNS (device discovery)', 68: 'DHCP', 67: 'DHCP server', 123: 'NTP time', 137: 'NetBIOS', 138: 'NetBIOS', 5355: 'LLMNR', 161: 'SNMP', 53: 'DNS' };
    var up = '';
    ud.slice(0, 8).forEach(function (e) { up += '<tr><td>' + e.port + '</td><td class="n">' + e.sockets + '</td><td class="n">' + e.rx_queue + '</td><td class="n ' + (e.drops > 0 ? 'hot' : '') + '">' + e.drops + '</td><td>' + esc(known[e.port] || '') + '</td></tr>'; });
    $('#udpp tbody').html(up || '<tr><td colspan="5" class="dim">none</td></tr>');
    $('#n-note').text(f ? 'Measured on this controller only: it sees the traffic that reaches it, not the rest of the network. Broadcast and multicast are counted whether or not the controller wants them.' : 'The network readings are not available on this controller (the kernel files were not readable).');

    // 0.5.0: C-Bus network card
    var b = s.cbus || null;
    if (b && b.ok) {
      $('#b-util').text((b.util_recent_pct == null ? '-' : b.util_recent_pct + ' %') + ' / ' + (b.util_avg_pct == null ? '-' : b.util_avg_pct + ' %'));
      var rt = b.rates || {};
      $('#b-tx').text(rt.tx_per_s == null ? '-' : rt.tx_per_s);
      $('#b-rx').text(rt.rx_per_s == null ? '-' : rt.rx_per_s);
      $('#b-err').text(rt.errors_per_min == null ? '-' : rt.errors_per_min);
      $('#b-nack').text(b.tx && b.tx.attempts ? Math.round((b.tx.nack || 0) / b.tx.attempts * 1000) / 10 + ' %' : '-');
      var bw = b.warnings || [];
      if (bw.length) { $('#bus-warn').text(bw.join(' ')).show(); } else { $('#bus-warn').hide(); }
      $('#bus-tiles').toggle(!!b.online);
      $('#b-note').text('Status: ' + (b.state || '-') + (b.unit_address != null ? ', unit address ' + b.unit_address : '') + (b.ncc && b.ncc.firmware ? ', interface firmware ' + b.ncc.firmware : '') + '. Read from ' + b.path + '.');
    } else {
      $('#bus-warn').hide(); $('#bus-tiles').hide();
      $('#b-note').text(b ? ('C-Bus statistics are not available: ' + b.err + '.') : ('The C-Bus reading is not available: ' + (libs.cbus || 'library not loaded') + '.'));
    }

    var rows = '';
    (s.top || []).forEach(function (p) {
      var w = Math.min(100, p.cpu);
      rows += '<tr><td>' + esc(p.name) + '</td><td>' + p.pid + '</td><td class="n ' + (p.cpu >= 50 ? 'hot' : '') + '">' + p.cpu + '</td>' +
        '<td><span class="bar"><i style="width:' + w + '%"></i></span></td><td class="n">' + mb(p.rss_kb) + '</td></tr>';
    });
    $('#top tbody').html(rows);
    var mrows = '';
    (s.topmem || []).forEach(function (p) { mrows += '<tr><td>' + esc(p.name) + '</td><td>' + p.pid + '</td><td class="n">' + mb(p.rss_kb) + '</td></tr>'; });
    $('#mem tbody').html(mrows);
    var h = '';
    (r.hist || []).slice().reverse().forEach(function (e) {
      h += '<tr><td>' + esc(e.t) + '</td><td class="n">' + (e.load == null ? '-' : e.load) + '</td><td class="n">' + (e.busy == null ? '-' : e.busy) + '</td><td class="n">' + (e.forks == null ? '-' : e.forks) + '</td><td>' + esc(e.top) + '</td><td class="n">' + (e.free_mb == null ? '-' : e.free_mb) + '</td><td class="n">' + (e.disk_w_kbs == null ? '-' : e.disk_w_kbs) + '</td><td class="n">' + (e.bus_pct == null ? '-' : e.bus_pct) + '</td></tr>';
    });
    $('#hist tbody').html(h);
    var wc = '';
    (s.web_clients || []).forEach(function (w) { wc += '<tr><td>' + esc(w.ip) + '</td><td class="n">' + w.est + '</td><td class="n">' + w.wait + '</td></tr>'; });
    $('#webc tbody').html(wc || '<tr><td colspan="3" class="dim">none</td></tr>');
    $('#webc-note').text(s.web_clients_err || 'An address with many open connections is a browser or app holding the dashboard open (each page opens a live socket).');
    var wr = '', q = s.web_requests || {};
    (q.list || []).forEach(function (w) { wr += '<tr><td>' + esc(w.who) + '</td><td class="n">' + w.n + '</td></tr>'; });
    $('#webr tbody').html(wr || '<tr><td colspan="2" class="dim">none</td></tr>');
    $('#webr-note').text(q.err ? q.err : (q.path ? ('Read from ' + q.path + ' at ' + q.at + ' (' + q.total + ' requests in the tail).') : 'The access log is read once a minute.'));
    var rr = '';
    (s.recent || []).slice(-25).forEach(function (p) { rr += '<tr><td>' + esc(p.t) + '</td><td>' + p.pid + '</td><td>' + esc(p.cmd || p.name) + '</td></tr>'; });
    $('#recent tbody').html(rr || '<tr><td colspan="3" class="dim">none yet</td></tr>');
  }
  function poll() {
    $.ajax({ url: 'api.lp', dataType: 'json', cache: false })
      .done(render)
      .fail(function (x) { $('#warn').text('api.lp answered HTTP ' + (x && x.status) + (x && x.responseText ? ': ' + String(x.responseText).slice(0, 200) : '')).show(); })
      .always(function () { setTimeout(poll, 5000); });
  }
  poll();
})(jQuery);
</script>
</body>
</html>
