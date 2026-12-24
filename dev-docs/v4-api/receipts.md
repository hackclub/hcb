# Managing Receipts with the v4 API

A reference for **receipts** in the HCB v4 API. It covers what a receipt is and the endpoints specific to receipts.

> This guide only documents what is **receipt-specific**. For everything general (authentication & OAuth, object shape (`id`/`object`/`created_at`), pagination, error responses, rate limits) see [`standards.md`](./standards.md). For the scope model, see [`scopes.md`](./scopes.md).

> **Building an automated receipt-upload agent?** See [`../for-agents/receipt-upload.md`](../for-agents/receipt-upload.md) for the workflow, matching heuristics, and behavioral rules. This file is the API reference that playbook links into. At minimum an agent needs the base URL `https://hcb.hackclub.com/api/v4` and an `Authorization: Bearer hcb_<token>` header on every request.

---

## What Is a Receipt?

A **receipt** is an uploaded file (image, PDF, or CSV) documenting a transaction. It is a polymorphic attachment to a "receiptable" (usually a **transaction**, sometimes a reimbursement expense), or it can be **unattached**, sitting in the user's **Receipt Bin** awaiting a match. On upload, HCB asynchronously runs text extraction and suggests pairings between receipts in the Receipt Bin and transactions missing one.

| | |
|---|---|
| Public ID prefix | `rct` (e.g. `rct_a1b2c3`) |
| API `object` value | `receipt` |
| Accepted file types | `image/*`, `application/pdf`, `text/csv` |
| Max file size | 50 MB |

> A "transaction" in v4 is an `HcbCode`, public-ID prefix `txn`. `transaction_id` means a `txn_…` ID.

### The Receipt Bin

The **Receipt Bin** is a per-user holding area for receipts that aren't attached to any transaction yet. A user adds a receipt to their Receipt Bin when they have the document but haven't matched it to a transaction; HCB then suggests pairings so it can later be attached to the right one. Each user has their own Receipt Bin, and only that user can see or manage its contents. A receipt leaves the Receipt Bin once it's attached to a transaction. Via the API, a receipt lands in the Receipt Bin whenever it's uploaded **without** a `transaction_id`.

### The Receipt Object

