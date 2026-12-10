#!/usr/bin/env python3
"""Per-repo dev workspace launcher for Hyprland/Omarchy.

Hyprland/Omarchy port of the macOS trmrdev tool (../macos). Ghostty tabs
become separate Ghostty windows, one Hyprland workspace per pane
(claude/dev/editor), identified by window title so the launcher can find its
own windows again without trusting a state file. See omarchy/README.md.

Panes live on NUMBERED workspaces from config.NUMBERED_WORKSPACE_POOL, not
named ones: Omarchy's default SUPER+1-9/0 bindings switch to a specific
workspace ID and never traverse named workspaces, so a named workspace is
invisible to that keyboard workflow no matter what this script does. A pane
claims whatever pool slot is free and gives it back once packed up.

Usage:
    launcher.py open [--repo NAME]   # fzf-pick under config.REPO_ROOT if omitted
    launcher.py open --host H [--repo NAME] [--port N]
                                     # the repo is on H (macOS or Linux): every
                                     # window is an ssh into it, and the
                                     # runserver window forwards the port here
    launcher.py pack [--repo NAME]   # fzf-pick from currently open repos if omitted
    launcher.py pack --host H --repo NAME
"""

import argparse
import json
import os
import re
import shlex
import signal
import socket
import subprocess
import sys
import time
from pathlib import Path

from config import NUMBERED_WORKSPACE_POOL, PANE_ORDER, PANES, REPO_ROOT, SHARED_APPS, SHARED_APPS_ORDER, TITLE_PREFIX


# --------------------------------------------------------------------- hyprctl


def lua_string(s: str) -> str:
    """Escape a Python string as a Lua double-quoted string literal."""
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def hypr_dispatch(lua_expr: str) -> None:
    subprocess.run(["hyprctl", "dispatch", lua_expr], capture_output=True, text=True)


def hypr_clients() -> list[dict]:
    out = subprocess.run(["hyprctl", "clients", "-j"], capture_output=True, text=True, check=True)
    return json.loads(out.stdout)


def exec_cmd(shell_cmd: str, workspace: str | None = None) -> None:
    """Run a shell command via Hyprland, optionally opening on a given workspace.

    The workspace rule is a best-effort request: Hyprland's exec_cmd tracks the
    spawned PID, so a command that forks before opening a window (Chromium's
    setsid/uwsm-app chain, for web apps) won't land on the requested workspace.
    Ghostty spawns directly, so this is reliable for the per-repo windows.
    """
    rules = f'{{ workspace = {lua_string(workspace)} }}' if workspace else "{}"
    hypr_dispatch(f"hl.dsp.exec_cmd({lua_string(shell_cmd)}, {rules})")


def focus_address(address: str) -> None:
    hypr_dispatch(f'hl.dsp.focus({{ window = {lua_string("address:" + address)} }})')


def move_and_focus(address: str, workspace: str) -> None:
    hypr_dispatch(
        f'hl.dsp.window.move({{ window = {lua_string("address:" + address)}, workspace = {lua_string(workspace)} }})'
    )
    focus_address(address)


def close_address(address: str) -> None:
    hypr_dispatch(f'hl.dsp.window.close({{ window = {lua_string("address:" + address)} }})')


def find_by_title(title: str, clients: list[dict] | None = None) -> dict | None:
    clients = clients if clients is not None else hypr_clients()
    for c in clients:
        if c["title"] == title or c["initialTitle"] == title:
            return c
    return None


def find_by_class(klass: str, clients: list[dict] | None = None) -> dict | None:
    clients = clients if clients is not None else hypr_clients()
    for c in clients:
        if c["class"] == klass:
            return c
    return None


def poll_for_class(klass: str, timeout: float = 8.0, interval: float = 0.3) -> str | None:
    deadline = time.time() + timeout
    while time.time() < deadline:
        c = find_by_class(klass)
        if c:
            return c["address"]
        time.sleep(interval)
    return None


# ------------------------------------------------------------------- ghostty


def build_ghostty_cmd(title: str, cwd: Path, inner_command: str | None) -> str:
    argv = ["ghostty", f"--title={title}", f"--working-directory={cwd}"]
    if inner_command:
        # Drop back to an interactive shell after the command exits/is
        # interrupted, so the window doesn't just close under you.
        # Use the login shell rather than hardcoding zsh (the macOS version's
        # shell): Omarchy ships bash and no zsh, and Ghostty fails with
        # "Requested executable not found" if the -e program is missing.
        shell = os.environ.get("SHELL") or "bash"
        argv += ["-e", shell, "-c", f"{inner_command}; exec {shlex.quote(shell)}"]
    return shlex.join(argv)


