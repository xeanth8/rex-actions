-- Object subtitles: use a resource name or a group-qualified name as the key.
-- Fields are dotted paths. Special fields: "age" and "jobStatus" (for Jobs).
local subtitle_fields = {
  -- pods = { "status.phase", "spec.nodeName", "age" },
  -- ["deployments.apps"] = { "status.readyReplicas", "spec.replicas", "age" },
}

local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
local dir = source:match("^(.+)/[^/]+$") or "."
local background_lookup = dofile(dir .. "/../shared/background_lookup.lua")
local exec_input = dofile(dir .. "/../shared/exec_input.lua")
local terminal = "com.superlogical.terminal"

local shells = { sh = true, bash = true, zsh = true, fish = true, dash = true, ash = true, ksh = true }

local kubectl_path = [[export PATH="$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"]]
local lookup = kubectl_path .. [[

  printf '\nREX_KUBE_BEGIN\n'
  if ! command -v kubectl >/dev/null 2>&1; then
    printf '%s\n' 'kubectl not found on the terminal host. Install it or add it to your shell startup PATH.'
    exit 127
  fi
  server=$(kubectl config view --minify -o 'jsonpath={.clusters[0].cluster.server}' </dev/null 2>/dev/null)
  if [ "$?" -ne 0 ] || [ -z "$server" ]; then
    printf '%s\n' 'No usable Kubernetes context on the terminal host. Configure ~/.kube/config or set KUBECONFIG in your shell startup files.'
    exit 1
  fi
  output=$(kubectl --request-timeout=10s "$@" </dev/null) || exit "$?"
  printf '\nREX_KUBE_OUTPUT\n'
  printf '%s\n' "$output" | sed -n '1,2000p'
  printf '\nREX_KUBE_END\n'
]]

local function shell_at(ctx)
  local info, err = rex.block.call(terminal, "process", { session_id = ctx.session_id, block_id = ctx.block_id })
  if err then error("Cannot inspect the focused terminal: " .. err) end
  local shell = info and info.foreground
  if not shell or not shells[shell.name] or not shell.cwd or shell.cwd:sub(1, 1) ~= "/" then
    error("Focus a supported Unix shell prompt on a Rex host. Plain SSH panes are not supported.")
  end
  return shell
end

local function pause()
  if rex.sleep then return rex.sleep(0.2) end
  -- rex.sleep is only available in scripts, not in init.lua actions.
  local argv = package.config:sub(1, 1) == "\\"
    and { "powershell.exe", "-NoProfile", "-NonInteractive", "-Command", "Start-Sleep -Milliseconds 200" }
    or { "/bin/sleep", "0.2" }
  local result, err = rex.exec(argv, { timeout = 2 })
  if not result or result.code ~= 0 then error("Cannot wait for kubectl: " .. (err or "sleep failed")) end
end

local function run_kubectl(ctx, cwd, operation, ...)
  -- rex.exec would use the config host. Start the lookup in the terminal's session instead.
  local options = {
    cwd = cwd, interactive = true, exit = { on_completion = false },
    size = { columns = 512, rows = 24 },
    command = { "/bin/sh", "-c", lookup, "sh", ... },
  }
  local ok, output = pcall(background_lookup, ctx.session_id, "Kubernetes lookup", options, function(block_id)
    for _ = 1, 75 do
      local process, process_err = rex.block.call(terminal, "process", { session_id = ctx.session_id, block_id = block_id })
      if not process then error(process_err) end
      if type(process.last_exit) == "table" then
        local screen, capture_err = rex.block.call(terminal, "format", {
          session_id = ctx.session_id, block_id = block_id, trim = true, unwrap = true,
        })
        if not screen then error(capture_err) end
        local content = "\n" .. screen.content:gsub("\r\n", "\n") .. "\n"
        if process.last_exit.exit_code ~= 0 then
          local detail = (content:match("\nREX_KUBE_BEGIN\n(.*)") or content):match("^%s*(.-)%s*$")
          error(detail ~= "" and detail:sub(-1200) or "kubectl exited unsuccessfully", 0)
        end
        return assert(content:match("\nREX_KUBE_OUTPUT\n(.-)\nREX_KUBE_END\n"), "Could not read complete kubectl output")
      end
      pause()
    end
    error("kubectl lookup timed out", 0)
  end)
  if not ok then error(operation .. ": " .. tostring(output)) end
  return output
end

local function resource_item(line)
  -- SHORTNAMES may be blank; read APIVERSION, NAMESPACED, and KIND from the right.
  local name, version, namespaced, kind = line:match("^([a-z][a-z0-9.%-]*)%s+.-(%S+)%s+(%a+)%s+([%w%-]+)%s*$")
  if namespaced ~= "true" and namespaced ~= "false" then return end
  local group = version:match("^([a-z0-9.%-]+)/[^/]+$")
  if not group and version:find("/", 1, true) then return end
  return { id = group and name .. "." .. group or name, title = kind, subtitle = name }
end

