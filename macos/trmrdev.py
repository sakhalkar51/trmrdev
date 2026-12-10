#!/usr/bin/env python3
"""trmrdev — launch a per-repo workspace in Rex. No tmux anywhere.

    trmrdev                   print the quick help
    trmrdev --no-upgrade      pick a repo with fzf and launch
    trmrdev --repo zeus       skip the picker
    trmrdev --upgrade         brew upgrade first
    trmrdev --host mini       the same workspace for a repo on another machine

Installing and checking dependencies is not this file's job — that lives in
the Makefile beside it: `make install`, `make check`.

Layout (ported 1:1 from the tmux windows this replaced):

    Tab  claude    claude, in the repo root
    Tab  dev       3 panes — runserver (top-left), shell (bottom-left),
                   gitui (right, full height)
    Tab  editor    nvim with the file explorer open

Where it lands:

    Each workspace is its own Rex session, labelled with the repo name, and
    the Rex app is switched to it. Packing up kills that session.

The session lives in the Rex server, not in the app's window: close the
window, or quit Rex, and the workspace is still there for the next
`trmrdev --repo X` to re-attach to. --suspend stops its servers and apps
but keeps it; only --kill ends it.

With --host, the repo lives on another machine (macOS or Linux) and every
pane is an ssh into it; the server pane's ssh also forwards the dev port, so
http://localhost:8000 here is runserver there. See the remote section below.

Rex is driven through its own `rex` CLI, so there is no third-party module to
install — hence no venv.

On a machine with nothing installed, run `make install` first — this file
cannot run there at all, because its shebang needs a python3 that a Mac
without the Command Line Tools does not have. The Makefile is shell for
exactly that reason.
"""

from __future__ import annotations

import argparse
import json
import os
import pwd
import re
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path

DEV_ROOT = Path.home() / "dev"
TOOL_DIR = Path(__file__).resolve().parent


def die(msg: str, code: int = 1) -> "None":
    print(f"trmrdev: {msg}", file=sys.stderr)
    sys.exit(code)


# ------------------------------------------------------------------ inputs

QUICK_HELP = """trmrdev — a per-repo workspace in Rex

  trmrdev -nu                       pick where (this machine, a known host,
                                    or type a new one), then a repo
  trmrdev -nu --repo zeus           skip the picker
  trmrdev -u                        brew upgrade first, then launch
  trmrdev -s --repo zeus            suspend it: servers and apps stop, the
                                    Rex session stays for the next open
  trmrdev -k --repo zeus            kill it: the Rex session ends too
  trmrdev -s | -k                   pick from what is open
  trmrdev -nu --host mini           a workspace for a repo on mini, over
                                    ssh; localhost:8000 here is its server
  trmrdev --help                    every launch option

The long forms all still work: -nu is --no-upgrade, -u is --upgrade,
-s is --suspend, -k is --kill.

Dependencies live in the Makefile, not here:

  make -C ~/trmrdev check           what is present and what is missing
  make -C ~/trmrdev install         install the missing, write the config

Bare `trmrdev` prints this. Skipping the upgrade is the default, so
--no-upgrade is how you say "just launch" out loud. Running it twice for the
same repo raises that workspace rather than building a second one, and
resumes it if it was suspended."""


def parse_args(argv: list[str]) -> "tuple[bool, Target | None, str, str, int]":
    # Bare `trmrdev` says what it can do rather than launching something.
    if not argv:
        print(QUICK_HELP)
        sys.exit(0)

    parser = argparse.ArgumentParser(
        prog="trmrdev",
        description="Launch a per-repo workspace in Rex: a claude tab, a "
        "3-pane dev tab and an editor tab. "
        "Dependencies are the Makefile's job: make install, make check.",
        epilog="Running trmrdev twice for the same repo raises the existing "
        "workspace instead of building a second one.",
    )

    upgrade = parser.add_mutually_exclusive_group()
    upgrade.add_argument(
        "-u", "--upgrade",
        dest="upgrade",
        action="store_true",
        help="run 'brew upgrade' before launching",
    )
    # argparse accepts a multi-character single-dash option, and -nu is
    # unambiguous here only because no -n exists to combine with.
    upgrade.add_argument(
        "-nu", "--no-upgrade",
        dest="upgrade",
        action="store_false",
        help="skip the upgrade (the default)",
    )
    parser.set_defaults(upgrade=False)

    parser.add_argument(
        "--repo",
        metavar="PATH",
        help="a directory under ~/dev, by name or full path. Omit it to pick "
        "one with fzf — but it is required where there is no terminal for fzf "
        "to draw in, such as an Apple Shortcut.",
    )

    close = parser.add_mutually_exclusive_group()
    close.add_argument(
        "-s", "--suspend",
        dest="action", action="store_const", const="suspend",
        help="suspend the workspace for --repo instead of opening it: stop "
        "its dev servers and the apps this tool started, keep the Rex session "
        "so the next open resumes it. Without --repo, pick an active one.",
    )
    close.add_argument(
        "-k", "--kill",
        dest="action", action="store_const", const="kill",
        help="kill the workspace for --repo: everything --suspend does, and "
        "end the Rex session with every tab and pane in it. Without --repo, "
        "pick from the open ones.",
    )
    parser.set_defaults(action="open")

    parser.add_argument(
        "--host",
        metavar="HOST",
        help="open the workspace for a repo on HOST (anything ssh accepts: a "
        "Tailscale name, user@host, an ~/.ssh/config alias). Every pane runs "
        "there over ssh, the repo is found in ~/dev or ~/Work on HOST, and the "
        "server pane forwards --port, so http://localhost:PORT here is "
        "runserver there. Needs key login: ssh-copy-id HOST.",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=DEFAULT_PORT,
        help=f"with --host, the dev port runserver binds on HOST and the "
        f"tunnel forwards here (default {DEFAULT_PORT})",
    )

    # What a remote workspace's pane runs (remote_command): exec that pane's
    # ssh. Internal, so hidden from --help.
    parser.add_argument("--pane", choices=REMOTE_ROLES, help=argparse.SUPPRESS)

    parser.add_argument(
        "--list-open",
        dest="list_open",
        action="store_true",
        help="print each workspace open in Rex as '<name><TAB>open' or "
        "'<name><TAB>suspended', and exit; a remote one is named "
        "<repo>@<host>. The Spotlight app reads this to mark them.",
    )
    # The app's Where? list and a host's repo list. Machine-readable, for
    # the app; the terminal has the fzf pickers instead.
    parser.add_argument(
        "--list-hosts", dest="list_hosts", action="store_true",
        help="print each known host as '<host><TAB><used>,<online>' (each "
        "yes or no), and exit",
    )
    parser.add_argument(
        "--list-repos", dest="list_repos", action="store_true",
        help="with --host, print the host's repos, one per line, and exit; "
        "fails with the fix if ssh to it needs a password",
    )
    parser.add_argument(
        "--cached", action="store_true",
        help="with --list-repos, print the list as last fetched, without "
        "ssh (empty if never fetched)",
    )
    parser.add_argument(
        "--this-host", dest="this_host", action="store_true",
        help="print this machine's host name (its MagicDNS name when "
        "Tailscale is up) and exit",
    )

    args = parser.parse_args(argv)

    if args.list_open:
        state = load_state()
        for repo in open_workspaces():
            suspended = state.get(str(repo), {}).get("suspended")
            print(f"{repo.name}\t{'suspended' if suspended else 'open'}")
        # Remote ones from the state file, but only while Rex still has
        # them: "open" means what --suspend and --kill would find.
        for key, entry in sorted(state.items()):
            if key.startswith("/"):
                continue
            target = Target.from_key(key, entry)
            if find_session(target.label, entry.get("session", "")):
                print(f"{target.label}\t{'suspended' if entry.get('suspended') else 'open'}")
        sys.exit(0)

    if args.list_hosts:
        for host, used, online in known_hosts():
            print(f"{host}\t{'yes' if used else 'no'},{'yes' if online else 'no'}")
        sys.exit(0)

    if args.this_host:
        print(this_host())
        sys.exit(0)

    if args.list_repos:
        if not args.host or not HOST_RE.fullmatch(args.host):
            die("--list-repos needs --host HOST")
        if args.cached:
            print("\n".join(cached_repos(args.host)))
            sys.exit(0)
        # ssh_check first: its failure names the fix, and its success is
        # what remembers a host typed into the app's Add Host.
        ssh_check(args.host)
        print("\n".join(remote_repos(args.host)))
        sys.exit(0)

    if args.host and not HOST_RE.fullmatch(args.host):
        die(f"not a host ssh can be given bare: {args.host!r}")
    if not 0 < args.port < 65536:
        die(f"not a port: {args.port}")

    target = None
    if args.repo and args.host:
        if not NAME_RE.fullmatch(args.repo):
            die(f"with --host, --repo is a folder name in ~/dev or ~/Work on "
                f"{args.host}, not a path: {args.repo!r}")
        target = Target.remote(args.host, args.repo, args.port)
        if args.pane:
            exec_pane(target, args.pane)
    elif args.repo:
        repo = Path(args.repo).expanduser()
        if not repo.is_absolute():
            repo = DEV_ROOT / repo
        repo = repo.resolve()
        if not repo.is_dir():
            die(f"not a directory: {repo}")
        target = Target.local(repo)

    return args.upgrade, target, args.action, args.host or "", args.port


