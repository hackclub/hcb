# Known False Positives & HCB Runtime Realities

Always load this reference. Check findings at every severity against these codebase facts before filing.

## IDs, Finders & Routing
- **`hashid-rails`:** Models that `include Hashid::Rails` accept **both** a hashid and a raw integer ID in `Model.find(...)` (gem defaults). Many models, including some core money models, do not include it. Do **not** flag `Model.find(params[:id])` on those models as breaking integer IDs or hashids; do check that the model actually includes `Hashid::Rails`. Real bugs to flag instead: `find_by(id: hashid)` (silently returns `nil`), `find_by_hashid` given an integer ID (no fallback), and `where_hashid` (`config/initializers/hashid.rb`) / `where_public_id` (`app/models/concerns/public_identifiable.rb`), which silently drop invalid IDs, return unordered results, are **unscoped**, and raise above 1,000 IDs.
- **`friendly_id`:** `Event` and `User` use `:slugged` without `:history` or `:finders`, so plain `Event.find(slug)` does **not** resolve slugs; use `.friendly.find`, which falls back to integer ID. Renaming a slug changes the URL.
- **API v4 error mapping (`app/controllers/concerns/api/v4/error_handling.rb`):** Always read `ErrorHandling` before claiming an uncaught v4 `500`. It maps `RecordNotFound` to `404`, `Authz::NotAuthorized` (policy denials and `Authz::Forbidden`) to `403`, and validation-style errors (`ArgumentError`, `RecordInvalid`, `RecordNotSaved`, `UnknownAttributeError`, `ReadOnlyRecord`, Stripe `InvalidRequestError`) to `400` with codes such as `invalid_record` / `invalid_operation`. Stripe errors get the code `stripe_error`; database connection errors return `503`; other `ActiveRecord::ActiveRecordError`s (e.g. `RecordNotUnique`, `StatementInvalid`) become a JSON `500`. Web controllers differ: `ApplicationController` re-raises `ArgumentError` (except an HTML "invalid base64" error, which resets the session).
- **Open redirects:** `ApplicationController` already passes `params[:return_to]` through `url_from`. Flag only new redirect targets that bypass it.

## Webhook Authentication (Middleware & IP Allowlists)
A webhook controller without an inline auth filter is **not** automatically an auth bypass. Verify the provider's actual boundary first:
- **Twilio:** Signature verified in a `before_action` (`TwilioController#verify_signature`).
- **Stripe:** Signature verification + IP allowlist (`config/initializers/rack_attack.rb`).
- **Column:** HMAC of raw body + IP allowlist (`rack_attack.rb`). Handler errors are reported and acknowledged with `200`, so a handler change must not rely on provider retries; verify new handlers are idempotent and that failures are surfaced and recoverable.
- **DocuSeal:** Static shared-secret header.
- **TaxBandits:** Fixed IP allowlist + HMAC of client ID and timestamp. Treat the payload as a notification and fetch authoritative state from the API.

## Encryption, Soft-Delete & Versioning Gems
- **Lockbox (`has_encrypted`) + `blind_index`:** Encrypted values live in `*_ciphertext`. Equality lookups (`where(attr: val)`, `find_by`) and uniqueness validations work **only** if the model declares `blind_index :attr`. `pluck(:attr)` works (Lockbox decrypts it). `order`, `LIKE`/`ILIKE`, ranges, grouping and raw SQL on the plain attribute **never** work on encrypted attributes, with or without a blind index.
- **`acts_as_paranoid`:** Adds a default `deleted_at IS NULL` scope on many models. Do not flag `destroy` as hard-deleting paranoid models; **do** flag raw SQL/CTEs, uniqueness indexes, or ActiveJob GlobalID arguments that forget soft-deleted rows.
- **`paper_trail`:** `update_column(s)`, `update_all`, `insert_all`, and `upsert_all` bypass versions, callbacks, and AASM guards. `whodunnit` and `user_session_id` are controller-populated and `nil` in jobs/tasks unless set explicitly.
- **`money-rails`:** `monetize :x_cents` exposes a `Money` object (`ROUND_HALF_UP`, default USD). Verify whether a callee expects integer cents or `Money` before flagging arithmetic/comparisons.
- **`Flipper`:** Gate config is cached (cleared on write); groups evaluate live; unknown flags warn rather than raise.