local job_status_template = '{{$complete := false}}{{range .status.conditions}}'
  .. '{{if and (eq .type "Complete") (eq .status "True")}}{{$complete = true}}{{end}}{{end}}'
  .. '{{if $complete}}Completed{{else if .status.active}}Running{{else}}{{urlquery "Not Running"}}{{end}}'

local function object_template(fields)
  local template = { '{{range .items}}{{.metadata.name}}' }
  for _, field in ipairs(fields) do
    template[#template + 1] = '{{"|"}}'
    if field == "jobStatus" then
      template[#template + 1] = job_status_template
    else
      local path = (field == "age" and "metadata.creationTimestamp" or field):gsub("^%.", "")
      if not path:match("^[%a_][%w_.]*$") or path:find("%.[^%a_]") or path:sub(-1) == "." then
        error("Invalid Kubernetes subtitle field: " .. field)
      end
      -- Encode values before they pass through the lookup terminal. A field may contain tabs or newlines.
      template[#template + 1] = '{{$value := .' .. path
        .. '}}{{if ne $value nil}}{{urlquery (printf "%.160s" (printf "%v" $value))}}{{end}}'
    end
  end
  template[#template + 1] = '{{"\\n"}}{{end}}'
  return table.concat(template)
end

local function age(timestamp, now)
  local y, m, d, h, min, s = timestamp:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)Z$")
  if not y then return end
  y, m = tonumber(y), tonumber(m)
  local year = m <= 2 and y - 1 or y
  local month = m <= 2 and m + 9 or m - 3
  -- Convert the UTC date directly to epoch days, independent of the client's timezone.
  local days = 365 * year + math.floor(year / 4) - math.floor(year / 100) + math.floor(year / 400)
    + math.floor((153 * month + 2) / 5) + d - 1 - 719468
  local seconds = math.max(0, now - (days * 86400 + h * 3600 + min * 60 + s))
  if seconds >= 86400 then return math.floor(seconds / 86400) .. "d" end
  if seconds >= 3600 then return math.floor(seconds / 3600) .. "h" end
  if seconds >= 60 then return math.floor(seconds / 60) .. "m" end
  return seconds .. "s"
end

local function object_item(line, fields, now)
  local name, rest = line:match("^([%w][%w_.:%-]*)(.*)$")
  if not name or (rest ~= "" and rest:sub(1, 1) ~= "|") then return end
  local subtitle = {}
  local running = false
  local i = 0
  for encoded in rest:gmatch("|([^|]*)") do
    i = i + 1
    local value = encoded:gsub("+", " "):gsub("%%(%x%x)", function(hex)
      return string.char(tonumber(hex, 16))
    end)
    value = value:gsub("%c", " "):match("^%s*(.-)%s*$")
    if fields[i] == "jobStatus" and value == "Running" then running = true end
    if fields[i] == "age" then value = age(value, now) end
    if value and value ~= "" then subtitle[#subtitle + 1] = value end
  end
  return { id = name, title = name, subtitle = #subtitle > 0 and table.concat(subtitle, " · ") or nil }, running
end

local function pick(title, output, parse, empty)
  local items, choices, running = {}, {}, {}
  for line in output:gmatch("[^\r\n]+") do
    local item, is_running = parse(line)
    if item and not choices[item.id] then
      items[#items + 1] = item
      choices[item.id] = item
      if is_running then running[item.id] = true end
    end
  end
  if #items == 0 then error(empty) end
  table.sort(items, function(a, b)
    if running[a.id] ~= running[b.id] then return running[a.id] == true end
    if a.title ~= b.title then return a.title < b.title end
    return a.id < b.id
  end)
  for i = #items, 2001, -1 do
    choices[items[i].id] = nil
    items[i] = nil
  end

  local name, why = rex.ui.pick{ title = title, items = items }
  if not name then
    if why and why ~= "cancelled" then error("Kubernetes picker: " .. why) end
    return
  end
  if not choices[name] then error("Invalid Kubernetes picker selection") end
  return choices[name]
end

local function terminal_shell(ctx)
  if not ctx.session_id or not ctx.block_id then error("Focus a terminal first") end
  local target = rex.session.describe_block{ session_id = ctx.session_id, block_id = ctx.block_id }
  local block = target and target.block
  if not block or block.creator_name ~= terminal then error("Focus a terminal first") end
  local server = rex.call("server.status", {})
  if not server or not block.host_id or block.host_id ~= server.host_id then
    error("Could not verify the terminal's Rex host")
  end
  return shell_at(ctx)
end

local function check_shell(ctx, shell)
  local current = shell_at(ctx)
  if current.pid ~= shell.pid or current.cwd ~= shell.cwd then
    error("The terminal's shell or working directory changed. Run the picker again.")
  end
end

local function pick_object(ctx, shell, resource, name)
  local is_job = resource == "jobs.batch" or resource == "jobs" or resource == "job"
  local fields = subtitle_fields[resource] or subtitle_fields[name]
    or (is_job and { "jobStatus", "age" } or { "status.phase", "age" })
  local output = run_kubectl(ctx, shell.cwd, "Cannot list " .. resource,
    "get", resource, "-o", "go-template=" .. object_template(fields))
  local now = os.time()
  local object = pick(resource, output, function(line) return object_item(line, fields, now) end,
    "No Kubernetes objects found for " .. resource)
  if not object then return end

  check_shell(ctx, shell)
  local _, write_err = rex.block.call(terminal, "write", {
    session_id = ctx.session_id, block_id = ctx.block_id, data = object.id,
  })
  if write_err then error("Kubernetes picker: " .. write_err) end
end

local function discover_and_pick(ctx)
  local shell = terminal_shell(ctx)
  local output = run_kubectl(ctx, shell.cwd, "Cannot discover Kubernetes resources", "api-resources", "--verbs=list", "--no-headers")
  local resource = pick("Resource", output, resource_item, "No listable Kubernetes resource types found")
  if resource then pick_object(ctx, shell, resource.id, resource.subtitle) end
end

rex.action{
  name = "kubernetes_resource_picker",
  title = "Kubernetes: Send Resource Name…",
  description = "Choose a Kubernetes resource type and send an object's name to the focused terminal.",
  keywords = "kubectl kubernetes k8s resource name kget",
  run = discover_and_pick,
}

rex.action{
  name = "kubernetes_resource_picker_by_type",
  title = "Kubernetes: Send Resource Name by Type…",
  description = "Enter a Kubernetes resource type, then choose an object's name to send to the terminal.",
  keywords = "kubectl kubernetes k8s resource name type text kget",
  run = function(ctx)
    local resource, why = rex.ui.input{ title = "Resource Type", placeholder = "e.g. pods or deployments.apps; leave blank to browse" }
    if not resource then
      if why and why ~= "cancelled" then error("Kubernetes picker: " .. why) end
      return
    end
    resource = resource:match("^%s*(.-)%s*$"):lower()
    if resource == "" then return discover_and_pick(ctx) end
    if not resource:match("^[a-z][a-z0-9.%-]*$") then error("Enter one Kubernetes resource type, such as pods or deployments.apps") end
    pick_object(ctx, terminal_shell(ctx), resource, resource:match("^[^.]+"))
  end,
}

local function open_pod(ctx, follow_logs)
  local shell = terminal_shell(ctx)
  local fields = subtitle_fields.pods or (follow_logs and { "status.phase", "age" } or { "age" })
  local format = "go-template=" .. object_template(fields)
  local output
  if follow_logs then
    output = run_kubectl(ctx, shell.cwd, "Cannot list pods", "get", "pods", "-o", format)
  else
    output = run_kubectl(ctx, shell.cwd, "Cannot list running pods", "get", "pods",
      "--field-selector=status.phase=Running", "-o", format)
  end
  local now = os.time()
  local pod = pick("Pod", output, function(line) return object_item(line, fields, now) end,
    "No " .. (follow_logs and "" or "running ") .. "Kubernetes pods found in the current namespace")
  if not pod then return end

  local text, interactive
  if not follow_logs then
    text, interactive = exec_input.prompt()
    if not text then return end
  end

  check_shell(ctx, shell)
  if not follow_logs and not interactive then
    local data = exec_input.command_line({ "kubectl", "exec", pod.id, "--", "sh", "-c", text }, shell.name)
    local _, err = rex.block.call(terminal, "write", { session_id = ctx.session_id, block_id = ctx.block_id, data = data })
    if err then error("Cannot insert pod command: " .. err) end
    return
  end

  local command = { "/bin/sh", "-c", kubectl_path .. '\nexec kubectl "$@"', "sh" }
  local args = follow_logs and { "logs", "--follow", pod.id } or { "exec", "-it", pod.id, "--", text }
  for _, arg in ipairs(args) do command[#command + 1] = arg end
  local split, err = rex.session.new_split{
    session_id = ctx.session_id, anchor_id = ctx.block_id, direction = "vertical", side = "after", focus = true,
    layout = rex.layout.block{
      flavor = terminal .. ".shell", label = follow_logs and pod.id .. " logs" or pod.id,
      options = {
        cwd = shell.cwd, interactive = true,
        exit = follow_logs and { on_completion = false } or nil,
        command = command,
      },
    },
  }
  if not split then error((follow_logs and "Cannot open pod logs: " or "Cannot open pod shell: ") .. err) end
end

rex.action{
  name = "kubernetes_pod_shell_picker",
  title = "Kubernetes: Open Pod Shell…",
  description = "Choose an interactive shell or insert a command for a running pod.",
  keywords = "kubectl kubernetes k8s pod exec sh shell",
  run = function(ctx) open_pod(ctx, false) end,
}

rex.action{
  name = "kubernetes_pod_logs_picker",
  title = "Kubernetes: Follow Pod Logs…",
  description = "Follow a pod's logs in a split that stays open after the stream ends.",
  keywords = "kubectl kubernetes k8s pod logs follow tail",
  run = function(ctx) open_pod(ctx, true) end,
}