def has_tty() -> bool:
    """fzf draws on /dev/tty, not stdin — a Shortcut has neither."""
    try:
        os.close(os.open("/dev/tty", os.O_RDONLY))
        return True
    except OSError:
        return False


def pick_repo() -> Path:
    if not DEV_ROOT.is_dir():
        die(f"{DEV_ROOT} does not exist")
    candidates = sorted(p for p in DEV_ROOT.iterdir() if p.is_dir())
    if not candidates:
        die(f"no repos under {DEV_ROOT}")

    if not has_tty():
        listing = "\n  ".join(p.name for p in candidates)
        die(
            "no terminal to draw fzf in — name the repo with --repo instead. "
            f"Available:\n  {listing}"
        )

    if not shutil.which("fzf"):
        die("fzf not found on PATH")

    picked = subprocess.run(
        ["fzf", "--prompt=trmrdev > "],
        input="\n".join(str(p) for p in candidates),
        capture_output=True,
        text=True,
    )
    chosen = picked.stdout.strip().splitlines()
    if picked.returncode != 0 or not chosen:
        sys.exit(0)  # cancelled
    return Path(chosen[0])


# ------------------------------------------------------------------- probes

# venv ships one activate script per shell family; plain `activate` is the
# POSIX one (bash, zsh) and is a syntax error in fish or csh.
ACTIVATE_SUFFIX = {"fish": ".fish", "csh": ".csh", "tcsh": ".csh"}


def login_shell() -> str:
    """The shell a pane runs. Rex starts the account's login shell when a
    block names no `shell`, so read that — not $SHELL, which is whatever
    the process calling trmrdev happened to inherit."""
    try:
        return Path(pwd.getpwuid(os.getuid()).pw_shell).name
    except KeyError:
        return Path(os.environ.get("SHELL", "")).name


def find_activate(repo: Path) -> "Path | None":
    """Both venv conventions live under ~/dev: `.venv/` (xenocrates, sitedump)
    and `venv/` (eninesites, zeus). Within one, the activate script matching
    the pane's shell wins, falling back to the POSIX one."""
    suffix = ACTIVATE_SUFFIX.get(login_shell(), "")
    for venv in (repo / ".venv", repo / "venv"):
        for name in dict.fromkeys(("activate" + suffix, "activate")):
            candidate = venv / "bin" / name
            if candidate.is_file():
                return candidate
    return None


def find_manage(repo: Path) -> "Path | None":
    """manage.py sits at the repo root in the single-project repos, but one
    level down in the pypkg+server shape (xenocrates: server/manage.py)."""
    if (repo / "manage.py").is_file():
        return repo / "manage.py"
    for child in sorted(repo.iterdir()):
        if child.is_dir() and not child.name.startswith("."):
            if (child / "manage.py").is_file():
                return child / "manage.py"
    return None


# -------------------------------------------------------------------- panes

class DevError(Exception):
    """A failure reported while building the workspace."""


class Pane:
    """One terminal: a label, a working directory, a command to land on.

    `setup` is the plumbing — venv, pane label — and is wiped from the
    screen before `run` takes over, so the pane opens on its program (or a
    clean prompt), not on the lines this script typed to get there.

    Where a pane sits in its tab is build()'s business, not the pane's.
    """

    def __init__(
        self,
        label: str,
        cwd: Path,
        *setup: str,
        run: str = "",
    ) -> None:
        self.label = label
        self.cwd = cwd

        # No `cd` here: the Rex block is created with its working directory
        # (see block()), so the terminal starts where it
        # belongs instead of walking there in full view.
        #
        # The pane label is set from inside the shell rather than over the API.
        # oh-my-zsh's termsupport rewrites the name in preexec — which fires on
        # this very line, after any name we could have set beforehand — so the
        # only ordering that survives is: disable it, then set the title as a
        # step of the line itself. DISABLE_AUTO_TITLE is read at hook time, so
        # exporting it here is enough, and it is scoped to this pane; other
        # shells keep their cwd titles.
        #
        # `clear` is the last plumbing step: \033[3J takes the scrollback with
        # it, so the typed line is gone rather than one page up. It has to come
        # before `run`, because `run` is usually a program that never returns.
        # `command clear` is the real one: the shell's own `clear` may be a
        # function that prints fastfetch after clearing (the fish config does
        # that in Rex), which would leave it above the pane's program. It also
        # wipes the fastfetch the shell printed when it started.
        steps = [
            "export DISABLE_AUTO_TITLE=true",
            f"printf '\\033]0;%s\\a' {shlex.quote(label)}",
            *(s for s in setup if s),
            "command clear && printf '\\033[3J'",
        ]
        if run:
            steps.append(run)
        self.command = " && ".join(steps)


