---
name: build-todo
description: |
  Decompose work into racecar-schema TODO items (shared/TODO_FORMAT.md) for a
  governed repo. NORMAL invocation takes no task description at all: it runs
  /racecar-issue's triage pick list against the repo's real GitHub issues and
  decomposes whichever one is chosen, so items cite real issue numbers instead of
  floating free. A task description is only for work that isn't tracked yet.
  Reads the actual code the task touches, the concern doc that owns the area, and
  the repo's real make targets before decomposing — never plans from a description
  or an issue body alone. Shows the draft (items + DAG render + open questions)
  first; only writes into the concern's `## TODO` on explicit approval, then runs
  the format checker and reports its exact output.
  Use when asked to "build a TODO", "turn this into TODO items", "decompose this
  task", "add this to the tracker/backlog", "what should I work on" for a racecar
  repo, or "write a racecar TODO for X".
allowed-tools:
  - Bash
  - Read
  - Grep
  - Glob
  - Skill
  - Edit
  - Write
---

# /build-todo — decompose tracked work into racecar TODO items

Build a detailed TODO against a governed repo (racecar installed: `~/dev/racecar`).
Show the draft first; write nothing until approved.

## Invocation — no task description is the norm

**`/build-todo` with nothing after it is the expected, everyday invocation.** This
skill's job is to turn what's *already on the tracker* into racecar TODO items, not
to make the user re-describe work that a GitHub issue already describes. Do not
treat a bare invocation as under-specified and do not ask the user to supply a
description before doing anything — that inverts the point of this skill.

On a bare `/build-todo`:

1. Run `/racecar-issue` (no argument) in the target repo. Its pick list (one
   recommendation, up to five alternates, each with its ranking evidence) is the
   source of what to decompose.
2. Present that pick list and ask which one to decompose, defaulting to the top
   recommendation on "go" / "the first one" / an unqualified approval.
3. Treat the chosen issue's own body as the task: its "What is wrong" / "Proposed
   change" sections are already a reconciled-to-source account, which is most of
   step 1's gather work done for you. Still verify against current source before
   decomposing — an issue can go stale exactly like any other doc, and step 1's
   "reconcile against the source" rule applies to an issue body the same as it
   would to a paragraph the user typed.

If the target repo has no open, pickable issues (triage comes back empty), say so
plainly and stop — that's a real "nothing to decompose" outcome, not a prompt to
invent scope.

**Two explicit overrides, when the caller actually has something to say:**

- `/build-todo <N>` or `/build-todo #<N>` — decompose that specific issue number
  directly, skipping the pick-list presentation (the caller already knows what they
  want).
- `/build-todo <task description>` — for work that genuinely isn't on the tracker
  yet. This is the exception path, not the default: still run the tracker
  cross-check in step 1 (the task may turn out to already be filed, or to collide
  with something in flight), and still flag a verified-but-untracked defect as a
  `/racecar-issue create` candidate rather than letting the TODO item be its only
  record.

## 0. Resolve first — route, don't restate

- racecar's baseline (`AGENTS.md`, `shared/OPERATIONAL.md`, `OWNERSHIP.md`,
  `PERSONA.md`, `VOICE.md`, `architecture/PRINCIPLES.md`) is force-loaded every
  session by `session_load_standards` — it is already in context, don't re-read it.
- `shared/TODO_FORMAT.md` and `shared/OPERATIONAL.md` rules 7-12 are **routed, not
  ambient** (per `AGENTS.md`'s own baseline note) — read `shared/TODO_FORMAT.md` now,
  every run, for the exact item schema. Do not invent a format; conform to what it
  says. Rules 7-12 of `OPERATIONAL.md` decide what an item's `Status:`/`Accept:` may
  claim — re-read them if this session's copy is stale.
- Load a lens ON DEMAND, only if the task actually touches it — never speculatively:
  `arch-python/` (or its `arch-coherence` alias) for imports, layers, cycles, surfaces;
  `eng-review/PYTHON.md` for hygiene and the Definition of Done;
  `eng-review/DJANGO.md` for DB, query performance, security;
  `doc-coherence/` for docs, drift, link integrity.
- Never paste racecar's rules into the TODO body. Cite the file (one home per rule).
- The TODO-format checker actually lives at `~/dev/racecar/scripts/check_todo_format.py`
  (not under `doc-coherence/scripts/` — confirm the path holds before relying on it,
  paths drift).

## 1. Gather before decomposing

- **Read the code the task touches.** Reconcile against the source, not against the
  task description, a summary, or memory of the area (`P-03`).
- **Locate where this work belongs.** Open work is federated by concern
  (`TODO_FORMAT.md` "Source schema"): the root `TODO.md` is a resolver, not a
  container. Find the concern doc that owns this area and its `## TODO`. If none
  exists, say so in the draft and propose one — don't create it silently.
- **Read the existing item ids** in that concern's file so new ids don't collide.
- **Read this repo's actual gates** — what `make check` and `make arch` really run —
  so `Accept:` lines name real targets, not assumed ones.
- **Triage the issue tracker.** Run `/racecar-issue` (no argument) in this repo to get
  its current pick list — the one recommendation plus alternates, each with its
  ranking evidence. Cross-check the task against it and against a plain issue search:
  - If the task IS an open issue (or squarely overlaps one), the resulting item(s)
    cite that issue number directly — don't mint a parallel, untracked description of
    a defect the tracker already holds.
  - If `/racecar-issue`'s triage reports the area as **blocked** (an open PR, a live
    branch, or a higher-ranked issue collides with this footprint), surface that in
    the draft's under-specified/proposals section — don't decompose into items that
    would collide with work already in flight.
  - If part of the task is a real, verified defect with no tracked issue at all, do
    not silently invent a TODO item as its only record — flag it as a candidate for
    `/racecar-issue create` in the proposals section (separate from the item set),
    since that is the sanctioned way to add a new tracked entry to this repo's
    tracker. The TODO item itself still gets written; it just names the gap.
  - Issue independent reads (code, concern doc, existing ids, gates, triage) in one
    turn, not serially (`OPERATIONAL.md` rule 2).

