---
name: explain-it
description: >-
  Create and open a self-contained HTML report that explains completed Firstmate work in plain English, adds an ELI5 explanation, and shows a component diagram.
  Use when the captain invokes /explain-it or $explain-it, asks "explain what you did", requests a visual explanation, or supplies a PR, report, component, time window, or topic to explain.
user-invocable: true
metadata:
  internal: true
---

# explain-it

Create a private HTML explanation for a captain who has not followed the work and does not know the files involved.
Write for understanding first and completeness second.
Put complete technical evidence in the final collapsible section.

## Resolve the scope

1. Read the optional text after `/explain-it` or `$explain-it`.
2. If no text follows the invocation, search backward through the live conversation for the captain's most recent work-initiating instruction before this invocation.
   Treat that instruction as the start of the explanation window and this invocation as its end.
   Explain everything Firstmate did in that window, including work dispatched and completed, PRs merged, deployments, findings, corrections, and decisions taken.
   A bare acknowledgement does not start a new window.
   A previous `/explain-it` or `$explain-it` invocation does not start a new window.
   Do not include older unrelated work.
   If the live context does not contain a qualifying instruction, say that no qualifying work is visible instead of guessing or silently widening the scope.
3. If text follows the invocation, explain exactly what the captain named.
   The text can identify a PR URL or number, a report, a component or repository area, a time window, or a free-text topic.
   Resolve a bare PR number against the repository established by the conversation or active project context.
   Ask one concise question only when more than one repository remains plausible after inspection.
4. Gather only the evidence needed for the selected scope.
   Use the live conversation, relevant private reports under the active home's `data/` directory, read-only project inspection, and read-only `gh-axi` PR inspection when the scope names a PR.
   Do not change a project, fleet record, PR, deployment, or task while creating this report.
5. Reconcile evidence into one account of the outcome.
   Prefer the final corrected result over superseded intermediate attempts.
   State uncertainty when the evidence does not establish a fact.

## Build the report

Use the following four sections in this exact order.
Each section must make sense without the conversation or prior knowledge of the files.
Apply `AGENTS.md` section 9's captain-facing translation contract to the first three sections.
Keep paths, URLs, task identifiers, worktree terms, watcher terms, harness names, and internal state labels out of the first three sections.

### 1. What happened

Lead with the outcome in plain English.
Use the captain's nouns.
Explain what changed, why the change was needed, what the result means for the captain, and what happens next.
If no next action remains, say so directly.

### 2. ELI5

Put this section in a visually distinct callout box.
Explain the same result to a smart five-year-old.
Use one concrete analogy.
Use short sentences.
Use no technical vocabulary.
Do not introduce a second analogy or facts that do not appear elsewhere in the report.

### 3. Component diagram

Hand-author one self-contained diagram of the components in the selected scope.
Use inline SVG for arrows with absolutely positioned HTML boxes, or use pure inline SVG.
Do not use Mermaid, an image, an external library, or an external asset.
Show the important unchanged context when it helps a new reader understand the changed components.
If no component changed, label the inspected components as unchanged context and state that no component changed.

The diagram must meet these rules:

- Give every component a clear human-readable name and a one-line purpose.
- Mark every component as `Modified`, `Added`, `Removed`, or `Unchanged context` in visible text.
- Use a different high-contrast color for each status, but never use color as the only status signal.
- Label every arrow with the action or information that flows through it.
- Include a legend with all four statuses, even when the diagram does not use every status.
- Use auto height or a minimum height for every HTML component box, normal text wrapping, and `overflow-wrap: anywhere` for long labels.
- Never use a fixed box height, clipped overflow, or an SVG view box that cuts off text.
- Size the diagram canvas from the laid-out boxes and redraw arrows after initial layout and resize when HTML boxes are used.
- Keep arrow lines behind boxes and keep arrow labels readable in light and dark modes.
- Verify at a compact viewport and a wide viewport that every label is visible and no box overlaps another box.

### 4. The details

Put all content in one plain `<details>` element with a useful `<summary>` label.
Include every relevant full PR URL.
Group the components and file areas touched by component.
Link to the relevant local evidence reports or remote evidence.
Use exact paths, task identifiers, and other precise evidence only in this section.
Clearly separate changed files from files that supplied context.

## Create and open the file

1. Resolve the active Firstmate home and create its `data/explain-it/` directory.
2. Generate a UTC timestamp in `YYYYMMDDTHHMMSSZ` format.
3. Generate a short lowercase slug from the selected scope.
   Use only ASCII letters, digits, and single hyphens.
   Remove leading and trailing hyphens.
   Use `explanation` when the scope does not produce a useful slug.
4. Write the report to `data/explain-it/<UTC-timestamp>-<slug>.html` under the active Firstmate home.
   If that exact path exists, add a numeric suffix instead of replacing it.
5. Make the file fully self-contained.
   Put all CSS and optional JavaScript inline.
   Add no remote font, stylesheet, script, image, tracking request, or other external request.
   Give the document a useful `<title>`, `lang="en"`, a viewport meta tag, semantic headings, and visible keyboard focus styles.
   Escape all evidence and captain-supplied text before inserting it into HTML.
   Exclude credentials, secret values, and unrelated private information.
6. Define the light theme as the default and add a complete dark theme through `@media (prefers-color-scheme: dark)`.
   Test text, borders, diagram nodes, arrow labels, the legend, links, focus rings, and the ELI5 callout in both themes.
7. Validate the final file before opening it.
   Confirm the four required sections appear in order.
   Confirm the file makes no external requests.
   Confirm the diagram includes status text, arrow labels, a legend, responsive spacing, and no clipped text.
8. Get the file's absolute path and run `open "<absolute path>"` on macOS.
   Never invoke `lavish`, `lavish-axi`, or a Lavish session while this skill runs.
9. If `open` succeeds, reply with exactly one chat line in this form: `Captain, the explanation is open in your browser: <absolute path>`.
   If `open` fails, do not claim that the browser opened.
   Reply with exactly one chat line that says the report was saved but did not open, followed by the absolute path.

## Quality check

Read the report once as a person with no session context and no knowledge of the files.
Remove statements that require hidden context.
Replace unexplained technical terms in the first three sections.
Prefer fewer clear statements over an exhaustive main narrative.
Keep the complete evidence in The details.
