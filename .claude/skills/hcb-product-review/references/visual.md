# Review the screen as a designer

Start with hierarchy. What does someone scan first, which action should be
closest to their hand, and what must stay visible while they decide? Review a
screen that works but makes this harder just as carefully as a broken screen.

## Read the two versions side by side

- For each changed surface identify its **closest peer** by task, such as
  the neighboring field, another row in the same list, the equivalent admin
  tab, or the other form for the same action. Read the peer and its styles.
  Look past the class name to what it controls. Compare where the primary
  action sits, the order of fields, the active navigation item, section
  boundaries, and how the eye reaches the next step.
- For a **restyle**, subtract the old treatment from the new. Track lost
  centering, spacing, muted text, icons, hit areas, wrappers, state selectors
  and theme overrides. Check inherited styles, CSS specificity, the loaded
  bundle and any shared component defaults that restore them. A removed class
  alone proves little, but a removed centering, spacing, muted or state class
  is concrete evidence when the old and new element are otherwise the same and
  no replacement rule or peer supplies that treatment. Say which visual cue is
  lost and compare the nearest surviving sibling.
- For a **new element**, compare the same element used elsewhere. Check native
  file inputs, tooltips, empty-state actions, badges, warnings, buttons in
  text rows, and the scale of icons. Does the icon already mean a different
  action here? Does a second action steal attention from the one needed?
  Does an explanation bury a field, interrupt a scan, duplicate a heading
  or turn a brief toast into instructions? Long helper copy directly under a
  field label is a density and scan problem when the same guidance can be a
  concise hint or tooltip. Prefer removing, moving or reusing what is already
  there. Give the exact cut or replacement.
- For an empty search or picker state, treat the message and its recovery or
  creation action as one unit. A button placed in a detached row below “no
  results” is easy to miss when the action belongs inside the empty-state
  container. Compare the placement with the closest empty state in the app.
  The detached placement is a product finding when the DOM makes the recovery
  action a separate row. It does not require a screenshot to establish that
  relationship.
- For a **list or responsive layout**, map each meaningful desktop field to
  its phone equivalent. Trace a long name or unbroken identifier, a large
  amount and each distinct status through the actual grid, table, flex or
  truncation rules. For tables containing emails, names or other unbroken
  identifiers, trace the actual column widths, `nowrap`, overflow and
  truncation rules. Do not assume a responsive table wraps safely because its
  container has overflow handling. Compare a pending or reversed row with a settled one.
  Check that text and icon colors still communicate the same priority in both
  themes. Inspect the empty state and the first and subsequent rows.
- For an **interaction**, compare the first render to the next one. Trace a
  selection, an error, or a streamed replacement from the triggering event
  through the new DOM, including where focus and the next pointer target
  land. Look for content inserted above a moving target without reserved
  space. Verify whether listeners and tooltips initialize on that path.
  A screenshot of the initial render cannot settle this.

## Decide what the evidence supports

A proven hierarchy or HCB pattern mismatch is worth a concrete suggestion
even if the task succeeds. Name the actual peer or old treatment and why it
helps. For example, a destructive treatment applied to ordinary confirmations
makes the dangerous one harder to recognize. Missing mobile information can
be proved by tracing both branches. A long string on its own cannot prove
overflow. Report a precise comparison to render when the cascade or geometry
is unresolved. Reserve that caveat for cascade, breakpoint and viewport
questions. Do not claim to have seen a screen without a matching image.
