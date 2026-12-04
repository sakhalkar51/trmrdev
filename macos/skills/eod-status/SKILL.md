---
name: eod-status
description: |
  Draft and send an end-of-day status update for the #dev Slack channel by
  gathering today's work yourself — git activity across every repo under ~/dev
  plus Claude Code session logs for work that left no git trace. Never asks
  which repos or what was worked on; finds it. Shows a draft first, sends only
  as a Slack DM to the user on request.
  Use when asked to "write my EOD status", "EOD update", "end of day status",
  "status for #dev", or similar end-of-day reporting requests.
allowed-tools:
  - Bash
  - Read
  - Glob
  - Grep
  - mcp__claude_ai_Slack__slack_send_message
  - mcp__claude_ai_Slack__slack_search_users
---

# /eod-status — EOD Status for #dev

Write the user's end-of-day status message. Gather everything yourself — never ask
the user which repos or branches to look at, or what they worked on. Only ask when
genuinely blocked (e.g. a repo's activity is ambiguous and changes what gets reported).

## 1. Gather

**Current branch first.** Run `git branch --show-current` in the active working
directory. Report this back to the user before writing the draft, so they can correct
it if it's wrong.

**Git activity, every repo.** Enumerate every git repo under `~/dev` (each top-level
directory containing a `.git`), not just the current one. For each:
- `git log --author="$(git config --global user.email)" --since="6am" --all --stat` — today's commits
- `git diff` and `git status` — uncommitted work on the working branch

State explicitly which repos had no activity today — don't just omit them silently.

**Session logs for work with no git trace.** Claude Code session logs live at
`~/.claude/projects/<project-slug>/*.jsonl`, one directory per working directory,
slug-formed by replacing every `/` in the absolute path with `-` (e.g. `~/dev/zeus`
→ `-Users-<you>-dev-zeus`). For each repo under `~/dev`, and for the
home-directory session log (`$HOME` slugged the same way), read today's `*.jsonl` files
and pull:
- the user's own prompts
- the final assistant message of each session
looking for content edits, audits, investigations, or findings that never touched git
(e.g. EnineSites CMS edits via MCP, analysis-only sessions, BatteryOS queries).

Only pull *today's* logs — filter by file mtime or embedded timestamps for the current
date.

**Issue triage for Tomorrow.** For every repo that had activity today, run
`/racecar-issue` in that repo to get its triage pick list (the one recommendation plus
alternates, each with the evidence for its rank). Use this — not guesswork — to build
the Tomorrow section: it tells you what's actually next in the tracker, what's blocked,
and what a fix would touch. Also pull the state (open/closed) and title of any issue
number that came up in today's git or session-log work (e.g. via `gh issue view <N>`)
so Tomorrow and the per-project bullets cite accurate, current issue state rather than
a stale recollection from a commit message or prompt.

## 2. Structure

Group everything by project/product (e.g. Vulcan, Zeus, EnineSites, Cllctivly, deuces,
bosassets — use whatever project names the repos and session content actually surface,
don't force this exact list). One bold/heading line per project.

Under each project, one bullet per distinct change, leading with the OUTCOME (what now
works / what was fixed), phrased like a commit summary.

Add ONE sub-point under a change only when the root cause or mechanism isn't obvious
from the outcome. Explain WHY it was wrong and HOW it's fixed. Name the specific file,
function, endpoint, or value. Keep it to 1-2 lines.

Then these standalone sections, in this order:
- **Github** — which branch each thing was pushed to, whether it was merged (to
  dev/main), where it was deployed, and what's left uncommitted and why. If commits
  from someone else's branch are riding on the user's branch, note them with
  attribution so it's clear they aren't the user's work.
- **Tomorrow** — a to-do list heavily incorporated into issues, not a vague set of
  intentions. Every item should name the concrete next action, and where an open
  GitHub issue exists for it, cite it by number (`#51`, `#60`) so the reader can click
  through to the real spec. Draw this from the `/racecar-issue` triage pick list
  gathered above (its recommendation and top alternates) plus any issue filed or
  touched today. An item with no corresponding issue yet and no CI/merge follow-up is a
  signal to say so plainly rather than padding the list — don't invent busywork just to
  fill it out.
- **Blockers**

Only mention yesterday if it carries over into today's work.

## 3. Content rules

- No omissions, no inaccuracies. If a test failed or a result is unverified, say so
  plainly.
- Don't label things `[WIP]`. A finished work product is finished — report it as done
  and put its pending next step under Tomorrow. Only genuinely un-started work gets
  called out as not done.
- Skip anything that only affected the local machine — venv installs, `.env` edits,
  local config. Nobody else can act on it.
- Skip tooling/infrastructure failures (API errors, flaky network, editor crashes). If
  one cost a task, just say the task didn't get done — don't describe the failure.
- Be specific and concrete. Prefer "rounded published prices at the boundary in
  `prices.py`" over "fixed pricing." No filler, no adjectives-for-effort.
- Don't invent work. If git and the session logs show nothing for a claim, leave it
  out.

## 4. Format

Slack markdown.
- Top-level bullets use `-`.
- Sub-points use `-` too, indented once (four spaces) under their parent bullet. A
  further level indents once more.
- Backticks for code identifiers, file paths, commit hashes, and branch names. Bold
  for section headings.
- Start with `EOD Status:` on its own line.
- Keep it scannable — the top-level bullets alone should give the gist.

## 5. Delivery

1. Show the draft in the conversation and let the user iterate on it. Don't send
   anything yet.
2. When the user says to send it, DM it to them on Slack — never post to a channel,
   including #dev itself. Use `mcp__claude_ai_Slack__slack_send_message` with
   `channel_id` set to the user's own Slack user ID (their DM-to-self channel). Find
   that ID with `mcp__claude_ai_Slack__slack_search_users`, querying on the user's
   email from `git config --global user.email`; never guess it.
