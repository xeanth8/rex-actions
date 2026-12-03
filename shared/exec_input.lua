local shells = {
  sh = true, bash = true, zsh = true, fish = true, dash = true, ash = true,
  ksh = true, mksh = true, csh = true, tcsh = true, nu = true,
}

local function prompt()
  local text, why = rex.ui.input{ title = "Shell or command", value = "bash" }
  if not text then
    if why and why ~= "cancelled" then error("Cannot choose a shell or command: " .. why) end
    return
  end
  if text:find("%c") then error("Enter a single line without control characters") end
  text = text:match("^%s*(.-)%s*$")
  if text == "" then return end
  local binary = text:match("^([%a]+)$")
    or (text:match("^/[%w_./%-]+$") and text:match("/([%a]+)$"))
  return text, shells[binary] == true
end

local function command_line(argv, shell)
  local args = {}
  for i, arg in ipairs(argv) do
    if arg:find("%c") then error("Cannot insert a command containing control characters") end
    if arg:match("^[%w_./:%-]+$") then
      args[i] = arg
    elseif shell == "fish" then
      args[i] = "'" .. arg:gsub("[\\']", "\\%0") .. "'"
    else
      args[i] = "'" .. arg:gsub("'", "'\\''") .. "'"
    end
  end
  return table.concat(args, " ")
end

local function supports_insert(shell)
  return shells[shell] == true and shell ~= "csh" and shell ~= "tcsh" and shell ~= "nu"
end

return { prompt = prompt, command_line = command_line, supports_insert = supports_insert }
