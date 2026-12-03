local windows = package.config:sub(1, 1) == "\\" or os.getenv("OS") == "Windows_NT"
local zed = windows and "zed.exe" or "/Applications/Zed.app/Contents/MacOS/cli"
local run_windows
if windows then
  local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
  local dir = source:match("^(.+)/[^/]+$") or "."
  run_windows = dofile(dir .. "/../shared/windows_exec.lua")
end

local workspace_query = [[
  SELECT w.workspace_id, w.paths, w.paths_order, r.host, r.port, r.user AS username
  FROM workspaces AS w LEFT JOIN remote_connections AS r ON r.id = w.remote_connection_id
  WHERE w.paths <> '' AND (w.remote_connection_id IS NULL OR (r.kind = 'ssh' AND r.host <> ''))
  ORDER BY w.timestamp DESC, w.workspace_id DESC LIMIT 2000;
]]

-- A current SQLite may not be on PATH on Windows. Use Python's bundled SQLite.
local read_windows = [[
import json, pathlib, sqlite3, sys, urllib.parse

if sqlite3.sqlite_version_info < (3, 37, 0):
    raise SystemExit("Python must include SQLite 3.37 or newer to read Zed's history.")
path = pathlib.Path(sys.argv[1]).absolute()
unc = path.as_posix()
# Use an empty URI authority for UNC shares; SQLite rejects a server as authority.
uri = "file://" + urllib.parse.quote(unc, safe="/:") if unc.startswith("//") else path.as_uri()
with sqlite3.connect(uri + "?mode=ro", uri=True, timeout=2) as db:
    db.row_factory = sqlite3.Row
    print(json.dumps([dict(row) for row in db.execute(sys.argv[2])]))
]]

local function run_local(argv, context, timeout, run)
  local result, err = (run or rex.exec)(argv, { timeout = timeout or 5 })
  if not result then error(context .. ": " .. err) end
  if result.code ~= 0 then
    local detail = result.stderr:gsub("%s+$", "")
    error(context .. ": " .. (detail ~= "" and detail or "exit code " .. result.code))
  end
  return result.stdout
end

local function read_workspaces()
  local output
  if windows then
    local data = assert(os.getenv("LOCALAPPDATA"), "LOCALAPPDATA is not set")
    output = run_local({ "pythonw.exe", "-I", "-c", read_windows,
      data .. "\\Zed\\db\\0-stable\\db.sqlite", workspace_query,
    }, "Cannot read Zed's workspace history (Windows requires pythonw.exe on PATH)")
  else
    local home = assert(os.getenv("HOME"), "HOME is not set")
    output = run_local({ "/usr/bin/sqlite3", "-readonly", "-json",
      home .. "/Library/Application Support/Zed/db/0-stable/db.sqlite", workspace_query,
    }, "Cannot read Zed's workspace history")
  end
  return output:match("%S") and assert(rex.json.decode(output)) or {}
end

local function ordered_roots(workspace)
  local roots, ordered, seen = {}, {}, {}
  for path in workspace.paths:gmatch("[^\n]+") do roots[#roots + 1] = path end
  for index in (workspace.paths_order or ""):gmatch("%d+") do
    local i = tonumber(index) + 1
    if roots[i] and not seen[i] then
      ordered[#ordered + 1] = roots[i]
      seen[i] = true
    end
  end
  for i, path in ipairs(roots) do
    if not seen[i] then ordered[#ordered + 1] = path end
  end
  return ordered
end

local function encode(value, keep_slashes)
  local pattern = keep_slashes and "[^%w%-%._~/]" or "[^%w%-%._~]"
  return (value:gsub(pattern, function(c) return string.format("%%%02X", c:byte()) end))
end

local function authority(workspace)
  local host = workspace.host
  if host:find(":", 1, true) then
    if not host:match("^%[?[%x:.]+%]?$") then error("Invalid IPv6 host in Zed history") end
    if host:sub(1, 1) ~= "[" then host = "[" .. host .. "]" end
  elseif not host:match("^[%w_.%-]+$") then
    error("Invalid SSH host in Zed history")
  end
  local user = workspace.username
  return (user and user ~= "" and encode(user) .. "@" or "") .. host
    .. (workspace.port and ":" .. workspace.port or "")
end

rex.action{
  name = "zed_remote_project_picker",
  title = "Zed: Open Project…",
  keywords = "zed editor local remote ssh workspace recent project code <",
  run = function()
    -- Use the local database and app, not the server that owns the focused pane.
    local items, choices = {}, {}
    for _, workspace in ipairs(read_workspaces()) do
      local roots = ordered_roots(workspace)
      if #roots > 0 then
        local id = tostring(workspace.workspace_id)
        local display_path = windows and not workspace.host and roots[1]:gsub("\\", "/") or roots[1]
        local title = display_path:match("([^/]+)/?$") or roots[1]
        if #roots > 1 then title = title .. " +" .. (#roots - 1) .. " folders" end
        local host = workspace.host or (windows and "This PC" or "This Mac")
        items[#items + 1] = { id = id, title = title, subtitle = host .. " · " .. roots[1] }
        choices[id] = { workspace = workspace, roots = roots }
      end
    end
    if #items == 0 then error("No saved local or SSH workspaces found in Zed") end

    local id, why = rex.ui.pick{
      title = "Zed Project",
      placeholder = "Filter saved workspaces",
      items = items,
    }
    if not id then
      if why and why ~= "cancelled" then error("Zed picker: " .. why) end
      return
    end

    local choice = assert(choices[id], "Invalid Zed workspace selection")
    local prefix = choice.workspace.host and "ssh://" .. authority(choice.workspace)
    local argv = { zed, "--" }
    -- Pass all saved roots together so Zed can match the existing workspace.
    for _, path in ipairs(choice.roots) do
      if prefix then
        path = prefix .. (path:sub(1, 1) == "/" and "" or "/") .. encode(path, true)
      end
      argv[#argv + 1] = path
    end
    local context = windows and "Cannot open the workspace in Zed (check that Zed's CLI is on PATH)"
      or "Cannot open the workspace in Zed"
    run_local(argv, context, windows and 15 or nil, run_windows)
  end,
}
