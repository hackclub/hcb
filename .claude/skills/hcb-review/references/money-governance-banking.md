# Money Movement, Governance & Banking Invariants

Owning guides: `dev-docs/guides/wires.md`, `dev-docs/guides/contracts.md`, `dev-docs/guides/reimbursements_transaction_engine.md`.

## Outbound Rails & Pending Holds
Rails: `AchTransfer`, `Wire`, `IncreaseCheck` (Column checks), `WiseTransfer` (manual admin entry — no Wise API/webhook integration exists), `PaypalTransfer`, `Disbursement`.
- **Pending hold lifecycle:** Every rail creates a negative `CanonicalPendingTransaction` in `after_create` (exception: scheduled ACH creates its hold on send day), and **every** terminal reject/failure state must `decline!` that CPT. Front only guaranteed settlement (Column book transfers; never bounceable rails).
- **Units & currency at boundaries:** Verify every model's unit and currency before arithmetic or limit checks:
  - ACH, check, disbursement: `amount` (integer USD cents).
  - `Wire`: `amount_cents` is in the foreign `currency`; USD is `usd_amount_cents`.
  - `WiseTransfer`: local `amount_cents`, `quoted_usd_amount_cents`, and admin-entered `usd_amount_cents`.
  - `DisbursementService::Create`: takes a dollar string.
  - Watch raw string params (in Ruby `"1234.56" * 100` repeats the string, not multiplies!).
- **External POST-then-persist safety:** Sending follows guard (`may_*?`) → external POST → persist state/external ID. Because DB writes can fail after the POST, `ColumnService.post` requires deterministic idempotency keys, and coupled side effects (fees, ledger writes, emails) must be atomic or safely re-runnable.
- **Reconciliation & upstream fan-out:** Success is reconciled asynchronously by hourly/nightly bank-import jobs (webhooks carry failures, returns, and check status). Each rail has at most one upstream (`Reimbursement::PayoutHolding`, `Employee::Payment`, or `Payment::Attempt`); failure/reject/success callbacks fan out manually — any new rail, upstream, or terminal state must update every callback branch.
- **Originating-org attribution:** `transfer.event` can be the Clearinghouse and `transfer.user` the system user. Resolve per-org rules (fees, waivers, limits, notifications, authorization) through the upstream record.

## AASM, Locking & Uniqueness
- **Lock before check-then-transition:** Only `Contract` sets `requires_lock: true`. Everywhere else, callers must acquire a row lock (`with_lock` — **never** on `User`, see `cards-donations-receipts-jobs.md`) and re-check state inside the lock.
- **`after` vs `after_commit`:** AASM `after` runs **inside** the transition's DB transaction — never make external HTTP calls or send mail inside `after` (use `after_commit`).
- **`whiny_persistence`:** Only rail models set `whiny_persistence: true`; upstream state machines (reports, holdings, payments, attempts, tax forms, payroll) can return `false` on save failure unless handled explicitly.
- **Validation-only uniqueness:** One holding per report, one payout per expense, one active attempt per payment, one non-void contract per contractable, and one approval per transfer are enforced by validations, not DB unique indexes — callers must lock the parent record to prevent duplicates.

## Governance Approval Limits & Entry-Point Parity
- **Rolling 24h `Governance::Limit`:** Decisions run under `limit.with_lock` and commit **separately before** the send. Required order: authorize → sudo → all input/eligibility validation & guards → governance approval → send (never burn limits on invalid requests).
- **Amount & redundancy:** Pass USD cents of the outgoing amount. Repeat approval by the same user records `redundantly_approved` without re-checking limits/impersonation, so the approved amount is fixed on first approval.
- **Context & error handling:** Impersonation checks skip when `Current.governance_request_context` is `nil` (jobs/console). `MissingApprovalLimitError` is not rescued by `TransferApprovable`.
- **Entry-point parity:** Web controllers, `AdminController`, API v4, `create_transfer`, nightly jobs, and console helpers must consistently enforce sudo, governance, payability, and frozen-org checks (invariants belong in models/services, not only one controller).

## Payees, Legal Entities, Tax, Payout Methods & Contracts
- **Payee vs Legal Entity:** A payee is an org-scoped handle; a `LegalEntity` is the global taxpayer. `(legal_entity, event)` is unique among non-archived payees; a managed entity has one payee. Payee email (once linked to a non-managed entity), `managing_event`, and `tin_hash` are immutable.
- **Single payability source:** Always use `LegalEntity#payable?(requires_tax_form:)` and re-evaluate eligibility (archived/unsupported payout methods, banned TINs, frozen orgs, expired tax forms) at **send/retry time**, not just creation.
- **Payments & attempts:** `Payment` → `Payment::Attempt` → rail (one active attempt; terminal attempts immutable; transfers built via `payout_method.create_transfer`). A bounced attempt leaves `Payment` in `sent`, so totals must use `Payment.paid`. Every event that can make an entity payable must call idempotent `refresh_pending_contractors_payments!`.
- **Payout method lifecycle:** Edits create a new record and archive the old one (one default per entity; locked while a report is submitted through approved).
- **TIN privacy:** Never store or log raw TINs; only KMS HMAC `tin_hash` (country/type namespaced) is stored; never group on `nil` hash; scrub error causes; masked TIN is visible to the taxpayer only.
- **DocuSeal contracts:** Create only via `Contractable#send_contract`. Parties freeze once sent; emails freeze once signed. `send_using_docuseal!` runs before `mark_sent!`, so failures between the two require explicit cleanup.

## Per-Provider Webhook Contracts & Outbound Clients
| Provider | Auth | On handler error | Reviewer must check |
| --- | --- | --- | --- |
| **Stripe** | Signature + IP allowlist | `500` (retries) | Idempotent side effects, exact object/event-type guards, out-of-order safety |
| **Column** | Raw-body HMAC + IP allowlist | **Rescued `200`** | Any unhandled error **permanently drops the event**; `ach.incoming_transfer.scheduled` is sync debit auth (checks frozen, deposit-only, balance) |
| **DocuSeal** | Shared-secret header | `500` | Idempotent handlers, AASM guards on replay/out-of-order |
| **TaxBandits** | IP + HMAC (client ID + timestamp) | Not rescued | Webhook is a poke; pull authoritative state from API |

- **No swallowed errors as business outcomes:** Never let bare `rescue`/`safely`/`Rails.error.handle` in payout loops or webhooks turn an unexpected exception into "failed, email user invalid bank details" or a silently dropped event.
- **Outbound URL interpolation:** User-controlled IDs interpolated into any outbound API path must pass central validation/encoding against path traversal.
