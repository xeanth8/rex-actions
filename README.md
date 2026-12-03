# Rex Actions

Load the pickers you want with `dofile` in your Rex `init.lua`. For example, if the repo is checked out at `dev/rex-actions` under your user profile:

```lua
local home = os.getenv("USERPROFILE") or os.getenv("HOME")
local actions = home .. "/dev/rex-actions"
dofile(actions .. "/ssh-picker/picker.lua")
dofile(actions .. "/frappe-picker/picker.lua")
dofile(actions .. "/zed-picker/picker.lua")
dofile(actions .. "/kubernetes-picker/picker.lua")
dofile(actions .. "/orbstack-picker/picker.lua")
```

Load these actions on the machine you use Rex from. On Windows, the default config is `%APPDATA%\rex\init.lua`. Use `rex config check` to validate your config and `rex config reload` to reload it.

- **Connect SSH…** reads host aliases from your local OpenSSH user config (`%USERPROFILE%\.ssh\config` on Windows, `~/.ssh/config` on macOS/Linux), including `Include` files. Windows uses `ssh.exe` on the local Rex server's `PATH` and Windows PowerShell for wildcard includes. The action looks for either `rex.exe` or the bundled `rex-server.exe` on `PATH`. Windows helpers use `pythonw.exe` to run without opening a console. Address subtitles are not shown on Windows. Connections open in a local Rex tab, even when the active pane is remote. If you use a non-default local socket or named pipe, set `REX_ACTIONS_LOCAL_ENDPOINT` in the action runner's environment to its `unix:///…` or `npipe:////./pipe/…` URL.
- **Frappe: Open Console… / Open MariaDB…** require a shell prompt in a bench on a **Linux or macOS Rex server**, local or remote. From Windows, connect to a Linux or macOS Rex server; native Windows panes and plain `ssh` shells do not qualify. The picker inserts the command without submitting it.
- **Zed: Open Project…** opens recent local and SSH workspaces from the local Zed Stable history, even when a remote Rex pane is focused. Windows needs Zed's CLI (`zed.exe`, from the installation's `bin` directory) and `pythonw.exe` with SQLite 3.37 or newer on the Rex server's `PATH`. History lookup and CLI launch do not open a console. It reads `%LOCALAPPDATA%\Zed\db\0-stable\db.sqlite` without modifying it. WSL workspace entries are not listed.

- **Kubernetes: Send Resource Name…** runs `kubectl` on the Unix Rex server hosting the focused terminal, local or remote. It loads that host's default shell startup files and uses its `~/.kube/config` or exported `KUBECONFIG`. Exports made only in an already-running pane and plain `ssh` panes are not supported. Choose a resource type, then an object in the current namespace (or cluster-wide for cluster-scoped resources). The picker inserts only the object's name without pressing Return. Object subtitles show status phase (when available) and age by default. Jobs show `Completed`, `Running`, or `Not Running` instead of phase; use `"jobStatus"` to include that value in a custom Job subtitle. Edit `subtitle_fields` at the top of `kubernetes-picker/picker.lua` to choose dotted field paths per resource (for example, `pods = { "status.phase", "spec.nodeName", "age" }`). Nonempty values are joined by ` · `; use `{}` to hide the subtitle for that resource. Avoid choosing fields that contain secrets.

- **Kubernetes: Send Resource Name by Type…** lets you type a resource type (such as `pods` or `deployments.apps`) instead of choosing it from the discovery list. Submit a blank answer to browse the discovery list instead. It then uses the same object picker and inserts the selected name without pressing Return.
- **Kubernetes: Open Pod Shell…** lists Running pods in the current namespace on the focused terminal’s Rex host and prompts for a shell or command (default: `bash`). A shell opens interactively in the pod’s default container in a split below; other text inserts an editable `kubectl exec … -- sh -c …` command without running it.
- **Kubernetes: Follow Pod Logs…** follows the selected pod’s default container logs in a split below the focused terminal. It lists pods in the current namespace, including completed pods, and leaves the split open with its output when `kubectl logs` exits.
- **OrbStack: Open Container Shell…** prompts for a shell or command (default: `bash`) after you choose a running local container. A shell opens interactively in a split below the focused local terminal. Other text inserts an editable `docker exec … sh -c …` command without running it. If the focused pane is remote, OrbStack uses a new local tab instead.

Kubernetes and GitHub PR lookups run in temporary background tabs on the focused terminal’s Rex server. They don’t take focus and close when collection finishes.

Run the picker tests from the repository root with `luajit tests/pickers.lua` (or `lua tests/pickers.lua`), and the launcher tests with `python3 -m unittest discover -s tests`.

## Resume Frappe Bench commands after a Rex Server restart

Use `frappe-picker/rex-bench` in place of `bench` on a Linux or macOS Rex **server** that supports [OSC 7577](https://www.superlogical.com/rex/docs/build/program-resume), such as Preview build 2147. It launches a fresh process in the original pane; it does not preserve Python variables, SQL sessions or transactions, or in-flight requests or jobs. A client-only restart does not need this launcher.

On the machine running the bench, run the helper from the bench directory or one of its subdirectories:

```sh
"$HOME/dev/rex-actions/frappe-picker/trust-bench-resume" && rex config reload
```

The helper finds the nearest directory containing a `Procfile`. Pass a directory as the only argument to start the search there instead. Only run it for a bench whose Procfile and apps you trust. It validates and adds [trust rules](https://www.superlogical.com/rex/docs/customize/resume-rules) for that bench and the adjacent `rex-bench` executable, without duplicating them on reruns. It uses `REX_CONFIG` when set, otherwise `${XDG_CONFIG_HOME:-$HOME/.config}/rex/init.lua`.

From the bench root in a Rex pane, use the launcher path the helper prints, or add its directory to `PATH`:

```sh
rex-bench start
rex-bench worker --queue short
rex-bench --site my-site.example console
rex-bench --site my-site.example mariadb
```

The resumable options are `--no-dev`, `--no-prefix`, and `--concurrency` (`-c`) for `start`; `--queue`, `--quiet`, and `--strategy` for `worker`; and `--autoreload` for `console`. Both consoles need an explicit `--site` to resume, so they do not reopen against a potentially different default site. Other commands and options, including `migrate`, burst workers, and MariaDB batch commands, pass through to Bench without registering for resume. Redirected or background jobs are not registered.

Keep `rex_bench.py` next to the launcher and helper if copying them without the checkout. `python3`, `bench`, and the usual Bench dependencies must be on the shell's startup `PATH` on restart; a `PATH` override typed into one pane is not saved. From another pane, inspect `rex block call -b BLOCK program_resume_records` and look for `chosen: true` and `trusted: true`. Stop a stack or worker with Ctrl+C; exit a console normally to clear its record.

Bench replaces itself with a process manager for `start`, so a normal Procfile entry cannot register the whole stack as a trusted job. `rex-bench` stays running as the process Rex can relaunch. This is best-effort session recovery, not uptime management. For services that must run independently of Rex, use an external supervisor or container restart policy instead.
