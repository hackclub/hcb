# Reimbursements

Endpoints for reimbursement reports and the expenses on them. They follow the [v4 standards](./standards.md): shallow routes, cursor pagination on lists, `expand` for related objects, and the standard error shape.

A report belongs to one person (the reimbursee) and one organization. It starts as a `draft`; its expenses can only be added, changed or deleted while it is a draft.

---

## Authentication & Scopes

OAuth Bearer tokens as described in [Authentication](./standards.md#authentication). Scopes are only enforced for tokens that also carry `restricted` (see [`scopes.md`](./scopes.md)).

| Action | Endpoint | Required scope |
|--------|----------|----------------|
| List reports | `GET /api/v4/reimbursement_reports` | `reimbursements:read` |
| Show a report | `GET /api/v4/reimbursement_reports/:id` | `reimbursements:read` |
| Create a report | `POST /api/v4/reimbursement_reports` | `reimbursements:write` |
| Update a report | `PATCH /api/v4/reimbursement_reports/:id` | `reimbursements:write` |
| Delete a report | `DELETE /api/v4/reimbursement_reports/:id` | `reimbursements:write` |
| Submit a report | `POST /api/v4/reimbursement_reports/:id/submit` | `reimbursements:write` |
| Return a report to draft | `POST /api/v4/reimbursement_reports/:id/draft` | `reimbursements:write` |
| List a report's expenses | `GET /api/v4/reimbursement_expenses?report_id=rmr_…` | `reimbursements:read` |
| Show an expense | `GET /api/v4/reimbursement_expenses/:id` | `reimbursements:read` |
| Create an expense | `POST /api/v4/reimbursement_expenses` | `reimbursements:write` |
| Update an expense | `PATCH /api/v4/reimbursement_expenses/:id` | `reimbursements:write` |
| Delete an expense | `DELETE /api/v4/reimbursement_expenses/:id` | `reimbursements:write` |

Sending a `receipt` file when creating or updating an expense also needs `receipts:write`. An expense's receipts are listed with `GET /api/v4/receipts?receiptable_id=rme_…` (`receipts:read`, see [`receipts.md`](./receipts.md)).

Approving, rejecting and paying out reports are not available through the API.

---

## The Report Object

Beyond the standard [`object_shape`](./standards.md#object-shape) fields (`id` is an `rmr_…` ID, `object` is `reimbursement_report`):

| Field | Type | Description |
|-------|------|-------------|
| `name` | string | The report's name. |
| `status` | string | `draft`, `submitted`, `reimbursement_requested`, `reimbursement_approved`, `reimbursed`, `rejected` or `reversed`. |
| `status_text` | string | A label for the status, for display. |
| `currency` | string | The currency the reimbursee is paid in. |
| `amount_cents` | integer | The report's total, in `currency`. Fees are not included. |
| `maximum_amount_cents` | integer \| null | The most the organization will reimburse, if capped. |
| `submitted_at`, `reimbursement_requested_at`, `reimbursement_approved_at`, `reimbursed_at`, `rejected_at` | string \| null | When the report reached each status. |
| `user_id` | string | The reimbursee. Expandable as `user`. |
| `organization_id` | string \| null | The organization. Expandable as `organization`, but only for callers who can read the organization; a reimbursee who isn't on its team always gets the ID. |
| `reviewer_id` | string \| null | The assigned reviewer. Expandable as `reviewer`. |

## The Expense Object

Beyond the standard fields (`id` is an `rme_…` ID, `object` is always `reimbursement_expense`):

| Field | Type | Description |
|-------|------|-------------|
| `memo` | string \| null | What the expense was for. |
| `description` | string \| null | Longer notes. |
| `category` | string \| null | The transaction category slug, e.g. `travel`. |
| `expense_type` | string | `standard`, `mileage`, or `fee` (added by HCB, never by clients). |
| `amount_cents` | integer | The expense's amount, in `currency`. |
| `currency` | string | The report's currency, except for fees, which are always `USD`. |
| `value` | string | What the amount is computed from, as a decimal string: the amount in whole currency units for a standard expense, miles for a mileage expense. |
| `status` | string | `pending` or `approved`. |
| `approved_at` | string \| null | When it was approved. |
| `report_id` | string | The report. Expandable as `report`. |

---

## Reports

### List Reports

```
GET /api/v4/reimbursement_reports                            # the current user's reports
GET /api/v4/reimbursement_reports?organization_id=org_h1izp  # an organization's reports
GET /api/v4/reimbursement_reports?user_id=usr_a8b2c          # another user's reports (admin:read)
```

Paginated, newest first. Listing an organization's reports requires being able to read the organization. Listing another user's reports requires the `admin:read` scope.

### Create a Report

```
POST /api/v4/reimbursement_reports
{ "reimbursement_report": { "organization_id": "org_h1izp", "name": "Hackathon snacks" } }
```

The report is created for the current user. Optional: `invite_message`, `maximum_amount_cents`. The caller must be on the organization's team, or the organization must have its public reimbursement page enabled.

### Update a Report

```
PATCH /api/v4/reimbursement_reports/:id
{ "reimbursement_report": { "name": "…", "maximum_amount_cents": 5000, "reviewer_id": "usr_…", "organization_id": "org_…" } }
```

All fields are optional. `maximum_amount_cents` and `reviewer_id` need a manager of the organization. Changing `organization_id` needs a manager of the new organization (or the reimbursee, for a report with no organization yet) and resets every expense to `pending`.

### Submit a Report / Return It to Draft

```
POST /api/v4/reimbursement_reports/:id/submit
POST /api/v4/reimbursement_reports/:id/draft
```

Submitting needs a payout method, a receipt, category and amount on every expense, and a total within the report's maximum. If the organization requires a reviewer and the caller isn't a manager, pass `reviewer_id`. Both answer `400 invalid_operation` when the report can't make the change.

### Delete a Report

```
DELETE /api/v4/reimbursement_reports/:id
```

---

## Expenses

### Create an Expense

```
POST /api/v4/reimbursement_expenses
{ "report_id": "rmr_…", "reimbursement_expense": { "memo": "Pizza", "value": "12.50", "category": "food-fun" } }
```

| Param | Description |
|-------|-------------|
| `report_id` | The report to add the expense to. Required. |
| `reimbursement_expense[memo]`, `[description]` | Text. |
| `reimbursement_expense[value]` | A number or numeric string: the amount for a standard expense, miles for mileage. |
| `reimbursement_expense[category]` | A transaction category slug. Mileage defaults to `travel`. |
| `reimbursement_expense[expense_type]` | `standard` (default) or `mileage`. |
| `receipt` | Optional file upload (`multipart/form-data`). If the receipt is rejected, the expense is not created. |

### Update / Delete an Expense

```
PATCH  /api/v4/reimbursement_expenses/:id
DELETE /api/v4/reimbursement_expenses/:id
```

`PATCH` takes the same `reimbursement_expense` fields and optional `receipt` as create. Both are only allowed while the report is a draft, and never on a fee.