# ---------------------------------------------------------------- repo shape


def find_repo(name: str) -> Path:
    repo = REPO_ROOT / name
    if not repo.is_dir():
        sys.exit(f"no such repo: {repo}")
    return repo


def list_repos() -> list[str]:
    return sorted(p.name for p in REPO_ROOT.iterdir() if p.is_dir() and not p.name.startswith("."))


def fzf_pick(options: list[str], prompt: str) -> str:
    if not options:
        sys.exit(f"nothing to pick for: {prompt}")
    result = subprocess.run(["fzf", "--prompt", f"{prompt}> "], input="\n".join(options), capture_output=True, text=True)
    choice = result.stdout.strip()
    if not choice:
        sys.exit("nothing selected")
    return choice


def find_activate(repo: Path) -> Path | None:
    for base in (repo, REPO_ROOT):
        for d in ("venv", ".venv"):
            activate = base / d / "bin" / "activate"
            if activate.exists():
                return activate
    return None


def find_manage(repo: Path) -> Path | None:
    candidates = [repo / "manage.py", *repo.glob("*/manage.py")]
    for candidate in candidates:
        if candidate.exists():
            return candidate
    return None


def venv_source(repo: Path) -> str | None:
    activate = find_activate(repo)
    return f"source {shlex.quote(str(activate))}" if activate else None


def resolve_window_cmd(repo: Path, pane: str, window: dict) -> str | None:
    """claude, dev/runserver and dev/shell get the repo's venv activated
    first if it has one -- matching the macOS version's `plan()`, which
    applies venv activation to exactly those three, not the others (gitui
    doesn't need Python; editor/nvim isn't run inside the venv either)."""
    name = window["name"]
    source = venv_source(repo)

    if pane == "claude" and name == "claude":
        return f"{source} && claude" if source else "claude"
    if pane == "dev" and name == "runserver":
        manage = find_manage(repo)
        if not manage:
            return source  # no manage.py: still activate the venv if there is one
        run = f"python {shlex.quote(str(manage))} runserver"
        return f"{source} && {run}" if source else run
    if pane == "dev" and name == "shell":
        return source

    return window["cmd"]  # static commands (gitui, editor) or None (plain shell)


# ------------------------------------------------------------------ remote
#
# `open --host H`: the repo lives on H -- a Mac (~/dev) or a Linux box
# (~/Work) -- and every window is an ssh into it running that window's
# program there. The runserver window's ssh also forwards the dev port
# (-L PORT:127.0.0.1:PORT), so the "Django Dev" web app's localhost:8000
# reaches runserver on H, and the tunnel lives exactly as long as the server:
# Ctrl-C ends both, and the window drops back to a local shell.
#
# REMOTE_SCRIPT must stay identical to ../macos/trmrdev.py's; the reasons for
# its shape (POSIX sh, one line, no ' and no \ so any login shell on the
# server -- fish included -- passes it through untouched) are recorded there.

DEFAULT_PORT = 8000
HOST_RE = re.compile(r"[A-Za-z0-9._@-]+")
NAME_RE = re.compile(r"[A-Za-z0-9._-]+")

REMOTE_SCRIPT = (
    'PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"; export PATH; '
    'r=; for d in "$HOME/dev" "$HOME/Work"; do '
    'if [ -d "$d/$1" ]; then r="$d/$1"; break; fi; done; '
    'if [ -z "$r" ]; then echo "trmrdev: no $1 in ~/dev or ~/Work on $(hostname)"; '
    'exec "${SHELL:-/bin/sh}" -l; fi; '
    'cd "$r" || exit 1; '
    'for v in .venv venv ../.venv ../venv; do '
    'if [ -f "$v/bin/activate" ]; then . "$v/bin/activate"; break; fi; done; '
    'case "$2" in '
    'server) m=; for f in manage.py */manage.py; do '
    'if [ -f "$f" ]; then m="$f"; break; fi; done; '
    'if [ -n "$m" ]; then cd "$(dirname "$m")" && python3 manage.py runserver "127.0.0.1:$3"; exit; fi; '
    'echo "trmrdev: no manage.py in $r; port $3 is forwarded for whatever you start";; '
    'claude) claude;; gitui) gitui;; editor) nvim +Neotree;; '
    'esac; '
    'exec "${SHELL:-/bin/sh}" -l'
)
assert "'" not in REMOTE_SCRIPT and "\\" not in REMOTE_SCRIPT and "\n" not in REMOTE_SCRIPT

