# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

```sh
make install    # CLT, Homebrew, packages, eza + ~/.zshrc config, the trmrdev and rex symlinks; one run is enough
make check      # what is present and what is missing; changes nothing; exits 1 if anything is missing
make clean      # nothing to remove; kept so the verb exists
make eza        # install the eza catppuccin theme (install calls it)
make zshrc      # re-splice the ~/.zshrc block (install calls it)
make link       # relink $(brew --prefix)/bin/trmrdev and bin/rex (install calls it)
make skills     # symlink each skills/<name> into ~/.claude/skills (install calls it; never overwrites a non-symlink)
make app        # build /Applications/trmrdev.app, the Spotlight entry (install calls it; Swift + App Intents with Xcode, AppleScript picker without)

trmrdev -nu | --no-upgrade      # pick a repo with fzf, launch the workspace
trmrdev -nu --repo X            # skip the picker; X is a name under ~/dev or a full path
trmrdev -u  | --upgrade         # brew upgrade first, then launch
trmrdev -s  | --suspend         # stop servers and apps, keep the Rex session; pick from the active ones
trmrdev -k  | --kill            # all of that, and end the session; pick from the open ones
trmrdev -s  --repo X            # suspend that one (-k: kill it)
trmrdev --list-open             # '<repo>\t<open|suspended>' per open workspace (the Spotlight app reads it)
```

`-nu` is a multi-character single-dash option. argparse resolves it by exact
match, so it stays unambiguous even if a `-n` is added later — but it reads
like combined short flags to a human, and it is one character away from `-u`,
which triggers a system-wide `brew upgrade`.

`make install` converges in **one run**: it waits for the Command Line Tools to
finish installing rather than asking to be re-run, and verifies itself with
`make check` at the end instead of assuming it worked.

There is **no test suite, no linter, and no CI** — don't go looking. `make check`
is the only verification the repo has: it probes the toolchain, every
`manifest.txt` entry, `/Applications/Rex.app`, the `~/.zshrc`
block and both symlinks, then exits non-zero on any gap. Run it after touching the
Makefile or the manifest. Beyond that, verification is manual: run `trmrdev
--no-upgrade --repo <something>` and look at the window.

macOS only. Nothing here runs or is meaningfully testable on Linux.

## The shell/Python split

The single most load-bearing decision, and the reason for two languages:

- **`Makefile` is the installer and checker, in POSIX shell**, because it must
  run on a bare Mac where `/usr/bin/make`, `python3` and `git` are all Xcode CLT
  stubs. That machine is precisely the one that needs installing. Do not port
  installer logic to Python — it would be unrunnable exactly when it is needed.
- **`trmrdev.py` is only the launcher.** It installs nothing and checks no
  dependencies. If a change wants to install something from Python, it belongs
  in the Makefile instead. It needs no venv: Rex is driven through its own
  `rex` CLI via the single `rex()` helper, so there is no third-party module.

## Architecture

Seven artifacts, each with one job:

| File | Role |
|---|---|
| `Makefile` | install · check · clean, in shell. The only thing that writes outside the repo. |
| `manifest.txt` | `<kind> <name> <why>` per line. Read by *both* `check` and `install` via the same `while read` loop — adding a dependency means one line here and nothing else. |
| `zshrc-block.zsh` | The managed `~/.zshrc` block, spliced between markers. |
| `trmrdev.py` | The Rex launcher. |
| `skills/` | Claude Code skills (`eod-status`, `build-todo`), symlinked into `~/.claude/skills` by `make skills`. They hold no personal identifiers: author, email and Slack ID are read at run time from `git config`. `build-todo` needs racecar at `~/dev/racecar`. |
| `trmrdev.applescript` | The fallback `/Applications/trmrdev.app`, built only without Xcode: a native repo list marking the open ones (from `trmrdev --list-open`); an open one offers set up again, suspend or kill; a suspended one offers set up again or kill. Set up again is plain idempotent setup (`--no-upgrade`), never a teardown. Every step is a `choose from list`, so it is keyboard only. Compiled by `make app` with the launcher's path substituted. |
| `spotlight/` | The Swift `trmrdev.app`, a SwiftUI `App` with one `Window` scene, so the Dock icon, menus and window are the system's own. `Sources/Picker.swift` is that window in stock SwiftUI — a `List` with selection, `.searchable` in the toolbar, a `NavigationStack` of Where? (This Mac, known hosts, Add Host…) → a place's repos → an open repo's actions, `.glass` buttons — keyboard driven, and it stays open after an action. It learns hosts and a host's repos from the launcher (`--list-hosts`, `--list-repos --host`, run off the main thread), never by sshing itself; a `Repo` is `name` here or `name@host` there, which is also how `--list-open` names it. Spotlight's Tab offers one intent, `WorkspaceIntent`, with three optional fields filled in order — host (`HostEntity`: this Mac by `--this-host`, the known hosts, or a typed name), repo (`RepoQuery` follows the host field via `@IntentParameterDependency`), action (`WorkspaceVerb`). A host's repos come from the list `--list-repos` saved (`--cached`), refreshed behind, so Spotlight waits on ssh only for a host never fetched. With a field empty it opens the window at the furthest step known. The one AppKit hook disables the green button, which SwiftUI cannot do on a resizable window. `Sources/TrmrdevApp.swift` declares that intent and its entities. Every field is optional because Spotlight silently denies an action whose required field is empty, with no screen to ask on. |

