# Who gets the change?

Review access, copy and the actual task together. Work outward from each
changed entry point, including an entry introduced by a new caller or by
removing a guard. A list of all possible roles tells the author very little.
Find the two real people or states for whom the result differs.

## Compare the boundary

1. Read both sides of each condition and its enclosing section. Look up the
   predicate and the possible states in this revision. Write down the smallest
   counterexample to the apparent intent. A negated state can admit a third
   state. An organization can be waiting for approval without having been
   declined. A feature can be closed to new signups and still have existing
   users. Test each of these against the actual code.
2. Trace **who can see, who can start, who can finish**. Compare the menu,
   picker query, link destination, policy, and submit handler. Compare sibling
   links, including unchanged ones inside the changed experience. If a new
   entry leads somewhere unusable, cite that entry. When access narrows,
   check what a reader loses along with the action. Keep useful information
   visible. Restrict just the action when possible.
3. Look for the **one exception among peers**. For a page gaining read-only
   access, inventory every field, selector, upload, submit and secondary
   action, including unchanged controls. Verify the rendered element, inherited
   fieldset, keyboard behavior and any explanation. Check the opposite
   direction too. A person allowed one action may still need its input.

## HCB boundaries worth tracing

- A person can hold different roles in related organizations. Resolve direct
  and inherited positions, then compare with the actual picker or recipient
  query. Look for linked people outside the team, such as a payee, grant
  recipient, submitter or user attached to a legal entity. Check whether
  a shared label tells the sender *which other person* will see their message.
- A signed-in outsider, a signed-out Transparency Mode visitor and a reader
  can share a view. Follow both desktop and mobile entry points. An admin
  link or internal ID within an otherwise public row needs its own guard.
  Read the helper behind each wrapper. In HCB, auditors can see staff tools
  without having write privileges. Check impersonation and staff overrides
  where relevant.
- Check real plan, feature, country, person/business and onboarding choices.
  Test a record that predates the change and a newly created one. A default
  that silently selects the wrong tax or payout path matters even when the
  resulting form submits.
- For a notification, start at the job or caller. Compare the actual
  recipients with the people affected. Read subject, body, footer and CTA
  for the actor receiving their own message **and** for a different recipient.
  Is the message internal, external or both? Check a shared address, who can
  follow the link, which step is still theirs, and what changes after the
  deadline in the stated time zone. A message sent to the right people can
  still address the wrong person.
- Treat audience-specific boilerplate as part of the contract. An internal
  manager, an outside contractor, a payee and a signed-out recipient may need
  different disclaimers, next steps and terminology even when they receive the
  same template. Remove an external or legal-sponsorship footer from an
  internal message when it adds no decision or recovery step for that reader.
  When the mailer class and template split the message, cite the rendered
  template line containing the boilerplate. The recipient experiences the
  rendered email, not the caller that selected it.
- A name, attribution or status in a shared row must be safe for every viewer.
  If new markup turns it into a link, follow the destination through its
  policy and signed-out or reader paths. Keep it as text, or choose a shared
  destination, when a regular organizer can see the row but only an admin can
  open the linked page.

## Test the outcome

Read what happens when the person succeeds, retries, changes mode or
encounters an existing record. Verify removed instructions or actions have
a usable replacement for that same person. Apply the copy checklist to
each promise. Prove the consequence using the changed entry, the decisive
guard or data source, and the smallest fix. Discard a concern when the
actual caller excludes the person or another route already solves it.
