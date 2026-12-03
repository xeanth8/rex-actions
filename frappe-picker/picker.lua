
local terminal = "com.superlogical.terminal"
local shells = { sh = true, bash = true, zsh = true, fish = true, dash = true, ash = true, ksh = true }

local function require_unix_host(ctx)
  local message = "Frappe picker requires a terminal on a Linux or macOS Rex host."
  local version = rex.call("server.version", {})
  local platform = version and version.platform
  if type(platform) ~= "string" or not (platform:match("^linux_") or platform:match("^darwin_")) then
    error(message)
  end

  local pane = rex.session.describe_block{ session_id = ctx.session_id, block_id = ctx.block_id }
  local block = pane and pane.block
  local server = rex.call("server.status", {})
  if not block or block.creator_name ~= terminal or type(block.host_id) ~= "string"
    or block.host_id == "" or not server or server.host_id ~= block.host_id then
    error(message .. " Could not verify the focused terminal's host.")
  end

end

local function terminal_call(ctx, method, args)
  args = args or {}
  args.session_id = ctx.session_id
  args.block_id = ctx.block_id
  local result, err = rex.block.call(terminal, method, args)
  if err then error("Frappe picker: " .. err) end
  return result
end

local function foreground_shell(ctx)
  local info = terminal_call(ctx, "process")
  local process = info and info.foreground
  if not process or not shells[process.name] then
    error("Focus a shell prompt in a Frappe bench directory. Plain SSH panes are not supported.")
  end
  return process
end

local function find_bench(ctx, cwd)
  if not cwd or cwd:sub(1, 1) ~= "/" then
    error("Cannot determine the focused shell's working directory")
  end
  local dir = cwd
  while true do
    local path = (dir == "/" and "" or dir) .. "/sites"
    local root = terminal_call(ctx, "list_dir", { path = path })
    if root.status == "ok" then return root end
    if root.status ~= "missing" and root.status ~= "not_dir" then
      error("Cannot read " .. path .. ": " .. root.status)
    end
    if dir == "/" then break end
    dir = dir:match("^(.*)/[^/]+/?$") or ""
    if dir == "" then dir = "/" end
  end
  error("No Frappe bench with a sites/ directory found at or above " .. cwd)
end

local function pane_sites(ctx, root)
  local sites = {}
  for _, entry in ipairs(root.entries or {}) do
    if not entry.name:find("%c") then
      local site = terminal_call(ctx, "list_dir", {
        path = root.path .. "/" .. entry.name, files = true, prefix = "site_config.json",
      })
      for _, file in ipairs(site.entries or {}) do
        if file.file and file.name == "site_config.json" then
          sites[#sites + 1] = entry.name
          break
        end
      end
    end
  end
  if #sites == 0 then error("No configured Frappe sites in " .. root.path) end
  table.sort(sites)
  for i = #sites, 2001, -1 do sites[i] = nil end
  return sites
end

local function shell_quote(text)
  if text:find("%c") then error("Cannot insert a path containing control characters") end
  return "'" .. text:gsub("'", "'\\''") .. "'"
end

local function pick_site(ctx, command, title)
  if not ctx.session_id or not ctx.block_id then error("Focus a terminal in a Frappe bench directory first") end
  require_unix_host(ctx)
  local shell = foreground_shell(ctx)
  local root = find_bench(ctx, shell.cwd)
  local site, why = rex.ui.pick{
    title = "Open " .. title .. " for",
    placeholder = "Filter sites in this bench",
    items = pane_sites(ctx, root),
  }
  if not site then
    if why and why ~= "cancelled" then error("Frappe picker: " .. why) end
    return
  end

  local current = foreground_shell(ctx)
  if current.pid ~= shell.pid or current.cwd ~= shell.cwd then
    error("The terminal's shell or working directory changed. Run the picker again.")
  end
  local data = "bench --site " .. shell_quote(site) .. " " .. command

  -- Leave the command editable at the prompt rather than submitting it.
  terminal_call(ctx, "write", { data = data })
end

local function register(command, title)
  rex.action{
    name = "frappe_" .. command,
    title = "Frappe: Open " .. title .. "…",
    description = "Choose a site in a bench on a Linux or macOS Rex host.",
    keywords = "frappe bench site " .. command,
    run = function(ctx) pick_site(ctx, command, title) end,
  }
end

register("console", "Console")
register("mariadb", "MariaDB")
