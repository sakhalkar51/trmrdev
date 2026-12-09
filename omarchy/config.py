"""Editable configuration for the Omarchy trmrdev workspace launcher.

Edit PANE_ORDER to change which panes open and in what order for every repo.
Edit PANES to change what's inside a pane. Edit SHARED_APPS_ORDER/SHARED_APPS
for the cross-repo apps (Slack, browser) that aren't tied to any one repo.
This file is the intended place to hand-edit or ask Claude to edit -- the
launcher only ever reads it, never writes it.
"""

from pathlib import Path

REPO_ROOT = Path.home() / "Work"

# Each pane is one named Hyprland workspace (trmrdev:<repo>:<pane>). A pane
# with more than one window tiles them on that workspace -- this is where the
# macOS version's "dev" tab split (runserver/shell/gitui) lives now, as three
# separate windows instead of Ghostty splits.
#
# "cmd": None means the launcher resolves the command at runtime (see
# launcher.py's resolve_window_cmd) -- used for things that depend on the
# repo's own shape, like whether manage.py or a venv exists.
PANE_ORDER = ["claude", "dev", "editor"]

PANES = {
    "claude": [
        # cmd resolved at runtime: venv gets activated first if the repo has
        # one, then `claude` runs (matches the macOS version's "claude" pane).
        {"name": "claude", "cmd": None},
    ],
    "dev": [
        # Open order: gitui first so it's the lone window in dwindle's outer
        # split, runserver/shell second/third so they cluster in the other
        # half (runserver on top since it's opened before shell). The outer
        # split itself always puts the first-opened window on the left
        # (dwindle:force_split=2 on this system, deterministic, not
        # cursor-based) -- launcher.py flips it with a "swapsplit" layout
        # message afterward to put gitui on the right, matching the macOS
        # version's layout.
        {"name": "gitui", "cmd": "gitui"},
        {"name": "runserver", "cmd": None},
        {"name": "shell", "cmd": None},
    ],
    "editor": [
        {"name": "editor", "cmd": "nvim +Neotree"},
    ],
}

# Apps shared across every repo: one instance each, never duplicated per
# repo, always moved back to the same workspace ID so they're in the same
# place every time. `match_class` was found by actually launching each app
# once and reading its window class off `hyprctl clients -j` -- Chromium
# app-mode windows fork through setsid/uwsm-app, so a window-open rule can't
# reliably target their workspace; the launcher instead launches, polls for
# the class to appear, then explicitly moves it.
SHARED_APPS_ORDER = ["github", "slack", "browser", "files", "btop", "zen"]

SHARED_APPS = {
    "github": {
        "workspace": "3",
        "match_class": "chrome-github.com__-Default",
        "desktop_file": "GitHub",
    },
    "slack": {
        "workspace": "2",
        "match_class": "chrome-app.slack.com__client_T029VAHB475-Default",
        "desktop_file": "Slack",
    },
    "browser": {
        "workspace": "1",
        "match_class": "chrome-localhost__-Default",
        "desktop_file": "Django Dev",
    },
    # The three below have no web-app .desktop file in ~/.local/share, so they
    # carry a `cmd` instead of `desktop_file`. files and btop share workspace 4
    # on the left screen and tile there; zen goes to slot 4 on the right (14).
    "files": {
        "workspace": "4",
        # Folio replaced Nautilus as Omarchy's file manager (folio.desktop is
        # the inode/directory default). Class read off hyprctl clients -j.
        "match_class": "folio",
        "cmd": "folio",
    },
    "btop": {
        "workspace": "4",
        # Own app-id, not omarchy-launch-tui's default org.omarchy.btop: Omarchy
        # floats that class (default/hypr/apps/system.lua), and this btop must
        # tile beside Folio. org.omarchy.* still gets the terminal tag.
        "match_class": "org.omarchy.trmrdev-btop",
        "cmd": "omarchy-launch-tui --app-id=org.omarchy.trmrdev-btop btop",
    },
    "zen": {
        "workspace": "14",
        "match_class": "zen",
        "cmd": "zen-browser",
    },
}

# Workspace IDs follow Omarchy 4.5's per-monitor blocks: each physical monitor
# owns ten IDs, recorded in ~/.local/state/omarchy/monitor-workspaces. Here the
# left BenQ (HDMI-A-2) owns 1-10 and the right one (HDMI-A-3) owns 11-20, and
# SUPER+1-9/0 goes to that slot on the FOCUSED monitor -- SUPER+1 is
# workspace 1 on the left screen and workspace 11 on the right.
#
# Shared apps (above) sit on the left's slots 1-4 and the right's slot 4
# (14, Zen). Repo panes claim free slots on the right -- 11-13, then 15-17,
# skipping Zen's 14 -- so SUPER+1-3 and SUPER+5-7 with the right screen
# focused reach them. A pane must use a numbered ID, never a named workspace:
# the SUPER bindings only switch to numbers. Omarchy moves any workspace
# that isn't on its owner's screen back home on every reload or monitor
# change, so these IDs decide the screen; a rule cannot override them.
NUMBERED_WORKSPACE_POOL = [11, 12, 13, 15, 16, 17]

TITLE_PREFIX = "trmrdev"
