#!/usr/bin/env python3
"""trmrdev — launch a per-repo workspace in Rex. No tmux anywhere.

    trmrdev                   print the quick help
    trmrdev --no-upgrade      pick a repo with fzf and launch
    trmrdev --repo zeus       skip the picker
    trmrdev --upgrade         brew upgrade first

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
import shlex
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

DEV_ROOT = Path.home() / "dev"
TOOL_DIR = Path(__file__).resolve().parent


def die(msg: str, code: int = 1) -> "None":
    print(f"trmrdev: {msg}", file=sys.stderr)
    sys.exit(code)


# ------------------------------------------------------------------ inputs

QUICK_HELP = """trmrdev — a per-repo workspace in Rex

  trmrdev -nu                       pick a repo with fzf, then launch
  trmrdev -nu --repo zeus           skip the picker
  trmrdev -u                        brew upgrade first, then launch
  trmrdev -s --repo zeus            suspend it: servers and apps stop, the
                                    Rex session stays for the next open
  trmrdev -k --repo zeus            kill it: the Rex session ends too
  trmrdev -s | -k                   pick from what is open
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


def parse_args(argv: list[str]) -> "tuple[bool, Path | None, str]":
    # Bare `trmrdev` says what it can do rather than launching something.
    if not argv:
        print(QUICK_HELP)
        sys.exit(0)

    parser = argparse.ArgumentParser(
        prog="trmrdev",
        description="Launch a per-repo workspace in Rex: a claude tab, a "
        "3-pane dev tab, an editor tab, plus VS Code, Firefox and Slack. "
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
        "--list-open",
        dest="list_open",
        action="store_true",
        help="print each repo whose workspace is open in Rex as "
        "'<name><TAB>open' or '<name><TAB>suspended', and exit. The "
        "Spotlight app reads this to mark them.",
    )

    args = parser.parse_args(argv)

    if args.list_open:
        state = load_state()
        for repo in open_workspaces():
            suspended = state.get(str(repo), {}).get("suspended")
            print(f"{repo.name}\t{'suspended' if suspended else 'open'}")
        sys.exit(0)

    repo = None
    if args.repo:
        repo = Path(args.repo).expanduser()
        if not repo.is_absolute():
            repo = DEV_ROOT / repo
        repo = repo.resolve()
        if not repo.is_dir():
            die(f"not a directory: {repo}")

    return args.upgrade, repo, args.action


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
        steps = [
            "export DISABLE_AUTO_TITLE=true",
            f"printf '\\033]0;%s\\a' {shlex.quote(label)}",
            *(s for s in setup if s),
            "clear && printf '\\033[3J'",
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
DESKTOP_APPS = (
    ("Visual Studio Code", "Code", True),
    ("Firefox Developer Edition", "firefox", False),
    ("Slack", "Slack", False),
)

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


# How long an app we just started may still grab the front. Slack brings
# itself forward once it has loaded, seconds after `open -g` returned.
FOCUS_GUARD_SECONDS = 20


def guard_focus(launched: "list[str]") -> None:
    """Keep the apps this run started from taking the front.

    `open -g` launches them in the background, but an app can bring itself
    forward later, when it has finished loading — Slack does, after the
    launcher has moved on. So a detached watcher outlives this process: for
    a while it checks which app is in front, and if one of these comes
    forward it puts Rex back, once, and stops. An app that was already
    running is not in the list and is never touched.
    """
    processes = [p for n, p, _ in DESKTOP_APPS if n in launched]
    if not processes:
        return
    subprocess.Popen(
        [sys.executable, str(Path(__file__).resolve()), "--guard-focus", ",".join(processes)],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        start_new_session=True, env=clean_env(),
    )


def watch_focus(processes: "list[str]") -> None:
    """The watcher guard_focus starts: see there."""
    ask = 'tell application "System Events" to get name of first process whose frontmost is true'
    deadline = time.monotonic() + FOCUS_GUARD_SECONDS
    while time.monotonic() < deadline:
        front = subprocess.run(["osascript", "-e", ask],
                               capture_output=True, text=True).stdout.strip()
        if front in processes:
            subprocess.run(["open", "-a", str(REX_APP)], check=False, env=clean_env())
            return
        time.sleep(0.5)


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
    subprocess.run(["open", "-a", str(REX_APP)], check=False, env=clean_env())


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


def build(layout: "dict[str, list[Pane]]", repo: Path) -> str:
    """Build the whole workspace as one Rex session; return its id.

    One session.create call: Rex creates every window or none, so a failure
    leaves no half-built workspace behind to find later.
    """
    plan_tabs = tabs(layout)
    created = rex_call("session.create", {
        "label": repo.name,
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
        and find_session(repo, state.get(str(repo), {}).get("session", ""))
    ]


def find_session(repo: Path, session_id: str = "") -> str:
    """Find this repo's open workspace: its session id, or "".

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
        if s.get("label") != repo.name:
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


def resume(session: str, repo: Path, layout: "dict[str, list[Pane]]") -> None:
    """Restart what --suspend stopped: the dev server, in its own pane.

    The pane is found by its label, and only typed into when no server of
    this repo is running — otherwise the text would go to runserver's stdin.
    The apps need nothing here: opening launches them as it always does.
    """
    if not find_manage(repo) or repo_servers(repo):
        return
    server = layout["dev"][0]
    try:
        view = rex_call("session.view", {}, session=session)
    except RexError:
        return
    for window in view.get("windows", []):
        for layer in window.get("layers", []):
            for block in layer.get("blocks", []):
                if block.get("label") == server.label:
                    rex_call("com.superlogical.terminal.write", {
                        "block_id": block["block_id"],
                        "args": {"data": server.command + "\n"},
                    }, session=session)
                    return


def kill_session(session: str) -> bool:
    try:
        rex("kill", session)
        return True
    except RexError:
        return False


# --------------------------------------------------------------------- main

def main() -> None:
    # Internal: the focus watcher guard_focus starts. Not a user command.
    if sys.argv[1:2] == ["--guard-focus"]:
        watch_focus(sys.argv[2].split(",") if len(sys.argv) > 2 else [])
        return

    upgrade, repo, action = parse_args(sys.argv[1:])

    if action == "suspend":
        close_workspace(repo or pick_open_workspace("suspend", False), kill=False)
        return
    if action == "kill":
        close_workspace(repo or pick_open_workspace("kill", True), kill=True)
        return

    if upgrade:
        print("Running brew upgrade...")
        subprocess.run(["brew", "upgrade"])

    if repo is None:
        repo = pick_repo()
    layout = plan(repo)

    # Started before the workspace is built, not after: launching is instant
    # but these apps take seconds to draw a window, and they spend that time
    # usefully while the workspace is being set up.
    launched = start_desktop_apps(repo)

    ensure_rex()

    state = load_state()
    entry = state.get(str(repo), {})

    session = find_session(repo, entry.get("session", ""))
    if session:
        try:
            restored = repair(session, layout)
        except (RexError, KeyError, StopIteration, json.JSONDecodeError) as error:
            restored = []
            print(f"trmrdev: could not repair {repo.name} ({error})", file=sys.stderr)
        if restored:
            print(f"trmrdev: restored {', '.join(restored)}", file=sys.stderr)
        if entry.get("suspended"):
            # A server pane that repair just recreated already has its
            # runserver typed; resuming would type it a second time.
            if not {"the dev tab", "the server pane"} & set(restored):
                resume(session, repo, layout)
            print(f"trmrdev: resumed {repo.name}", file=sys.stderr)
        elif not restored:
            print(f"trmrdev: {repo.name} workspace already up, raising it", file=sys.stderr)
    else:
        try:
            session = build(layout, repo)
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
    entry["opened"] = entry.get("opened") or time.strftime("%Y-%m-%d %H:%M:%S")
    state[str(repo)] = entry
    save_state(state)

    fullscreen_desktop_apps()
    # Fullscreening the companions left the screen on Slack's Space; come back
    # to the terminal, which is where the work starts, and onto this session.
    subprocess.run(["open", "-a", str(REX_APP)], check=False, env=clean_env())
    show_session(session)
    guard_focus(launched)



# ------------------------------------------------------- suspend and kill

def close_workspace(repo: Path, kill: bool) -> None:
    """Suspend or kill one workspace, undoing only what opening it did.

    Both stop the repo's dev servers and quit the apps trmrdev launched, once
    no other ACTIVE workspace still needs them. Suspend keeps the Rex session
    — claude, the shells, their scrollback — and marks it suspended, so the
    next open resumes it. Kill ends the session and forgets the workspace.

    Idempotent: suspending what is suspended, or killing what is gone, reports
    so and changes nothing.
    """
    state = load_state()
    entry = state.get(str(repo))
    already_suspended = bool(entry and entry.get("suspended"))

    # No record does not mean nothing is open: a run that died before saving
    # still left a real session. find_session falls back to the repo label.
    session = find_session(repo, entry.get("session", "") if entry else "")

    servers = repo_servers(repo)
    for pid in servers:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass

    session_closed = False
    if kill:
        # The whole session goes: every tab and pane in it, including any you
        # added — it is this repo's workspace, not a shared window.
        session_closed = bool(session) and kill_session(session)
        state.pop(str(repo), None)
    elif session:
        entry = entry or {}
        entry["session"] = session
        entry["suspended"] = True
        state[str(repo)] = entry

    # Apps are machine-wide but workspaces are not, so the last ACTIVE one out
    # turns the lights off; a suspended workspace needs no apps. When others
    # still need them, the record of what trmrdev launched moves to one of
    # those, so whichever closes last can still quit them.
    ours = list(entry.get("launched", [])) if entry else []
    if entry is not None and str(repo) in state:
        state[str(repo)]["launched"] = []
    active = sorted(k for k, v in state.items()
                    if k != str(repo) and not v.get("suspended"))
    quit_names: list[str] = []
    if ours and not active:
        for name in ours:
            if quit_app(name):
                quit_names.append(name)
    elif ours:
        heir = state[active[0]]
        heir["launched"] = sorted(set(heir.get("launched", [])) | set(ours))
        remaining = ", ".join(Path(k).name for k in active)
        print(
            f"trmrdev: leaving {', '.join(ours)} open — still needed by {remaining}",
            file=sys.stderr,
        )

    save_state(state)

    if kill and not (entry or session_closed or servers):
        print(f"trmrdev: nothing open for {repo.name}", file=sys.stderr)
        return
    if not kill and not session:
        print(f"trmrdev: nothing open for {repo.name}", file=sys.stderr)
        return
    if not kill and already_suspended and not (servers or quit_names):
        print(f"trmrdev: {repo.name} is already suspended", file=sys.stderr)
        return

    did = []
    if session_closed:
        did.append("the Rex session")
    if servers:
        did.append(f"{len(servers)} dev server{'s' if len(servers) > 1 else ''}")
    if quit_names:
        did.append(", ".join(quit_names))
    verb = "killed" if kill else "suspended"
    print(f"trmrdev: {verb} {repo.name} ({'; '.join(did) or 'state only'})",
          file=sys.stderr)


def pick_open_workspace(prompt: str, include_suspended: bool) -> Path:
    """Which workspace to act on, chosen from the ones actually open."""
    state = load_state()
    keys = sorted(k for k, v in state.items()
                  if include_suspended or not v.get("suspended"))
    if not keys:
        die("no workspaces are open")
    if len(keys) == 1:
        return Path(keys[0])
    if not has_tty() or not shutil.which("fzf"):
        listing = "\n  ".join(Path(k).name for k in keys)
        die(f"name the one to {prompt} with --repo. Open:\n  {listing}")
    picked = subprocess.run(
        ["fzf", f"--prompt={prompt} > "],
        input="\n".join(keys), capture_output=True, text=True,
    )
    chosen = picked.stdout.strip().splitlines()
    if picked.returncode != 0 or not chosen:
        sys.exit(0)
    return Path(chosen[0])


if __name__ == "__main__":
    main()
