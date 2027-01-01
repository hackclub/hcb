# Payments

Endpoints for paying people: **payments**, and the **payees** (recipients) they go to. They follow the [v4 standards](./standards.md): shallow routes, cursor pagination on lists, `expand` for related objects, and the standard error shape.

Payments replace creating raw transfers (`POST /ach_transfers`, `/checks`, `/wires`) on organizations that have Payments. You say who to pay, how much, and why. HCB picks the kind of transfer from the payee's payout method, collects tax forms when they're needed, and makes the transfer.

An organization has Payments when `GET /api/v4/organizations/:id?expand=payments_enabled` answers `"payments_enabled": true`. Without it, listing or creating payments and payees answers `403`. It is `false` for anyone who couldn't list the organization's payments.

---

## Two Kinds of Payee

| | Who enters the payout details | What happens when you pay them |
|---|---|---|
| **Regular** (`managed: false`) | The recipient | HCB emails them for their payout method, and a tax form if one is needed. The payment waits in `pending_legal_entity` until they're done, then goes out on its own. Later payments don't usually have to wait. |
| **Managed** (`managed: true`) | You, when creating a payment | The transfer is made right away. If a tax form is needed first, the recipient is emailed for it and the payment waits. |

Use a managed payee only when the recipient can't enter their own details. HCB reviews every transfer either way.

---

## Authentication & Scopes

