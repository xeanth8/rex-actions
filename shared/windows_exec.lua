-- pythonw has no console of its own. CREATE_NO_WINDOW prevents console programs
-- launched by it from opening one, while Rex still supplies the standard streams.
local runner = [[
import subprocess, sys

try:
    result = subprocess.run(sys.argv[2:], stdin=sys.stdin, stdout=sys.stdout,
                            stderr=sys.stderr, creationflags=subprocess.CREATE_NO_WINDOW,
                            timeout=float(sys.argv[1]))
except subprocess.TimeoutExpired:
    sys.exit("Command timed out")
except OSError as error:
    sys.exit(str(error))
sys.exit(result.returncode)
]]

return function(argv, opts)
  local options = {}
  for key, value in pairs(opts or {}) do options[key] = value end
  local timeout = options.timeout or 5
  local command = { "pythonw.exe", "-I", "-c", runner, tostring(timeout) }
  for _, arg in ipairs(argv) do command[#command + 1] = arg end
  options.timeout = timeout + 1
  local result, err = rex.exec(command, options)
  if not result then return nil, "Could not start the windowless launcher (check that pythonw.exe is on PATH): " .. err end
  return result
end
