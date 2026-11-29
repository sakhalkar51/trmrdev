-- trmrdev.app: the Spotlight entry point. Cmd-Space, type trmrdev, pick a repo.
--
-- `make app` compiles this into ~/Applications/trmrdev.app, substituting the
-- launcher's absolute path for the placeholder below. Edit this file, not the
-- app, and re-run `make app`.
--
-- fzf needs a terminal to draw in and an app launched from Spotlight has none,
-- so the repo is picked from a native list here and handed over with --repo,
-- the same path an Apple Shortcut takes.

property launcher : "@LAUNCHER@"

on run
	set listing to do shell script "find \"$HOME/dev\" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -exec basename {} \\; | sort -f"
	if listing is "" then
		display alert "trmrdev" message "No repos under ~/dev."
		return
	end if

	set picked to choose from list (paragraphs of listing) with title "trmrdev" with prompt "Open a workspace for:" OK button name "Open"
	if picked is false then return -- cancelled

	try
		-- stderr is folded into stdout and discarded: trmrdev prints its
		-- warnings there (an app not installed, Remote Control off) and exits
		-- 0. A real failure exits non-zero, and `do shell script` raises
		-- with the output it captured.
		do shell script quoted form of launcher & " --no-upgrade --repo " & quoted form of (item 1 of picked) & " 2>&1"
	on error failure
		display alert "trmrdev could not open " & (item 1 of picked) message failure as critical
	end try
end run
