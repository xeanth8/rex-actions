local terminal = "com.superlogical.terminal"
local activate = {
  sh = "activate", bash = "activate", zsh = "activate", dash = "activate",
  ash = "activate", ksh = "activate", fish = "activate.fish",
}

local function terminal_call(ctx, method, args)
  args = args or {}
  args.block_id = ctx.block_id
  local result, err = rex.block.call(terminal, method, args)
  if err then error("Python venv picker: " .. err) end
  return result
end

local function focused_shell(ctx)
  local info = terminal_call(ctx, "process")
  local shell = info and info.foreground
  if not shell or not activate[shell.name] then
    error("Focus a supported shell prompt. Plain SSH panes are not supported.")
  end
  if not shell.cwd or shell.cwd:sub(1, 1) ~= "/" then
    error("Cannot determine the focused shell's working directory")
  end
  return shell
end

local function join(dir, name)
  return (dir == "/" and "" or dir) .. "/" .. name
end

local function find_venvs(ctx, shell)
  local cwd = shell.cwd:gsub("/+$", "")
  if cwd == "" then cwd = "/" end
  local listing = terminal_call(ctx, "list_dir", { path = cwd })
  if listing.status ~= "ok" then error("Cannot read " .. cwd .. ": " .. listing.status) end

  local items = {}
  local script = activate[shell.name]
  local function check(dir)
    if dir:find("%c") or #items >= 2000 then return end
    local bin = join(dir, "bin")
    local result = terminal_call(ctx, "list_dir", { path = bin, files = true, prefix = script })
    if result.status ~= "ok" then return end
    for _, entry in ipairs(result.entries or {}) do
      if entry.file and entry.name == script then
        items[#items + 1] = { id = join(bin, script), title = dir:match("[^/]+$") or dir, subtitle = dir }
        return
      end
    end
  end

  check(cwd)
  if cwd ~= "/" then
    local parent = cwd:match("^(.*)/[^/]+$")
    check(parent == "" and "/" or parent)
  end
  local children = listing.entries or {}
  table.sort(children, function(a, b) return a.name < b.name end)
  for _, entry in ipairs(children) do check(join(cwd, entry.name)) end
  return items
end

local function quote(path, shell)
  if shell == "fish" then
    return "'" .. path:gsub("[\\']", "\\%0") .. "'"
  end
  return "'" .. path:gsub("'", "'\\''") .. "'"
end

rex.action{
  name = "python_venv_picker",
  title = "Python: Activate Virtual Environment…",
  keywords = "python venv virtualenv activate environment",
  run = function(ctx)
    if not ctx.block_id then error("Focus a terminal first") end
    local shell = focused_shell(ctx)
    local items = find_venvs(ctx, shell)
    if #items == 0 then error("No Python virtual environment found here, one level up, or one level down") end

    local path, why = rex.ui.pick{
      title = "virtualenv",
      placeholder = "Filter nearby virtual environments",
      items = items,
    }
    if not path then
      if why and why ~= "cancelled" then error("Python venv picker: " .. why) end
      return
    end

    local current = focused_shell(ctx)
    if current.pid ~= shell.pid or current.name ~= shell.name or current.cwd ~= shell.cwd then
      error("The terminal's shell or working directory changed. Run the picker again.")
    end
    local command = (shell.name == "fish" and "source " or ". ") .. quote(path, shell.name)
    terminal_call(ctx, "write", { data = command })
  end,
}
