local terminal = "com.superlogical.terminal.shell"

return function(session_id, label, options, collect)
  -- Floating panes cannot start minimized and can flash on slow remotes.
  local window, err = rex.session.new_window{
    session_id = session_id,
    window_label = label,
    focus = false,
    layout = rex.layout.block{ flavor = terminal, options = options },
  }
  if not window then error("Cannot start " .. label .. ": " .. tostring(err)) end

  local ok, result = pcall(function()
    local block_id = assert(window.block_ids and window.block_ids[1], "Lookup terminal was not created")
    return collect(block_id)
  end)
  local _, close_err = rex.session.close_window{ session_id = session_id, window_id = window.window_id }
  if not ok then
    local message = tostring(result)
    if close_err then message = message .. "; could not close the lookup tab: " .. close_err end
    error(message, 0)
  end
  if close_err then error("Could not close " .. label .. " tab: " .. close_err) end
  return result
end
