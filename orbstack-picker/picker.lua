-- Rex actions may run without /usr/local/bin in PATH.
local docker = "/usr/local/bin/docker"
local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
local dir = source:match("^(.+)/[^/]+$") or "."
local local_server = dofile(dir .. "/../shared/local_server.lua")
local open_local_tab = dofile(dir .. "/../shared/local_tab.lua")
local exec_input = dofile(dir .. "/../shared/exec_input.lua")
local terminal = "com.superlogical.terminal"

rex.action{
  name = "orbstack_container_picker",
  title = "OrbStack: Open Container Shell…",
  keywords = "docker orbstack container exec sh shell",
  run = function(ctx)
    local result, err = rex.exec({
      docker, "--context", "orbstack", "ps", "--no-trunc", "--format", "{{.ID}}\t{{.Names}}\t{{.Image}}",
    }, { timeout = 5 })
    if not result then error("Cannot list OrbStack containers: " .. err) end
    if result.code ~= 0 then
      local detail = result.stderr:gsub("%s+$", "")
      error("Cannot list OrbStack containers: " .. (detail ~= "" and detail or "Docker exited with code " .. result.code))
    end

    local items, names = {}, {}
    for id, name, image in result.stdout:gmatch("(%x+)\t([^\t\r\n]+)\t([^\r\n]+)") do
      items[#items + 1] = { id = id, title = name, subtitle = image }
      names[id] = name
    end
    if #items == 0 then error("No running OrbStack containers") end
    table.sort(items, function(a, b) return a.title < b.title end)
    for i = #items, 2001, -1 do
      names[items[i].id] = nil
      items[i] = nil
    end

    local id, why = rex.ui.pick{
      title = "Container",
      placeholder = "Filter running containers",
      items = items,
    }
    if not id then
      if why and why ~= "cancelled" then error("OrbStack picker: " .. why) end
      return
    end

    if not names[id] then error("Invalid OrbStack container selection") end
    local text, interactive = exec_input.prompt()
    if not text then return end
    local target = ctx.session_id and ctx.block_id
      and rex.session.describe_block{ session_id = ctx.session_id, block_id = ctx.block_id }
    local block = target and target.block
    local local_pane = block and block.creator_name == terminal and block.host_id
      and block.host_id == local_server.connect()("server.status").host_id
    if not interactive then
      local args = { docker, "--context", "orbstack", "exec", id, "sh", "-c", text }
      if not local_pane then
        return open_local_tab(ctx, names[id], nil, nil, exec_input.command_line(args, "bash"))
      end
      local pane = { session_id = ctx.session_id, block_id = ctx.block_id }
      local info = rex.block.call(terminal, "process", pane)
      local shell = info and info.foreground and info.foreground.name
      if not exec_input.supports_insert(shell) then error("Focus a local shell prompt before inserting a command") end
      pane.data = exec_input.command_line(args, shell)
      local _, err = rex.block.call(terminal, "write", pane)
      if err then error("Cannot insert OrbStack command: " .. err) end
      return
    end

    -- Rex can prefix argv[0] with "-"; the OrbStack launcher rejects "-docker".
    local command = { "/bin/sh", "-c", 'exec "$@"', "sh", docker, "--context", "orbstack", "exec", "-it", id, text }
    if not local_pane then return open_local_tab(ctx, names[id], command) end

    local split, split_err = rex.session.new_split{
      session_id = ctx.session_id, anchor_id = ctx.block_id, direction = "vertical", side = "after",
      focus = not ctx.client_id,
      layout = rex.layout.block{
        flavor = terminal .. ".shell", label = names[id],
        options = { shell = "none", command = command },
      },
    }
    if not split then error("Cannot open OrbStack shell: " .. split_err) end
    -- Keep the anchor focused until the app can move keyboard focus out of the picker.
    if ctx.client_id then
      rex.client.queue("pane.focus", { direction = "down", wrap = false })
    end
  end,
}
