# trmrdev — a per-repo workspace in Rex.
#
#   make install    everything: CLT, Homebrew, packages, eza + zsh config, the commands
#   make check      what is present and what is missing; changes nothing
#   make clean      nothing to remove any more; kept so the verb still exists
#
# This file is the installer and the checker, in shell, on purpose: it has to
# run on a machine with no Python and no venv — precisely the machine that
# needs installing. Python appears only in what it builds.
#
# On a bare Mac, /usr/bin/make is a stub fronting the Xcode Command Line Tools
# (the same shim as python3 and git), so invoking make at all raises the CLT
# install dialog. Accept it and install waits for it to finish rather than
# asking you to start over: one run is meant to be enough, and it verifies
# itself at the end rather than trusting that it worked.
#
# The dependency list lives in manifest.txt, not here.

SHELL := /bin/sh
HERE  := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))

LAUNCHER   := $(HERE)/trmrdev.py
BLOCK      := $(HERE)/zshrc-block.zsh
APP_SRC    := $(HERE)/trmrdev.applescript
# /Applications, not ~/Applications: Finder's sidebar "Applications" and
# the Apps view show only /Applications, so an app in ~/Applications is
# reachable from Spotlight but invisible where people look for it. Admin
# accounts can write there without sudo.
APP        := /Applications/trmrdev.app
# Where earlier versions installed it; removed so Spotlight lists one copy.
OLD_APP    := $(HOME)/Applications/trmrdev.app
# With Xcode, the app is the Swift one in spotlight/, which adds the App
# Intents Spotlight lists after Tab; without, it is the AppleScript picker
# alone. DEVELOPER_DIR points the build at Xcode without `xcode-select -s`,
# which needs sudo.
SPOTLIGHT  := $(HERE)/spotlight
XCODE_DEV  := /Applications/Xcode.app/Contents/Developer
# The team of the Apple Development certificate in the keychain, read at build
# time rather than written here: the repo is shared, the team is personal.
# App Intents only run for an app with a Team ID — linkd refuses an ad-hoc
# signed one ("Unable to get teamId"), so its Tab actions list but never run.
# A free Apple ID signed into Xcode gives one (Settings > Accounts > Manage
# Certificates > Apple Development).
SIGN_TEAM  := $(shell security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]*\).*/\1/p' | head -1)
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
SWIFT_SRC  := $(SPOTLIGHT)/project.yml $(wildcard $(SPOTLIGHT)/Sources/*.swift) \
              $(wildcard $(SPOTLIGHT)/trmrdev.icon/icon.json $(SPOTLIGHT)/trmrdev.icon/Assets/*)
MANIFEST   := $(HERE)/manifest.txt
NVIM_OVERLAY := $(HERE)/nvim
# Claude Code skills shipped with the workspace. Each directory under skills/
# is symlinked into ~/.claude/skills, so the repo copy is the one home and a
# git pull updates the installed skill. An existing non-symlink is left alone.
SKILLS_SRC := $(HERE)/skills
SKILLS_DST := $(HOME)/.claude/skills
# Rex is not in Homebrew: it is installed by hand, and its CLI ships inside
# the app bundle. `make link` puts that CLI on PATH as `rex`.
REX_APP    := /Applications/Rex.app
REX_CLI    := $(REX_APP)/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex
ZSHRC      := $(HOME)/.zshrc
BEGIN_MARK := \# >>> trmrdev >>>
END_MARK   := \# <<< trmrdev <<<

OMZ        := $(HOME)/.oh-my-zsh
NVIM       := $(HOME)/.config/nvim

# The editor tab opens nvim on its file explorer, so nvim needs a config that
# provides one. LazyVim's starter is that config; its .git is dropped after
# cloning so the result is yours to commit, not a fork of a template.
# An existing ~/.config/nvim is never touched.
NVIM_REPO  := https://github.com/LazyVim/starter

# Homebrew may be installed but missing from PATH — normal in a fresh shell
# that has not run `brew shellenv`. One line, because a multi-line define
# cannot survive a backslash-continued recipe.
LOAD_BREW := for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do [ -x "$$b" ] && eval "$$($$b shellenv)" && break; done; true

.DEFAULT_GOAL := help
.PHONY: help install check clean eza zshrc link app skills

help:
	@echo 'trmrdev — a per-repo workspace in Rex'
	@echo
	@echo '  make install    CLT, Homebrew, packages, eza + ~/.zshrc config, the commands, the Claude skills'
	@echo '  make check      what is present and what is missing (changes nothing)'
	@echo '  make clean      nothing to remove (no venv: Rex is driven by its own CLI)'
	@echo
	@echo 'Then: trmrdev --no-upgrade    pick a repo and launch'
	@echo '      trmrdev --help          every launch option'

# ---------------------------------------------------------------------- check

check:
	@$(LOAD_BREW); \
	miss=0; \
	if xcode-select -p >/dev/null 2>&1; then \
	  printf '  %s  %-9s %-30s %s\n' 'ok     ' toolchain xcode-clt "$$(xcode-select -p)"; \
	else \
	  printf '  %s  %-9s %-30s %s\n' 'MISSING' toolchain xcode-clt 'run: xcode-select --install'; \
	  miss=$$((miss+1)); \
	fi; \
	if command -v brew >/dev/null 2>&1; then \
	  printf '  %s  %-9s %-30s %s\n' 'ok     ' toolchain homebrew "$$(command -v brew)"; \
	  while read -r kind name reason; do \
	    case "$$kind" in ''|\#*) continue;; esac; \
	    if [ "$$kind" = cask ]; then \
	      brew list --cask "$$name" >/dev/null 2>&1 && s='ok     ' || { s='MISSING'; miss=$$((miss+1)); }; \
	    else \
	      brew list --versions "$$name" >/dev/null 2>&1 && s='ok     ' || { s='MISSING'; miss=$$((miss+1)); }; \
	    fi; \
	    printf '  %s  %-9s %-30s %s\n' "$$s" "$$kind" "$$name" "$$reason"; \
	  done < '$(MANIFEST)'; \
	else \
	  printf '  %s  %-9s %-30s %s\n' 'MISSING' toolchain homebrew 'make install will fetch it'; \
	  miss=$$((miss+1)); \
	  echo '  (skipping package checks: nothing to ask)'; \
	fi; \
	for pair in '$(OMZ)|oh-my-zsh|the framework .zshrc is built on' \
	            '$(NVIM)|nvim-config|the LazyVim config the editor tab opens'; do \
	  p=$${pair%%|*}; rest=$${pair#*|}; n=$${rest%%|*}; r=$${rest#*|}; \
	  [ -d "$$p" ] && s='ok     ' || { s='MISSING'; miss=$$((miss+1)); }; \
	  printf '  %s  %-9s %-30s %s\n' "$$s" extra "$$n" "$$r"; \
	done; \
	if [ -d '$(REX_APP)' ]; then \
	  printf '  %s  %-9s %-30s %s\n' 'ok     ' app rex '$(REX_APP)'; \
	else \
	  printf '  %s  %-9s %-30s %s\n' 'MISSING' app rex 'install by hand: https://www.superlogical.com/rex'; \
	  miss=$$((miss+1)); \
	fi; \
	: Tailscale being up is a state, not a dependency: only trmrdev --host \
	  needs it, and logging in takes a browser, so it is noted, never MISSING. ; \
	if command -v tailscale >/dev/null 2>&1 && tailscale status >/dev/null 2>&1; then \
	  printf '  %s  %-9s %-30s %s\n' 'ok     ' extra tailscale-up "$$(tailscale ip -4 2>/dev/null | head -1)"; \
	else \
	  printf '  %s  %-9s %-30s %s\n' 'note   ' extra tailscale-up 'not up; only trmrdev --host needs it (make install says how)'; \
	fi; \
	rexlink="$$(brew --prefix 2>/dev/null || echo /usr/local)/bin/rex"; \
	if [ "$$(readlink "$$rexlink" 2>/dev/null)" = '$(REX_CLI)' ] || { [ -e "$$rexlink" ] && [ ! -L "$$rexlink" ]; }; then \
	  printf '  %s  %-9s %-30s %s\n' 'ok     ' config rex-cli "$$rexlink"; \
	else \
	  printf '  %s  %-9s %-30s %s\n' 'MISSING' config rex-cli "$$rexlink"; miss=$$((miss+1)); \
	fi; \
	for d in '$(SKILLS_SRC)'/*/; do \
	  n=$$(basename "$$d"); dst='$(SKILLS_DST)'/$$n; \
	  if [ "$$(readlink "$$dst" 2>/dev/null)" = '$(SKILLS_SRC)'/$$n ]; then \
	    printf '  %s  %-9s %-30s %s\n' 'ok     ' skill "$$n" "$$dst"; \
	  else \
	    printf '  %s  %-9s %-30s %s\n' 'MISSING' skill "$$n" "$$dst: make skills"; miss=$$((miss+1)); \
	  fi; \
	done; \
	if grep -qF '$(BEGIN_MARK)' '$(ZSHRC)' 2>/dev/null; then \
	  printf '  %s  %-9s %-30s %s\n' 'ok     ' config zshrc-block '$(ZSHRC)'; \
	else \
	  printf '  %s  %-9s %-30s %s\n' 'MISSING' config zshrc-block '$(ZSHRC)'; miss=$$((miss+1)); \
	fi; \
	if [ "$$(/usr/libexec/PlistBuddy -c 'Print :TrmrdevLauncher' '$(APP)/Contents/Info.plist' 2>/dev/null)" = '$(LAUNCHER)' ] \
	   || osadecompile '$(APP)/Contents/Resources/Scripts/main.scpt' 2>/dev/null | grep -qF '"$(LAUNCHER)"'; then \
	  printf '  %s  %-9s %-30s %s\n' 'ok     ' config trmrdev.app '$(APP)'; \
	else \
	  printf '  %s  %-9s %-30s %s\n' 'MISSING' config trmrdev.app 'the Spotlight entry: make app'; miss=$$((miss+1)); \
	fi; \
	link="$$(brew --prefix 2>/dev/null || echo /usr/local)/bin/trmrdev"; \
	if [ "$$(readlink "$$link" 2>/dev/null)" = '$(LAUNCHER)' ]; then \
	  printf '  %s  %-9s %-30s %s\n' 'ok     ' config trmrdev "$$link"; \
	else \
	  printf '  %s  %-9s %-30s %s\n' 'MISSING' config trmrdev "$$link"; miss=$$((miss+1)); \
	fi; \
	echo; \
	if [ "$$miss" -gt 0 ]; then echo "$$miss missing — run \`make install\`"; exit 1; \
	else echo 'all dependencies present'; fi

# -------------------------------------------------------------------- install

install:
	@if ! xcode-select -p >/dev/null 2>&1; then \
	  echo 'make: installing the Xcode Command Line Tools — accept the dialog.'; \
	  xcode-select --install >/dev/null 2>&1 || true; \
	  printf 'make: waiting for it to finish'; \
	  n=0; \
	  while ! xcode-select -p >/dev/null 2>&1; do \
	    n=$$((n+1)); \
	    [ $$n -gt 900 ] && { echo; echo 'make: the Command Line Tools never appeared; install them and re-run' >&2; exit 1; }; \
	    printf '.'; sleep 2; \
	  done; \
	  echo ' done.'; \
	fi
	@$(LOAD_BREW); \
	if ! command -v brew >/dev/null 2>&1; then \
	  echo 'make: installing Homebrew (it will ask for your password)...'; \
	  /bin/bash -c "$$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"; \
	  $(LOAD_BREW); \
	fi; \
	command -v brew >/dev/null 2>&1 || { echo 'make: Homebrew still not on PATH' >&2; exit 1; }; \
	while read -r kind name reason; do \
	  case "$$kind" in ''|\#*) continue;; esac; \
	  if [ "$$kind" = cask ]; then \
	    brew list --cask "$$name" >/dev/null 2>&1 || { \
	      echo "make: installing $$name — $$reason"; brew install --cask "$$name"; }; \
	  else \
	    brew list --versions "$$name" >/dev/null 2>&1 || { \
	      echo "make: installing $$name — $$reason"; brew install "$$name"; }; \
	  fi; \
	done < '$(MANIFEST)'
	@[ -d '$(OMZ)' ] || echo 'make: oh-my-zsh is missing. Install it by hand — its installer REWRITES ~/.zshrc, which would destroy the managed block.'
	@if [ -d '$(NVIM)' ]; then \
	  echo 'make: ~/.config/nvim already exists, leaving it alone'; \
	else \
	  echo 'make: cloning $(NVIM_REPO) to ~/.config/nvim'; \
	  git clone --depth=1 '$(NVIM_REPO)' '$(NVIM)' \
	    || echo 'make: could not clone the nvim config; the editor tab will open a bare nvim' >&2; \
	  rm -rf '$(NVIM)/.git'; \
	  echo 'make: applying the nvim overlay'; \
	  cp '$(NVIM_OVERLAY)/lazyvim.json' '$(NVIM)/'; \
	  cp -R '$(NVIM_OVERLAY)/lua' '$(NVIM)/'; \
	  echo 'make: installing nvim plugins'; \
	  nvim --headless "+Lazy! sync" +qa >/dev/null 2>&1 || true; \
	fi
	@[ -d '$(REX_APP)' ] || echo 'make: Rex is not installed and Homebrew has no cask for it. Install it from https://www.superlogical.com/rex, then re-run.'
	@# Not run from here: the service needs sudo and the login a browser.
	@# --operator lets this user run tailscale switch/status without sudo.
	@$(LOAD_BREW); \
	if command -v tailscale >/dev/null 2>&1 && ! tailscale status >/dev/null 2>&1; then \
	  echo 'make: Tailscale is installed but not up (only trmrdev --host needs it). In a terminal:'; \
	  echo '        sudo brew services start tailscale'; \
	  echo '        sudo tailscale up --operator=$$USER     # then open the login URL it prints'; \
	fi
	@$(MAKE) --no-print-directory eza zshrc link skills app
	@echo
	@echo 'make: verifying...'
	@$(MAKE) --no-print-directory check >/dev/null 2>&1 \
	  && echo 'make: done. Run `exec zsh`, then `trmrdev --no-upgrade`.' \
	  || { echo 'make: some things are still missing —' >&2; $(MAKE) --no-print-directory check | grep MISSING >&2; \
	       echo 'make: re-run `make install`, or fix the above by hand.' >&2; exit 1; }

# The eza catppuccin-mocha theme. Rex's own settings (theme, Option as Alt,
# cursor, font) live in the Rex app and cannot be written from here; the
# README lists them as manual setup.
eza:
	@mkdir -p '$(HOME)/.config/eza'
	@cp '$(HERE)/themes/eza-theme.yml' '$(HOME)/.config/eza/theme.yml'
	@echo 'make: installed the eza catppuccin-mocha theme'

# Splice the block between its markers, leaving every line around it alone.
# Appends when the markers are absent, and never writes without a backup.
zshrc:
	@if [ -f '$(ZSHRC)' ] && ! grep -qF '$(BEGIN_MARK)' '$(ZSHRC)' \
	   && grep -qE '^# >>> (trmrdev|dev workspace).*>>>$$' '$(ZSHRC)'; then \
	  cp '$(ZSHRC)' "$(ZSHRC).trmrdev-$$(date +%Y%m%d-%H%M%S)"; \
	  sed -i '' -E 's|^# >>> (trmrdev\|dev workspace).*>>>$$|$(BEGIN_MARK)|' '$(ZSHRC)'; \
	  sed -i '' -E 's|^# <<< dev workspace <<<$$|$(END_MARK)|' '$(ZSHRC)'; \
	  echo 'make: migrated an older ~/.zshrc marker'; \
	fi
	@if [ -f '$(ZSHRC)' ] && grep -qF '$(BEGIN_MARK)' '$(ZSHRC)'; then \
	  cp '$(ZSHRC)' "$(ZSHRC).trmrdev-$$(date +%Y%m%d-%H%M%S)"; \
	  awk -v blockfile='$(BLOCK)' -v b='$(BEGIN_MARK)' -v e='$(END_MARK)' ' \
	    BEGIN { while ((getline line < blockfile) > 0) block = block line "\n" } \
	    $$0 == b { printf "%s", block; skip = 1; next } \
	    skip && $$0 == e { skip = 0; next } \
	    !skip { print } \
	  ' '$(ZSHRC)' > '$(ZSHRC).new' && mv '$(ZSHRC).new' '$(ZSHRC)'; \
	  echo 'make: refreshed the ~/.zshrc block'; \
	else \
	  [ -f '$(ZSHRC)' ] && cp '$(ZSHRC)' "$(ZSHRC).trmrdev-$$(date +%Y%m%d-%H%M%S)" || true; \
	  printf '\n' >> '$(ZSHRC)'; cat '$(BLOCK)' >> '$(ZSHRC)'; \
	  echo 'make: added the ~/.zshrc block'; \
	fi

link:
	@$(LOAD_BREW); \
	link="$$(brew --prefix 2>/dev/null || echo /usr/local)/bin/trmrdev"; \
	if [ -e "$$link" ] && [ ! -L "$$link" ]; then \
	  echo "make: $$link exists and is not a symlink — leaving it alone" >&2; \
	elif [ "$$(readlink "$$link" 2>/dev/null)" = '$(LAUNCHER)' ]; then \
	  :; \
	else \
	  ln -sf '$(LAUNCHER)' "$$link"; echo "make: linked $$link"; \
	fi; \
	rexlink="$$(brew --prefix 2>/dev/null || echo /usr/local)/bin/rex"; \
	if [ ! -x '$(REX_CLI)' ]; then \
	  echo "make: no rex CLI at $(REX_CLI) — install Rex first" >&2; \
	elif [ -e "$$rexlink" ] && [ ! -L "$$rexlink" ]; then \
	  echo "make: $$rexlink exists and is not a symlink — leaving it alone" >&2; \
	elif [ "$$(readlink "$$rexlink" 2>/dev/null)" = '$(REX_CLI)' ]; then \
	  :; \
	else \
	  ln -sf '$(REX_CLI)' "$$rexlink"; echo "make: linked $$rexlink"; \
	fi

skills:
	@mkdir -p '$(SKILLS_DST)'
	@for d in '$(SKILLS_SRC)'/*/; do \
	  n=$$(basename "$$d"); src='$(SKILLS_SRC)'/$$n; dst='$(SKILLS_DST)'/$$n; \
	  if [ "$$(readlink "$$dst" 2>/dev/null)" = "$$src" ]; then \
	    :; \
	  elif [ -e "$$dst" ] && [ ! -L "$$dst" ]; then \
	    echo "make: $$dst exists and is not a symlink — leaving it alone" >&2; \
	  else \
	    ln -sfn "$$src" "$$dst"; echo "make: linked $$dst"; \
	  fi; \
	done

# The Spotlight entry: the Swift app when Xcode is installed, else the
# AppleScript picker alone. Rebuilt only when its sources change, not on every
# install: the app is ad-hoc signed, and macOS ties an Accessibility grant to
# that exact signature, so a needless rebuild would silently revoke it.
app: $(APP)

$(APP): $(APP_SRC) $(SWIFT_SRC)
	@mkdir -p '$(dir $(APP))' '$(SPOTLIGHT)/build'
	@# Spotlight must not index the build folder: an app bundle left there is
	@# offered beside the installed one, launching a stale copy.
	@touch '$(SPOTLIGHT)/build/.metadata_never_index'
	@sed 's|@LAUNCHER@|$(LAUNCHER)|' '$(APP_SRC)' > '$(SPOTLIGHT)/build/picker.applescript'
	@set -e; \
	if [ -d '$(XCODE_DEV)' ] && command -v xcodegen >/dev/null 2>&1; then \
	  cd '$(SPOTLIGHT)' && xcodegen generate --quiet; \
	  : make exports its own variables, and xcodebuild reads the environment as \
	    build settings, so they are cleared for it -- with them set it fails 65. ; \
	  if [ -n '$(SIGN_TEAM)' ]; then \
	    sign="-allowProvisioningUpdates CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY=Apple\ Development DEVELOPMENT_TEAM=$(SIGN_TEAM)"; \
	  else \
	    sign=''; \
	    echo 'make: no Apple Development certificate: signing ad hoc, so Spotlight Tab actions will list but not run (sign in to Xcode, see the Makefile)' >&2; \
	  fi; \
	  eval env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL DEVELOPER_DIR='$(XCODE_DEV)' xcodebuild -quiet -project "'$(SPOTLIGHT)/trmrdev.xcodeproj'" \
	    -scheme trmrdev -destination "'generic/platform=macOS'" -configuration Release -derivedDataPath "'$(SPOTLIGHT)/build/dd'" \
	    $$sign TRMRDEV_LAUNCHER="'$(LAUNCHER)'" build; \
	  rm -rf '$(APP)'; \
	  ditto '$(SPOTLIGHT)/build/dd/Build/Products/Release/trmrdev.app' '$(APP)'; \
	  $(LSREGISTER) -u '$(SPOTLIGHT)/build/dd/Build/Products/Release/trmrdev.app' >/dev/null 2>&1 || true; \
	  rm -rf '$(SPOTLIGHT)/build/dd/Build/Products'; \
	  echo 'make: built $(APP) — Cmd-Space, trmrdev: Return for the picker, Tab for Workspace (host, repo, action)'; \
	else \
	  rm -rf '$(APP)'; \
	  osacompile -o '$(APP)' '$(SPOTLIGHT)/build/picker.applescript'; \
	  echo 'make: built $(APP) as the AppleScript picker — install Xcode and xcodegen for Spotlight Tab actions'; \
	fi
	@if [ -d '$(OLD_APP)' ] && [ '$(OLD_APP)' != '$(APP)' ]; then \
	  $(LSREGISTER) -u '$(OLD_APP)' >/dev/null 2>&1 || true; \
	  rm -rf '$(OLD_APP)'; echo 'make: removed the old copy at $(OLD_APP)'; \
	fi
	@# Register it now, so Spotlight indexes the app and its intents without
	@# waiting for its next pass.
	@$(LSREGISTER) -f '$(APP)' >/dev/null 2>&1 || true
	@mdimport '$(APP)' >/dev/null 2>&1 || true

clean:
	@echo 'nothing to clean: the tool has no build output'
	@echo '(there is no venv — Rex is driven by its own CLI, no third-party module)'
