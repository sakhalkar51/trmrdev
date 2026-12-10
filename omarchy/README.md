# trmrdev — Omarchy/Hyprland port

A per-repo dev workspace for Hyprland/Omarchy, built to the same idea as
[`../macos`](../macos): pick a repo, get a window set. The implementation is
different because the platform is: no AppleScript, no Homebrew, no macOS
Spaces.

## What's different from the macOS version

- Repos live under `~/Work`, not `~/dev`.
- No VS Code.
- Browser is Chromium (the system default), and it's not a raw window this
  tool drives — the repo's local dev server is an Omarchy web app
  (`omarchy webapp install`), launched/focused like any other app.
- Ghostty *tabs* are replaced by separate Ghostty *windows*, each pinned to a
  per-repo named Hyprland workspace via `windowrulev2`, identified by a
  `trmrdev:<repo>:<pane>` window title instead of Ghostty's `titleOverride`.
- The macOS version's "dev" tab (runserver / shell / gitui as one tab with
  splits) becomes three separate tiled windows here, not Ghostty splits.

## Layout

Per repo, 3 panes, 5 windows total:

| Pane | Windows |
|---|---|
| `claude` | `claude` |
| `dev` | `runserver`, `shell`, `gitui` (tiled) |
| `editor` | `nvim +Neotree` |

Every window is titled `trmrdev:<repo>:<pane>[:<window>]`, which is how the
launcher finds its own windows again for raise/pack-up without trusting a
state file — same idea as the macOS version's `TAB_TITLES`, different
mechanism (Hyprland window titles vs. Ghostty tab titles).

Panes live on **numbered** workspaces (`config.NUMBERED_WORKSPACE_POOL`, 11-13 and 15-17 on the right screen; see Dual-monitor layout),
not named ones. First attempt used named workspaces (`trmrdev:<repo>:<pane>`)
so any number of repos could each get their own without colliding — but
Omarchy's default SUPER+1-9/0 bindings switch to a specific numbered
workspace ID and never traverse named ones, so those workspaces were
completely unreachable by hand once you switched away. Each pane now claims
the lowest free slot in the pool (reused if that pane already has a window
open) and gives it back when packed up. This caps concurrent repos at
`len(pool) // 3` (2, with the default pool of 6) — a real tradeoff, but the
workspaces are actually usable, which the named-workspace version wasn't.
Workspaces 1-4 and 14 are carved out for the shared apps below, not available
to repo panes.

Venv activation matches the macOS version's `plan()` exactly: `claude`,
`dev/runserver`, and `dev/shell` source the venv first if one exists;
`dev/gitui` and `editor` don't (gitui and nvim don't need it). `runserver`
additionally runs `manage.py runserver` if the repo has one (root or one
level down) -- without it, the pane is still venv-activated, just sitting at
a plain prompt. `find_activate` checks `<repo>/venv` and `<repo>/.venv`
first, then falls back to the same two names directly under `REPO_ROOT`
(`~/Work/venv`) -- a venv doesn't have to live inside each repo.

GitHub, Slack, the local dev server (the "Django Dev" Omarchy web app), a
Folio file explorer, btop and Zen are **not** part of any repo's 3
workspaces — they're shared across every repo, pinned to fixed workspace IDs
(left screen: Django Dev 1, Slack 2, GitHub 3, Folio and btop tiled on 4;
right screen: Zen on 14, slot 4) so they're always in the same place, launched/focused (never duplicated) every time `open`
runs. They never carry a `trmrdev:` title, so `pack`'s window-matching loop
(which matches on that prefix) never touches them directly while another repo
is still open — `pack` on one of two open repos only closes that repo's own
windows.

Packing up the **last** open repo also closes the shared apps: `pack_repo`
checks `open_repo_names()` against every repo *other* than the one being
packed, and if none remain, calls `close_shared_apps()` (matched by window
class, same as `open_shared_apps()`) right after closing that repo's own
windows. So the shared apps track whether any repo workspace is active at
all, not any one repo's lifecycle.

`pack --all` closes every open repo instead of picking one, then closes the
shared apps once at the end -- not by calling `pack_repo` in a loop, which
would race: closing a window is async (`hyprctl dispatch` returns before the
app actually unmaps), so a `pack_repo` call run immediately after another can
still see the just-closed repo's windows and wrongly conclude another repo
is open. `pack_all` shares `close_repo_windows()` with `pack_repo` but skips
its last-repo check entirely, since packing everything already guarantees
nothing will be left open.

## Dual-monitor layout

Omarchy 4.5 gives each physical monitor its own block of ten workspace IDs,
recorded by make/model/serial in `~/.local/state/omarchy/monitor-workspaces`.
On this desk the left BenQ (`HDMI-A-2`) owns 1-10 and the right one
(`HDMI-A-3`) owns 11-20. SUPER+N goes to slot N on the *focused* monitor:
SUPER+1 is workspace 1 on the left and workspace 11 on the right.

So the workspace number alone decides the screen:

| What | Workspaces | Screen | Keys (with that screen focused) |
|---|---|---|---|
| Django Dev, Slack, GitHub (shared apps) | 1, 2, 3 | left | SUPER+1/2/3 |
| Folio + btop (shared apps) | 4 | left | SUPER+4 |
| Zen (shared app) | 14 | right | SUPER+4 |
| Repo panes (`NUMBERED_WORKSPACE_POOL`) | 11-13, 15-17 | right | SUPER+1-3, SUPER+5-7 |

