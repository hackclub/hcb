# Money Movement, Governance & Banking Invariants

Owning guides: `dev-docs/guides/wires.md`, `dev-docs/guides/contracts.md`, `dev-docs/guides/reimbursements_transaction_engine.md`.

## Outbound Rails & Pending Holds
Rails: `AchTransfer`, `Wire`, `IncreaseCheck` (Column checks), `WiseTransfer` (sent manually by staff in Wise; HCB calls the Wise API only for quotes, with no transfer API or webhooks), `PaypalTransfer`, `Disbursement`.
- **Pending hold lifecycle:** Every rail creates a negative `CanonicalPendingTransaction` when the transfer is created (usually `after_create`; `Disbursement`'s comes from `DisbursementService::Create`, and scheduled ACH creates its hold on send day). Terminal states reached **before** money leaves (rejected, cancelled, failed to send) must `decline!` that CPT. States reached after money left (e.g. ACH and wire `mark_failed` returns) do not decline it, because the return arrives as its own transaction; check which case a new state is. Front only guaranteed settlement (Column book transfers; never bounceable rails).
- **Units & currency at boundaries:** Verify every model's unit and currency before arithmetic or limit checks:
  - ACH, check, disbursement: `amount` (integer USD cents).
  - `Wire`: `amount_cents` is in the foreign `currency`. `usd_amount_cents` is a method, not a column: it uses the HCB code's amount once the wire has a pending or settled transaction, and before that (e.g. while a new wire is being built) converts through `MoneyService`, an outbound exchange-rate call.
  - `PaypalTransfer`: `amount_cents` (integer USD cents).
  - `WiseTransfer`: local `amount_cents`, `quoted_usd_amount_cents`, and admin-entered `usd_amount_cents`.
  - `DisbursementService::Create`: takes a dollar string.
  - Watch raw string params (in Ruby `"1234.56" * 100` repeats the string, not multiplies!).
- **External POST-then-persist safety:** Sending follows guard (`may_*?`) → external POST → persist state/external ID. Because DB writes can fail after the POST, `ColumnService.post` requires deterministic idempotency keys, and coupled side effects (fees, ledger writes, emails) must be atomic or safely re-runnable.
- **Reconciliation & upstream fan-out:** Success is reconciled asynchronously by hourly/nightly bank-import jobs (webhooks carry failures, returns, and check status). Each rail has at most one upstream (`Reimbursement::PayoutHolding`, `Employee::Payment`, or `Payment::Attempt`); failure/reject/success callbacks fan out manually — any new rail, upstream, or terminal state must update every callback branch.
- **Originating-org attribution:** `transfer.event` can be the Clearinghouse and `transfer.user` the system user. Resolve per-org rules (fees, waivers, limits, notifications, authorization) through the upstream record.

## AASM, Locking & Uniqueness
- **Lock before check-then-transition:** Do not assume AASM transitions lock. Unless the machine declares `requires_lock: true`, callers must acquire a row lock (`with_lock`, **never** on `User`, see `cards-donations-receipts-jobs.md`) and re-check state inside the lock.
- **`after` vs `after_commit`:** AASM `after` runs **inside** the transition's DB transaction. Never make synchronous external HTTP calls or `deliver_now` there (use `after_commit`); `deliver_later` and job enqueues are the established pattern.
- **`whiny_persistence`:** Only rail models set `whiny_persistence: true`; upstream state machines (reports, holdings, payments, attempts, tax forms, payroll) can return `false` on save failure unless handled explicitly.
- **Cardinality invariants on money paths** (one holding per report, one payout per expense, one active attempt per payment, one non-void contract per contractable, one approval per transfer): any change that creates these records must hold a lock on the parent (or rely on a unique index) so concurrent requests cannot create duplicates. Validations alone are not sufficient.

## Governance Approval Limits & Entry-Point Parity
- **Admin transfer approval limits (`app/models/governance/admin/transfer/`):** A rolling window (`Limit::WINDOW_DURATION`). Decisions run under `limit.with_lock` and commit **separately before** the send. Required order: authorize → sudo → all input/eligibility validation & guards → governance approval → send (never burn limits on invalid requests).
- **Amount:** Pass USD cents of the outgoing amount. If a change lets a transfer's amount or destination change after approval, verify that a fresh approval (and limit check) is required.
- **Context & errors:** New approval entry points outside the controllers that already include `SetGovernanceRequestContext` (jobs, console helpers, API) must decide deliberately what request context they pass, and handle the governance errors they can raise.
- **Entry-point parity:** Web controllers, `AdminController`, API v4, `create_transfer`, nightly jobs, and console helpers must consistently enforce sudo, governance, payability, and frozen-org checks (invariants belong in models/services, not only one controller).

## Payees, Legal Entities, Tax, Payout Methods & Contracts
- **Payee vs Legal Entity:** A payee is an org-scoped handle; a `LegalEntity` is the global taxpayer. `(legal_entity, event)` is unique among non-archived payees; a managed entity has one payee. Payee email (once linked to a non-managed entity), `managing_event`, and `tin_hash` are immutable.
- **Payability:** Use `LegalEntity#payable?(requires_tax_form:)` for the entity-level checks (banned TIN, archival, tax-form state) rather than re-implementing them. Payout-method and frozen-org eligibility are checked separately. Re-evaluate all of them at **send/retry time**, not just at creation.
- **Payments & attempts:** `Payment` → `Payment::Attempt` → rail (one active attempt; terminal attempts immutable; transfers built via `payout_method.create_transfer`). A bounced attempt leaves `Payment` in `sent`, so totals must use `Payment.paid`. Every event that can make an entity payable must call idempotent `refresh_pending_contractors_payments!`.
- **Payout method lifecycle:** Edits create a new record and archive the old one (one default per entity; locked while a report is submitted through approved).
- **TIN privacy:** Never store or log raw TINs; only KMS HMAC `tin_hash` (country/type namespaced) is stored; never group on `nil` hash; scrub error causes; masked TIN is visible to the taxpayer only.
- **DocuSeal contracts:** Create only via `Contractable#send_contract`. Parties freeze once sent; emails freeze once signed. `send_using_docuseal!` runs before `mark_sent!`, so failures between the two require explicit cleanup.

## Per-Provider Webhook Contracts & Outbound Clients
| Provider | Auth | On handler error | Reviewer must check |
| --- | --- | --- | --- |
| **Stripe** | Signature + IP allowlist | `500` (retries) | Idempotent side effects, exact object/event-type guards, out-of-order safety |
| **Column** | Raw-body HMAC + IP allowlist | Acknowledged `200` on error | Handlers must be idempotent and must surface failures; do not depend on provider retries. `ach.incoming_transfer.scheduled` is a synchronous debit authorization (checks frozen, deposit-only, balance) |
| **DocuSeal** | Shared-secret header | `500` | Idempotent handlers, AASM guards on replay/out-of-order |
| **TaxBandits** | IP + HMAC (client ID + timestamp) | Not rescued | Webhook is a poke; pull authoritative state from API |

- **No swallowed errors as business outcomes:** Never let bare `rescue`/`safely`/`Rails.error.handle` in payout loops or webhooks turn an unexpected exception into "failed, email user invalid bank details" or a silently dropped event.
- For **authenticated provider requests**, trace caller-supplied identifiers through validation and the final URL builder. Verify each stays within its intended path segment. If a caller can direct a more privileged client outside the authorized operation, that is an authorization bypass (`P0`), even for staff or read-only requests. Check upstream constraints and client encoding before reporting it. A missing format check alone is insufficient evidence.