REMOTE_LIST = (
    'for d in "$HOME/dev" "$HOME/Work"; do for p in "$d"/*/; do '
    'if [ -d "$p" ]; then basename "$p"; fi; done; done'
)

SSH_OPTS = ("-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3")

# config.PANES window name -> the role REMOTE_SCRIPT runs for it.
REMOTE_ROLES = {"claude": "claude", "runserver": "server", "shell": "shell",
                "gitui": "gitui", "editor": "editor"}


def remote_command(host: str, name: str, role: str, port: int) -> str:
    argv = ["ssh", "-t", *SSH_OPTS]
    if role == "server":
        argv += ["-o", "ExitOnForwardFailure=yes", "-L", f"{port}:127.0.0.1:{port}"]
    remote = f"sh -c {shlex.quote(REMOTE_SCRIPT)} trmrdev {name} {role} {port}"
    return shlex.join([*argv, host, remote])


def ssh_check(host: str) -> None:
    """Fail once, with the fix, rather than in five windows at once: each
    window opens its own ssh, so a password prompt would appear five times."""
    done = subprocess.run(
        ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", host, "true"],
        capture_output=True, text=True, stdin=subprocess.DEVNULL,
    )
    if done.returncode != 0:
        sys.exit(
            f"cannot ssh to {host} without a password "
            f"({done.stderr.strip() or 'no reason given'}).\n"
            f"  Is it up? tailscale status\n"
            f"  Key login, once: ssh-copy-id {host}\n"
            f"  On the host: Remote Login on (macOS), or "
            f"systemctl enable --now sshd (Linux)"
        )
    remember_host(host)


# Hosts that have passed ssh_check, offered by pick_host(). The same file
# ../macos/trmrdev.py keeps, and the same picker: keep the two in step.
HOSTS_FILE = Path.home() / ".local/state/trmrdev/hosts.json"
LOCAL_CHOICE = "local"


