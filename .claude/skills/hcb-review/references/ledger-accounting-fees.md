# Ledger, Accounting, Fees & Metrics Invariants

Owning guides: `dev-docs/guides/fees.md`, `dev-docs/guides/fronted_transactions.md`, `dev-docs/guides/intrafi-sweeps.md`, `dev-docs/guides/transaction_imports.md`. Where a guide and the code disagree (for example the fee reason list), the code (`app/models/fee.rb`, the engines) is the source of truth; flag the stale guide as `P3`.

## Bank-Statement Truth & Net-to-Zero Accounts
- **Every money movement appears on a bank statement:** Internal moves (org transfers, fees, reimbursements, Stripe fee refunds) are paired Column book transfers between FS Main and FS Operating — one negative leg and one positive leg, each mapped to its org.
- **Net-to-zero accounts/orgs:** FS Operating, HCB Sweeps, and over time the Reimbursement Clearinghouse must net to zero. Inflows to FS Operating must precede outflows (`BankFeeService::Nightly`).
- **Settling a pending row:** `CanonicalTransaction` (CT) is a settled bank row; `CanonicalPendingTransaction` (CPT) is an expected row. Setting an HCB code does **not** settle a CPT — only a `CanonicalPendingSettledMapping` settles it (non-unique because one CPT can settle into multiple CTs).

## Pending, Fronted & Intended Balance Rules
- **Outgoing unsettled CPTs** always reduce balance.
- **Incoming unsettled CPTs** count **only if `fronted`**. Fronting is permitted only when settlement is guaranteed (Column book transfers, internal/affiliate disbursements) — never check deposits or other bounceable rails.
- **Partial settlement must not double-count:** Fronted contribution is capped at `max(fronted - settled_cts, 0)`. Declined CPTs are excluded.
- **`intended` items** (`ct_count == 0 && cpt_count == 0`) never count toward balances (`Ledger::Query#execute` drops them).

## Dual-Ledger Semantics (`HcbCode` vs `Ledger::Item`)
- **Not interchangeable:** `HcbCode` (legacy, keyed by string, stored `event_id` falling back to `events.first`, CT sum or all CPTs) and `Ledger::Item` (current, `ledger_item_id`, single primary mapping enforced by a partial unique index on `ledger_mappings`, cached `amount`/`status`/`datetime`/`counts`/`receipt_required`) differ intentionally in amount, date (`date` vs `datetime`), status, and methods. Always verify methods exist on the class actually in use, and remember the linked domain object's amount (e.g., original charge) is not necessarily the ledger amount after partial refunds, over-captures, FX, or fees.
- Prefer `Ledger::Item` for new transaction views, mailers, API fields and tool lookups. Flag new dependence on `HcbCode` when a ledger item already supplies the data (`P2`). Preserve legacy IDs and URLs required by existing callers.
- **Mapping precedence & ownership:** Human-set mappings always beat the system mapper (`Ledger::Mapper#run` returns early). Card-grant items belong to the **card grant's own primary ledger**, not the event's main ledger.
- **Remap completeness:** Remapping an item must update all dependents: tags (`prune_tags_outside_event!`), event mapping and its `Fee` (at current rate), category, and subledger.
- **Cache freshness (`Ledger::Item#refresh!`):** Bulk writes (`update_all`, `update_column`, `insert_all`, `delete_all`) on CTs, CPTs, mappings, receipts, or comments skip callbacks and leave cached ledger columns stale. Every write affecting grouping, event, amount, memo, receipts, or status must end in `refresh!` on both old and new items.

## Fees & Weekly Reconciliation
- **Computed per mapping, reconciled weekly:** Each CT event mapping gets a `Fee` row (`BigDecimal` `amount * event.revenue_fee`, storing the rate). Never hardcode 7% — always read from the event's plan.
- **Reason taxonomy:** Only `revenue` and `manual` charge; refunds, transfer returns, HCB fees, waived revenue, and `tbd` do not. Check that new incoming money types (internal moves, returns, refunds) are not accidentally charged fees.
- **Rounding & credits:** `fee_balance = ceil(sum_of_fees) - fees_paid` — round up on the **total**, never per row. Weekly `BankFee` charges the difference; post-charge waivers become credits (positive `BankFee`). Available balance holds back `max(fronted_fee_balance, 0)`; **credits are never spendable**.
- **Duplicate-fee protection:** Whenever fee creation changes, verify a mapping cannot receive two `Fee` rows under concurrency or retries (lock, unique index, or idempotent create).
- **Deferred fees:** `FeeEngine::Create` creates no `Fee` while a transaction has no HCB code, and `FeeEngine::Hourly` backfills it later. Changes to either must keep that hand-off intact.

## Parallel Calculations, Attribution & Rollups
- **Search all sibling calculations:** Balance, revenue, and expense totals live in multiple places (`Ledger#*_cents`, `Event#*_v2_cents`, `Event#total_raised`/`total_spent_cents`, `StatementOfActivity`, `Metric::Event::Total*`, `BreakdownEngine`; fee balance and `sum_fronted_amount` exist on both `Event` and `Ledger`). Update all siblings or document intentional scope differences.
- **Accounting identities:** Repayments deduct from **both** revenue and expenses everywhere; `Ledger#revenue - expenses == available_balance`; `raised + spent == net_change`.
- **Originating-org attribution:** Reimbursement payouts leave from the Clearinghouse org (`EventMappingEngine::EventIds`), so per-org rules (fees, waivers, plan features, limits, notifications, metrics) must resolve back to the originating org via the report/holding.
- **Sub-org rollups & platform metrics:** Dedupe event IDs; use `visible_descendant_ids` (never `descendant_ids`) so private sub-orgs don't leak; decide explicitly whether grant ledgers are included; exclude intra-group transfers **only when both legs** are inside the event set and date range; exclude system/`omit_stats` orgs from platform-wide metrics.

## New Transaction Type Checklist
When introducing a new transaction type, verify all classification touchpoints:
- HCB code prefix, `SyntaxSugarService::LinkedObject` / `linked_object_v2`, `LINKED_OBJECT_TYPES`
- `Ledger::Mapper` event resolution, `calculate_status`, `calculate_receipt_required` exclusions, memo/author/icon
- `FeeEngine::Create#determine_reason`, short-code category, `BreakdownEngine::MoneyFlow` labels
- Metric exclusion lists (`included_in_stats`, `hcb_code ILIKE` filters) and pending-engine map/settle/decline

## SQL, Dates, Units & Metrics Hygiene
- **Units:** Integer cents everywhere; `BigDecimal` for fee fractions; floats for display only.
- **Date consistency:** Paired numbers on one view/report must use the same date column (`CT#date` vs `Ledger::Item#datetime`) and inclusive boundaries (`end_of_day`, UTC year extraction).
- **SQL traps:** `NOT IN`/`where.not` over a `LEFT JOIN` drops `NULL` rows; `where.not(a:, b:)` is NAND; `INTERSECT` binds tighter than `EXCEPT`; running-balance window `ORDER BY` must exactly invert display order including tie-breakers; group/dedupe before `LIMIT` and preserve priority ordering when calling `.reorder`/`.unscope(:order)`.
- **Metrics fail silently & privacy floors:** `Metric#populate!` rescues errors into `failed` state (specs must assert values, not just no-raise). Paired metrics must share classification and exclusion sets. Keep `HAVING count > N` privacy thresholds on public aggregates.
