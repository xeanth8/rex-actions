local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
local dir = source:match("^(.+)/[^/]+$") or "."
local background_lookup = dofile(dir .. "/../shared/background_lookup.lua")
local terminal = "com.superlogical.terminal"
local shells = { sh = true, bash = true, zsh = true, fish = true, dash = true, ash = true, ksh = true }

local function shell_at(ctx)
  local info = rex.block.call(terminal, "process", { block_id = ctx.block_id })
  local shell = info and info.foreground
  if not shell or not shells[shell.name] or not shell.cwd then
    error("Focus a shell in a GitHub repository. Plain SSH panes are not supported.")
  end
  return shell
end

local function list_prs(ctx, cwd)
  -- Run on the pane's server: rex.exec itself would use the config host's filesystem and gh login.

  local options = {
    cwd = cwd,
    exit = { on_completion = false },
    command = { "/bin/sh", "-c", [[
      export PATH="$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"
      export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 GH_NO_EXTENSION_UPDATE_NOTIFIER=1 NO_COLOR=1
      output=$(gh pr list --state open --limit 100 --json number,title,url,headRefName,isDraft) || exit "$?"
      printf '\nREX_PR_BEGIN\n%s\nREX_PR_END\n' "$output"
    ]] },
  }
  local screen = background_lookup(ctx.session_id, "GitHub PR lookup", options, function(block_id)
    local pane = { session_id = ctx.session_id, block_id = block_id }
    for _ = 1, 40 do
      local process, process_err = rex.block.call(terminal, "process", pane)
      if not process then error("Cannot read GitHub PR lookup: " .. tostring(process_err)) end
      if type(process.last_exit) == "table" then
        if process.last_exit.exit_code ~= 0 then
          error("gh pr list failed. Check that gh is installed and authenticated on this server, and that the current directory is a GitHub repository.")
        end
        local output, capture_err = rex.block.call(terminal, "format", {
          session_id = ctx.session_id, block_id = block_id, trim = true, unwrap = true,
        })
        if not output then error("Cannot read GitHub PR lookup: " .. tostring(capture_err)) end
        return output
      end
      rex.exec({ "/bin/sleep", "0.2" }, { timeout = 1 })
    end
    error("GitHub PR lookup timed out")
  end)

  local text = screen.content:match("REX_PR_BEGIN\r?\n(.-)\r?\nREX_PR_END")
  local rows = text and rex.json.decode(text)
  if type(rows) ~= "table" then error("Could not decode GitHub PR results") end
  return rows
end

rex.action{
  name = "github_pr_checkout_picker",
  title = "GitHub: Check Out Pull Request…",
  keywords = "gh github git pr pull request checkout branch",
  run = function(ctx)
    if not ctx.block_id then error("Focus a terminal in a GitHub repository first") end
    local shell = shell_at(ctx)
    local items, choices = {}, {}
    local repository
    for _, pr in ipairs(list_prs(ctx, shell.cwd)) do
      local number = tostring(pr.number)
      local repo = pr.url:match("^https?://[^/]+/[^/]+/([^/]+)/pull/%d+")
      if number:match("^%d+$") and repo then
        repository = repository or repo
        items[#items + 1] = {
          id = number,
          title = "#" .. number .. " " .. pr.title,
          subtitle = (pr.isDraft and "Draft" or "Open") .. " · " .. pr.headRefName,

        }
        choices[number] = true
      end
    end
    if #items == 0 then error("No open pull requests found for this repository") end

    local id, why = rex.ui.pick{ title = repository, placeholder = "Filter open PRs", items = items }
    if not id then
      if why and why ~= "cancelled" then error("GitHub PR picker: " .. why) end
      return
    end
    if not choices[id] then error("Invalid pull request selection") end
    local current = shell_at(ctx)
    if current.pid ~= shell.pid or current.cwd ~= shell.cwd then
      error("The terminal's shell or working directory changed. Run the picker again.")
    end
    local _, err = rex.block.call(terminal, "write", { block_id = ctx.block_id, data = "gh pr checkout " .. id })
    if err then error("Cannot insert checkout command: " .. err) end
  end,
}