def load_hosts() -> list[str]:
    try:
        hosts = json.loads(HOSTS_FILE.read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        return []
    return [h for h in hosts if isinstance(h, str) and HOST_RE.fullmatch(h)]


def remember_host(host: str) -> None:
    hosts = load_hosts()
    if host in hosts:
        return
    HOSTS_FILE.parent.mkdir(parents=True, exist_ok=True)
    HOSTS_FILE.write_text(json.dumps(sorted([*hosts, host]), indent=1))


def tailnet_peers() -> list[str]:
    """Online peers of the current tailnet, by MagicDNS name (DNSName's
    first label, what ssh resolves). Empty when tailscale is missing or down."""
    try:
        done = subprocess.run(["tailscale", "status", "--json"],
                              capture_output=True, text=True, timeout=5)
        status = json.loads(done.stdout) if done.returncode == 0 else {}
    except (OSError, subprocess.TimeoutExpired, json.JSONDecodeError):
        return []
    names = []
    for peer in (status.get("Peer") or {}).values():
        name = (peer.get("DNSName") or "").split(".", 1)[0]
        if peer.get("Online") and HOST_RE.fullmatch(name):
            names.append(name)
    return sorted(names)


def pick_host() -> str:
    """Where to open: "" for this machine, else a host -- one used before, an
    open remote workspace's, an online tailnet peer, or a new name typed in
    (fzf exits 1 on Enter with no match, and --print-query hands it back)."""
    used = set(load_hosts())
    used |= {n.split("@", 1)[1] for n in open_repo_names() if "@" in n}
    online = set(tailnet_peers())
    rows = [f"{LOCAL_CHOICE}\tthis machine"]
    for host in sorted(used | online):
        notes = [n for n, yes in (("used before", host in used),
                                  ("online on the tailnet", host in online)) if yes]
        rows.append(f"{host}\t{', '.join(notes)}")
    picked = subprocess.run(
        ["fzf", "--prompt=where> ", "--print-query", "--delimiter=\t",
         "--header=Enter to choose, or type a new host and Enter"],
        input="\n".join(rows), capture_output=True, text=True,
    )
    lines = picked.stdout.splitlines()
    if picked.returncode == 0 and len(lines) > 1:
        choice = lines[1].split("\t", 1)[0]
    elif picked.returncode == 1 and lines and lines[0].strip():
        choice = lines[0].strip()
    else:
        sys.exit("nothing selected")
    if choice == LOCAL_CHOICE:
        return ""
    if not HOST_RE.fullmatch(choice):
        sys.exit(f"not a host ssh can be given bare: {choice!r}")
    return choice


def port_free(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        try:
            s.bind(("127.0.0.1", port))
            return True
        except OSError:
            return False


def list_remote_repos(host: str) -> list[str]:
    listed = subprocess.run(
        ["ssh", "-o", "BatchMode=yes", host, f"sh -c {shlex.quote(REMOTE_LIST)}"],
        capture_output=True, text=True, stdin=subprocess.DEVNULL,
    )
    return sorted({n for n in listed.stdout.split() if NAME_RE.fullmatch(n)})


# ------------------------------------------------------------------- open


def window_title(title_base: str, pane: str, window_name: str, multi: bool) -> str:
    return f"{title_base}:{pane}:{window_name}" if multi else f"{title_base}:{pane}"


def occupied_numbered_workspaces(clients: list[dict]) -> set[int]:
    used = set()
    prefix = f"{TITLE_PREFIX}:"
    for c in clients:
        title = c["title"] or c["initialTitle"]
        if not title.startswith(prefix):
            continue
        wsid = c["workspace"]["id"]
        if isinstance(wsid, int) and wsid > 0:
            used.add(wsid)
    return used


def allocate_pane_workspace(title_base: str, pane: str, clients: list[dict], reserved: set[int]) -> str:
    """A pane's windows all share one workspace: reuse it if any of the pane's
    windows already exist, otherwise claim the lowest free slot in the pool.

    `reserved` is mutated as slots are claimed -- this run's own prior
    allocations must count as taken immediately, since exec_cmd is async and
    a fresh `hyprctl clients` query right after wouldn't see them yet.
    """
    windows = PANES[pane]
    multi = len(windows) > 1
    for window in windows:
        title = window_title(title_base, pane, window["name"], multi)
        existing = find_by_title(title, clients)
        if existing:
            return str(existing["workspace"]["id"])
    for slot in NUMBERED_WORKSPACE_POOL:
        if slot not in reserved:
            reserved.add(slot)
            return str(slot)
    sys.exit(
        f"no free workspace left for {title_base}:{pane} "
        f"(all of {NUMBERED_WORKSPACE_POOL} are in use -- pack up a repo first)"
    )


def open_pane(cwd: Path, title_base: str, pane: str, clients: list[dict], reserved: set[int], cmd_for) -> bool:
    """Returns True if any window in the pane was newly created (as opposed
    to all of them already existing) -- callers use this to run fixups that
    must only happen once, at creation time.

    `cmd_for(pane, window)` is the window's command: resolve_window_cmd for a
    repo here, an ssh line for one on a host (open_remote)."""
    windows = PANES[pane]
    workspace = allocate_pane_workspace(title_base, pane, clients, reserved)
    multi = len(windows) > 1
    created_any = False
    for window in windows:
        title = window_title(title_base, pane, window["name"], multi)
        existing = find_by_title(title, clients)
        if existing:
            focus_address(existing["address"])
            continue
        cmd = cmd_for(pane, window)
        ghostty_cmd = build_ghostty_cmd(title, cwd, cmd)
        exec_cmd(ghostty_cmd, workspace)
        created_any = True
        if multi:
            # dwindle's placement depends on the real mapping order, which
            # can differ from dispatch order if exec_cmd calls fire faster
            # than Ghostty actually starts up -- wait for this one to map
            # before creating the next, so the pane's internal layout (and
            # fixup_dev_layout's assumptions about it) are deterministic.
            wait_for_title(title)
    return created_any


def wait_for_title(title: str, timeout: float = 5.0, interval: float = 0.15) -> dict | None:
    deadline = time.time() + timeout
    while time.time() < deadline:
        c = find_by_title(title)
        if c:
            return c
        time.sleep(interval)
    return None


def fixup_dev_layout(title_base: str) -> None:
    """gitui needs to end up full-height on the right (macOS layout parity:
    runserver top-left, shell bottom-left, gitui right at full height).
    dwindle's outer split deterministically puts the first-opened window
    (gitui, see config.py's PANES ordering) on the left -- flip it with a
    swapsplit layout message. Only call this once, right after the dev
    pane's windows are freshly created: swapsplit is a toggle, so calling it
    again on an already-correct layout would flip it right back.
    """
    title = window_title(title_base, "dev", "gitui", True)
    c = wait_for_title(title)
    if c:
        focus_address(c["address"])
        hypr_dispatch('hl.dsp.layout("swapsplit")')


def desktop_exec(desktop_file: str) -> str:
    path = Path.home() / ".local/share/applications" / f"{desktop_file}.desktop"
    for line in path.read_text().splitlines():
        if line.startswith("Exec="):
            return line[len("Exec=") :]
    raise RuntimeError(f"no Exec= line in {path}")


def open_shared_apps() -> None:
    clients = hypr_clients()
    for key in SHARED_APPS_ORDER:
        app = SHARED_APPS[key]
        existing = find_by_class(app["match_class"], clients)
        if existing:
            if str(existing["workspace"]["id"]) != app["workspace"]:
                move_and_focus(existing["address"], app["workspace"])
            else:
                focus_address(existing["address"])
            continue
        exec_cmd(app["cmd"] if "cmd" in app else desktop_exec(app["desktop_file"]))
        address = poll_for_class(app["match_class"])
        if address:
            move_and_focus(address, app["workspace"])
        else:
            print(f"warning: {key} did not appear within the timeout", file=sys.stderr)


def focus_first_pane(title_base: str) -> None:
    """Bring the view to this repo's first pane.

    Named workspaces aren't reachable through the SUPER+1-9/0 bindings (those
    are hard-bound to numbered workspaces only), so without this, opening a
    repo whose window happens to land off-screen -- or re-opening one that's
    already running after you've switched away -- leaves no way back except
    cycling every workspace on the system with SUPER+TAB. Focusing a specific
    window (not the workspace by name) is what reliably switches the visible
    workspace to it.
    """
    first_pane = PANE_ORDER[0]
    windows = PANES[first_pane]
    title = window_title(title_base, first_pane, windows[0]["name"], len(windows) > 1)
    c = wait_for_title(title)
    if c:
        focus_address(c["address"])


def open_workspace(title_base: str, cwd: Path, cmd_for) -> None:
    clients = hypr_clients()
    reserved = occupied_numbered_workspaces(clients)
    for pane in PANE_ORDER:
        created = open_pane(cwd, title_base, pane, clients, reserved, cmd_for)
        if pane == "dev" and created:
            fixup_dev_layout(title_base)
    open_shared_apps()
    focus_first_pane(title_base)


def open_repo(repo: Path) -> None:
    open_workspace(f"{TITLE_PREFIX}:{repo.name}", repo,
                   lambda pane, window: resolve_window_cmd(repo, pane, window))


def remote_title_name(host: str, name: str) -> str:
    """The repo part of a remote workspace's window titles: name@host, so it
    never collides with a checkout of the same repo here. Titles split on
    ':', which HOST_RE and NAME_RE both exclude."""
    return f"{name}@{host}"


def open_remote(host: str, name: str, port: int) -> None:
    title_base = f"{TITLE_PREFIX}:{remote_title_name(host, name)}"
    # The tunnel needs localhost:PORT free -- unless this workspace's own
    # runserver window already holds it, which is what re-opening finds.
    server_title = window_title(title_base, "dev", "runserver", len(PANES["dev"]) > 1)
    if not find_by_title(server_title) and not port_free(port):
        sys.exit(f"localhost:{port} is already taken here, so the tunnel cannot "
                 f"forward it -- stop what holds it, or pass --port")
    open_workspace(
        title_base, Path.home(),
        lambda pane, window: remote_command(host, name, REMOTE_ROLES[window["name"]], port),
    )


# ------------------------------------------------------------------- pack


def open_repo_names(clients: list[dict] | None = None) -> list[str]:
    clients = clients if clients is not None else hypr_clients()
    prefix = f"{TITLE_PREFIX}:"
    names = set()
    for c in clients:
        title = c["title"] or c["initialTitle"]
        if title.startswith(prefix):
            rest = title[len(prefix) :]
            names.add(rest.split(":", 1)[0])
    return sorted(names)


def kill_dev_server(repo: Path) -> None:
    repo_real = repo.resolve()
    for proc_dir in Path("/proc").glob("[0-9]*"):
        try:
            cwd = (proc_dir / "cwd").resolve()
            if cwd != repo_real:
                continue
            cmdline = (proc_dir / "cmdline").read_bytes().decode(errors="ignore")
            if "runserver" not in cmdline:
                continue
            os.kill(int(proc_dir.name), signal.SIGTERM)
        except (OSError, ValueError):
            continue


def close_shared_apps() -> None:
    clients = hypr_clients()
    for key in SHARED_APPS_ORDER:
        existing = find_by_class(SHARED_APPS[key]["match_class"], clients)
        if existing:
            close_address(existing["address"])


def close_repo_windows(title_name: str) -> None:
    """Close the windows of one workspace, by the repo part of their titles:
    a repo name here, or name@host for a remote one. A local repo's dev
    server is also hunted down by cwd; a remote one needs no hunt -- closing
    the window hangs up its ssh, and the host ends runserver with the pty."""
    title_base = f"{TITLE_PREFIX}:{title_name}"
    clients = hypr_clients()
    for c in clients:
        title = c["title"] or c["initialTitle"]
        if title == title_base or title.startswith(title_base + ":"):
            close_address(c["address"])
    if "@" not in title_name:
        kill_dev_server(find_repo(title_name))


def pack_repo(title_name: str) -> None:
    # Computed before closing: "is any *other* repo currently open",
    # independent of whether this one itself was among them (packing a repo
    # that was never open still counts as packing the last one if nothing
    # else is open).
    other_repo_open = any(name != title_name for name in open_repo_names())
    close_repo_windows(title_name)
    if not other_repo_open:
        close_shared_apps()


def pack_all() -> None:
    """Pack every currently open repo, then close the shared apps once at
    the end -- not via pack_repo's own last-repo check in a loop, which
    would race: closing a window is async (hyprctl dispatch returns before
    the app actually unmaps), so a second pack_repo call run immediately
    after the first can still see the just-closed repo's windows and think
    another repo is open. Since pack_all already knows by definition that
    nothing will be left open, it skips that check entirely.
    """
    for name in open_repo_names():
        close_repo_windows(name)
    close_shared_apps()


# --------------------------------------------------------------------- main


def main() -> None:
    parser = argparse.ArgumentParser(prog="launcher.py")
    sub = parser.add_subparsers(dest="action", required=True)

    host_help = ("the repo is on HOST (anything ssh accepts: a Tailscale name, "
                 "user@host, an ~/.ssh/config alias), found in ~/dev or ~/Work there")

    p_open = sub.add_parser("open", help="open or raise a repo's workspace")
    p_open.add_argument("--repo")
    p_open.add_argument("--host", help=host_help + "; needs key login: ssh-copy-id HOST")
    p_open.add_argument("--port", type=int, default=DEFAULT_PORT,
                        help=f"with --host, the dev port forwarded here (default {DEFAULT_PORT})")

    p_pack = sub.add_parser("pack", help="close a repo's workspace")
    pack_target = p_pack.add_mutually_exclusive_group()
    pack_target.add_argument("--repo")
    pack_target.add_argument("--all", action="store_true", help="close every open repo, and the shared apps with it")
    p_pack.add_argument("--host", help=host_help)

    args = parser.parse_args()

    if args.host and not HOST_RE.fullmatch(args.host):
        sys.exit(f"not a host ssh can be given bare: {args.host!r}")
    if args.repo and args.host and not NAME_RE.fullmatch(args.repo):
        sys.exit(f"with --host, --repo is a folder name on {args.host}, not a path: {args.repo!r}")

    if args.action == "open":
        # Neither --host nor --repo: ask where first (this machine, a known
        # host, or a new one). Naming a --repo alone means this machine.
        if not args.host and not args.repo:
            args.host = pick_host()
        if args.host:
            if not 0 < args.port < 65536:
                sys.exit(f"not a port: {args.port}")
            ssh_check(args.host)
            name = args.repo or fzf_pick(list_remote_repos(args.host), f"open {args.host}")
            open_remote(args.host, name, args.port)
        else:
            repo = find_repo(args.repo) if args.repo else find_repo(fzf_pick(list_repos(), "open"))
            open_repo(repo)
    elif args.action == "pack":
        if args.all:
            pack_all()
        elif args.repo and args.host:
            pack_repo(remote_title_name(args.host, args.repo))
        elif args.repo:
            pack_repo(find_repo(args.repo).name)
        else:
            # Remote workspaces are listed as name@host beside the local ones.
            pack_repo(fzf_pick(open_repo_names(), "pack"))


if __name__ == "__main__":
    main()
