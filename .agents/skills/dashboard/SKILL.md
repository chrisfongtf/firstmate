---
name: dashboard
description: Render a single browsable dashboard page combining a plain-language changelog of completed work with a "Currently in progress" section for live work, published by default as a private Claude Artifact (data/dashboard.html as the local-file fallback when the Artifact tool is unavailable or publishing fails). Use when the captain invokes /dashboard or asks for a changelog, a status dashboard, a history of what shipped, "what have we done lately", or a browsable report combining past and current work. Reuses fm-bearings-snapshot.sh for fleet state (never a parallel gatherer), cross-references backlog files for real per-item dates and project names, and composes each item as one plain-language sentence following AGENTS.md section 9's vocabulary; read-mostly, mutates no task state beyond its own single output.
user-invocable: true
metadata:
  internal: true
---

# dashboard

Render one browsable page that reads as a single fleet dashboard: a "Currently in progress" section for live work, followed by a historical changelog grouped by project and date.
This is deliberately one combined page, not a narrow changelog and a separate status report - the captain wants a dashboard, and splitting it into two outputs would defeat that.
Publish it by default as a private Claude Artifact; fall back to a local `data/dashboard.html` file only when the `Artifact` tool is unavailable in this session or the publish call fails.
This skill is read-mostly.
It reads fleet state and backlog files and produces exactly one output (the Artifact, or as a fallback, the single local file).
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
   - A synthetic/diagnostic pseudo-entry that `fm-bearings-snapshot.sh` emits for a fleet-health gap - identifiable by a parenthesized, non-lookupable id such as `gates` id `"(main-inventory)"` (main backlog invalid) or `secondmates` id `"(registry)"` (registry unreadable) - has no real backlog row to cross-reference; skip the lookup for it entirely rather than guessing a project or date.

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
   A synthetic/diagnostic pseudo-entry (see step 2's carve-out) does not get a project heading or a place in either grouping - it has no real project to attach to.
   Instead, fold it into one brief plain-language note near the top of the page, alongside the existing thin-history note, stating in plain terms that some local fleet state could not be read - do not invent a project heading or fake repo name for it.

5. **Nice-to-have: deeper merged-PR history via `gh-axi`/`gh`, only if time and API cost justify it.**
   The backlog-derived history above is the required baseline for a first version.
   If the captain's ask or context suggests wanting a fuller picture, you may additionally query `gh-axi pr list --state merged` (or equivalent) per registered project for merged PRs the backlog didn't track, translated the same plain-language way and merged into the same project/date grouping.
   Treat this as optional depth, not a requirement - do not block finishing the page on it, and do not build a new persistent script for it.

6. **Compose the page content ONCE as a body fragment - this is the single source of truth for both output paths.**
   Build one HTML fragment containing a `<title>Firstmate Dashboard</title>` tag, an inline `<style>` block (tokens below), and the visible content (masthead, "Currently in progress", "Changelog").
   Do not wrap it in `<!doctype html>`, `<html>`, `<head>`, or `<body>` tags at this stage - those differ per output path (step 7) and a stray `<head>` breaks the Artifact tool's own wrapping.
   Escape every piece of fleet-derived text (titles, project names, PR URLs) as HTML; none of it is trusted markup.

7. **Publish: Artifact by default, local file only as a fallback.**
   Load the `artifact-design` skill once per session before the first publish call, for its tool-usage mechanics (self-contained HTML, the favicon requirement, the CSP that blocks external fonts/CDNs) - the design tokens below are already the settled output of that skill's design-plan process, so you do not need to redo the design exercise itself, just apply them.
   - **Default path:** call the `Artifact` tool directly on the fragment from step 6 (no wrapping needed - Artifact wraps it).
     Use `title` "Firstmate Dashboard" (already set via the fragment's own `<title>` tag, so the parameter is redundant but harmless), a one-sentence `description` such as "A live snapshot of what's in progress and what's shipped, grouped by project.", and `favicon` 🧭 (a compass).
     Keep that exact emoji on every future redeploy; only change it on a hard pivot in what this page is about, per the `Artifact` tool's own stability rule.
     Do not pass `capabilities` - this is a static snapshot, not a live-updating page.
     Reuse the same file path for every dashboard render within one session (a fixed name in your scratchpad directory) so repeat runs in the same conversation redeploy the same Artifact URL instead of minting a new one each time.
     If the captain instead asks you to update a previously-published dashboard from an earlier conversation, pass its URL via the `url` parameter (find it with `action: "list"` if you don't have it) rather than starting a fresh one.
     Artifacts publish privately by default, which already satisfies the internal-detail caution this skill previously handled by refusing to publish at all; sharing the link further is the captain's own call, not something this skill decides.
   - **Fallback path:** if the `Artifact` tool is not available in this session, or the publish call errors, wrap the SAME fragment in `<!doctype html><html><head>...</head><body>...</body></html>` and write it to `data/dashboard.html`, overwriting any existing copy (this is a full current snapshot, not an incremental diff).
     Tell the captain the local path so they can open it; do not attempt to serve or browser-navigate to it yourself unless asked to verify the render.
   - Either way, tell the captain plainly what happened: the Artifact URL, or the local file path and why that path was taken (so a captain expecting a link understands why they got a path instead).

## Design tokens

Applied to every render, so every invocation looks the same rather than re-deriving a design each time.
This is a utilitarian internal dashboard, not an editorial page - polished, not flashy.

- **Color** (define as `:root` custom properties; redefine the same set under `@media (prefers-color-scheme: dark)` AND under `:root[data-theme="dark"]` / `:root[data-theme="light"]`, since the Artifact viewer's theme toggle stamps `data-theme` and must win in both directions over the media query): `--ink` (near-black/near-white text), `--paper` (page background, a cool-tinted neutral - not warm cream), `--panel` (card background), `--line` (hairline borders), `--marine` (the one accent - a deep marine blue, lighter in dark mode for contrast), `--flag` plus `--flag-bg` (a separate amber semantic tone for "needs your call" / "waiting to start" tags - distinct from the accent so a flag reads as status, not brand).
- **Type**: a serif display face (`ui-serif, "Iowan Old Style", "Palatino Linotype", Palatino, Georgia, serif`) for the page title and each project heading only; a sans body face (`ui-sans-serif, system-ui, -apple-system, "Segoe UI", Roboto, sans-serif`) for every sentence; `font-variant-numeric: tabular-nums` on the generated timestamp and date headings.
  System stacks only - the Artifact CSP blocks font CDNs, and a webfont would need an inlined `@font-face` data URI on every single render, which is unnecessary weight for a page an agent recomposes from scratch each time.
- **Layout**: a single reading column (`max-width: 42rem`), laid out with `flex`/`gap` rather than per-element margins.
  Each project is one bordered card (`--panel` background, `--line` border, minimal radius - a crisp ledger feel, not a rounded bubble) with its heading underlined in `--marine`.
  A masthead carries the page title, the generation timestamp, and the thin-history note when applicable, and every heading gets `text-wrap: balance`.
- Keep it readable and simple; do not add a hero, decorative imagery, or animation - this page is scanned for status, not read for impression.

## Supervision discipline

This skill is read-mostly, exactly like `bearings`.
Do not tear down a task, merge a PR, dispatch queued work, or mutate any `state/` or `data/` file other than the single fallback `data/dashboard.html` file as a side effect of producing the page.
Publishing the default Artifact is not an escalation-worthy action - Artifacts are private by default, which is what makes this a safe default in the first place; do not ask before publishing, but never take the further step of sharing the link yourself.
If the underlying state suggests an action - a decision pending, a PR ready to merge - name it plainly in the page and let the captain act on it from there; this skill never acts on it.
