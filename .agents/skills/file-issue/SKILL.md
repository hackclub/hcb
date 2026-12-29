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

## Before you write

- **Check other places it could occur.** Quickly inspect the codebase for other pages, flows, or roles where the same issue might show up, and note them in plain user-facing terms when useful.
- **Check for duplicates** on Linear with `list_issues` in team `HCB`.
- **For technical changes**, ask the user if they want to propose a technical fix. If yes, come up with a few short options and offer to include their pick in the issue.

## How to write it

- **Keep it short.** A clear title plus 2–4 plain sentences. Add a few short plain bullets only when there are distinct behaviors, affected places, or an edge case that matters.
- **Super casual, plain English.** Write like a human prompting an AI — no PM-speak, no section templates (`## Problem`, `## Desired experience`, `## Acceptance criteria`, `## Edge cases`), and no `**Bold label:** ...` bullets.
- **Include desired behavior when it's not obvious.** If the fix isn't self-evident from the bug, state what should happen instead (ask one quick question if you're not sure).
- **Screenshots are recommended for UI bugs.** Upload with `prepare_file_upload` on Linear and embed the image instead of describing the UI in words.
- **Product perspective in the main body.** Describe what the user sees, clicks, and expects — not controllers, models, routes, file paths, or columns.
- **Always tuck technical jargon inside a collapsed accordion and keep it minimal.** If technical details or a user-approved technical fix belong in the issue, put them in a short collapsed section at the bottom — never in the main text. Skip it completely for normal user-facing issues.

```markdown
>>> Technical notes

Keep this brief — only the few pointers or the chosen fix option.

>>>
```
*(Use `<details><summary>Technical notes</summary>...</details>` if filing on GitHub.)*

### Examples

Good (UI bug with other places checked):
> **Title:** Hide "Select from Receipt Bin" when the Receipt Bin is empty
>
> Right now "Select from Receipt Bin" shows up whenever you're adding a receipt, even when your Receipt Bin is empty, so clicking it just opens a dead-end empty state.
>
> *(screenshot)*
>
> Hide that button anywhere it appears (transaction pages and popovers, ledger rows, reimbursement expenses, disbursements, and payments) when the user has nothing in their Receipt Bin, and show it again once they have at least one receipt waiting.

Good (behavior fix where desired behavior isn't obvious):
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
- Putting controllers, file paths, policies, or implementation plans in the main description (or dumping a wall of text inside the accordion)

## Filing on Linear

1. **Keep metadata light.** Check `list_issue_labels` or `list_projects` only when a label (like `Bug`, `Feature`, `Improvement`) or project obviously fits. Don't invent priorities, estimates, or assignees unless asked.
2. **Draft vs. file:** if desired behavior isn't clear (or it's a technical change where they might want to pick a proposed fix), ask first. If asked to draft, show the draft and wait; if asked to file and everything's clear, create it with `save_issue` and return the issue ID and link.
