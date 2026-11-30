# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

## Users

**Primary: teen organizers.** High schoolers running hackathons, Hack Clubs, robotics teams, and similar projects, managing their organization's money on HCB. They are often first-time handlers of real organizational finances, working between school and the project itself (mobile share unverified; check analytics before assuming). Their jobs: raise money (donations, recurring donations, invoices to sponsors), spend it (HCB cards, card grants, reimbursements, ACH/check/wire transfers), keep records (receipts, tags, comments), and manage their team (inviting organizers, roles).

**Secondary:** donors and sponsors paying into an organization (donation pages, invoices); adult-run nonprofits and events also fiscally sponsored on HCB; HCB operations staff using the admin tooling to review, approve, and support organizations.

In the code an organization is an `Event`; membership is `OrganizerPosition`.

## Product Purpose

HCB is Hack Club's open-source fiscal sponsorship platform. It gives organizations a restricted fund backed by Hack Club's 501(c)(3) status, so they can accept tax-deductible donations, issue cards, and pay for things like a real nonprofit without incorporating one. Success means organizers move money confidently and correctly, with receipts and records in order, and without needing HCB staff to intervene.

## Positioning

- **Teens get 501(c)(3) power.** Minors get nonprofit status, cards, and tax-deductible donations they could not otherwise obtain. The product treats teenagers as capable operators of real money.
- **Radical transparency.** The codebase is open source, and organizations can opt into public ledgers (Transparency Mode) so anyone can see how money is raised and spent.

## Operating Context

- Built and run by Hack Club since 2018; internal framing: "a tool for hackers to hack on the real world, like GitHub, but for building with atoms and people."
- Real money moves through partner banks (primarily Column) and Stripe (cards, donations, invoices). Mistakes have financial and compliance consequences.
- Receipts are a core ritual: card charges and reimbursements require receipts; there is a receipt bin and email receipt upload.
- Fees: HCB takes a fiscal sponsorship fee on revenue (see `dev-docs/guides/fees.md`).
- Contributors coordinate in `#hcb-dev` on the Hack Club Slack.

## Capabilities and Constraints

- Ruby on Rails app with server-rendered ERB views, Stimulus/Turbo, Tailwind plus legacy SCSS (`app/assets/stylesheets/`), with a dark theme.
- Major surfaces: organization dashboard and ledger, transactions/HCB codes, cards and card grants, reimbursements, transfers (ACH, check, wire, Wise, disbursements), donations and recurring donations, invoices/sponsors, receipts, documents, team management, user settings, public transparency pages, marketing pages for funders, admin tooling, and transactional email (mailers).
- Security and anti-abuse are product constraints: invisible_captcha honeypots and Cloudflare Turnstile on public forms; strict CSP via secure_headers; sudo mode and WebAuthn for sensitive actions.
- A public v4 API exists (`dev-docs/v4-api`); UI changes must not break its contracts.

## Brand Commitments

- Name: **HCB** (formerly Hack Club Bank); "HCB by Hack Club". Part of the Hack Club brand family; primary brand color is Hack Club red.
- Voice: friendly, plain-spoken, hacker-positive ("Happy hacking"), never condescending to teens, but precise wherever money is involved.
- Logo assets are hosted on the Hack Club CDN (see `README.md`).

## Evidence on Hand

- Public usage stats endpoint (`/stats`): weekly and daily transaction counts and currently-online users.
- Real organizations' public transparency ledgers.
- No curated testimonials, case studies, or press kit in this repo; do not fabricate any.

## Product Principles

1. **Trust teens with real power.** Expose real capability, not a sandboxed version; explain consequences instead of hiding options.
2. **Money must be unambiguous.** Amounts, status (pending, settled, declined), and who did what are always clear and verifiable.
3. **Transparency by default.** Make it easy to show where money came from and went, publicly when the organization chooses.
4. **Keep the paperwork light.** Receipts, records, and compliance should feel like a quick habit, not a burden.
5. **Don't slow the work.** Organizers are busy students; common tasks should be fast, including on mobile.

## Accessibility & Inclusion

No formal standard has been adopted (undecided). Best-effort accessibility; the existing dark theme should be preserved.
