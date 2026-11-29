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
-- typing a repo's first letters must still find it whatever its state.
property openMark : "  — open"
property suspendedMark : "  — suspended"

property actSwitch : "Switch to it"
property actResume : "Resume"
property actRebuild : "Set up again (kill, then open fresh)"
property actSuspend : "Suspend (stop servers and apps, keep the session)"
property actKill : "Kill (end the session)"

on run
	set listing to do shell script "find \"$HOME/dev\" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -exec basename {} \\; | sort -f"
	if listing is "" then
		display alert "trmrdev" message "No repos under ~/dev."
		return
	end if

	-- Which workspaces are open, and which suspended, is asked of the
	-- launcher, which asks Rex: one "<name><TAB><open|suspended>" per line.
	-- Failing that, nothing is marked and opening still works.
	set openOnes to {}
	set suspendedOnes to {}
	try
		set statusLines to paragraphs of (do shell script quoted form of launcher & " --list-open")
		set AppleScript's text item delimiters to tab
		repeat with statusLine in statusLines
			set fields to text items of (statusLine as text)
			if (count of fields) is 2 then
				if item 2 of fields is "suspended" then
					set end of suspendedOnes to item 1 of fields
				else
					set end of openOnes to item 1 of fields
				end if
			end if
		end repeat
		set AppleScript's text item delimiters to ""
	on error
		set AppleScript's text item delimiters to ""
	end try

	set entries to {}
	repeat with repoName in paragraphs of listing
		set repoName to repoName as text
		if openOnes contains repoName then
			set end of entries to repoName & openMark
		else if suspendedOnes contains repoName then
			set end of entries to repoName & suspendedMark
		else
			set end of entries to repoName
		end if
	end repeat

	set picked to choose from list entries with title "trmrdev" with prompt "Open a workspace for:" OK button name "Choose"
	if picked is false then return -- Esc
	set entry to item 1 of picked

	if entry ends with openMark then
		set repoName to text 1 thru ((length of entry) - (length of openMark)) of entry
		set choices to {actSwitch, actRebuild, actSuspend, actKill}
		set question to repoName & " is open."
	else if entry ends with suspendedMark then
		set repoName to text 1 thru ((length of entry) - (length of suspendedMark)) of entry
		set choices to {actResume, actRebuild, actKill}
		set question to repoName & " is suspended."
	else
		trmrdev(entry, "--no-upgrade")
		return
	end if

	set choice to choose from list choices with title "trmrdev" with prompt question default items {item 1 of choices} OK button name "Do it"
	if choice is false then return -- Esc
	set choice to item 1 of choice
	if choice is actSwitch or choice is actResume then
		trmrdev(repoName, "--no-upgrade")
	else if choice is actRebuild then
		if trmrdev(repoName, "--kill") then trmrdev(repoName, "--no-upgrade")
	else if choice is actSuspend then
		trmrdev(repoName, "--suspend")
	else
		trmrdev(repoName, "--kill")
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
