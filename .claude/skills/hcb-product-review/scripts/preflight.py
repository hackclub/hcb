#!/usr/bin/env python3
"""Print deterministic review prompts from an untrusted PR diff.

This is a checklist, not a verdict. Claude must verify each item in the tree.
It deliberately uses only the diff text and never executes PR code.
"""
from pathlib import Path
import re
import sys

diff = Path(sys.argv[1]).read_text(errors="replace")
lines = diff.splitlines()
print("# Product preflight signals")
print("These are deterministic prompts from the diff. Verify them against the source and drop false positives.")

removed = []
for line in lines:
    if line.startswith("---") or not line.startswith("-"):
        continue
    text = line[1:].strip()
    if re.search(r"[A-Za-z]{3,}.*(?:[.!?]|<%=|%>)", text) and not re.match(r"(?:require|import|class|def|end|if|else|elsif|when|return|#|//|/\*|\*|[A-Za-z_]+\s*=)", text):
        removed.append(text[:240])
if removed:
    print("\n## Removed reader-facing text")
    for text in removed[:20]:
        print(f"- Check whether this removal loses a next step, reassurance, or useful state: {text}")

checks = [
    (r"hidden_field.{0,180}required\s*:\s*true|required\s*:\s*true.{0,180}hidden_field", "A hidden input appears to carry required validation. Confirm a visible field or server-side validation enforces the requirement."),
    (r"repeating-(?:linear|radial)-gradient", "A repeating gradient changed. Compare the first and final color stops for a seam at the tile boundary and check both themes."),
    (r"turbo[_-](?:frame|stream)|modal|dialog", "A Turbo or modal flow changed. Trace success, validation failure, preserved input, and whether the frame closes or stays open."),
    (r"placeholder", "A placeholder changed. Compare every sibling input and check whether the example helps someone discover the expected value."),
    (r"(?:amount|price|fee|cost|balance|currency|usd|eur|gbp|money)", "Money-related text or controls changed. Verify units, currency, fee payer, formatting, and pending versus final state."),
    (r"(?:pending|approved|rejected|failed|success|sent|complete)", "A status or outcome changed. Follow the actual state transition and make sure the copy matches the state after the action."),
    (r"(?:unless|if|elsif).{0,100}(?:approved|unapproved|pending|visible|signed_in|policy)|(?:approved|unapproved|pending).{0,100}(?:unless|if|elsif)", "A visibility or audience guard changed. Compare every sibling navigation item and lifecycle state, especially pending approval versus explicitly unapproved records."),
    (r"(?:link_to|button_to).{0,180}disabled\s*:\s*true|disabled\s*:\s*true.{0,180}(?:link_to|button_to)", "A disabled control changed. Verify the rendered element has real keyboard and assistive-technology semantics, not just pointer styling, and explain why it is unavailable."),
    (r"(?:reader|member|manager|admin|auditor|organizer_signed_in|is_public|policy|organizer_position|legal_entity|contractor|payee)", "An audience or role path changed. Build a before/after matrix for signed-out visitors, Transparency Mode, readers, members, managers, auditors, admins, parent/sub-organization members, organizer positions, linked legal-entity users, contractors, payees, donors, and card grant recipients when relevant."),
    (r"(?:tooltip|tooltipped|turbo[_-]stream|after-stream|data-dark|dark:|responsive|mobile|pending|reversed|declined|selected|empty|error|grid|flex|hidden)", "A visual state or client-side replacement may have changed. Compare the nearest sibling in light/dark, desktop/mobile, and the relevant state. Treat omitted classes, tokens, DOM height/order changes, and skipped lifecycle setup as findings only when the code proves the consequence."),
]
for pattern, message in checks:
    if re.search(pattern, diff, re.I):
        print(f"\n- {message}")

files = []
for line in lines:
    if line.startswith("+++ b/"):
        path = line[6:]
        if re.search(r"(?:form|modal|mailer|settings|transfer|payout|transaction|nav|invite|notification|email)", path, re.I):
            files.append(path)
if files:
    print("\n## High-attention changed surfaces")
    for path in sorted(set(files))[:30]:
        print(f"- Trace callers, roles, states, and sibling UI for {path}")
