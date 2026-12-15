---
name: run-hcb
description: >-
  Launch and drive the local HCB app in headless Chrome to see a change working:
  screenshot pages signed in or out, in light/dark mode, at desktop or phone
  width, and catch JS errors. Use when asked to run the app, test a page in a
  browser, take screenshots, or visually verify a UI change.
---

# Run HCB in a browser

One command does it all (checks the server, signs in a throwaway user,
screenshots, cleans up):

```bash
.claude/skills/run-hcb/scripts/browser_test --theme both --width 1280 --width 390 /my/cards /my/reimbursements
```

Then **look at the screenshots** in `tmp/browser-shots/` with the Read tool.
For each path it prints status, final URL, title and JS errors. A
`WARNING: redirected to sign in` means the page needed a session you didn't
give it.

Options: `--as EMAIL` (sign in as an existing dev user, e.g. an admin; never
cleaned up), `--signed-out`, `--theme light|dark|both`, `--width N`
(repeatable), `--keep` (keep the throwaway user so you can seed data for it),
`--base URL`, `--out DIR`. `--help` prints them all.

## Before you run it

- **The server must already be running** on port 3000 (`bin/dev`, or
  `bin/rails server`). The script won't start one; check first with
  `lsof -i :3000`. The user often has one running already.
- **Pending migrations make every page 500.** The script stops and tells you.
  Run `bin/rails db:migrate`, then run `git diff db/schema.rb app/models/` and
  revert anything that isn't part of your branch: the local dev DB can have
  columns that exist only there, and the schema dump and model annotations
  pick them up.

## Pages that need data

Seed data for the throwaway user with `bin/rails runner`, using `--keep` so
the user sticks around, then run `scripts/cleanup.rb` yourself when you're done:

```bash
.claude/skills/run-hcb/scripts/browser_test --keep /          # creates browser-test@example.com
bin/rails runner 'RecurringDonation.create!(event: Event.first, name: "Browser Tester", email: "browser-test@example.com", amount: 25_00, stripe_status: "active", stripe_subscription_id: "sub_fake_#{SecureRandom.hex(4)}", stripe_current_period_end: 1.month.from_now)'
.claude/skills/run-hcb/scripts/browser_test /my/recurring_donations   # page added in #15280
bin/rails runner .claude/skills/run-hcb/scripts/cleanup.rb    # deletes the user and anything seeded under its email
```

- Passing a fake `stripe_*_id` skips `before_create` Stripe calls on models
  like `RecurringDonation`. Actions that do call Stripe (cancel, update card)
  will fail against fake IDs; say that you didn't test them.
- Cleanup only touches `browser-test*@example.com` addresses. Data you seed
  under other records (events, etc.) is yours to remove.

## Emails

Render the mailer with `bin/rails runner`, write the HTML to a file, and pass
the `file://` URL to `shoot.rb`:

```bash
bin/rails runner 'File.write("tmp/browser-shots/email.html", DonationMailer.with(donation: Donation.last).donor_receipt.html_part.body.decoded)'
bundle exec ruby .claude/skills/run-hcb/scripts/shoot.rb "file://$PWD/tmp/browser-shots/email.html"
```

## Clicking around

`scripts/shoot.rb` only loads and screenshots. To click, fill in or submit,
write a short Ferrum script based on it (Ferrum ships with cuprite):
`browser.at_xpath("//a[normalize-space()='Manage']").click`. Turbo confirms
render as an in-page modal, not a native `confirm()`, so screenshot after the
click to see them, and press Escape to dismiss.

## Gotchas

- **Signing in.** `scripts/sign_in.rb` makes a verified `User::Session` and
  prints the encrypted `session_token` cookie, **URL-escaped**. Rack unescapes
  cookie values, so the raw encrypted value gets mangled and you look signed
  out. A verified session also needs `users.verified = true`, and a name and
  phone number to skip the onboarding redirect; the script sets both on
  throwaway users.
- **Dark mode** comes from the `theme` cookie (`light`/`dark`), not
  `prefers-color-scheme`.
- **Known console noise:** Help Scout Beacon errors and "Error fetching
  notification count" show up on every local page. `shoot.rb` filters them out.
- Everything runs against the **development** DB; the Ruby scripts refuse to
  run in any other environment.
