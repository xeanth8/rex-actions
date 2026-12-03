"""OSC 7577 support for selected foreground Frappe Bench commands."""

import base64
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time


RESUME_FLAGS = {
    "start": {"--no-dev": 0, "--no-prefix": 0, "--concurrency": 1, "-c": 1},
    "worker": {"--queue": 1, "--quiet": 0, "--strategy": 1},
    "console": {"--site": 1, "--autoreload": 0},
    "mariadb": {"--site": 1},
}
INTERACTIVE_COMMANDS = {"console", "mariadb"}


def resume_invocation(args):
    """Return (Bench arguments, resume arguments) for an allowlisted invocation."""
    prefix = []
    if args and args[0] == "--site":
        prefix, args = args[:2], args[2:]
    elif args and args[0].startswith("--site="):
        prefix, args = args[:1], args[1:]
    if not args or args[0] not in RESUME_FLAGS:
        return None

    command, *tail = args
    options = prefix + tail
    flags = RESUME_FLAGS[command]
    site = []
    command_options = []
    seen = set()
    i = 0
    while i < len(options):
        flag, equals, value = options[i].partition("=")
        if flag not in flags or flag in seen:
            return None
        seen.add(flag)
        end = i + 1
        if flags[flag]:
            if not equals:
                if end == len(options):
                    return None
                value = options[end]
                end += 1
            if not value or value.startswith("-"):
                return None
        elif equals:
            return None

        if flag == "--site":
            if value == "all" or not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", value):
                return None
            site = options[i:end]
        else:
            command_options.extend(options[i:end])
        i = end

    if command in INTERACTIVE_COMMANDS and not site:
        return None  # Don't resume against a potentially different default site.

    # Rex matches the command as a prefix and checks the original flags. Keep
    # their order and spelling, but move the subcommand first in the report.
    return [*site, command, *command_options], [command, *options]


def report(token, fields):
    body = f"pid={os.getpid()}:time={int(time.time())}:{fields}"
    mac = hashlib.sha256(f"{body}:{token}".encode()).hexdigest()
    sequence = f"\x1b]7577;{body}:mac={mac}\x1b\\".encode()
    if len(sequence) > 2048:
        return
    try:
        with open("/dev/tty", "wb", buffering=0) as tty:
            tty.write(sequence)
    except OSError:
        pass  # Bench can run even if the terminal doesn't accept a report.


def resume_fields(args):
    command = os.path.abspath(sys.argv[0])
    cwd = os.getcwd()
    strings = [command, *args, cwd]
    if any(re.search(r"[\x00-\x1f\x7f-\x9f]", value) for value in strings):
        return None
    try:
        *argv, directory = (base64.b64encode(value.encode()).decode() for value in strings)
    except UnicodeEncodeError:
        return None
    return f"argv={','.join(argv)}:cwd={directory}"


def foreground_terminal():
    try:
        return os.isatty(0) and os.isatty(1) and os.tcgetpgrp(0) == os.getpgrp()
    except OSError:
        return False


def run(bench_args, resume_args=None, interactive=False):
    bench = shutil.which("bench")
    if not bench:
        raise OSError("bench not found on PATH")
    if os.path.samefile(bench, sys.argv[0]):
        raise OSError("bench on PATH points to the launcher; put the real Bench CLI on PATH")
    bench = os.path.abspath(bench)
    command = [bench, *bench_args]

    token = os.environ.pop("OSC7577_TOKEN", "")
    fields = None
    if token and resume_args is not None and foreground_terminal() and os.path.isfile("Procfile"):
        fields = resume_fields(resume_args)
    if fields is None:
        os.execv(bench, command)

    child = None
    pending = None
    shutting_down = False

    def stop(signum, _frame):
        nonlocal pending, shutting_down
        if signum == signal.SIGINT and interactive:
            return  # The terminal already delivers Ctrl+C to the console.
        if signum in (signal.SIGHUP, signal.SIGTERM):
            shutting_down = True
        pending = signal.SIGTERM if shutting_down else signal.SIGINT
        if child is not None:
            child.send_signal(pending)

    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, stop)

    # Leave consoles attached to the foreground terminal. Isolate the dev
    # stack and worker so their managers get a clean shutdown signal on HUP.
    child = subprocess.Popen(
        command, stdin=None if interactive else subprocess.DEVNULL,
        start_new_session=not interactive,
    )
    if pending is not None:
        child.send_signal(pending)
    else:
        report(token, fields)

    status = child.wait()
    if not shutting_down and status not in (-signal.SIGHUP, -signal.SIGTERM):
        report(token, "clear=1")
    return status if status >= 0 else 128 - status


def main():
    args = sys.argv[1:]
    try:
        invocation = resume_invocation(args)
        if invocation is None:
            return run(args)
        bench_args, resume_args = invocation
        return run(bench_args, resume_args, interactive=resume_args[0] in INTERACTIVE_COMMANDS)
    except OSError as exc:
        sys.exit(f"{os.path.basename(sys.argv[0])}: {exc}")


def print_trust_rules(key, launcher, directory):
    def quote(value):
        return json.dumps(value, ensure_ascii=False)

    for command, flags in RESUME_FLAGS.items():
        options = ", ".join(
            f"[{quote(flag)}] = " + ('{ "keep", values = 1 }' if arity else '"keep"')
            for flag, arity in flags.items()
        )
        print(
            f'rex.set("{key}_{command}", {{ command = {{ {quote(launcher)}, "{command}" }}, '
            f"dir = {quote(directory)}, flags = {{ {options} }} }})"
        )


if __name__ == "__main__":
    print_trust_rules(*sys.argv[1:])
