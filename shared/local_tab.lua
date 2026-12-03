local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
local dir = source:match("^(.+)/[^/]+$") or "."
local local_server = dofile(dir .. "/local_server.lua")

local function select_tab(ctx, session_id, window_id)
  if ctx.client_id then
    rex.client.queue("session.select", { session_id = session_id, window_id = window_id })
  end
end

return function(ctx, label, command, cwd, initial_input)
  local tab = {
    window_label = label,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = { shell = initial_input and "/bin/bash" or "none", command = command, cwd = cwd, initial_input = initial_input },
    },
  }
  local override = os.getenv("REX_ACTIONS_LOCAL_ENDPOINT")
  -- A palette or key action with no server override already targets the config server.
  -- On Windows, create the tab there without spawning a chain of console programs.
  if local_server.windows and ctx.session_id and (not ctx.server or ctx.server == "")
    and (ctx.origin == "palette" or ctx.origin == "key") and (not override or override == "") then
    tab.session_id = ctx.session_id
    tab.focus = true
    local window, err = rex.session.new_window(tab)
    if not window then error("Cannot open local Rex tab: " .. err) end
    if ctx.client_id then
      -- Windows can leave the old tab selected even after session.select by window ID.
      local view = rex.session.view{ session_id = ctx.session_id }
      for index, entry in ipairs(view and view.windows or {}) do
        if entry.window_id == window.window_id then
          local args = { index = index }
          -- The app may receive the action before it sees the new tab in its view.
          for _ = 1, 5 do
            local selected = rex.call("client.perform", {
              client_id = ctx.client_id, session_id = ctx.session_id,
              action = "client.tab.goto", args = args, origin = ctx.origin, timeout_ms = 150,
            })
            if selected then return end
          end
          rex.client.queue("client.tab.goto", args)
          return
        end
      end
      select_tab(ctx, ctx.session_id, window.window_id)
    end
    return
  end

  local local_call = local_server.connect()
  local session_id
  for _, session in ipairs(local_call("session.list").sessions or {}) do
    if session.session_id == ctx.session_id then
      session_id = session.session_id
      break
    elseif session.label == "Connections" and not session_id then
      session_id = session.session_id
    end
  end

  local window_id
  if session_id then
    tab.session_id = session_id
    tab.focus = true
    window_id = local_call("session.new_window", tab).window_id
  else
    local session = local_call("session.create", { label = "Connections", initial_windows = { tab } })
    session_id = session.session_id
    window_id = session.initial_windows[1].window_id
  end

  select_tab(ctx, session_id, window_id)
end
