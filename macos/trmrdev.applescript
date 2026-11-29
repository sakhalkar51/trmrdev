-- trmrdev.app: the Spotlight entry point. Cmd-Space, type trmrdev, pick a repo.
--
-- `make app` compiles this into ~/Applications/trmrdev.app, substituting the
-- launcher's absolute path for the placeholder below. Edit this file, not the
-- app, and re-run `make app`.
--
-- fzf needs a terminal to draw in and an app launched from Spotlight has none,
-- so the repo is picked from a native list here and handed over with --repo,
-- the same path an Apple Shortcut takes.
--
-- Keyboard only, on purpose: every step is a `choose from list`, where the
-- arrows or typing select, Return confirms and Esc cancels. A `display dialog`
-- with several buttons is avoided -- reaching its non-default buttons needs
-- the mouse, or macOS's Full Keyboard Access turned on.

property launcher : "@LAUNCHER@"
-- Appended, not prefixed: type-to-select matches the START of an entry, so
-- typing a repo's first letters must still find it whether it is open or not.
property openMark : "  — open"

property actSwitch : "Switch to it"
property actRebuild : "Set up again (pack up, then open fresh)"
property actPackUp : "Pack up"

on run
	set listing to do shell script "find \"$HOME/dev\" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -exec basename {} \\; | sort -f"
	if listing is "" then
		display alert "trmrdev" message "No repos under ~/dev."
		return
	end if

	-- Which workspaces are open is asked of the launcher, which asks Rex.
	-- Failing that, nothing is marked open and opening still works.
	try
		set openOnes to paragraphs of (do shell script quoted form of launcher & " --list-open")
	on error
		set openOnes to {}
	end try

	set entries to {}
	repeat with repoName in paragraphs of listing
		set repoName to repoName as text
		if openOnes contains repoName then
			set end of entries to repoName & openMark
		else
			set end of entries to repoName
		end if
	end repeat

	set picked to choose from list entries with title "trmrdev" with prompt "Open a workspace for:" OK button name "Choose"
	if picked is false then return -- Esc
	set entry to item 1 of picked

	if entry ends with openMark then
		set repoName to text 1 thru ((length of entry) - (length of openMark)) of entry
		set choice to choose from list {actSwitch, actRebuild, actPackUp} with title "trmrdev" with prompt repoName & " is already open." default items {actSwitch} OK button name "Do it"
		if choice is false then return -- Esc
		set choice to item 1 of choice
		if choice is actSwitch then
			trmrdev(repoName, "--no-upgrade")
		else if choice is actRebuild then
			if trmrdev(repoName, "--pack-up") then trmrdev(repoName, "--no-upgrade")
		else
			trmrdev(repoName, "--pack-up")
		end if
	else
		trmrdev(entry, "--no-upgrade")
	end if
end run

-- Run the launcher for one repo; true when it succeeded.
--
-- stderr is folded into stdout and discarded: trmrdev prints its warnings
-- there (an app not installed, a permission missing) and exits 0. A real
-- failure exits non-zero, and `do shell script` raises with the output it
-- captured, which is shown in an alert that Return dismisses.
on trmrdev(repoName, flag)
	try
		do shell script quoted form of launcher & " " & flag & " --repo " & quoted form of repoName & " 2>&1"
		return true
	on error failure
		display alert "trmrdev " & flag & " " & repoName & " failed" message failure as critical
		return false
	end try
end trmrdev
