---
name: dashboard
description: Render a single browsable HTML dashboard page combining a plain-language changelog of completed work with a "Currently in progress" section for live work. Use when the captain invokes /dashboard or asks for a changelog, a status dashboard, a history of what shipped, "what have we done lately", or a browsable report combining past and current work. Reuses fm-bearings-snapshot.sh for fleet state (never a parallel gatherer), cross-references backlog files for real per-item dates and project names, composes each item as one plain-language sentence following AGENTS.md section 9's vocabulary, and writes data/dashboard.html for the captain to open directly in a browser; read-mostly, mutates no task state, and is never published as an Artifact since it carries internal project detail.
user-invocable: true
metadata:
  internal: true
---

# dashboard

Render one browsable HTML page that reads as a single fleet dashboard: a "Currently in progress" section for live work, followed by a historical changelog grouped by project and date.
This is deliberately one combined page, not a narrow changelog and a separate status report - the captain wants a dashboard, and splitting it into two outputs would defeat that.
This skill is read-mostly.
It reads fleet state and backlog files and writes exactly one HTML file.
It never tears down a task, merges a PR, dispatches new work, or mutates any task state as a side effect of producing the page.

## What it does

1. **Gather live fleet state with the existing bearings gatherer - never a parallel data-collection path.**
   Run `bin/fm-bearings-snapshot.sh --all-landed --include-prs --json` and read its `--help` output first for the exact field contract.
   This one command already gives you bounded `in_flight`, `secondmates`, `decisions_open`, `gates`, and the cross-home `landed` roll-up (merged Done history across this home and every registered secondmate home).
   Drop `--include-prs` only if GitHub auth is unavailable or the captain asked for a strictly local pass - it is the one path in this command that touches the network, exactly as `bearings` documents.
   Do not hand-probe `fm-fleet-snapshot.sh` or reimplement backlog parsing; the bearings projection is this repo's single owner of that gathering step.

2. **Cross-reference real dates and project names, since the bearings projection intentionally drops them.**
   `landed` entries carry `{id, what, artifact, owner}`, `in_flight` entries carry `{id, kind, state, doing}`, `gates` entries carry `{id, title, blocked_by, reason, owner}`, and `decisions_open` entries carry `{id, key, verb, summary, owner}` - none of them carry the project (repo) name or (for gates and decisions_open) any date, because the bearings projection bounds and drops fields it doesn't need for a "pick up where I left off" read.
   For each item you want to place in a project group or a date bucket:
   - If `owner` (landed, gates, decisions_open) is `"(main)"`, or the item is a main `in_flight` row, read this home's `data/backlog.md` directly and find the row for that id (`- [ ] <id> - ... (repo: X) ...` or `- [x] <id> - ... (repo: X) ... (merged|done|reported YYYY-MM-DD)`).
     Take the project name from its `repo:` token and the date from the trailing `merged`/`done`/`reported` word (`since` for an in-flight row); a `gates` or `decisions_open` row needs only the `repo:` token, no date, since it has not started.
   - If `owner` names a registered secondmate, resolve that secondmate's home path from the `home:` token in its `data/secondmates.md` registry line, then read `<home>/data/backlog.md` the same way.
     For a secondmate `in_flight` row whose `doing` string names active children (`child-id: doing text; ...`), cross-reference each named child id against that same secondmate home's own backlog "In flight" section for its project.
   - If a landed id's row is missing from the live `data/backlog.md` (or a secondmate's), the tasks-axi markdown backend may already have archived it past `done_keep` (see `.tasks.toml`'s `[markdown].archive` path, typically `data/done-archive.md`); check that archive file with the same row shape before giving up.
   - `tasks-axi show <id>` (or `--json` if supported by the installed version) is an equivalent per-id fallback when a direct file read is unavailable, but prefer the direct backlog read - one file read per home beats one process spawn per item.
   - If a date genuinely cannot be found, place the item in an "undated" bucket at the end of its project group rather than guessing.

3. **Compose the plain-language write-up - this step is where your judgment matters, same division of labor as `bearings`: the script gathers raw facts, you do the translation.**
   Rewrite every item into ONE short, plain-language sentence a non-technical reader would understand.
   Never include a task id, internal jargon, or a file path in the visible sentence.
   Follow `AGENTS.md` section 9's translation table for vocabulary (a status verb like `done`/`working`/`blocked`/`paused` becomes the concrete result, wait, or blocker it names; `crewmate`/`worker`, `worktree`, `brief`, and similar internal nouns are translated or dropped; a PR is still called a PR - it's an accepted captain-facing noun - and its full `https://...` URL may appear as a secondary "View PR" link beside the sentence, never in place of the sentence).
   A project name (the repo/registry name itself, e.g. "firstmate") is not jargon and is required for grouping.

4. **Group and order: by project, then by date, newest first.**
   Historical items: one heading per project, then a dated sub-grouping newest-first within it (use the real date from step 2, not the generation date).
   In-progress items: one heading per project, listing each live item as a plain sentence; an item whose only open state is a captain decision is still shown here, phrased as waiting on a decision, not omitted.
   A `gates` item belongs in this same "Currently in progress" section, under its project heading alongside the active work: render it as one brief plain-language sentence naming what it's waiting on (derived from `blocked_by`/`reason`, translated per AGENTS.md section 9 - no ids, no internal jargon), with no date since it hasn't started.
   If the fleet's tracked history is only a few days old, the historical section will be thin - say so briefly in the page (e.g. "Tracked history starts a few days ago; this list will grow.") rather than treating a short list as a bug.

5. **Nice-to-have: deeper merged-PR history via `gh-axi`/`gh`, only if time and API cost justify it.**
   The backlog-derived history above is the required baseline for a first version.
   If the captain's ask or context suggests wanting a fuller picture, you may additionally query `gh-axi pr list --state merged` (or equivalent) per registered project for merged PRs the backlog didn't track, translated the same plain-language way and merged into the same project/date grouping.
   Treat this as optional depth, not a requirement - do not block finishing the page on it, and do not build a new persistent script for it.

6. **Write one static local HTML file and tell the captain where it is.**
   Write the complete page to `data/dashboard.html`, overwriting any existing copy (this is a full current snapshot, not an incremental diff).
   This file is a local artifact the captain opens directly in a browser - it is NOT published with the `Artifact` tool, because it carries internal project and task detail not meant for external sharing.
   Tell the captain the local path so they can open it; do not attempt to serve or browser-navigate to it yourself unless asked to verify the render.

## Rendering

- Single self-contained HTML file: inline `<style>`, no external assets, no network calls at view time.
- Structure: a short header (page title, generation time, the thin-history note when applicable), then "Currently in progress" grouped by project, then the historical changelog grouped by project and date.
- Keep styling clean, readable, and simple - this is an internal tool, not a polished product surface. A plain sans-serif stack, generous line-height, clear section/date headings, and a simple light/dark pair via `prefers-color-scheme` are enough; do not over-invest in visual design.
- Escape every piece of fleet-derived text (titles, project names, PR URLs) as HTML; none of it is trusted markup.

## Supervision discipline

This skill is read-mostly, exactly like `bearings`.
Do not tear down a task, merge a PR, dispatch queued work, or mutate any `state/` or `data/` file other than the single `data/dashboard.html` file as a side effect of producing the page.
If the underlying state suggests an action - a decision pending, a PR ready to merge - name it plainly in the page and let the captain act on it from there; this skill never acts on it.