Omarchy re-checks this on every config reload and monitor change. It moves any
workspace that holds windows but sits on another screen back to the screen
that owns its number. A Hyprland workspace rule that disagrees with the blocks
is undone, which is how the old nwg-displays rules (1-7 on the right) broke
after the update. `~/.config/hypr/workspaces.lua` and `workspaces.conf` now
state the same mapping as the blocks (1-10 left, 11-20 right). The rules still
matter: they decide which screen a new workspace is created on before
Omarchy's next check. If you re-apply nwg-displays' Workspaces dialog, keep
that mapping.

If the state file is ever reset and the blocks swap, change the IDs in
`config.py`; nothing else depends on them.

The `dev` pane's internal layout (runserver top-left, shell bottom-left,
gitui right at full height) needs its 3 windows created one at a time,
waiting for each to actually map before opening the next: dwindle's tiling
placement depends on real creation order, and firing all 3 `exec_cmd` calls
back-to-back can let Ghostty's startup time reorder that vs. dispatch order.
Skipping the wait produced a wrong, non-reproducible layout in testing.

## Install

```sh
cd omarchy
make check     # what's present and what's missing; changes nothing
make install   # packages via `omarchy pkg add` (manifest.txt), ~/Work, the trmrdev command
```

Mirrors [`../macos/Makefile`](../macos/Makefile)'s install/check/clean shape,
but not its shell-only constraint -- Omarchy ships python3 as part of the
base system rather than gating it behind a Command Line Tools install, so
there's no bare-machine bootstrapping problem to design around here. `make
install` ends by symlinking `omarchy/trmrdev` onto `~/.local/bin/trmrdev`
(never clobbering a pre-existing non-symlink there) so it runs as a bare
command from anywhere, not just `cd omarchy && python3 launcher.py`. The
symlink target is a small shell wrapper, not `launcher.py` directly --
Python sets `sys.path[0]` from the invoked path, and a plain symlink to
`launcher.py` would point that at `~/.local/bin` instead of `omarchy/`,
breaking `from config import ...`.

## Usage

```sh
trmrdev open                  # fzf-pick a repo under ~/Work
trmrdev open --repo NAME      # skip the picker
trmrdev pack                  # fzf-pick from currently open repos
trmrdev pack --repo NAME      # skip the picker
trmrdev pack --all            # close every open repo, and the shared apps with it
```

Without `make install`, run the same subcommands as `python3 launcher.py
<subcommand>` from inside `omarchy/`.

No package-upgrade step (the macOS version's `-u`/`brew upgrade` before
open) — removed on request.

Order of panes/apps is config, not code — edit `config.py`'s `PANE_ORDER` /
`SHARED_APPS_ORDER` (or ask Claude to) to change what opens and in what
sequence.

Named workspaces aren't reachable through the SUPER+1-9/0 bindings (those are
hard-bound to numbered workspaces only) — the only default way to reach one
otherwise is cycling every workspace on the system with SUPER+TAB. So `open`
always ends by focusing the first pane's window, which switches the visible
workspace to it. This makes `open` doubly useful on an already-open repo:
since it's idempotent (existing windows are focused, not duplicated), running
it again after you've switched away is how you get back.

## Remote workspaces

```sh
trmrdev open --host maitreyas-mac-mini --repo eninesites
trmrdev open --host maitreyas-mac-mini              # pick from the host's repos
trmrdev open                                        # pick where first: local, a
                                                    # known host, or type a new one
trmrdev pack --host maitreyas-mac-mini --repo eninesites
```

Same windows and workspaces, but the repo is on another machine -- a Mac
(`~/dev`) or a Linux box (`~/Work`) -- and every window is an `ssh -t` into
it, running claude, runserver, gitui, the shell or nvim there in the repo's
venv. The runserver window's ssh also forwards the dev port (`--port`,
default 8000), so the "Django Dev" web app's localhost:8000 reaches the
host's runserver; Ctrl-C there ends the server and the tunnel together.
Windows are titled `trmrdev:<repo>@<host>:<pane>`, so a remote workspace
never collides with a local checkout, and `pack` without `--repo` lists it.
Packing closes its windows, which hangs up the ssh and ends the remote
server with it.

The command each window runs is built by `remote_command()`, identical to
`../macos/trmrdev.py`'s; its `REMOTE_SCRIPT` must stay byte-identical there.

Once per pair of machines: Tailscale up on both, same tailnet (`make
install` installs it and prints the `sudo systemctl enable --now tailscaled`
/ `sudo tailscale up --operator=$USER` steps); sshd on the host (Remote
Login on a Mac, `systemctl enable --now sshd` on Linux); key login,
`ssh-copy-id <host>` -- `open --host` refuses without it; and claude, gitui
and nvim installed on the host.

## Menu

Wired into the Omarchy Super+Space menu
(`~/.config/omarchy/extensions/omarchy-menu.jsonc`) as two entries, each
running in a throwaway floating terminal:
- **Trmrdev Setup** — `open`
- **Trmrdev Packup** — `pack`

## Status

Tested end-to-end against two real repos (a Django app and a non-Django
repo), including both open concurrently — open, pack-up, the
manage.py-fallback path, focus-back-on-reopen, numbered-workspace pool
sharing across repos, the `dev` pane's internal layout (reproducible across
repeated open/pack/open cycles on both repos), and that `pack` never touches
the shared web apps, all verified working with no collisions. Not yet
tested: the dev-server-survives-pane-close safety net (`kill_dev_server` in
launcher.py) against an actual running `runserver` process, since neither
test repo had its Python deps installed.