## 2. Decomposition rules

- One item = one independently completable, independently revertible change.
- racecar compliance is made of real items, not a closing "run make check" line.
  Whatever applies becomes its own item: import-direction or layer work, the doc
  update for a changed invariant, the test that enforces a new invariant, the
  Definition of Done pass.
- If the task adds or changes a falsifiable claim in a `CLAUDE.md`, ADR, or contract
  doc, the test that would fail if the claim is violated goes in the SAME item —
  never as a follow-up (`OPERATIONAL.md` rule 10).
- Signoff-gated steps (migrations, or any change the repo's own conventions mark as
  requiring sign-off) get their own P0 item, with everything downstream declaring it
  in `Depends:` so nothing can start ahead of it.
- Three or more identical-shape edits is one scripted item, not N items
  (`OPERATIONAL.md` rule 5).
- `Depends:` is the real dependency graph. Don't understate it to make the plan look
  more parallel than it is.

## 3. Item format — per `shared/TODO_FORMAT.md` exactly

- Heading: `### {id} — {title}`. Id short, stable, unique within the concern file.
  Title ≤ 8 words and scope-honest: it means exactly its contents.
- Three fields, one per line, in this order:
  - `Prio:` one of `P0` `P1` `P2` `P3`
  - `Depends:` comma-separated ids, or `none`, or `LAST`
  - `Updated:` `YYYY-MM-DD`
- Then body lines: `What:` / `Why:` / `Status:`.
- **`Issue:` line** (this skill's addition, not TODO_FORMAT's — a free-form body
  line the checker does not constrain): when this item is tracked on the GitHub
  tracker, name it — `Issue: #51`. When it resolves what an issue is filed against,
  use `Issue: closes #51` so the eventual commit's `Closes: #N` has a home it agrees
  with. When no issue exists yet, write `Issue: none — see proposals` rather than
  omitting the line silently, so a reader scanning items alone can tell tracked work
  from untracked work without cross-referencing the proposals section.
- Then one `Accept:` line — the exact command and exit code that closes the item.
  Name the production-path command when the work has a user-facing path, not just
  the test suite (`OPERATIONAL.md` rule 7). An item you can't write an `Accept:` line
  for isn't ready to be written; flag it as under-specified instead of guessing.

## 4. Banned

- No "bulletproof", "production-ready", "comprehensive", "fully covered", "no
  regressions", "100% complete" (`OPERATIONAL.md` rule 12). State the falsifiable
  claim instead.
- Don't mark anything done or pre-fill a `Status:` of complete. This produces open
  work only.
- Don't invent scope that wasn't asked for. If something looks missing, list it
  separately as a proposal, outside the item set.

## 5. Output

1. The items in the source schema above, ready to paste into the concern's `## TODO`.
2. The DAG-level render — `L0`/`L1`/…/`Ln` — as Unicode box tables plus the
   `Suggested sprint order:` footer, exactly per `TODO_FORMAT.md`'s render rules
   (box-drawing characters, not ASCII; sort by priority within a level, id ascending
   tiebreak; reference items by id only in the sprint-order footer).
3. An **issue cross-reference**: which items map to which existing issue number, and
   which items have no issue yet (the `/racecar-issue create` candidates from step 1).
4. Then, separately: anything under-specified, and any scope proposals (new concern
   file needed, blocked work, tracker gaps).

## 6. Delivery

1. Show the draft and let the user iterate. Don't write anything yet.
2. On approval, write the items into the concern's `## TODO` (create the section if
   absent; add a resolver line to the root `TODO.md` if it's a new concern). Don't
   reformat or rewrite the surrounding file.
3. Then run `python3 ~/dev/racecar/scripts/check_todo_format.py` and paste the exact
   output and exit code.
4. Never commit. Commits are the owner's.