def plan(repo: Path) -> "dict[str, list[Pane]]":
    activate = find_activate(repo)
    manage = find_manage(repo)
    source = f"source {shlex.quote(str(activate))}" if activate else ""

    server = Pane(
        "server",
        manage.parent if manage else repo,
        source,
        run="python manage.py runserver" if manage else "",
    )
    # build() unpacks dev as (server, gitui, shell) and places them: server
    # top-left, shell bottom-left, gitui full height on the right.
    return {
        "claude": [Pane("claude", repo, source, run="claude")],
        "dev": [
            server,
            Pane("gitui", repo, run="gitui"),
            Pane("shell", repo, source),
        ],
        # :Neotree exists because the overlay enables LazyVim's neo-tree
        # extra; stock LazyVim 14+ ships the snacks explorer instead and this
        # command would fail.
        "editor": [Pane("editor", repo, run="nvim +Neotree")],
    }


# ------------------------------------------------------------------ remote

# A remote workspace is the same three tabs, but every pane is an ssh into
# another machine — macOS or Linux — where the repo, its venv, claude, gitui
# and nvim all live. Only the terminals are here.
#
# The server pane's ssh also carries the tunnel (-L PORT:127.0.0.1:PORT), so
# http://localhost:PORT here reaches runserver there, and the two share one
# lifetime: Ctrl-C ends runserver, which ends that ssh and the forward with
# it; retyping the line (as resume() does) brings both back. A tunnel in a
# pane of its own would outlive the server it points at, and need its own
# place in the layout. The omarchy port builds the same command; keep the
# two REMOTE_SCRIPTs identical.

DEFAULT_PORT = 8000
# Bare words only: both are spliced into a command line two shells deep.
HOST_RE = re.compile(r"[A-Za-z0-9._@-]+")
NAME_RE = re.compile(r"[A-Za-z0-9._-]+")

# What each remote pane runs on the server: sh -c REMOTE_SCRIPT trmrdev NAME
# ROLE PORT. POSIX sh on purpose, because the server's login shell is
# whatever its owner chose — bash on Linux, zsh or fish on a Mac — and ssh
# hands the command line to that shell first. That is also why it is one line
# with no single quote and no backslash: every one of those shells reads a
# single-quoted string with neither in it the same way (fish treats \ and '
# as escapes even inside single quotes), and the client types it into a
# shell where a newline would submit half of it.
#
# It finds the repo under ~/dev (the macOS layout) or ~/Work (omarchy), the
# venv in it or beside it, and puts Homebrew and ~/.local/bin on PATH, which
# a non-interactive ssh session does not get from a Mac. runserver binds
# 127.0.0.1 only — the tunnel is the way in, not the network — and when it
# ends the ssh ends; every other role drops to a login shell on the server.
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

# The repos a host offers, for the picker: folder names under ~/dev and ~/Work.
REMOTE_LIST = (
    'for d in "$HOME/dev" "$HOME/Work"; do for p in "$d"/*/; do '
    'if [ -d "$p" ]; then basename "$p"; fi; done; done'
)
assert "'" not in REMOTE_LIST and "\\" not in REMOTE_LIST

# Keepalives so a dropped network ends the ssh within ~90s instead of
# leaving a pane frozen on a dead connection.
SSH_OPTS = ("-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3")


@dataclass(frozen=True)
class Target:
    """What a workspace is for: a repo here, or a repo by name on a host.

    `key` names it in the state file (the repo path, or host:name) and
    `label` names its Rex session (the repo name, or name@host, so a remote
    workspace never collides with a local checkout of the same repo).
    """
    key: str
    label: str
    repo: "Path | None" = None
    host: str = ""
    port: int = DEFAULT_PORT

    @classmethod
    def local(cls, repo: Path) -> "Target":
        return cls(key=str(repo), label=repo.name, repo=repo)

    @classmethod
    def remote(cls, host: str, name: str, port: int = DEFAULT_PORT) -> "Target":
        return cls(key=f"{host}:{name}", label=f"{name}@{host}", host=host, port=port)

    @classmethod
    def from_key(cls, key: str, entry: dict) -> "Target":
        """Rebuild a target from its state-file key: paths are absolute, so
        anything else is host:name."""
        if key.startswith("/"):
            return cls.local(Path(key))
        host, _, name = key.partition(":")
        return cls.remote(host, name, entry.get("port", DEFAULT_PORT))

    @property
    def name(self) -> str:
        return self.label.split("@", 1)[0] if self.host else self.label


REMOTE_ROLES = ("claude", "server", "gitui", "shell", "editor")


def remote_argv(target: Target, role: str) -> "list[str]":
    """The ssh that runs one pane's role on the target host, as argv."""
    argv = ["ssh", "-t", *SSH_OPTS]
    if role == "server":
        # ExitOnForwardFailure: if the port is taken here, say so and stop,
        # rather than run a server nothing can reach.
        argv += ["-o", "ExitOnForwardFailure=yes",
                 "-L", f"{target.port}:127.0.0.1:{target.port}"]
    remote = (f"sh -c {shlex.quote(REMOTE_SCRIPT)} trmrdev "
              f"{target.name} {role} {target.port}")
    return [*argv, target.host, remote]


def remote_command(target: Target, role: str) -> str:
    """The line typed into a remote pane: this launcher again, with --pane,
    which execs remote_argv() — not the ssh line itself.

    The ssh line is over 1000 bytes, and a pane's line is typed before its
    shell reads it, into the terminal's canonical-mode buffer, which macOS
    caps at 1024 bytes (MAX_CANON): the rest is dropped, and the shell is
    left in an open quote. The server pane's line, the longest, was cut at
    `exec "${SHELL:-/bin` the first time this ran. Exec'ing from here also
    keeps the local shell, fish or not, from ever parsing the script.
    """
    return shlex.join([str(Path(__file__).resolve()), "--pane", role,
                       "--host", target.host, "--repo", target.name,
                       "--port", str(target.port)])


def exec_pane(target: Target, role: str) -> "None":
    """Become the pane's ssh. clean_env, as for every process trmrdev
    starts: the remote claude must not inherit this machine's CLAUDE*."""
    argv = remote_argv(target, role)
    os.execvpe(argv[0], argv, clean_env())


def ssh_check(host: str) -> None:
    """Fail now, with the fix, rather than in five panes at once.

    BatchMode refuses to prompt: every pane opens its own ssh at the same
    moment, and five simultaneous password prompts are not a workspace.
    """
    done = subprocess.run(
        ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", host, "true"],
        capture_output=True, text=True, stdin=subprocess.DEVNULL,
    )
    if done.returncode != 0:
        die(f"cannot ssh to {host} without a password "
            f"({done.stderr.strip() or 'no reason given'}).\n"
            f"  Is it up? tailscale status\n"
            f"  Key login, once: ssh-copy-id {host}\n"
            f"  On the host: Remote Login on (macOS), or "
            f"systemctl enable --now sshd (Linux)")
    remember_host(host)


