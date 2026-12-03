local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
local dir = source:match("^(.+)/[^/]+$") or "."
local local_server = dofile(dir .. "/../shared/local_server.lua")
local open_local_tab = dofile(dir .. "/../shared/local_tab.lua")
local windows = local_server.windows

local function config_words(text)
  local words, i = {}, 1
  while i <= #text do
    local char = text:sub(i, i)
    if char == "#" then break end
    if not char:match("%s") then
      local word, quote = {}, nil
      while i <= #text do
        char = text:sub(i, i)
        if not quote and char:match("%s") then break end
        local next_char = text:sub(i + 1, i + 1)
        if char == "\\" and (next_char == '"' or next_char == "'" or next_char:match("%s")) then
          word[#word + 1] = next_char
          i = i + 1
        elseif char == quote then
          quote = nil
        elseif not quote and (char == '"' or char == "'") then
          quote = char
        else
          word[#word + 1] = char
        end
        i = i + 1
      end
      if quote then return {} end
      words[#words + 1] = table.concat(word)
    end
    i = i + 1
  end
  return words
end

local function expand_glob(pattern)
  local result
  if windows then
    -- Pass config text as data, not as part of the PowerShell command.
    local err
    result, err = local_server.run({ "powershell.exe", "-NoProfile", "-NonInteractive", "-Command", [[
      [Console]::InputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
      $pattern = [Console]::ReadLine()
      Get-ChildItem -Path $pattern -File -Force -ErrorAction SilentlyContinue |
        ForEach-Object { [Console]::WriteLine($_.FullName) }
    ]] }, { stdin = pattern .. "\n", timeout = 2 })
    if not result then error("Cannot expand SSH Include: " .. err) end
  else
    result = rex.exec({ "sh", "-c", 'IFS=; for f in $1; do [ ! -f "$f" ] || printf "%s\\n" "$f"; done', "sh", pattern }, { timeout = 2 })
  end
  return result and result.code == 0 and result.stdout or ""
end

local function ssh_hosts(home)
  if windows then home = home:gsub("\\", "/") end
  home = home:gsub("/+$", "")
  local hosts, seen_files = {}, {}
  local ssh_dir = home .. "/.ssh/"

  local function read_config(path, depth)
    if windows then path = path:gsub("\\", "/") end
    local key = windows and path:lower() or path
    if depth > 8 or seen_files[key] then return end
    seen_files[key] = true
    local file = io.open(path, "r")
    if not file then return end

    for line in file:lines() do
      local directive, values = line:match("^%s*(%a+)[%s=]+(.*)$")
      directive = directive and directive:lower()
      if directive == "host" then
        for _, alias in ipairs(config_words(values)) do
          if alias:match("^[%w_][%w_.-]*$") then hosts[alias] = true end
        end
      elseif directive == "include" then
        for _, pattern in ipairs(config_words(values)) do
          if pattern ~= "" and not pattern:find("%c") then
            if windows then pattern = pattern:gsub("\\", "/") end
            if pattern:sub(1, 2) == "~/" then
              pattern = home .. pattern:sub(2)
            elseif pattern:sub(1, 1) ~= "/" and not (windows and pattern:match("^%a:/")) then
              pattern = ssh_dir .. pattern
            end
            if pattern:find("[%*%?%[]") then
              for match in expand_glob(pattern):gmatch("[^\r\n]+") do read_config(match, depth + 1) end
            else
              read_config(pattern, depth + 1)
            end
          end
        end
      end
    end
    file:close()
  end

  read_config(ssh_dir .. "config", 0)
  local items = {}
  for alias in pairs(hosts) do items[#items + 1] = alias end
  table.sort(items)
  for i = #items, 2001, -1 do items[i] = nil end
  return items
end

local function ssh_items(aliases)
  if windows then return aliases end
  -- Resolve in parallel with one deadline so slow DNS cannot hold up the picker.
  local result = rex.exec({ "/usr/bin/xargs", "-P", "8", "-n", "1", "/bin/sh", "-c", [[
    alias=$1
    config=$(/usr/bin/ssh -G -- "$alias" 2>/dev/null) || exit 0
    host=$(printf '%s\n' "$config" | /usr/bin/awk '$1 == "hostname" { print $2; exit }')
    [ -n "$host" ] || exit 0
    case "$host" in
      *:* ) address=$host ;;
      *[!0-9.]* )
        family=$(printf '%s\n' "$config" | /usr/bin/awk '$1 == "addressfamily" { print $2; exit }')
        address=$(/usr/bin/dscacheutil -q host -a name "$host" | /usr/bin/awk -v family="$family" '
          $1 == "ip_address:" && !v4 { v4 = $2 }
          $1 == "ipv6_address:" && !v6 { v6 = $2 }
          END {
            if (family == "inet6") print v6
            else if (family == "inet" || v4) print v4
            else print v6
          }') ;;
      * ) address=$host ;;
    esac
    printf '%s\t%s\n' "$alias" "${address:-$host}"
  ]], "sh" }, { stdin = table.concat(aliases, "\n") .. "\n", timeout = 5 })

  local subtitles = {}
  for alias, subtitle in (result and result.stdout or ""):gmatch("([^\t\r\n]+)\t([^\r\n]+)") do
    subtitles[alias] = subtitle
  end
  local items = {}
  for i, alias in ipairs(aliases) do
    items[i] = { id = alias, title = alias, subtitle = subtitles[alias] }
  end
  return items
end

rex.action{
  name = "ssh_host_picker",
  title = "Connect SSH...",
  keywords = "ssh connect host",
  run = function(ctx)
    local aliases = ssh_hosts(assert(local_server.home, windows and "USERPROFILE is not set" or "HOME is not set"))
    if #aliases == 0 then error("No SSH host aliases found in ~/.ssh/config") end

    local host, why = rex.ui.pick{
      title = "Host",
      placeholder = "Filter SSH hosts",
      items = ssh_items(aliases),
    }
    if not host then
      if why and why ~= "cancelled" then error("SSH picker: " .. why) end
      return
    end

    for _, alias in ipairs(aliases) do
      if host == alias then
        open_local_tab(ctx, host, { windows and "ssh.exe" or "ssh", "--", host })
        return
      end
    end
    error("Invalid SSH host selection")
  end,
}