## Rails Views, Forms & Modals
- **`form_with`:** Virtual or non-model field names in `form_with(model: ...)` do not raise `NoMethodError` (`allow_method_names_outside_object` defaults to true).
- **Modals inside Turbo Frames (`dev-docs/guides/modals.md`):** `<dialog>` modals are **frame-agnostic** because they move to `<body>` while open, so links/forms inside them navigate the page rather than the enclosing frame. Do **not** flag a modal for being rendered inside a Turbo Frame; do flag `<form>` modals nested inside another `<form>` or relying on surrounding Herb reactive state.
- **Read-only `edit?` pages:** HCB intentionally allows read-only roles (auditors, org readers) to open disabled `edit` forms (`EventPolicy#edit?`, `UserPolicy#edit?`). Do **not** flag `edit?` being looser than `update?` unless mutating controls or the `update` action itself lack write authorization.
- **Link methods and confirms:** Use `data: { turbo_method: }` and `data: { turbo_confirm: }`. RuboCop's `Hcb/TurboMethod` and `Hcb/TurboConfirm` cops (`lib/rubocop/cop/hcb/`) already enforce this in Ruby and ERB, so CI owns it; do not re-flag.
- **Routing & mailer URLs:** Duplicate `resources` route names do **not** raise on boot (Rails silently skips taken names). `link_to @record` in mailer views generates absolute URLs automatically.

## Migrations & Safety Annotations
- **`strong_migrations`** is configured and CI runs new migrations plus a rollback. `safety_assured` is used legitimately across HCB migrations for staged deploys and validated DDL. Do not flag it reflexively; check whether the wrapped operation is genuinely safe against the *previous* deploy's running code and whether the migration explains its deploy ordering.
- A **batched** backfill inside a migration is acceptable when it uses a migration-local model class and its comment explains why it must run with the schema change (e.g. no deploy may see the column without it, and the table is small). Judge it on batching and lock impact, not on location alone.

## Claims That Need a Source
- Leave **Ruby class spacing** to RuboCop. HCB sets `Layout/EmptyLinesAroundClassBody` to `ending_only` in `.rubocop.yml`, which requires a blank line immediately before the closing `end` of a nonempty multiline class. Never suggest removing it.
- **"No spec covers this":** Never say a path is untested, or ask for a spec, without reading the PR's spec files and grepping `spec/` for the method, rule or route. Request specs often cover a helper, registration or rescue that has no spec of its own.
- **Framework and tool behavior from memory:** Read the installed version's source before claiming a Rails, gem or third-party tool misbehaves. For example, `find_or_create_by!` on the Rails version in `Gemfile.lock` already recovers from a concurrent insert by retrying through `create_or_find_by!`, so it does not surface `RecordNotUnique` on a unique-indexed lookup.
- **Speculative nil guards:** Do not ask for a nil guard, fallback or rescue for a state you cannot show a real path produces. Name the path that leaves the value `nil`, or drop the note.
- **Notes you would not act on:** If the note itself concludes the code is fine, safe or acceptable, leave it out. On a re-review, do not repeat a non-blocking note the author has seen unless the code it is about changed.

## Silent Error Suppression
- **`safely` (`safely_block`):** Re-raises `StandardError` (including `NameError`/`NoMethodError`) in dev/test, but **swallows it and returns `nil`** in staging/production. A passing test suite does **not** prove a `safely` block is safe in production; never assume `safely` lets a caller fail loudly.
