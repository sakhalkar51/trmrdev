# trmrdev

A per-repo development workspace in [Rex](https://www.superlogical.com/rex).
Pick a repo, get a Rex session named after it:

| Tab | Contents |
|---|---|
| `claude` | claude, in the repo root |
| `dev` | runserver top-left, shell bottom-left, gitui right at full height |
| `editor` | nvim with the file-tree sidebar focused |

Rex goes fullscreen on its own Space; the focus stays where you started it
from. Slack is left to you, since it is not per repo. Running it twice for the
same repo raises that workspace rather than building a second one.

macOS only, and Homebrew-based.

## Install

```sh
cd trmrdev
make install
```

On a machine with nothing on it, `/usr/bin/make` is a stub fronting the Xcode
Command Line Tools, so `make install` raises the CLT dialog. Accept it and the
install waits rather than asking you to start over — from there it installs
Homebrew, every package, the eza theme, the `~/.zshrc` block and the
`trmrdev` and `rex` commands, then verifies itself.

Rex itself is the exception: it has no Homebrew cask, so install it by hand
from <https://www.superlogical.com/rex> first. `make check` reports it missing
until you do. Rex is driven through its own `rex` CLI, so there is no venv and
no third-party Python module to install.

```sh
exec zsh          # pick up the shell config
trmrdev -nu       # pick a repo with fzf and launch
```

Or use the **trmrdev app**: from the Dock, or **Cmd-Space, type `trmrdev`**.

- **Return** (or a click in the Dock) opens its window, a stock macOS
  window on glass. It starts on **Where?**, as `trmrdev -nu` does: This Mac,
  each known host (used before, or online on the tailnet, with how many
  workspaces are open there), and **Add Host…** to type a new one. Choosing
  one lists its repos — a host's are fetched over ssh in the background, and
  a host it cannot reach says why, with Try Again — open and suspended ones
  first and labelled, with a search field in its toolbar. It is driven entirely from the
  keyboard: ↑ ↓ or Tab ⇧Tab to move, Page Up / Page Down to jump, type a
  name to jump to it; Return to choose; Backspace (or ⌘[) to
  go back from the actions. Choosing an
  open or suspended repo shows its actions: set up again, suspend, kill.
  With the mouse, clicking a row only selects it; each row's button (Set up,
  Actions, or the action's name) is what acts. After an action the window
  stays, refreshed, and a macOS notification says what happened. **Edit**
  (⌘E) lists every folder in `~/dev` to choose which ones the app shows:
  Return, Space or a row's button toggles one; ⌘E or Done finishes. ⌘W closes the window
  and ⌘Q quits, from the menu bar like any app; Esc does nothing.
- **Tab** offers **Workspace**, whose three fields fill in order, Tab
  between them, each with suggestions: the **host** (this Mac by its own
  host name, each known host, or a new name typed in), a **repo** on it,
  and the **action** — Set up, Suspend or Kill. Return runs it in the
  background and a notification says what happened; with a field left
  empty, the window opens at the furthest step known. A host's repos are
  suggested from the list saved the last time it was fetched, refreshed
  behind; a host never fetched makes Spotlight wait on ssh once. Actions only run for an
  app signed with a developer team: sign an Apple ID into Xcode (Settings >
  Accounts, a free one will do), create an Apple Development certificate
  under Manage Certificates, and `make app` signs with it. Without one the
  actions are listed but do nothing.
"Set up again" is the same idempotent setup as opening: it raises the
workspace, puts back what is missing and resumes it if suspended. Without
Xcode, the app is the older AppleScript picker, `trmrdev.applescript`: the
same choices in plain system lists, and no Tab actions.
`make install` builds that app at `/Applications/trmrdev.app`. The Tab
actions are App Intents, which only Xcode can build: with Xcode installed it
is the Swift app in `spotlight/`, which carries the picker inside it; without,
it is the picker alone. Edit `trmrdev.applescript` (the picker) or
`spotlight/` and run `make app` to rebuild.

| Command | Does |
|---|---|
| `make install` | everything; one run is enough, and it verifies itself |
| `make check` | what is present and what is missing; changes nothing |
| `make skills` | symlink the Claude Code skills in `skills/` (`/eod-status`, `/build-todo`) into `~/.claude/skills` |
| `make clean` | nothing to remove — there is no build output |
| `trmrdev` | the quick help |
| `trmrdev -nu` | pick a repo and open its workspace (`--no-upgrade`) |
| `trmrdev -u` | `brew upgrade` first, then open (`--upgrade`) |
| `trmrdev -s --repo zeus` | suspend it: servers and apps stop, the session stays (`--suspend`) |
| `trmrdev -k --repo zeus` | kill it: the session ends too (`--kill`) |
| `trmrdev -s` / `-k` | pick which from what is open |
| `trmrdev --help` | every launch option |

Opening, suspending and killing are all idempotent. Opening a repo that is
already open raises it rather than building a second copy, and puts back
whatever of it you closed — a whole tab, or a pane of the dev tab, in its
usual place — without touching what is still running; suspending or
killing one twice says so the second time and changes nothing.

The workspace lives in the Rex server, not in the app's window: closing the
window or quitting Rex leaves it running, and the next `trmrdev --repo X`
re-attaches to it.

**Suspend** ends the dev servers running in that repo (they outlive their
pane often enough to matter) and quits the apps *trmrdev* started, but keeps
the Rex session: claude, the shells and their scrollback survive. Opening it
again resumes it — the apps come back and `runserver` restarts in its pane.

**Kill** does all of that and also ends **that repo's Rex session** — every
tab and pane in it, including any you added there. Other sessions are
untouched.

Either way, an app you already had open is not trmrdev's to close, and the
ones it did start stay put while any other *active* workspace still needs
them; a suspended workspace needs none.

## Remote workspaces

```sh
trmrdev -nu --host maitreyas-mac-mini --repo eninesites
trmrdev -nu --host maitreyas-mac-mini          # pick from the host's repos
trmrdev -nu                                    # pick where first, then the repo
trmrdev -s --host maitreyas-mac-mini --repo eninesites   # suspend; -k to kill
```

The same three tabs, but the repo is on another machine — a Mac or a Linux
box — and every pane is an `ssh -t` into it: claude, runserver, gitui, the
shell and nvim all run there, in the repo's venv. The repo is found by name
in `~/dev` or `~/Work` on the host. The server pane's ssh also forwards the
dev port, so **http://localhost:8000 here is runserver there**; `--port`
picks another. The tunnel lives exactly as long as the server: Ctrl-C in the
server pane stops both, and suspend/resume stop and restart both.

With neither `--host` nor `--repo`, trmrdev asks where first: `local`
(this machine), the hosts that have connected before, and the online peers
of the current tailnet. Type a name that matches none and press Enter to
connect to a new host; it is remembered (`~/.local/state/trmrdev/hosts.json`)
once ssh to it works. `--repo` alone always means this machine, and the
Spotlight app always names its repo, so it never asks.

The Rex session is labelled `<repo>@<host>`, so it never collides with a
local checkout of the same repo. Remote workspaces are not listed by
`--list-open`, so the Spotlight app does not show them; `-s` and `-k`
without `--repo` do.

Once per pair of machines:

1. **Tailscale up on both**, on the same tailnet. `make install` installs
   the CLI here and prints the two `sudo` steps it cannot run.
2. **SSH on the host**: Remote Login (System Settings → General → Sharing) on
   a Mac, `sudo systemctl enable --now sshd` on Linux.
3. **Key login**: `ssh-copy-id <host>`. trmrdev refuses to start without it —
   every pane opens its own ssh, and five password prompts at once are not a
   workspace.
4. **The tools on the host**: claude, gitui and nvim. Running this repo's
   `make install` there (macOS or omarchy) installs them.

## Things you must do by hand

None can be scripted, and the workspace is degraded without them.

1. **Grant Accessibility** to whichever app you launch `trmrdev` from (Rex,
   Terminal, Shortcuts, or `trmrdev.app` when you use Spotlight) in System Settings → Privacy & Security → Accessibility.
   Only fullscreen depends on it — Rex's and the companion apps' — the
   workspace itself works regardless. macOS exposes native fullscreen solely as an accessibility
   attribute, so nothing can reach it another way. The permission is per
   launching app: switching terminals means granting it again.
2. **Theme Slack and Firefox** — both apply themes through their own UI, with
   no config file to write. `themes/README.md` has the Slack colour string and
   the Firefox Color link, both Mocha. Everything else is themed by
   `make install`.
3. **Set up Rex** in its Settings. Rex keeps these in the app, not in a file
   `make install` could write:
   - **General → Client Info → Remote Control: on.** Without it Rex.app
     refuses to switch to the new session; trmrdev builds it anyway and says so.
   - **Terminal → Keyboard → Option key: send Alt**, so alt-arrow and
     alt-backspace reach the shell.
   - **Terminal → Cursor → Cursor style: block.**
   - **Terminal → Typography → Terminal font: JetBrainsMono Nerd Font** (or
     Fira Code Nerd Font). `make install` installs the fonts, but nothing can
     select one for you — until you do, the prompt and `eza --icons` render as
     tofu boxes.

Then run **`p10k configure`** once to build your prompt. The block sources
powerlevel10k, but the theme's own settings live in `~/.p10k.zsh`, which only
that wizard writes.

`oh-my-zsh` is deliberately not installed for you: its installer **rewrites
`~/.zshrc`**, which would destroy the managed block. `make install` tells you
if it is missing.

## What it assumes

- Your repos live in `~/dev`. Each workspace is one directory under it.
- A repo's virtualenv is `venv/` or `.venv/` at its root, and is *activated*,
  never created — so each repo keeps the interpreter it was built with.
  The activate script matches your login shell: `activate.fish` under fish,
  `activate.csh` under csh/tcsh, plain `activate` under bash or zsh.
- `manage.py` sits at the repo root or one level down. Found, it becomes the
  runserver pane; absent, that pane is just a shell.
- nvim has a config providing a file tree. If `~/.config/nvim` is missing,
  `make install` clones NvChad's starter there and drops its `.git`, so the
  result is yours to commit. An existing config is never touched.

## Making it yours

`manifest.txt` is the dependency list — one `<kind> <name> <why>` per line.
It is opinionated: it installs the prompt, shell plugins and applications this
setup is built around. Delete the lines you do not want before `make install`.

`zshrc-block.zsh` is spliced into `~/.zshrc` between markers on every install.
Edit it there, not in `~/.zshrc` — anything between the markers is replaced.
Everything outside them is left alone, and a backup is taken whenever a byte
moves.

## Layout

```
Makefile          install · check · clean, in shell
manifest.txt      the dependency list
zshrc-block.zsh   the managed ~/.zshrc block
trmrdev.py        the launcher
trmrdev.applescript  the Spotlight picker (make app)
spotlight/        the Spotlight app's Tab actions, in Swift (make app; needs Xcode),
                  and its icon, trmrdev.icon: tirimiri, the calico trmrdev is named after
(no venv — Rex is driven by its own CLI)
```

The installer is shell rather than Python on purpose: it has to run on a
machine that has neither, which is exactly the machine that needs installing.