# Hosts that have passed ssh_check, offered first by pick_host(). Machine
# state beside the state file, for the same reason it lives there.
HOSTS_FILE = Path.home() / ".local/state/trmrdev/hosts.json"


def load_hosts() -> "list[str]":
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


def tailnet_peers() -> "list[str]":
    """The online peers of the tailnet this machine is on, by MagicDNS name
    (the first label of DNSName — what ssh resolves), never this machine.
    Empty when tailscale is missing or down: the picker still works."""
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


LOCAL_CHOICE = "local"


def known_hosts() -> "list[tuple[str, bool, bool]]":
    """(host, used before, online on the tailnet), sorted by name: the hosts
    used before (and any with an open workspace), and the tailnet's online
    peers. What both the fzf picker and the app's Where? list offer."""
    used = set(load_hosts())
    used |= {Target.from_key(k, v).host for k, v in load_state().items()
             if not k.startswith("/")}
    online = set(tailnet_peers())
    return [(h, h in used, h in online) for h in sorted(used | online)]


def pick_host() -> str:
    """Where to open: "" for this machine, else a host.

    Offers this machine and known_hosts(). A name typed that matches none of
    them is taken as a new host: --print-query hands back the query, and fzf
    exits 1 when Enter is pressed on no match.
    """
    rows = [f"{LOCAL_CHOICE}\tthis machine"]
    for host, used, online in known_hosts():
        notes = [n for n, yes in (("used before", used),
                                  ("online on the tailnet", online)) if yes]
        rows.append(f"{host}\t{', '.join(notes)}")
    picked = subprocess.run(
        ["fzf", "--prompt=trmrdev where > ", "--print-query",
         "--delimiter=\t", "--header=Enter to choose, or type a new host and Enter"],
        input="\n".join(rows), capture_output=True, text=True,
    )
    lines = picked.stdout.splitlines()
    if picked.returncode == 0 and len(lines) > 1:
        choice = lines[1].split("\t", 1)[0]
    elif picked.returncode == 1 and lines and lines[0].strip():
        choice = lines[0].strip()
    else:
        sys.exit(0)  # cancelled
    if choice == LOCAL_CHOICE:
        return ""
    if not HOST_RE.fullmatch(choice):
        die(f"not a host ssh can be given bare: {choice!r}")
    return choice


def port_free(port: int) -> bool:
    """True if nothing here listens on localhost:port yet."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        try:
            s.bind(("127.0.0.1", port))
            return True
        except OSError:
            return False


# Each host's repo list as last fetched, so Spotlight can suggest a host's
# repos at once instead of waiting on ssh; the app refreshes it behind.
REPOS_CACHE = Path.home() / ".local/state/trmrdev/repos.json"


def cached_repos(host: str) -> "list[str]":
    try:
        names = json.loads(REPOS_CACHE.read_text()).get(host, [])
    except (FileNotFoundError, json.JSONDecodeError, AttributeError):
        return []
    return [n for n in names if isinstance(n, str) and NAME_RE.fullmatch(n)]


def remote_repos(host: str) -> "list[str]":
    listed = subprocess.run(
        ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", host,
         f"sh -c {shlex.quote(REMOTE_LIST)}"],
        capture_output=True, text=True, stdin=subprocess.DEVNULL,
    )
    names = sorted({n for n in listed.stdout.split() if NAME_RE.fullmatch(n)})
    if listed.returncode == 0:
        try:
            cache = json.loads(REPOS_CACHE.read_text())
            if not isinstance(cache, dict):
                cache = {}
        except (FileNotFoundError, json.JSONDecodeError):
            cache = {}
        cache[host] = names
        REPOS_CACHE.parent.mkdir(parents=True, exist_ok=True)
        REPOS_CACHE.write_text(json.dumps(cache, indent=1, sort_keys=True))
    return names


def this_host() -> str:
    """This machine's own host name, as other machines would name it: its
    MagicDNS name when Tailscale is up (what `ssh` from a peer resolves),
    else its local host name. Spotlight offers it as the "local" host."""
    try:
        done = subprocess.run(["tailscale", "status", "--json"],
                              capture_output=True, text=True, timeout=5)
        name = (json.loads(done.stdout).get("Self", {}).get("DNSName") or "").split(".", 1)[0]
        if done.returncode == 0 and HOST_RE.fullmatch(name):
            return name
    except (OSError, subprocess.TimeoutExpired, json.JSONDecodeError, AttributeError):
        pass
    done = subprocess.run(["scutil", "--get", "LocalHostName"], capture_output=True, text=True)
    return (done.stdout.strip() or socket.gethostname().split(".", 1)[0]).lower()


def pick_remote_repo(host: str, port: int) -> Target:
    names = remote_repos(host)
    if not names:
        die(f"no repos in ~/dev or ~/Work on {host} — name one with --repo")
    if not has_tty() or not shutil.which("fzf"):
        die(f"name the repo with --repo. On {host}:\n  " + "\n  ".join(names))
    picked = subprocess.run(
        ["fzf", f"--prompt=trmrdev {host} > "],
        input="\n".join(names), capture_output=True, text=True,
    )
    chosen = picked.stdout.strip().splitlines()
    if picked.returncode != 0 or not chosen:
        sys.exit(0)  # cancelled
    return Target.remote(host, chosen[0], port)


def plan_remote(target: Target) -> "dict[str, list[Pane]]":
    """plan()'s shape for a remote repo: same tabs, same panes, same labels,
    so build(), repair() and resume() need not know the difference. The
    terminals start in ~ here; where they land on the host is the script's."""
    home = Path.home()
    return {
        "claude": [Pane("claude", home, run=remote_command(target, "claude"))],
        "dev": [
            Pane("server", home, run=remote_command(target, "server")),
            Pane("gitui", home, run=remote_command(target, "gitui")),
            Pane("shell", home, run=remote_command(target, "shell")),
        ],
        "editor": [Pane("editor", home, run=remote_command(target, "editor"))],
    }


# ------------------------------------------------------------------- state

# What each open workspace opened, so closing undoes exactly that and no more.
# Kept outside the tool directory on purpose: that directory is what gets
# zipped and shared, and this is machine state, not part of the program.
STATE_FILE = Path.home() / ".local/state/trmrdev/workspaces.json"