Beyond the standard [`object_shape`](./standards.md#object-shape) fields (`id`, `object`, `created_at`):

| Field | Type | Description |
|-------|------|-------------|
| `url` | string | URL to the original uploaded file. |
| `preview_url` | string \| null | URL to a generated image preview. For CSV uploads, this is an image of the first rows of the file. `null` for files with no preview or if preview generation fails. |
| `filename` | string | Original filename. |
| `uploader` | object \| null | The `user` who uploaded it, or `null`. |
| `suggested_transaction_id` | string \| null | The `txn_…` ID HCB thinks a receipt in the Receipt Bin belongs to. Only set when listing the Receipt Bin and after ignoring a suggestion; `null` when there is no suggestion. With `expand=suggested_transaction`, this is replaced by `suggested_transaction`, the full transaction. |

---

## Authentication & Scopes

OAuth Bearer tokens as described in [Authentication](./standards.md#authentication). Scopes are only enforced for tokens that also carry `restricted` (see [`scopes.md`](./scopes.md)). Always use a `restricted` token for least privilege: without `restricted`, none of the per-action scopes below are enforced and the token keeps full legacy access to the API.

| Action | Endpoint | Required scope |
|--------|----------|----------------|
| List receipts | `GET /api/v4/receipts` | `receipts:read` |
| Upload a receipt | `POST /api/v4/receipts` | `receipts:write` |
| Attach a receipt in the Receipt Bin to a transaction | `PATCH /api/v4/receipts/:id` | `receipts:write` |
| Ignore a suggested transaction | `POST /api/v4/receipts/:id/ignore_suggestion` | `receipts:write` |
| Delete a receipt | `DELETE /api/v4/receipts/:id` | `receipts:write` |
| Mark a transaction no/lost receipt | `POST /api/v4/transactions/:id/mark_no_receipt` | `receipts:write` |
| Read transactions | `GET /api/v4/transactions/...` | `ledgers:read` |
| Find transactions missing a receipt | `GET /api/v4/user/transactions/missing_receipt` | `ledgers:read` |

> ⚠️ **`receipts:write` is broad.** A single `receipts:write` scope authorizes uploading, attaching, **and** deleting receipts **and** marking transactions as no/lost receipt. The scope does not distinguish them.

> A `restricted` token is **deny-by-default**: it can only reach actions that declare a scope it holds. Scopes gate the token; [policies](#delete-a-receipt) gate the user. Both must pass.

---

## Endpoints

The receipt CRUD routes documented here are [shallow and top-level](./standards.md#shallow-routing). (A nested `GET /organizations/:id/transactions/:transaction_id/receipts` also exists, but prefer the shallow `GET /receipts?transaction_id=…` below.)

### Create a Receipt

```
POST /api/v4/receipts
```

**Required scope:** `receipts:write`

This is the one endpoint that uses **`multipart/form-data`** rather than JSON, because a binary file can't be JSON-encoded.

| Param | Required | Description |
|-------|----------|-------------|
| `file` | yes | The receipt file (`image/*`, `application/pdf`, `text/csv`, ≤ 50 MB). |
| `transaction_id` | strongly recommended | A `txn_…` ID. Attaches the receipt to that transaction (user must pass `ReceiptablePolicy#upload?`, i.e. member+ on the org). **If omitted, the receipt goes to the [Receipt Bin](#the-receipt-bin)**, and can be [attached to a transaction](#attach-a-receipt-in-the-receipt-bin-to-a-transaction) later. |

```bash
# Attach to a transaction
curl -X POST https://hcb.hackclub.com/api/v4/receipts \
  -H "Authorization: Bearer hcb_<token>" \
  -F "transaction_id=txn_abc123" -F "file=@receipt.pdf"
```

Returns `201` with the [receipt object](#the-receipt-object). The upload is recorded as an `api` upload server-side (this is not part of the returned object); extraction and pairing run async after the response.

> Uploads aren't deduped, and an upload can hit the [30-second timeout and size limits](./standards.md#request-size--timeouts). If one times out you can't tell whether it landed, so check with `GET /receipts?transaction_id=…` before re-uploading.

### List Receipts

```
GET /api/v4/receipts                          # the current user's Receipt Bin (unattached)
GET /api/v4/receipts?transaction_id=txn_abc   # receipts attached to a transaction
```

**Required scope:** `receipts:read`

Returns an array of [receipt objects](#the-receipt-object).

**Expandable:** `suggested_transaction` (Receipt Bin only). A `restricted` token also needs `ledgers:read` to expand it. Suggestions are found in the background after an upload, so a new receipt may not have one for a few seconds.

### Attach a Receipt in the Receipt Bin to a Transaction

```
PATCH /api/v4/receipts/:id     # :id is an rct_… ID
```

**Required scope:** `receipts:write`

| Param | Required | Description |
|-------|----------|-------------|
| `transaction_id` | yes | The `txn_…` ID to attach the receipt to. It doesn't have to be the suggested one. |

The receipt must be in the user's own Receipt Bin (`ReceiptPolicy#link?`), and the user must be able to add receipts to the transaction (`ReceiptablePolicy#link?`). Otherwise it returns `403`, including when the receipt is already attached to a transaction. Returns the [receipt object](#the-receipt-object).

### Ignore a Suggested Transaction

```
POST /api/v4/receipts/:id/ignore_suggestion     # :id is an rct_… ID
```

**Required scope:** `receipts:write`

| Param | Required | Description |
|-------|----------|-------------|
| `transaction_id` | yes | The suggested `txn_…` ID to dismiss. |

HCB won't suggest that transaction for this receipt again. Returns the [receipt object](#the-receipt-object) with the next suggestion, if there is one. After two ignored suggestions, HCB stops suggesting transactions for the receipt. Returns `404` if the transaction isn't an open suggestion for the receipt.

### Delete a Receipt

```
DELETE /api/v4/receipts/:id     # :id is an rct_… ID
```

**Required scope:** `receipts:write`

Governed by `ReceiptPolicy#destroy?`: receipts in the Receipt Bin can be deleted only by the uploader; transaction receipts require member+ on the org (and unlocked); reimbursement-expense receipts require the report owner or org manager (and unlocked); admins always. Returns `{ "message": "Receipt successfully deleted" }`.

### Find Transactions Missing a Receipt

```
GET /api/v4/user/transactions/missing_receipt
```

**Required scope:** `ledgers:read`

Returns the authenticated user's transactions (card charges on their own Stripe cards) still missing a receipt, newest first, [paginated](./standards.md#pagination). This is scoped to the user's own card charges, not every transaction in their organizations. To find all of an organization's transactions missing a receipt, `GET /api/v4/organizations/:id/transactions?filters[missing_receipts]=true` does the same per organization.

### Mark a Transaction as No / Lost Receipt

```
POST /api/v4/transactions/:id/mark_no_receipt    # :id is a txn_… ID
```

**Required scope:** `receipts:write`

Removes the transaction from the missing-receipt list when no receipt exists. Requires `ReceiptablePolicy#mark_no_or_lost?` (member+). Returns `{ "message": "Transaction marked as no/lost receipt" }`.

> An automated agent must never call this without explicit, per-transaction human authorization. See the playbook's [Guardrails](../for-agents/receipt-upload.md#guardrails).

---

## Interpreting a `403`

The two authorization layers fail the **same way**. A scope failure (the token lacks the required scope, or a `restricted` token hit an action with no scope declaration) and a policy failure (this user may not touch this record) are both rescued as `Authz::NotAuthorized`, which renders an identical body:

```json
{ "error": "not_authorized" }
```

with status `403`. **You cannot tell the two apart from the response.** Disambiguate by construction: request the right scopes up front, so any `403` on a call your scopes cover points to a token misconfiguration rather than a per-record permission failure. (For the agent workflow's handling of this, see the playbook's [Guardrails](../for-agents/receipt-upload.md#guardrails).)

Error bodies a receipt integration will encounter (full taxonomy in [`standards.md`](./standards.md#error-responses)):

| Status | Body `error` | Meaning |
|--------|--------------|---------|
| `401` | `invalid_auth` | Token missing, expired, or invalid. Re-authenticate. |
| `403` | `not_authorized` | Missing scope **or** user not permitted for this record (indistinguishable). |
| `404` | `resource_not_found` | No record for the `rct_…` or `txn_…` id you passed. Pass ids obtained from the API (a `txn_…` from the transactions API, an `rct_…` from a receipt listing). |
| `400` | `invalid_record` / `invalid_operation` | Bad params (e.g. unsupported file type, missing `file`). |