There is no venv: the `rex` CLI needs no third-party module, which is why
`make clean` has nothing to remove.

Rex has no Homebrew cask, so it is the one dependency not in `manifest.txt`:
`make check` probes `/Applications/Rex.app` directly, and `make link` puts the
CLI that ships inside the bundle on PATH as `rex`.

`~/.local/state/trmrdev/workspaces.json` records what each open workspace
started, keyed by repo path: the Rex session id and the apps this tool
launched. Rex has nowhere to keep that on the session itself, so the file stays. It lives outside the repo deliberately — the repo is what gets shared,
and this is machine state.

### trmrdev.py: driving Rex

A workspace is one Rex **session** labelled with the repo name. In Rex's terms
a session holds windows (what the app shows as tabs) and a window holds blocks
(panes). Everything goes through `rex()` / `rex_call()`, which run the `rex`
CLI — on PATH, or straight out of the app bundle:

- `build()` is a single `session.create` call carrying all three windows and
  the dev tab's split layout. Rex creates all of it or none of it, so there is
  no half-built workspace to clean up. Each pane's command line is then typed
  into its shell with `com.superlogical.terminal.write` — Rex has no "initial
  input", and starting the program as the block's own command would close the
  pane when it exits instead of dropping back to a prompt.
- `find_session()` prefers the session id recorded in the state file, and
  falls back to a session labelled with the repo name that holds at least one
  of the `TAB_TITLES` windows — one, so a partly closed workspace is repaired
  rather than duplicated.
- `repair()` runs on every open of an existing session: a missing tab is
  recreated with `session.new_window` and moved back into place, a missing
  dev pane is split back in with `session.new_split` beside the survivors
  (`repair_dev()`; gitui is anchored on the tab's root split so it is full
  height again). Existing panes, and any you added, are never touched.
  `tabs()` is the one description of the layout that both `build()` and
  `repair()` read.
- `show_session()` switches the app with the `session.select` client action.
  Rex.app refuses client actions until **Remote Control** is on in its
  settings; the session is built regardless and the refusal is printed.
- `clean_env()` strips `CLAUDE*` from every `rex` and `open` call: the CLI
  autostarts a missing server with the caller's environment, and every pane
  inherits the server's.

**Sessions outlive the app.** They live in the Rex server, so closing the
window or quitting Rex leaves the workspace running, and the next launch
re-attaches. `--suspend` stops the servers and apps but keeps the session,
and marks it `"suspended": true` in the state file (Rex has nowhere to keep
that); the next open runs `resume()`, which retypes the server pane's command.
`--kill` is the only thing that ends a session. Both go through
`close_workspace()`.

### trmrdev.py: how the workspace is built

`plan(repo)` returns a `{tab_title: [Pane, ...]}` dict; `build()` unpacks the
dev tab as `(server, gitui, shell)` and owns the geometry — server top-left,
shell bottom-left, gitui full height on the right. `Pane` assembles one `&&`-joined shell line: optional venv activate, title
escape, then `clear` (with `\033[3J` to take the scrollback) before the program,
so the pane opens on its program rather than on the typed plumbing.

Repo shape is probed, not configured: `find_activate` accepts `venv/` or
`.venv/` and picks the activate script for the login shell (`activate.fish`
under fish, `activate.csh` under csh/tcsh, plain `activate` otherwise), `find_manage` looks for `manage.py` at the root or one level down. A
missing `manage.py` degrades the server pane to a plain shell rather than
failing.

