<?
--[[
  cbus-sysmon api.lp  VERSION 0.4.0 (2026-12-30)
  Returns the daemon's snapshot (including snap.scripts, one entry per controller script, and snap.scripts_src, where the names came from) and history as JSON. Read only. Every failure is answered as JSON with an "error" field (never a 500).
]]
local okj, json = pcall(require, "json")
pcall(require, "apps")
local function out(t)
  if okj then write(json.encode(t)) else write('{"error":"json library missing"}') end
end
if type(storage) ~= "table" or type(storage.get) ~= "function" then
  out({ error = "storage is not available in this page (require('apps') did not provide it)" })
else
  local ok, snap = pcall(storage.get, "app:cbus-sysmon:snap")
  local okh, hist = pcall(storage.get, "app:cbus-sysmon:hist")
  if not ok then out({ error = "storage.get failed: " .. tostring(snap) })
  elseif not snap or snap == "" then out({ error = "the monitor has not written a snapshot yet (is cbus-sysmon running?)" })
  else
    -- the snapshot is already JSON text; pass it through with the history beside it
    write('{"snap":' .. snap .. ',"hist":' .. ((okh and hist and hist ~= "") and hist or "[]") .. '}')
  end
end
?>
