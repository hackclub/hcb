---
name: file-issue
description: >-
  File or draft HCB issues on Linear in a short, casual, prompt-like style.
  Use whenever asked to file an issue, open a ticket, report a bug, draft an
  issue, or log follow-up work.
---

# File an issue

Write issues the way you'd write a quick prompt to an AI or a casual message to a teammate: explain what's broken or annoying for the user, and what needs to be fixed. That's it.

## Where to file

- **Always use Linear** (team `HCB`), not GitHub Issues.
- **If Linear isn't connected, ask the user to connect Linear** — do not fall back to GitHub.
- Only file on GitHub if the user explicitly asks for GitHub. Use the same writing style either way.

## How to write it

- **Keep it short.** A clear title plus 2–4 plain sentences. Add a few short plain bullets only when there are multiple distinct behaviors or an important edge case to call out.
- **Super casual, plain English.** Write like a human prompting an AI — no PM-speak, no section templates (`## Problem`, `## Desired experience`, `## Acceptance criteria`, `## Edge cases`), and no `**Bold label:** ...` bullets.
- **Product perspective, no technical jargon.** For user-facing issues, explain what the user sees, does, and expects — not controllers, models, routes, file paths, columns, or how to build it. Leave implementation to whoever picks it up.
- **Skip `>>> Agent notes` and implementation plans** unless technical notes were explicitly requested.
- **Screenshots beat paragraphs.** For visual or UI bugs, attach a screenshot instead of writing a paragraph describing the screen.
- **Internal/non-user issues:** when there genuinely is no end user (e.g. a dev/ops or API task), still keep it to 2–4 casual sentences on what's wrong and what needs to change — no file tour or spec doc.

### Examples

Good (bug):
> **Title:** Hide "Select from Receipt Bin" when the Receipt Bin is empty
>
> Right now "Select from Receipt Bin" shows up whenever you're adding a receipt, even when your Receipt Bin is empty, so clicking it just opens a dead-end empty state.
>
> Hide that button anywhere it appears if the user has nothing in their Receipt Bin, and show it again once they have at least one receipt waiting.

Good (behavior fix with a few edge cases):
> **Title:** Old agreement signing links show a misleading voided page after a reissue
>
> When a fiscal sponsorship agreement gets voided and reissued, clicking the link from the earlier email lands on a page saying you no longer need to sign it, even when the new agreement is still waiting on your signature.
>
> - Take the person straight to the current agreement if it's still theirs to sign
> - Only show the voided page when there's really nothing left for them to sign
> - If the cosigner changed on reissue, don't let the old cosigner's link open the new one

Bad (don't do this):
- Multi-section specs (`## Summary`, `## User Impact`, `## Proposed Solution`, `## Acceptance Criteria`)
- `**Current behavior:** ...` / `**Expected behavior:** ...` bold-label bullets
- Mentioning `app/controllers/...`, Pundit policies, migrations, or adding a `>>> Agent notes` implementation plan

## Filing on Linear

1. **Check for duplicates first** with `list_issues` in team `HCB`.
2. **Keep metadata light.** Check `list_issue_labels` or `list_projects` only when a label (like `Bug`, `Feature`, `Improvement`) or project obviously fits. Don't invent priorities, estimates, or assignees unless asked.
3. **Screenshots:** upload with `prepare_file_upload` and embed the markdown it returns.
4. **Draft vs. file:** if the desired behavior isn't clear, ask one quick question first. If asked to draft, show the draft and wait; if asked to file and the problem is clear, create it with `save_issue` and return the issue ID and link.