### trmrdev.py: remote workspaces (--host)

A `Target` is either a repo here (`Target.local`) or a repo by name on a
host (`Target.remote`); `key` names it in the state file (path, or
`host:name`) and `label` names its Rex session (`name`, or `name@host`).
`plan_remote()` returns `plan()`'s exact shape — same tabs, panes and labels
— with each pane's command an ssh line from `remote_command()`, so `build()`,
`repair()` and `resume()` do not know the difference.

- **`REMOTE_SCRIPT` is POSIX sh, one line, with no `'` and no `\`** — asserted
  at import. ssh hands it to the host's login shell first (bash, zsh or
  fish), and fish reads `\` and `'` as escapes even inside single quotes; the
  client types it into a shell, where a newline would submit half of it. It
  is tested through every client × server shell pairing; do the same after
  changing it. **The omarchy launcher carries an identical copy** — change
  both.
- **The tunnel rides on the server pane's ssh** (`-L PORT:127.0.0.1:PORT`,
  `ExitOnForwardFailure`). It lives exactly as long as runserver: so a taken
  port here *is* "the server is running" (`server_running()`), and suspend
  stops it with a Ctrl-C written to that pane (`stop_remote_server()`) rather
  than a pkill on a host whose `ps` it does not know.
- **A remote pane types `trmrdev.py --pane ROLE --host … --repo …`, not the
  ssh line** (`remote_command()`), and that execs `remote_argv()`. Pane lines
  are typed before the shell reads them, into the tty's canonical buffer,
  which macOS caps at 1024 bytes (`MAX_CANON`); the ssh line is ~1070, and
  the first run left the server pane in an open quote. Keep typed lines short.
- **`ssh_check()` runs BatchMode first** and dies with the fix: every pane
  opens its own ssh at once, so a password prompt would appear five times.
- A new remote workspace refuses to build if localhost:PORT is taken; an
  open one is not checked, since its own tunnel holds the port.

### Idempotency is the invariant everywhere

Every write in this repo is designed to be re-runnable, and several of the
non-obvious comments exist because the naive version was wrong:

- **Session reuse**: a workspace is recognised by its recorded session id,
  or else by its label plus any of its window labels, so it survives a state
  file that was never written. Opening it again converges it: closed tabs and
  dev panes are put back, nothing that exists is rebuilt.
- **Fullscreen is a setter, never a toggle.** Exiting and re-entering races
  macOS's animation; the `ctrl-cmd-F` menu shortcut would turn fullscreen *off*
  for the apps already correct. An app already fullscreen on its own Space
  reports no window to System Events (it can only enumerate the active Space) —
  that is the steady state, and it is silently ignored. Rex is fullscreened
  the same way; its own `client.window.fullscreen.toggle` action is a toggle
  with no readable state, so it is never used.
- **`make zshrc`** replaces only what sits between the two markers, backs up
  `~/.zshrc` whenever a byte moves, and appends the block when the markers are
  absent. The `BEGIN_MARK`/`END_MARK` in the Makefile must stay byte-identical
  to the first and last lines of `zshrc-block.zsh`.
- **`make app`** rebuilds only when `trmrdev.applescript` or `spotlight/`
  is newer than the app. The app is ad-hoc signed and macOS ties its
  Accessibility grant to that signature, so a rebuild on every install would
  silently revoke the grant.
- **Signed with a team, or Tab does nothing.** linkd, which runs App
  Intents, refuses an ad-hoc signed app ("Unable to get teamId"), so its
  actions list but never run. `make app` reads the team from the keychain's
  Apple Development certificate (`SIGN_TEAM`), never from the repo, and
  falls back to ad hoc with a warning. It clears make's own variables for
  xcodebuild, which reads the environment as build settings and fails with
  65 when MAKEFLAGS carries command-line overrides.
- **Stock components, not drawn ones.** Corners, glass, selection highlight
  and toolbar come from SwiftUI; nothing sets a corner radius or draws its
  own glass, which is what made the hand-built version's corners clash. The
  List keeps its own keys (arrows, Page Up/Down, type-to-jump); only Return,
  Backspace, Tab and Esc are added, with `onKeyPress` on each list. The
  green button is disabled (no zoom, no full screen); close and minimise
  work. A click on a row only selects it; each row's `.glass` button acts,
  through the same `choose()` as Return, and never takes keyboard focus.