OAuth Bearer tokens as described in [Authentication](./standards.md#authentication). Scopes are only enforced for tokens that also carry `restricted` (see [`scopes.md`](./scopes.md)).

| Action | Endpoint | Required scope | Who |
|--------|----------|----------------|-----|
| List payments | `GET /api/v4/payments?organization_id=org_…` | `payments:read` | The organization's team |
| Show a payment | `GET /api/v4/payments/:id` | `payments:read` | The organization's team |
| Create a payment | `POST /api/v4/payments` | `payments:write` | Managers |
| Cancel a payment | `POST /api/v4/payments/:id/cancel` | `payments:write` | Managers |
| Retry a payment | `POST /api/v4/payments/:id/retry` | `payments:write` | Managers |
| List payees | `GET /api/v4/payees?organization_id=org_…` | `payees:read` | Managers |
| Show a payee | `GET /api/v4/payees/:id` | `payees:read` | The organization's team |
| Create a payee | `POST /api/v4/payees` | `payees:write` | Managers |
| Update a payee | `PATCH /api/v4/payees/:id` | `payees:write` | Managers |
| Archive a payee | `POST /api/v4/payees/:id/archive` | `payees:write` | Managers |

Staff need `admin:read` to read and `admin:write` to do what managers can. A frozen organization can read and cancel payments, but can't create or retry them, or list or create payees.

Payments over the sudo mode threshold (**$500.00**) can't be created or retried through the API, because it has no way to ask for sudo mode. They can be on the web.

For the same reason, while a payment over the threshold is waiting to be sent, the API won't change where it would go: the payee's email, or a managed payee's payout details. Both answer `400 invalid_operation`.

---

## The Payment Object

Beyond the standard [`object_shape`](./standards.md#object-shape) fields (`id` is a `pay_…` ID, `object` is `payment`):

| Field | Type | Description |
|-------|------|-------------|
| `status` | string | See [Statuses](#statuses). |
| `status_text` | string | A label for the status, for display. |
| `amount_cents` | integer | The amount, in the smallest unit of `currency`. Fees are not included. |
| `currency` | string | Always `USD` for now. |
| `purpose` | string | What the payment is for. |
| `classification` | string | `goods`, `general_services` or `attorney_or_medical_services`. Decides whether a tax form is needed. |
| `cancelable` | boolean | Whether the payment can still be canceled. |
| `retryable` | boolean | Whether its last transfer fell through, so that another can be tried. [Retrying](#retry-a-payment) can still be refused. |
| `payout_method` | object \| null | `type` (`ach_transfer`, `check`, `international_wire` or `wise_transfer`) and a `summary` for display: `Account ••••6789` for a bank account, the first address line for a check, the bank and currency for Wise. `null` until there is one. |
| `latest_attempt` | object \| null | The newest transfer made for the payment: `status` (`pending`, `under_review`, `sent`, `successful`, `failed`, `rejected` or `canceled`), `status_text`, `transaction_id` (for [`/transactions`](./standards.md#shallow-routing)), `failed_at` and `created_at`. `null` until there is one. |
| `under_review_at`, `sent_at`, `successful_at`, `rejected_at` | string \| null | When the payment reached each status. |
| `organization_id` | string \| null | Expandable as `organization`. `null` if it was deleted. |
| `payee_id` | string | Expandable as `payee`. |
| `creator_id` | string | Who submitted the payment. Expandable as `creator`. |

### Statuses

| `status` | `status_text` | Meaning |
|----------|---------------|---------|
| `pending_legal_entity` | Awaiting recipient | Waiting on the recipient's payout method or tax form, or on a retry. |
| `under_review` | Processing | HCB is reviewing the transfer. |
| `sent` | Sent | The transfer is on its way. |
| `successful` | Successful | The money arrived. |
| `rejected` | Rejected | HCB rejected the payment. |
| `canceled` | Canceled | Someone on the team canceled it. |

A transfer can fail after it's made, and can bounce after it's sent. The payment is then `sent`, `latest_attempt.status` is `failed`, and `retryable` is `true`. HCB can also turn down one transfer without rejecting the payment: the payment goes back to `pending_legal_entity`, with a `rejected` `latest_attempt`, and is `retryable` too.

`payout_method.summary` is `null` when the recipient entered the payout details themselves and you are neither on the organization's own team nor staff. The team of a parent organization sees the `type` only. Details the organization entered for a managed payee are always summarized.

## The Payee Object

Beyond the standard fields (`id` is a `pye_…` ID, `object` is `payee`):

| Field | Type | Description |
|-------|------|-------------|
| `name` | string | The name the organization gave them. It needn't be their legal name, and transparent organizations show it publicly. |
| `email` | string | Where HCB emails them. |
| `managed` | boolean | Whether the organization enters their payout details. See [Two Kinds of Payee](#two-kinds-of-payee). |
| `entity_type` | string \| null | `person`, `business` (unincorporated) or `corporation`. Managed payees only. |
| `payout_method` | object \| null | The saved payout method, in the same shape as on a payment. Managed payees only; `null` for everyone else, and until one is saved. |
| `archived_at` | string \| null | When the payee was archived. |
| `organization_id` | string \| null | Expandable as `organization`. |

---

## Payments

### List Payments

```
GET /api/v4/payments?organization_id=org_h1izp
GET /api/v4/payments?organization_id=org_h1izp&status=pending_legal_entity,under_review
GET /api/v4/payments?organization_id=org_h1izp&payee_id=pye_a8b2c&expand=payee
```

Paginated, newest first. `status` takes one or more statuses separated by commas. Transfers that weren't made through Payments aren't listed.

The `after` cursor keeps working when its payment has since left the `status` you're filtering by. A negative `limit` answers `400`.

### Create a Payment

Send `multipart/form-data`, since a receipt or invoice is required.

```
POST /api/v4/payments
```

| Param | Description |
|-------|-------------|
| `organization_id` | The organization paying. Required. |
| `payment[payee_id]` | One of the organization's payees that isn't archived. Required. |
| `payment[amount_cents]` | The amount, as a whole number of US cents, up to `50000`. `12.50` is an error, not 12 cents. Required. |
| `payment[purpose]` | What the payment is for. Required. |
| `payment[file]` | The receipt or invoice. Required. Send `payment[file][]` for more than one. |
| `payment[classification]` | `general_services` (default), `goods` or `attorney_or_medical_services`. |
| `payment[payout_method][…]` | A managed payee's payout details, below. Required if they have none saved. |

Payout details are saved on the payee and used from then on, including for payments to them that are still waiting on a transfer. That is why they can't be sent while one of those payments is over $500.00. Leave `payout_method` out to keep the ones already saved: the masked values in a `summary` (`••••6789`) aren't accepted back. Sending it for a payee who isn't managed is an error.

| `payment[payout_method][type]` | Other fields, also in `payment[payout_method][…]` |
|--------|--------|
| `ach_transfer` | `routing_number`, `account_number` |
| `check` | `address_line1`, `address_line2`, `address_city`, `address_state`, `address_postal_code` (US addresses only) |
| `international_wire` | `recipient_name`, `recipient_country` (two letters, like `DE`), `account_number`, `bic_code`, the address fields above, and the fields the recipient's country needs |
| `wise_transfer` | `currency`, `recipient_country`, `recipient_birthday` (`MM/DD/YYYY`), `account_holder`, the address fields above, and the fields the currency needs |

The fields a country or currency needs are the ones the web form asks for, under the same names. They are listed by `information_required_for` in [`has_wire_recipient.rb`](../../app/models/concerns/has_wire_recipient.rb) (by country) and [`has_wise_recipient.rb`](../../app/models/concerns/has_wise_recipient.rb) (by currency). Details that fail a check answer `400`, with a message for each problem. Not every field is checked, so a `201` doesn't mean the details are complete: HCB reviews every transfer before it goes out, and rejects one it can't send.

Answers `201` with the payment. To a managed payee who doesn't need a tax form it's already `under_review`, or still `pending_legal_entity` with a `failed` `latest_attempt` if the transfer couldn't be made.

There are no idempotency keys yet. If a request times out, list the payee's payments before sending it again.

### Cancel a Payment

```
POST /api/v4/payments/:id/cancel
```

Also cancels the transfer. Answers `400 invalid_operation` unless the payment is `cancelable`.

### Retry a Payment

```
POST /api/v4/payments/:id/retry
```

Makes another transfer, to the payee's current payout method. For when the last one failed.

Answers `400` when the payment isn't `retryable`, is over $500.00, or has a recipient who can't be paid any more (they now owe a tax form, or have no usable payout method). Answers `403` on a frozen organization.

---

## Payees

### List Payees

```
GET /api/v4/payees?organization_id=org_h1izp
GET /api/v4/payees?organization_id=org_h1izp&q=orph                      # search names and emails
GET /api/v4/payees?organization_id=org_h1izp&email=orpheus@hackclub.com  # exact email
```

Paginated, newest first, without archived payees. Before creating a payee, look their email up and offer the match instead: duplicates are allowed, but a recipient would have to onboard again.

### Create a Payee

```
POST /api/v4/payees
{ "organization_id": "org_h1izp", "payee": { "name": "Orpheus", "email": "orpheus@hackclub.com" } }
```

`name` and `email` are required. For a managed payee, add `managed` and an `entity_type` (`person`, `business` or `corporation`) inside `payee`:

```
{ "organization_id": "org_h1izp", "payee": { "name": "Orpheus", "email": "orpheus@hackclub.com", "managed": true, "entity_type": "person" } }
```

HCB doesn't email the payee until they're paid.

### Update a Payee

```
PATCH /api/v4/payees/:id
{ "payee": { "name": "Orpheus", "email": "orpheus@hackclub.com" } }
```

Send either or both. The email can't change once the recipient is involved: for a regular payee that is when they choose the legal entity they're paid as, and for a managed one when they link their own for tax forms.

Changing the email sends the emails for their waiting payments again, to the new address, so it is refused while one of those payments is over $500.00. If the payee is a contractor who hasn't signed their agreement yet, it is reissued to the new address, and you have to sign it again on the web.

### Archive a Payee

```
POST /api/v4/payees/:id/archive
```

Hides them from the list and from new payments. Their past payments stay.

---

## Moving From Raw Transfers

| Before | Now |
|--------|-----|
| `POST /ach_transfers` | `POST /payees` with `managed: true`, then `POST /payments` with an `ach_transfer` `payout_method` |
| `POST /checks` | The same, with a `check` |
| `POST /wires` | The same, with an `international_wire` |
| Typing in a recipient's bank details | `POST /payees` without `managed`, then `POST /payments`: the recipient enters their own |
| Paying someone again | `GET /payees` to find them, then `POST /payments` with their `payee_id` |
| `recipient_name`, `recipient_email` | `payee[name]`, `payee[email]` |
| `payment_for`, `memo` | `payment[purpose]` |
| A check's `address_zip` | `address_postal_code` |
| `send_email_notification` | Gone. HCB emails the recipient about payments |
| A transfer's ID | `latest_attempt.transaction_id` on the payment |

Scheduled ACH transfers (`scheduled_on`) and wires in other currencies have no equivalent.
