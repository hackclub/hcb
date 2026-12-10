# Known False Positives & HCB Runtime Realities

Always load this reference. Verify every candidate `P0`/`P1` against these codebase facts before filing.

## IDs, Finders & Routing
- **`hashid-rails` (`override_find = true`, `fallback: true`):** `Model.find(id_or_hashid)` accepts **both** a hashid and a raw integer ID. Do **not** flag `Model.find(params[:id])` as breaking integer IDs or hashids. Real bugs to flag instead: `find_by(id: hashid)` (silently returns `nil`), `find_by_hashid` given an integer ID (no fallback), and `where_hashid`/`where_public_id` (`config/initializers/hashid.rb`), which silently drop invalid IDs, return unordered results, are **unscoped**, and raise above 1,000 IDs.
- **`friendly_id`:** `Event` and `User` use `:slugged` without `:history`. `friendly.find` falls back to integer ID; renaming a slug changes the URL.
- **API v4 error mapping (`app/controllers/concerns/api/v4/error_handling.rb`):** Maps `ArgumentError` and `ActiveRecord::RecordInvalid` to `400 bad_request`, and `ActiveRecord::RecordNotFound` to `404`. Always check `ErrorHandling` before claiming an uncaught v4 `500`.

## Webhook Authentication (Middleware & IP Allowlists)
A webhook controller without an inline auth filter is **not** automatically an auth bypass. Verify the provider's actual boundary first:
- **Twilio:** Authenticated in middleware via `Rack::TwilioWebhookAuthentication` (`config/initializers/twilio.rb`).
- **Stripe:** Signature verification + IP allowlist (`config/initializers/rack_attack.rb`).
- **Column:** HMAC of raw body + IP allowlist (`rack_attack.rb`). Note: Column's controller rescues handler errors and returns `200`, so a raised exception permanently drops the event rather than retrying.
- **DocuSeal:** Static shared-secret header.
- **TaxBandits:** Fixed IP allowlist + HMAC of client ID and timestamp.

## Encryption, Soft-Delete & Versioning Gems
- **Lockbox + `blind_index`:** Encrypted values live in `*_ciphertext`. Queries like `Model.where(attr: val)` **work** if and only if the model declares `blind_index :attr` (rewritten to `attr_bidx`). Only flag `where`, `pluck`, `order`, `LIKE`, or uniqueness validations on encrypted attributes **without** a `blind_index`.
- **`acts_as_paranoid`:** Adds a default `deleted_at IS NULL` scope (23 models). Do not flag `destroy` as hard-deleting paranoid models; **do** flag raw SQL/CTEs, uniqueness indexes, or ActiveJob GlobalID arguments that forget soft-deleted rows.
- **`paper_trail`:** `update_column(s)`, `update_all`, `insert_all`, and `upsert_all` bypass versions, callbacks, and AASM guards. `whodunnit` and `user_session_id` are controller-populated and `nil` in jobs/tasks unless set explicitly.
- **`money-rails`:** `monetize :x_cents` exposes a `Money` object (`ROUND_HALF_UP`, default USD). Verify whether a callee expects integer cents or `Money` before flagging arithmetic/comparisons.
- **`Flipper`:** Gate config is cached for 12h (cleared on write); groups evaluate live; strict mode is `:warn` (unknown flags warn rather than raise).

## Rails Views, Forms & Modals
- **`form_with`:** Defaults to `allow_method_names_outside_object: true` — virtual or non-model field names in `form_with(model: ...)` do not raise `NoMethodError`.
- **Modals inside Turbo Frames (`dev-docs/guides/modals.md`):** `<dialog>` modals are **frame-agnostic** because they move to `<body>` while open, so links/forms inside them navigate the page rather than the enclosing frame. Do **not** flag a modal for being rendered inside a Turbo Frame; do flag `<form>` modals nested inside another `<form>` or relying on surrounding Herb reactive state.
- **Read-only `edit?` pages:** HCB intentionally allows read-only roles (auditors, org readers) to open disabled `edit` forms (`EventPolicy#edit?`, `UserPolicy#edit?`). Do **not** flag `edit?` being looser than `update?` unless mutating controls or the `update` action itself lack write authorization.
- **Rails routing, UJS & Mailer URLs:** Duplicate `resources` route names do **not** raise on boot (Rails silently skips taken names); Sprockets loads `jquery_ujs`, which handles `method: :post`/`data-method`; `ActionMailer::Base.supports_path?` is `false`, so `link_to @record` in mailer views generates absolute URLs automatically.

## Migrations & Safety Annotations
- **`safety_assured`:** Used legitimately across HCB migrations for staged deploys and validated DDL. Do not flag `safety_assured` reflexively — check whether the operation is genuinely safe against the *previous* deploy's running code and explains its deploy ordering.

## Silent Error Suppression
- **`safely` (`safely_block`):** Re-raises `StandardError` (including `NameError`/`NoMethodError`) in dev/test, but **swallows it and returns `nil`** in staging/production. A passing test suite does **not** prove a `safely` block is safe in production; never assume `safely` lets a caller fail loudly.