- **A glass window, system colours.** `Sources/Glass.swift` makes the
  window background the system's glass material, untinted, with the lists
  transparent over it; text, selection and buttons are the system's own,
  and light or dark follows the Mac.
- **One window, ever.** Opening the app or clicking its Dock icon shows it;
  closing it keeps the app running, as any Mac app does. An intent without
  a repo narrows that same window; one with a repo runs and the window
  shows what it did. After any action the list is refreshed, the repo just
  acted on stays selected, and a macOS notification (`Sources/Notifier.swift`)
  says what happened, or what failed. Companion apps launch in the
  background (`open -g`, and fullscreen without raising them), and so does
  Rex: the launcher never moves the focus, and the app takes the front back
  after every action. Slack is not a companion app: it raises itself once
  loaded whatever the launch asks, and it is not per repo.
- **Edit mode chooses the app's repos.** ⌘E lists every folder; toggling
  one saves it in the app's own preferences (`Sources/HiddenRepos.swift`).
  Hidden repos leave the window and Spotlight's repo suggestions; the
  launcher and its fzf picker are unaffected.
- **`make link`** refuses to overwrite a non-symlink; **`make install`** never
  touches an existing `~/.config/nvim`.
- **`--kill` ends the repo's session and nothing else.** Every tab and pane
  in it goes, including ones you added there; other sessions are untouched.
- **Only apps this tool started are quit**, recorded at open time *before*
  launching anything — that is the one moment "was it already running" is
  knowable. An app you had open is not ours, and even ours stay while another
  *active* (not suspended) workspace is still open. When they stay, the record
  that we launched them moves to one of those workspaces; dropping it with the
  closing one meant the last workspace out could never quit them.
- **Neither reuse, suspend nor kill trusts the state file.** Both rediscover the
  session by its label and `TAB_TITLES` windows, so a workspace built by a run
  that died before saving is still reachable. Delete the state file and
  `--kill --repo X` still works.
- **The repo's dev servers are ended explicitly** by matching working directory:
  a `manage.py runserver` routinely survives its pane closing and keeps the port.

Edit `zshrc-block.zsh` and re-run `make install` (or `make zshrc`). Never edit
the block inside `~/.zshrc` — the next install overwrites it.

## Working in this codebase

- **The comments are the documentation, and most record a failure already paid
  for.** Do not strip them when editing. Non-obvious examples: `A || B && C`
  associates left in zsh, so the obvious guard idiom sources a file exactly when
  it is already loaded; `DISABLE_AUTO_TITLE` must be exported *within* the pane's
  command line because oh-my-zsh's `termsupport` rewrites titles in `preexec`;
  `clean_env` strips `CLAUDE*` from the environment handed to `rex` and `open` so a
  nested `claude` does not inherit `CLAUDE_CODE_CHILD_SESSION` and silently lose
  transcript saving; `glow -s auto` resolves to no-color in a pipe, so previews
  need `-s dark` while `execute()` bindings do not.
- **Build the app only with `make app`.** Any other build of it (an
  `xcodebuild` into another folder to check that it compiles) registers a
  second `local.trmrdev.app` with LaunchServices, and it stays registered
  after the folder is deleted; Spotlight then dropped the Workspace action
  entirely. If one slipped through: `lsregister -dump | grep trmrdev.app`,
  then `lsregister -u` each path that is not `/Applications/trmrdev.app`.
- **`DESKTOP_APPS` process names are not derivable** from app names (Firefox
  Developer Edition reports as `firefox`, VS Code as `Code`).
- **These setup steps cannot be scripted** and the workspace is degraded without
  them: Accessibility permission for whatever app launches `trmrdev` (only the
  companion apps' fullscreen needs it, and it is per launching app — switching
  terminals means granting it again); Rex's **Remote Control**, which gates
  every client action. Once it is on, Rex's other settings (Option as Alt,
  block cursor, theme, font) ARE scriptable as client actions —
  `rex -C <client> do client.setting.terminal.keyboard.option value=sends_alt`
  and siblings; `rex -C <client> actions` lists them. Then
  `p10k configure` once. Report these rather than trying to automate them.
- **`oh-my-zsh` is deliberately not installed by `make install`** — its installer
  rewrites `~/.zshrc` and would destroy the managed block. `install` only warns.
- User-facing errors go through `die()` and name the command to run next; keep
  that shape for new failure paths.
