local function getenv(name)
  local value = os.getenv(name)
  return value ~= "" and value or nil
end

local windows = package.config:sub(1, 1) == "\\" or getenv("OS") == "Windows_NT"
local home = windows and getenv("USERPROFILE") or getenv("HOME")
local run_windows
if windows then
  local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
  local dir = source:match("^(.+)/[^/]+$") or "."
  run_windows = dofile(dir .. "/windows_exec.lua")
end

local function run(argv, opts)
  if run_windows then return run_windows(argv, opts) end
  return rex.exec(argv, opts)
end

local function output(argv)
  local result, err = run(argv, { timeout = 2 })
  if windows and not result then error(err) end
  if result and result.code == 0 then return result.stdout:match("^%s*(.-)%s*$") end
end

local function readable(path)
  local file = io.open(path, "rb")
  if not file then return false end
  file:close()
  return true
end

local function local_endpoint()
  local override = getenv("REX_ACTIONS_LOCAL_ENDPOINT")
  if override then
    if not override:match("^unix:///") and not override:match("^npipe:////%./pipe/[^/\\]+$") then
      error("REX_ACTIONS_LOCAL_ENDPOINT must be a local Unix socket or Windows named pipe URL")
    end
    return override
  end

  local runtime = getenv("REX_RUNTIME_DIR")
  if windows then
    if runtime then error("Set REX_ACTIONS_LOCAL_ENDPOINT for a custom Windows Rex runtime directory") end
    local user = output({ "whoami.exe", "/user", "/fo", "csv", "/nh" })
    local sid = user and user:match('"(S%-%d+[%d%-]+)"$')
    if not sid then error("Could not determine the current Windows account's SID") end
    return "npipe:////./pipe/rex-" .. sid
  end

  if not runtime then
    if output({ "uname", "-s" }) == "Darwin" then
      runtime = assert(home, "HOME is not set") .. "/Library/Application Support/rex"
    else
      local xdg = getenv("XDG_RUNTIME_DIR")
      local uid = not xdg and output({ "id", "-u" })
      local dir = uid and uid:match("^%d+$") and "/run/user/" .. uid
      if xdg then
        runtime = xdg .. "/rex"
      elseif dir and readable(dir) then
        runtime = dir .. "/rex"
      else
        local state = getenv("XDG_STATE_HOME") or (assert(home, "HOME is not set") .. "/.local/state")
        runtime = state .. "/rex/run"
      end
    end
  end

  local socket = (runtime:gsub("/+$", "") .. "/server.sock"):gsub("[^%w%-%._~/]", function(c)
    return string.format("%%%02X", c:byte())
  end)
  return "unix://" .. socket
end

local function connect()
  local endpoint = local_endpoint()
  local cli = "rex"
  if windows then
    if output({ "rex.exe", "version" }) then
      cli = "rex.exe"
    elseif output({ "rex-server.exe", "version" }) then
      cli = "rex-server.exe"
    else
      error("Could not find the Rex CLI. Put rex.exe or rex-server.exe on PATH.")
    end
  elseif home then
    -- The Mac app may run with a PATH that does not include the user's Rex installation.
    local path = home .. "/.local/bin/rex"
    if readable(path) then cli = path end
  end

  return function(method, args)
    -- Never let an inherited Rex server or home selection route these calls to another machine.
    local result, err = run({
      cli, "-S", endpoint, "--autostart=false", "--color", "never", "--timeout", "5s",
      "api", "call", method, "-",
    }, {
      stdin = args and assert(rex.json.encode(args)) or "{}",
      env = { REX_SERVER = false, REX_SESSION = false, REX_BLOCK = false },
      timeout = 6,
    })
    if not result then error("Local Rex: " .. err) end
    if result.code ~= 0 then
      local detail = result.stderr:gsub("%s+$", "")
      error("Local Rex " .. method .. ": " .. (detail ~= "" and detail or "exit code " .. result.code))
    end
    return assert(rex.json.decode(result.stdout))
  end
end

return { connect = connect, windows = windows, home = home, run = run }