def load_state() -> dict:
    try:
        return json.loads(STATE_FILE.read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        return {}


def save_state(state: dict) -> None:
    STATE_FILE.parent.mkdir(parents=True, exist_ok=True)
    STATE_FILE.write_text(json.dumps(state, indent=1, sort_keys=True))


def app_running(app_name: str) -> bool:
    """True if that .app has a live process, asked by bundle rather than name.

    pgrep is not trustworthy here: it failed to match Ghostty at all — not by
    name, not with -f against the full command line — even while Ghostty was
    the parent of the shell asking. `ps` sees it. Getting this wrong is not
    cosmetic: a false "not running" means --kill quits an app the owner
    had open before trmrdev ran.

    Matching the bundle path also sidesteps guessing executable names, which
    do not follow the app (VS Code runs as Electron, Firefox Developer
    Edition as firefox).
    """
    listing = subprocess.run(
        ["ps", "-eo", "comm"], capture_output=True, text=True
    ).stdout
    return f"/{app_name}.app/" in listing


def quit_app(name: str) -> bool:
    return subprocess.run(
        ["osascript", "-e", f'tell application "{name}" to quit'],
        capture_output=True,
    ).returncode == 0


def repo_servers(repo: Path) -> "list[int]":
    """PIDs of dev servers running inside this repo.

    Closing the window SIGHUPs its shells, but a runserver started in a pane
    routinely survives that and keeps the port — so closing up has to find and
    end them by working directory rather than trusting the window to do it.
    """
    found = subprocess.run(
        ["pgrep", "-f", "manage.py runserver"], capture_output=True, text=True
    )
    pids = []
    for pid in found.stdout.split():
        cwd = subprocess.run(
            ["lsof", "-a", "-p", pid, "-d", "cwd", "-Fn"],
            capture_output=True, text=True,
        ).stdout
        for line in cwd.splitlines():
            if not line.startswith("n"):
                continue
            path = line[1:]
            if path == str(repo) or path.startswith(f"{repo}/"):
                pids.append(int(pid))
                break
    return pids


# ------------------------------------------------------------- desktop apps

# (app name, System Events process name, opens the repo). The process name is
# not derivable from the app name — Firefox Developer Edition reports itself as
# lowercase "firefox", and Visual Studio Code as "Code".
#
# Slack is not here on purpose: it is not per repo, it raises itself once it
# has loaded whatever the launch asked, and it is better left running all day
# than started and quit with each workspace.
# Empty: VS Code and Firefox Developer Edition were dropped. An entry looks like
# ("Visual Studio Code", "Code", True).
DESKTOP_APPS: "tuple[tuple[str, str, bool], ...]" = ()

# macOS exposes native fullscreen only as an accessibility attribute, so this
# needs Accessibility permission for whichever app runs trmrdev — Rex,
# Terminal or Shortcuts otherwise. Nothing else drives it: none of these three
# apps has an AppleScript dictionary, and no launch flag opens them fullscreen.
# Strictly a setter, never a toggle, and a no-op when the window is already
# fullscreen. An earlier version left fullscreen and re-entered it; exiting
# starts an animation that the re-entry races, so apps which launched already
# fullscreen ended up windowed. Leaving a fullscreen window alone is both
# correct and idempotent.
FULLSCREEN = """
tell application "System Events"
  tell process "{process}"
    set waited to 0
    repeat until (count of windows) > 0 or waited > 80
      delay 0.25
      set waited to waited + 1
    end repeat
    if (count of windows) is 0 then error "no accessibility window"
    if not (value of attribute "AXFullScreen" of window 1) then
      -- No `set frontmost`: the attribute takes effect on a background
      -- window too, and raising each app would put it in front of the work.
      set value of attribute "AXFullScreen" of window 1 to true
    end if
  end tell
end tell
"""

NO_ACCESSIBILITY = (
    "not allowed assistive access",
    "assistive access",
)


def start_desktop_apps(repo: Path) -> "list[str]":
    """Launch the companion apps; return the ones this run actually started.

    Fullscreen comes later, so the apps get their startup time for free while
    the workspace is being built.

    Whether *we* started an app decides whether --suspend or --kill may quit
    it later. An
    app the owner already had open is not ours to close, and the only moment
    that is knowable is here, before we launch anything.
    """
    launched = []
    for name, process, opens_repo in DESKTOP_APPS:
        if not (Path("/Applications") / f"{name}.app").is_dir():
            print(f"trmrdev: {name} is not installed, skipping", file=sys.stderr)
            continue
        was_running = app_running(name)
        # -g: launch in the background. The companions open beside the work,
        # not over it; Rex is brought forward on its own at the end.
        argv = ["open", "-g", "-a", name]
        if opens_repo:
            argv.append(str(repo))
        subprocess.run(argv, check=False)
        if not was_running:
            launched.append(name)
    return launched


# Rex itself goes fullscreen the same way, and only this way: its own
# client.window.fullscreen.toggle action is a toggle with no readable state,
# the trap described above.
FULLSCREEN_APPS = (*((name, process) for name, process, _ in DESKTOP_APPS), ("Rex", "Rex"))


def fullscreen_desktop_apps() -> None:
    """Send each running companion app, and Rex, to its own Space."""
    denied = False
    for name, process in FULLSCREEN_APPS:
        if not (Path("/Applications") / f"{name}.app").is_dir():
            continue
        result = subprocess.run(
            ["osascript", "-e", FULLSCREEN.format(process=process)],
            capture_output=True,
            text=True,
        )
        if result.returncode == 0:
            continue

        error = result.stderr.strip()
        if any(marker in error for marker in NO_ACCESSIBILITY):
            denied = True
            break

        # System Events can only enumerate windows on the ACTIVE Space, so an
        # app that is already fullscreen on a Space of its own reports no
        # window at all. That is the steady state this aims for, not a fault,
        # and it is silent on purpose. Forcing the issue with the ctrl-cmd-F
        # menu shortcut is not an option either: it toggles, so firing it
        # blindly turns fullscreen OFF for exactly the apps already correct.
        # These apps remember fullscreen across launches, so one manual
        # ctrl-cmd-F is all any of them ever needs.
        if "no accessibility window" in error:
            continue

        print(f"trmrdev: could not fullscreen {name} ({error})", file=sys.stderr)

    if denied:
        print(
            "trmrdev: fullscreen needs Accessibility permission.\n"
            "  Grant it to the app you run trmrdev from (Rex, Terminal, "
            "Shortcuts) in\n"
            "  System Settings > Privacy & Security > Accessibility, then run "
            "trmrdev again.\n"
            "  The workspace itself is up; only the other apps are not "
            "fullscreen.",
            file=sys.stderr,
        )


# ---------------------------------------------------------------------- Rex

REX_APP = Path("/Applications/Rex.app")
# The CLI ships inside the app bundle and is not on PATH until `make link`
# puts it there; falling back to the bundle keeps a fresh install working.
REX_BUNDLED = REX_APP / "Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
SHELL_FLAVOR = "com.superlogical.terminal.shell"

# The tab (Rex: window) labels this tool creates. A session whose label is the
# repo name is only taken for ours when it also has these windows, so a session
# you happened to name after a repo is never raised or killed by mistake.
TAB_TITLES = ("claude", "dev", "editor")


class RexError(Exception):
    """Rex refused something we asked of it."""


def clean_env() -> dict:
    """Our environment minus CLAUDE*.

    The rex CLI autostarts a missing server, and `open` hands our environment
    to the app it launches; either way every pane's shell inherits it. Running
    trmrdev from inside a Claude Code session would otherwise leak
    CLAUDE_CODE_CHILD_SESSION into the new claude, silently disabling its
    transcript saving.
    """
    return {k: v for k, v in os.environ.items() if not k.startswith("CLAUDE")}


def rex_bin() -> str:
    found = shutil.which("rex")
    if found:
        return found
    if REX_BUNDLED.is_file():
        return str(REX_BUNDLED)
    die(f"rex not found on PATH or at {REX_BUNDLED} — install Rex, then `make link`")
    return ""   # unreachable


def rex(*args: str) -> str:
    """Run one rex command and hand back its stdout.

    stdin is closed on purpose: `rex api call` reads its ARGS from stdin when
    given `-`, and an inherited terminal would leave it waiting.
    """
    done = subprocess.run(
        [rex_bin(), *args],
        capture_output=True, text=True, stdin=subprocess.DEVNULL, env=clean_env(),
    )
    if done.returncode != 0:
        raise RexError(done.stderr.strip() or f"rex {args[0]} failed")
    return done.stdout.strip()


def rex_call(method: str, payload: dict, session: str = "") -> dict:
    argv = ["api", "call"]
    if session:
        argv += ["-s", session]
    out = rex(*argv, method, json.dumps(payload))
    return json.loads(out) if out else {}


def ensure_rex() -> None:
    """Open the Rex app. The server is separate and the CLI starts it on
    demand, so the app is only needed to see the workspace — but that is the
    point of launching one."""
    if not REX_APP.is_dir():
        die(f"Rex is not installed at {REX_APP}")
    # -g: running, not in front. The launcher never moves the focus; whoever
    # ran it — the trmrdev app, or a terminal — keeps it.
    subprocess.run(["open", "-g", "-a", str(REX_APP)], check=False, env=clean_env())


def block(pane: "Pane") -> dict:
    """A layout leaf for one pane. The working directory is given to the
    terminal at birth, so it starts where it belongs instead of walking there."""
    return {"block": {
        "flavor": SHELL_FLAVOR,
        "label": pane.label,
        "options": {"cwd": str(pane.cwd)},
    }}


def left_column(server: "Pane", shell: "Pane") -> dict:
    """The dev tab's left column: server on top, shell below. vertical puts
    `before` on top of `after`."""
    return {"split": {
        "direction": "vertical", "ratio": 0.5,
        "before": block(server), "after": block(shell),
    }}


def tabs(layout: "dict[str, list[Pane]]") -> "list[tuple[str, dict, list[Pane]]]":
    """Each tab in order: (label, layout node, its panes in block_ids order).

    block_ids come back in layout order, each split's before side first, so
    the pane list is the order Rex will report the new blocks in.
    """
    server, gitui, shell = layout["dev"]
    return [
        ("claude", block(layout["claude"][0]), layout["claude"]),
        # horizontal puts `before` left of `after`: gitui keeps the full
        # height on the right, server and shell share the left column.
        ("dev", {"split": {
            "direction": "horizontal", "ratio": 0.5,
            "before": left_column(server, shell), "after": block(gitui),
        }}, [server, shell, gitui]),
        ("editor", block(layout["editor"][0]), layout["editor"]),
    ]


def type_commands(session: str, block_ids: "list[str]", panes: "list[Pane]") -> None:
    """Type each pane's command line into its new shell.

    Typed rather than given as the block's program: a pane started on `claude`
    or `runserver` would close when that exits, and these panes are meant to
    drop back to a prompt. The shell buffers what arrives before its first
    prompt, so there is nothing to wait for.
    """
    for block_id, pane in zip(block_ids, panes):
        if pane.command:
            rex_call("com.superlogical.terminal.write", {
                "block_id": block_id, "args": {"data": pane.command + "\n"},
            }, session=session)


def build(layout: "dict[str, list[Pane]]", label: str) -> str:
    """Build the whole workspace as one Rex session; return its id.

    One session.create call: Rex creates every window or none, so a failure
    leaves no half-built workspace behind to find later.
    """
    plan_tabs = tabs(layout)
    created = rex_call("session.create", {
        "label": label,
        "initial_windows": [
            {"window_label": label, "layout": node} for label, node, _ in plan_tabs
        ],
    })
    session = created["session_id"]
    windows = created["initial_windows"]
    for window, (_, _, panes) in zip(windows, plan_tabs):
        type_commands(session, window["block_ids"], panes)

    # The last window created becomes active; the work starts in claude.
    rex_call("session.focus_window",
             {"window_id": windows[0]["window_id"]}, session=session)
    return session


def repair(session: str, layout: "dict[str, list[Pane]]") -> "list[str]":
    """Put back whatever of the workspace was closed; return what was restored.

    Setup is idempotent, so on an existing session it converges rather than
    rebuilds: a missing tab is recreated in its place, a missing dev pane is
    split back in beside the ones that survived. Panes that exist are never
    touched, whatever runs in them, and panes you added are left alone.
    Focus does not move: new windows and splits are made in the background.
    """
    restored: list[str] = []
    view = rex_call("session.view", {}, session=session)
    windows = {w.get("label"): w for w in view.get("windows", [])}
    order = [label for label, _, _ in tabs(layout)]

    for label, node, panes in tabs(layout):
        window = windows.get(label)
        if window is None:
            made = rex_call("session.new_window", {
                "window_label": label, "layout": node, "focus": False,
            }, session=session)
            type_commands(session, made["block_ids"], panes)
            windows[label] = {"window_id": made["window_id"], "label": label}
            restored.append(f"the {label} tab")
        elif label == "dev":
            restored += repair_dev(session, window, layout)

    # A recreated tab lands at the end; put each back before its successor,
    # working from the back. From the front, placing dev before editor after
    # claude before dev drags dev away from claude again.
    for label, successor in reversed(list(zip(order, order[1:]))):
        rex_call("session.move_window", {
            "window_id": windows[label]["window_id"],
            "before_window_id": windows[successor]["window_id"],
        }, session=session)
    return restored


def repair_dev(session: str, window: dict, layout: "dict[str, list[Pane]]") -> "list[str]":
    """Split the dev tab's missing panes back in beside the survivors.

    The left column is mended first, so that gitui, if it too is missing, is
    split off the whole tab and gets the full height on the right again.
    """
    server, gitui, shell = layout["dev"]
    tiled = next((l for l in window.get("layers", []) if l.get("kind") == "tiled"), None)
    if tiled is None:
        return []
    have = {b.get("label"): b["block_id"] for b in tiled.get("blocks", [])}
    restored: list[str] = []

    def split(anchor: str, direction: str, side: str, node: dict, panes: "list[Pane]") -> None:
        made = rex_call("session.new_split", {
            "anchor_id": anchor, "direction": direction, "side": side,
            "layout": node, "focus": False,
        }, session=session)
        type_commands(session, made["block_ids"], panes)
        for pane, block_id in zip(panes, made["block_ids"]):
            have[pane.label] = block_id
        restored.extend(f"the {p.label} pane" for p in panes)

    if server.label not in have and shell.label not in have:
        if gitui.label in have:
            split(have[gitui.label], "horizontal", "before",
                  left_column(server, shell), [server, shell])
    elif server.label not in have:
        split(have[shell.label], "vertical", "before", block(server), [server])
    elif shell.label not in have:
        split(have[server.label], "vertical", "after", block(shell), [shell])

    if gitui.label not in have:
        # Re-read the layout: its root is now the left column's split, and
        # anchoring the root makes gitui span the tab's whole height.
        view = rex_call("session.view", {}, session=session)
        dev = next(w for w in view["windows"] if w["window_id"] == window["window_id"])
        root = next(l for l in dev["layers"] if l.get("kind") == "tiled")["layout"]
        anchor = root.get("split", {}).get("split_id") or root.get("block_id")
        split(anchor, "horizontal", "after", block(gitui), [gitui])
    return restored


def open_workspaces() -> "list[Path]":
    """The repos under ~/dev whose workspace is open in Rex.

    Asked of Rex, not the state file, and through find_session, so "open"
    means exactly what reuse, --suspend and --kill would find.
    """
    try:
        labels = {s.get("label") for s in
                  json.loads(rex("ls", "--json")).get("sessions", [])}
    except (RexError, json.JSONDecodeError):
        return []
    if not DEV_ROOT.is_dir():
        return []
    state = load_state()
    return [
        repo for repo in sorted(DEV_ROOT.iterdir())
        if repo.is_dir() and repo.name in labels
        and find_session(repo.name, state.get(str(repo), {}).get("session", ""))
    ]


def find_session(label: str, session_id: str = "") -> str:
    """Find this workspace's session by its label (Target.label): its id, or "".

    The id recorded at open time wins while it still exists. Without one — a
    run that died before saving, or a deleted state file — a session labelled
    with the repo name and holding at least one of our windows is taken as
    ours. One, not all three: a partly closed workspace is still ours to
    repair, not a stranger beside which to build a second.
    """
    try:
        sessions = json.loads(rex("ls", "--json")).get("sessions", [])
    except (RexError, json.JSONDecodeError):
        return ""
    if session_id and any(s["session_id"] == session_id for s in sessions):
        return session_id
    for s in sessions:
        if s.get("label") != label:
            continue
        try:
            view = rex_call("session.view", {}, session=s["session_id"])
        except RexError:
            continue
        labels = {w.get("label") for w in view.get("windows", [])}
        if set(TAB_TITLES) & labels:
            return s["session_id"]
    return ""


def show_session(session: str) -> None:
    """Switch the Rex app to the workspace.

    This is a client action, and Rex.app refuses client actions until Remote
    Control is turned on in its settings. The workspace exists either way;
    only the switch is lost, so it is reported, not fatal.
    """
    try:
        rex("do", "session.select", f"session_id={session}")
    except RexError as error:
        print(f"trmrdev: could not switch Rex to the workspace ({error})",
              file=sys.stderr)


def server_block(session: str, label: str = "server") -> str:
    """The block id of the pane labelled `label` in the session, or ""."""
    try:
        view = rex_call("session.view", {}, session=session)
    except RexError:
        return ""
    for window in view.get("windows", []):
        for layer in window.get("layers", []):
            for block in layer.get("blocks", []):
                if block.get("label") == label:
                    return block["block_id"]
    return ""


def server_running(target: Target) -> bool:
    """Is this workspace's dev server up?

    Here, by working directory. On a host, by the tunnel: the server pane's
    ssh holds localhost:PORT exactly as long as runserver runs (see
    remote_command), so a taken port means the pane is busy.
    """
    if target.host:
        return not port_free(target.port)
    return bool(target.repo and repo_servers(target.repo))


def resume(session: str, target: Target, layout: "dict[str, list[Pane]]") -> None:
    """Restart what --suspend stopped: the dev server, in its own pane.

    The pane is found by its label, and only typed into when no server of
    this repo is running — otherwise the text would go to runserver's stdin.
    The apps need nothing here: opening launches them as it always does.
    """
    if target.repo and not find_manage(target.repo):
        return
    if server_running(target):
        return
    server = layout["dev"][0]
    block_id = server_block(session, server.label)
    if block_id:
        rex_call("com.superlogical.terminal.write", {
            "block_id": block_id,
            "args": {"data": server.command + "\n"},
        }, session=session)


def stop_remote_server(session: str) -> bool:
    """Ctrl-C into a remote workspace's server pane: runserver stops, its ssh
    and the tunnel end with it, and the pane is back at the local prompt for
    resume() to retype the line. A process on the host is reached through its
    own terminal rather than hunted for with pkill, which would need to know
    the host's ps and could hit someone else's runserver."""
    block_id = server_block(session)
    if not block_id:
        return False
    try:
        rex_call("com.superlogical.terminal.write", {
            "block_id": block_id, "args": {"data": "\x03"},
        }, session=session)
        return True
    except RexError:
        return False


def kill_session(session: str) -> bool:
    try:
        rex("kill", session)
        return True
    except RexError:
        return False


# --------------------------------------------------------------------- main

def main() -> None:
    upgrade, target, action, host, port = parse_args(sys.argv[1:])

    if action == "suspend":
        close_workspace(target or pick_open_workspace("suspend", False), kill=False)
        return
    if action == "kill":
        close_workspace(target or pick_open_workspace("kill", True), kill=True)
        return

    # Neither --host nor --repo: ask where first. Only in a terminal — the
    # Spotlight app always names its repo, and so stays local.
    if not host and target is None and has_tty() and shutil.which("fzf"):
        host = pick_host()
    if host:
        # Before the picker, which itself needs ssh to list the host's repos.
        ssh_check(host)
    if target is None:
        target = pick_remote_repo(host, port) if host else Target.local(pick_repo())

    # After every question and check, not before: an upgrade takes minutes,
    # and it once ran in full only for ssh to the host to fail at the end.
    # It upgrades this machine only; the host's packages are its own.
    if upgrade:
        print("Running brew upgrade (this machine only)...")
        subprocess.run(["brew", "upgrade"])
    layout = plan_remote(target) if target.host else plan(target.repo)

    # Started before the workspace is built, not after: launching is instant
    # but these apps take seconds to draw a window, and they spend that time
    # usefully while the workspace is being set up. A remote workspace opens
    # none: the companions open the repo, and the repo is not here.
    launched = [] if target.host else start_desktop_apps(target.repo)

    ensure_rex()

    state = load_state()
    entry = state.get(target.key, {})

    session = find_session(target.label, entry.get("session", ""))
    if session:
        try:
            restored = repair(session, layout)
        except (RexError, KeyError, StopIteration, json.JSONDecodeError) as error:
            restored = []
            print(f"trmrdev: could not repair {target.label} ({error})", file=sys.stderr)
        if restored:
            print(f"trmrdev: restored {', '.join(restored)}", file=sys.stderr)
        if entry.get("suspended"):
            # A server pane that repair just recreated already has its
            # runserver typed; resuming would type it a second time.
            if not {"the dev tab", "the server pane"} & set(restored):
                resume(session, target, layout)
            print(f"trmrdev: resumed {target.label}", file=sys.stderr)
        elif not restored:
            print(f"trmrdev: {target.label} workspace already up, raising it", file=sys.stderr)
    else:
        # The tunnel needs the port free here; ExitOnForwardFailure would
        # stop it anyway, but in a pane, after the fact. Checked only for a
        # new workspace: an open one's own tunnel is what holds the port.
        if target.host and not port_free(target.port):
            die(f"localhost:{target.port} is already taken here, so the tunnel "
                f"cannot forward it — stop what holds it, or pass --port")
        try:
            session = build(layout, target.label)
        except (RexError, KeyError, IndexError, json.JSONDecodeError) as error:
            die(f"Rex refused to build the workspace: {error}")

    # Record what is open so --suspend and --kill can undo exactly this. Re-opening merges
    # rather than overwrites: the second run launches nothing, and forgetting
    # what the first run started would strand those apps open forever.
    entry["launched"] = sorted(set(entry.get("launched", [])) | set(launched))
    entry["session"] = session
    entry.pop("suspended", None)
    # Keys from the Ghostty era name tabs that no longer exist.
    entry.pop("tabs", None)
    entry.pop("window", None)
    if target.host:
        # The port lives here, not in the key: suspend and kill rebuild the
        # target from the key alone and need to know what to check.
        entry["port"] = target.port
    entry["opened"] = entry.get("opened") or time.strftime("%Y-%m-%d %H:%M:%S")
    state[target.key] = entry
    save_state(state)

    fullscreen_desktop_apps()
    # Select the session in Rex, without bringing Rex forward: the focus
    # stays with whoever ran this.
    show_session(session)



# ------------------------------------------------------- suspend and kill

def close_workspace(target: Target, kill: bool) -> None:
    """Suspend or kill one workspace, undoing only what opening it did.

    Both stop the repo's dev servers and quit the apps trmrdev launched, once
    no other ACTIVE workspace still needs them. Suspend keeps the Rex session
    — claude, the shells, their scrollback — and marks it suspended, so the
    next open resumes it. Kill ends the session and forgets the workspace.

    Idempotent: suspending what is suspended, or killing what is gone, reports
    so and changes nothing.
    """
    state = load_state()
    entry = state.get(target.key)
    already_suspended = bool(entry and entry.get("suspended"))
    if entry and target.host:
        # The port it was opened with, not whatever --port says today.
        target = Target.from_key(target.key, entry)

    # No record does not mean nothing is open: a run that died before saving
    # still left a real session. find_session falls back to the repo label.
    session = find_session(target.label, entry.get("session", "") if entry else "")

    servers: "list[int]" = []
    if target.repo:
        servers = repo_servers(target.repo)
        for pid in servers:
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
    elif session and server_running(target) and stop_remote_server(session):
        # Reported as one server, like a local one: what ran was runserver
        # on the host, and the tunnel went with it. Kill would end it anyway
        # by hanging up the ssh, but asking first lets Django shut down.
        servers = [0]

    session_closed = False
    if kill:
        # The whole session goes: every tab and pane in it, including any you
        # added — it is this repo's workspace, not a shared window.
        session_closed = bool(session) and kill_session(session)
        state.pop(target.key, None)
    elif session:
        entry = entry or {}
        entry["session"] = session
        entry["suspended"] = True
        state[target.key] = entry

    # Apps are machine-wide but workspaces are not, so the last ACTIVE one out
    # turns the lights off; a suspended workspace needs no apps. When others
    # still need them, the record of what trmrdev launched moves to one of
    # those, so whichever closes last can still quit them.
    # Only apps still in DESKTOP_APPS: an older run may have recorded one
    # trmrdev no longer manages (Slack), and that one is not ours to quit.
    managed = {name for name, _, _ in DESKTOP_APPS}
    ours = [n for n in (entry.get("launched", []) if entry else []) if n in managed]
    if entry is not None and target.key in state:
        state[target.key]["launched"] = []
    active = sorted(k for k, v in state.items()
                    if k != target.key and not v.get("suspended"))
    quit_names: list[str] = []
    if ours and not active:
        for name in ours:
            if quit_app(name):
                quit_names.append(name)
    elif ours:
        heir = state[active[0]]
        heir["launched"] = sorted(set(heir.get("launched", [])) | set(ours))
        remaining = ", ".join(Target.from_key(k, state[k]).label for k in active)
        print(
            f"trmrdev: leaving {', '.join(ours)} open — still needed by {remaining}",
            file=sys.stderr,
        )

    save_state(state)

    if kill and not (entry or session_closed or servers):
        print(f"trmrdev: nothing open for {target.label}", file=sys.stderr)
        return
    if not kill and not session:
        print(f"trmrdev: nothing open for {target.label}", file=sys.stderr)
        return
    if not kill and already_suspended and not (servers or quit_names):
        print(f"trmrdev: {target.label} is already suspended", file=sys.stderr)
        return

    did = []
    if session_closed:
        did.append("the Rex session")
    if servers:
        did.append(f"{len(servers)} dev server{'s' if len(servers) > 1 else ''}")
    if quit_names:
        did.append(", ".join(quit_names))
    verb = "killed" if kill else "suspended"
    print(f"trmrdev: {verb} {target.label} ({'; '.join(did) or 'state only'})",
          file=sys.stderr)


def pick_open_workspace(prompt: str, include_suspended: bool) -> Target:
    """Which workspace to act on, chosen from the ones actually open, local
    and remote alike (a remote one is listed by its key, host:name)."""
    state = load_state()
    keys = sorted(k for k, v in state.items()
                  if include_suspended or not v.get("suspended"))
    if not keys:
        die("no workspaces are open")
    if len(keys) == 1:
        return Target.from_key(keys[0], state[keys[0]])
    if not has_tty() or not shutil.which("fzf"):
        listing = "\n  ".join(Target.from_key(k, state[k]).label for k in keys)
        die(f"name the one to {prompt} with --repo (and --host for a remote "
            f"one). Open:\n  {listing}")
    picked = subprocess.run(
        ["fzf", f"--prompt={prompt} > "],
        input="\n".join(keys), capture_output=True, text=True,
    )
    chosen = picked.stdout.strip().splitlines()
    if picked.returncode != 0 or not chosen:
        sys.exit(0)
    return Target.from_key(chosen[0], state[chosen[0]])


if __name__ == "__main__":
    main()
