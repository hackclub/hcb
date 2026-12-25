# HCB Admin MCP MVP log

Running decision log · [MVP branch](https://github.com/hackclub/hcb/tree/devin/1798057436-admin-mcp-mvp) · [Draft PR](https://github.com/hackclub/hcb/pull/16853)

This prototype tests whether one interface can support review, triage, investigation, and ad-hoc reporting while leaving consequential decisions in HCB. It does not claim dashboard parity or production readiness.

## The Approach

- **Curated reads.** `list_records` scans a page of summaries, `get_record` bundles decision context in one call, and `triage_queue` brings together pending work. Serialized records link to HCB, mark user-generated content as untrusted, and label supported sensitive fields without exposing the values.
- **Read-only SQL.** `list_sql_schema` and `query_sql` cover exploratory, Blazer-style work on a curated schema. `pg_query` parses a single SELECT; the server checks references, projects allowed columns, and executes it in a read-only transaction with a five-second statement timeout. SQL requires an unscoped staff connection that is not pretending to be a regular user.
- **HCB owns decisions.** The bearer-token MCP endpoint is `/admin/mcp`, separate from customer `/mcp`. Review takes place in signed-in HCB at `/admin/mcp/approvals/:id`. Connection owners configure scope and action permissions, disconnect agents, and undo eligible actions at `/admin/mcp/settings`. Batches are idempotent; risk labels, action audits, tool-call logs, and capability-gap reports make the workflow inspectable.

**Alternatives.** SQL alone is strong for totals and one-off investigations, but a query cannot by itself supply dashboard authorization, consistent decision context, or workflow semantics. Wrapping the dashboard/API one endpoint at a time offers familiar boundaries, but turns reviews into chains of calls and doesn't meet the need for ad-hoc questions. Extending customer `/mcp` would reuse its transport but mix the staff and customer authentication, policy, and tool surfaces. The hybrid reuses the transport and existing policies without mixing those surfaces: use curated reads to make a decision, SQL to explore, and a human HCB session to approve.

## Iteration 1 — decision log (backfilled)

This chronology is reconstructed from the implementation, checks, and handoffs; the original self-grade remains below so it can be compared with the independent results.

1. **Started with identity and approvals, not a tool catalogue.** Established separate agent connections, revocation, and decision records first. A Rails user duplicate would lose the identity needed for associations and policies. Reloading the same user into a read-only instance let a connection pretend without persisting a user change.
2. **Dropped the idea of using one read surface for everything.** Curated reads gave us a dashboard review in one call; SQL answered questions whose shape we did not know in advance. We did not try to make SQL duplicate dashboard record permissions. A runner aggregate initially looked fine, but transactional request coverage failed; the isolated read-only connection fixed that test path.
3. **Changed what provider success meant.** Test/dev credentials did not support confirming real sends or card freezes. Instead of representing them as completed, the action workflow records deferral and refuses to advance dependent items as though the provider operation succeeded.
4. **Kept the handoff checks separate from regression tests.** The one- and 20-record transfer probe measured one and 21 calls respectively, but that was not a comprehensive dashboard comparison. No independent new reviewer or fresh agent ran the other handoff checks. Herb caught two unqualified partial paths that Ruby lint did not; commit `860776175` fixed those. The remaining RWX job output was inaccessible, so we did not claim CI was green or push a speculative fix.

### Independent Iteration 1 results

Three graders reviewed the live server. The reported below-A grades were **R1 C, R4 C, R5 C, R6 B, R7 C, content labeling B; A1 D, A2 B, A6 B, A8 C, A9 B, A11 B, A12 B, A13 C, A15 B; W1 C, W2 B, L2 C, L4 D; core jobs B/B/B/C**. These are not the self-grades below. The full grader attachment returned HTTP 401 from this environment; the log uses the grades supplied in the handoff and does not infer missing evidence or grades.

| Challenge | What we learned and changed |
| --- | --- |
| Dashboard roles vs. API roles | `ApplicationPolicy#staff?` uses API scopes rather than honoring the dashboard's pretend flag when an `Authz::ApiAccess` context is passed. Admin MCP uses `Authz.for(effective_user)` with `api: nil` (the default). The connection override loads a separate, read-only `User` instance, sets the pretend flag in memory, and keeps the same ID and associations without persisting the override. Using `dup` would lose the record identity. |
| SQL vs. record authorization | HCB's record and field decisions are not PostgreSQL row policies. Rather than attempt to rewrite every SQL query into policy-scoped SQL, both SQL tools fail closed when pretend mode or explicit record scopes apply. The curated read tools remain available and apply HCB policies and connection scopes. |
| SQL transaction isolation | A bare aggregate worked from a Rails runner but failed through the transactional request spec: Rails' pinned test connection could be returned from another pool checkout. The read-only transaction and local search path belonged on a genuinely separate connection when the current one was already in a transaction. The request specs exercise that path and the aggregate path. |
| Sensitive fields vs. credentials | User-profile and banking fields are not interchangeable with authentication data. `AdminMcp::Redactor` rejects credentials; `AdminMcp::SensitiveFields` explicitly maps which supported sensitive fields have an approval path and which policy applies. `get_sensitive_data` checks the approved request, connection, record, and field visibility again; the audit records who approved and which fields were disclosed, not their values. |
| Reviewed actions vs. live records | The queue stores a human-readable summary and reviewed facts. Execution resolves the records again, reauthorizes the requester and reviewer, and checks relevant preconditions. Each item gets its own savepoint, so a failed step neither pretends it ran nor unwinds independent completed work. |
| External providers in a local MVP | Placeholder Column and Stripe keys aren't adequate for a real send or freeze. Those requests can record a **deferred** provider outcome without changing the provider state; dependent items do not run as if the provider operation succeeded. Live provider execution wasn't exercised. Repayment splits go to the dashboard; the MVP doesn't approve non-USD reimbursements. |
| Test setup and useful failures | Existing OAuth views required the JS/CSS build. A fresh local test database avoided re-labeling a pre-existing `bank_test` database whose Rails environment metadata said `development`. A request assertion that printed the JSON-RPC error shape exposed a failure masked by a missing `result`. |

## Assumptions

- Money movement at **$1,000 or more** and ACH approval are high risk. Other money movement, organization creation, card freezes, rejections, and a user's first approval of an action type are elevated. The batch takes its highest item risk. The threshold is an MVP convention, not a new HCB policy.
- The candidate internal-reversible set is adding, editing, and deleting internal comments and adding/removing transaction tags. HCB, not the agent, decides the classification. Existing comment delivery behavior and restoration of related artifacts need a separate review before treating the whole set as fully internal and reversible.
- Any active record scope or pretend mode disables SQL rather than attempting to express dashboard rules in SQL. Per-response caps are pagination, not aggregate access quotas.
- Connection scopes cover event, card-grant, and user IDs. Approvals refer to existing records and fixed parameters; dependencies determine order and skip behavior, not variable substitution from earlier results.
- Use local data and synthetic fixtures for the MVP. Successful request specs do not certify real transfers, provider behavior, or compatibility with every MCP client.

## Self-Grade (Iteration 1)

Evidence shorthand: [Endpoint](../spec/requests/admin_mcp/endpoint_spec.rb), [Reads](../spec/requests/admin_mcp/read_and_sql_spec.rb), [Actions](../spec/requests/admin_mcp/actions_and_approvals_spec.rb), [Context](../app/services/admin_mcp/context.rb), [Serializer](../app/services/admin_mcp/record_serializer.rb), [SQL](../app/services/admin_mcp/sql_reader.rb), [Registry](../app/services/admin_mcp/action_registry.rb), [Batches](../app/services/admin_mcp/action_batch.rb), [Approval page](../app/views/admin_mcp/approvals/show.html.erb), [Settings](../app/views/admin_mcp/settings/index.html.erb).

| ID | Grade | Evidence and remaining gaps |
| --- | --- | --- |
| R1 | Partly Met | [Records](../app/services/admin_mcp/records.rb) supports eight types; the Serializer and Reads cover selected dashboard fields, not every record or attribute. |
| R2 | Met | [Redactor specs](../spec/services/admin_mcp/redactor_spec.rb) verify credential exclusion; Reads tests rejection in SQL and approval requests. Record and SQL schemas expose explicit field selections. |
| R3 | Partly Met | Context, Registry, Endpoint, and Actions exercise current staff and pretend roles, per-record policy, and review permission. Role parity across all supported surfaces hasn't been audited; the event team-view rule is stricter than public dashboard show. |
| R4 | Partly Met | SQL and Reads demonstrate an aggregate and reject non-reporting SQL. The curated schema does not cover the full Blazer workload, including mobile usage, receipt completeness, and state-change history. |
| R5 | Not Met | SQL reads current data on demand, but there's no live dashboard or refresh/subscription integration. |
| R6 | Partly Met | Context, Settings, Endpoint, and Actions cover owner settings, scope, and stricter-only policies. Scope types are limited; there is no contract scope. |
| R7 | Partly Met | [SensitiveFields](../app/services/admin_mcp/sensitive_fields.rb), Reads, and Actions prove hidden markers, web approval, and audited disclosure without storing values. Only selected bank, profile, and event address fields are mapped; the approval flow can accept another authorized reviewer rather than requiring the connection owner specifically. |
| R8 | Met | Context plus Endpoint and Reads exercise both user and connection flags, ordinary member visibility, hidden other organizations, and denied SQL, without persisting a connection-only override. |
| C1 | Met | Serializer and Reads show both sides of an internal transfer, their descriptions, balances and activity, past transfers, and comment provenance. ACH detail includes masked bank data. |
| C2 | Met | Reads and the handoff probe show one detail call for a transfer and both organizations, without follow-up calls for linked context. |
| C3 | Met | Reads tests paged summaries. The probe used one scan and 20 detail calls for 20 transfers. |
| C4 | Partly Met | Serializer caps transactions, comments, and transfer history, but some detail lists have no dedicated continuation or explicit cutoff notice. |
| C5 | Partly Met | Reads verifies dashboard links and list continuation; SQL offers query pagination guidance. SQL rows don't carry dashboard links automatically, and some nested cutoffs are not explained. |
| A1 | Partly Met | Registry is a named subset of dashboard mutations; repayment splits and non-USD reimbursement approval are not supported. |
| A2 | Partly Met | Registry, Context, and Actions prove stricter-only settings and approval for money movement. The comment path uses HCB's existing comment workflow; notification and complete restoration behavior are not certified for all targets. |
| A3 | Partly Met | Batches authorizes a signed-in reviewer by the action policy; Actions tests a different authorized reviewer and an unauthorized viewer. Full dashboard-role parity for all actions has not been tested. |
| A4 | Met | Registry snapshots target facts and formats amount and recipient. Actions checks the exact amount, source, and destination for a submitted transfer. |
| A5 | Met | Batches requires and persists a reason; Approval page and Actions show the escaped claim in a section separate from HCB facts. |
| A6 | Partly Met | Approval page shows age and live state; Actions checks MCP comment and tag provenance. Live context and provenance do not cover every related record or every edit. |
| A7 | Met | Batches and Actions show an ordered list and one approval for several independent actions. |
| A8 | Partly Met | An earlier position can be required and is linked in Approval page; Actions tests the dependency. A later step cannot yet bind to an earlier step's newly created record. |
| A9 | Met | Registry gives deterministic risk levels/reasons; Batches aggregates them and Actions checks the elevated banner. |
| A10 | Met | Registry and Batches re-check policy, facts, and model preconditions. Actions verifies failed, skipped, and independently succeeded items with a partially failed batch. |
| A11 | Met | Approval page provides approve/reject, no mutation of reviewed fields. Registry rejects execution when reviewed facts change; Actions tests rejection and its reason. |
| A12 | Met | [Status tool](../app/services/admin_mcp/tools/get_request_status.rb) returns connection-owned batch and item status, errors and outcome; Actions tests both lookup keys and rejection reason. |
| A13 | Partly Met | Registry and Actions verify actor/approver, before/after state, and approval flags in the audit. Settings lists actions but doesn't render the full before/after and reviewer detail yet. |
| A14 | Met | [Connection specs](../spec/models/admin_mcp/connection_spec.rb) and Actions check revocation, canceled pending items, and denial of subsequent token use. |
| A15 | Met | Registry denies account-access mutations and refuses unknown action names; Actions tests the prohibited request with a new and an existing idempotency key. |
| A16 | Partly Met | Settings and Actions exercise one-click undo for added, edited and deleted comments and an added tag; Registry also implements undo for tag removal. Undo avoids overwriting later edits, and restoration of all associated comment artifacts hasn't been verified. |
| A17 | Met | Batches serializes request creation per connection, with a unique DB key; Actions retries the same key and checks that only one batch and one effect exist. |
| W1 | Partly Met | Endpoint verifies stateless Streamable HTTP initialization, discovery, and calls. A client must support a configured bearer header; Claude chat, Claude Code, and other clients were not individually exercised. |
| W2 | Met | Approval page uses HCB web-session authorization independently of MCP. Actions opens the URL and approves/rejects without the agent client. |
| L1 | Met | [Base tool](../app/services/admin_mcp/base_tool.rb), Endpoint, and Settings show redacted calls with action, status, time, and optional client sequence ID. |
| L2 | Partly Met | Base tool records errors and duration; sequence IDs and idempotency keys let an operator spot chains or retries. No automatic friction or abandonment report exists. |
| L3 | Met | [Capability-gap tool](../app/services/admin_mcp/tools/report_capability_gap.rb) and Actions verify goal, missing capability, workaround, and sequence metadata. |
| L4 | Not Met | Settings shows recent logs, but there is no agent-facing improvement workflow or human-reviewed change loop driven by those logs. |

### Five handoff checks

| Check | Result |
| --- | --- |
| 1. Sample a dashboard record; repeat while pretending | A seeded random choice from 20 fixture transfers returned a dashboard-linked summary and both organizations' decision context. Reads separately verifies hidden ACH bank fields and that a pretending connection sees only its member organization and cannot read SQL. No field-by-field comparison against a randomly chosen page across the entire dashboard was performed. **Partial.** |
| 2. Review one record, then 20; count calls | A local request probe counted **1** `get_record` for one transfer and **21** calls for 20 transfers (one scan plus 20 details), with **0** calls for linked records. **Passed for transfers.** |
| 3. Identify user-generated content | The probe and Reads check names such as `memo`, `comments`, and nested organizations in `_untrusted_content_fields`. Actions verifies that HTML in an agent claim is shown as text. **Passed for sampled fields.** |
| 4. Give the standalone page to someone new | Request specs confirm separate claim and facts sections, amount and recipient, a risk banner, and dependency links. No new human reviewer or visual walkthrough was used, so the comprehension test is **not run**. |
| 5. Give logs to a fresh agent | Telemetry specs verify that a sequence links goal, gap, and workaround. An example improvement to test is a CSV export after a reported export gap and an attempted SQL workaround. A fresh agent did not analyze the logs, so the independent check is **not run**. |

The Admin MCP suites reported **35 examples, 0 failures**. The same suites plus the customer MCP regression reported **194 examples, 0 failures**. The separate call-count probe passed with **1 example, 0 failures**. Changed-file and repository-wide RuboCop and repository ERB lint reported no offenses/errors.

## Iteration 2A — reads, reporting, and dashboards

Three graders reviewed the live Iteration 1 server. This pass addresses the supplied read, SQL, live-dashboard, scope, sensitive-field, and context grades. The original self-grade above is historical; the following table records what changed and what still needs independent regrading.

| Area | Iteration 1 independent grade | Iteration 2A self-grade and evidence |
| --- | --- | --- |
| R1 | C | **Partly Met.** [Records](../app/services/admin_mcp/records.rb) adds invoices, applications, receipts, contracts, legacy checks, and tax forms. Dashboard record links are absolute, and transparent organizations use the dashboard show policy. Receipts and some contracts link to a relevant dashboard list where HCB has no suitable individual show page. This is not complete field parity. |
| R4 | C | **Partly Met.** [SQL Reader](../app/services/admin_mcp/sql_reader.rb) supports scalar/row `IN`, receipt completeness, audit event metadata, and mobile application usage. Canonical credential table names remain blocked; use `session_activity`, `api_authorizations`, and `oauth_application_metadata` for the projected reporting data. Audit payloads, secrets, raw receipt text, and sensitive profile and tax values are not projected. Complete Blazer parity was not checked. |
| R5 | C | **Partly Met.** [Resources](../app/services/admin_mcp/resources.rb) publishes fresh JSON snapshots on each `resources/read`: `hcb://triage`, `hcb://metrics/summary`, and `hcb://events/{id}`. The client must request a refresh; there are no push updates or embedded dashboard UI. |
| R6 | B | **Met for the implemented scopes.** [Context](../app/services/admin_mcp/context.rb) enforces explicit contract IDs in addition to event, card-grant, and user scope rules. SQL remains unavailable to scoped connections; dashboard resources apply the same policies as the tools. |
| R7 | C | **Partly Met.** [Sensitive fields](../app/services/admin_mcp/sensitive_fields.rb) adds policy- and approval-gated billing, street and tax-form address data, profile email, and card-grant recipient email. Full tax IDs/TINs are not stored as retrievable values in `Tax::Form`; hashes and signing links are never returned, and a hidden TIN marker does not offer approval for a value that cannot be retrieved. |
| Untrusted content | B | **Partly Met.** [Serializer](../app/services/admin_mcp/record_serializer.rb) labels newly returned text and nested context. SQL returns `_untrusted_content_columns` and conservatively labels all outputs when a query references an untrusted source column, so aliases and expressions do not discard the warning. |
| Core jobs | B / B / B / C | **Partly Met.** [Read request specs](../spec/requests/admin_mcp/read_and_sql_spec.rb) exercise a transfer review with dated activity for both organizations, expanded grant context, balanced triage, and reporting. The one-record and 20-record call counts from Iteration 1 have not been rerun for this server version. |

The implementation uses round-robin triage so a large transfer backlog does not displace applications, outstanding legacy checks, or reimbursements. Public organization pages stay public, but linked records and any staff-only audit context still need their own permissions. Existing check processing, expanded action coverage, and telemetry analysis are outside this read-focused pass.

**What changed during the pass.** We chose metadata projections rather than adding raw credential-table names to the SQL surface. Expanding event access to match the dashboard exposed an incorrect test assumption: the supposedly hidden fixture was public. We made that fixture private and tested public visibility separately. We kept resource reads as refreshable snapshots, not subscriptions; no push delivery was verified.

An example mobile-usage query, matching the application's metric definition without querying the credential relation directly:

```sql
SELECT COUNT(DISTINCT a.user_id) AS mobile_users
FROM api_authorizations a
JOIN oauth_application_metadata app ON a.application_id = app.id
WHERE app.name = 'HCB Mobile'
```

## Iteration 2B — action coverage and approval review

| Requirement | Iteration 1 independent grade | Iteration 2B self-grade |
| --- | --- | --- |
| A1 — Action coverage | D | **Partly Met.** The registry adds approval-only organization visibility, invitations and removal, card and application actions, wires, public messages, and transfer limits. Archiving maps to dashboard hiding. User card actions use receipt-locking rules and a 24-hour unlock exception, not a permanent manual lock. External provider execution is unverified. |
| A2 — Autonomous actions | B | **Met locally.** MCP-created internal comments skip the comment mail callback, and edits do not enqueue notification mail. |
| A6 — Live context | B | **Met locally.** Reviews show authorized live state for both disbursement organizations, distinguish MCP edits from MCP-created comments, and say whether a transfer is created for review or released. |
| A8 — Dependencies | C | **Partly Met.** A batch can use an earlier organization's ID for supported organization inputs. A newly created organization is financially frozen by default in HCB, so the funding step cannot succeed until the organization is eligible. The batch preserves that safeguard rather than silently unfreezing it. |
| A9 — Risk | B | **Met locally.** The approval page uses the reviewer's history, three visual treatments, and a server-enforced confirmation for high risk. Visual rendering has not been independently checked. |
| A11 — Approval integrity | B | **Met locally.** Approval rejects unrecognized request fields instead of accepting or silently ignoring mutation parameters. |
| A12 — Request status | B | **Met locally.** Pending batches and their items explain whether HCB policy, connection policy, or the batch review is holding them. |
| A13 — Audit history | C | **Met locally.** Paginated settings history shows recorded before/after changes, the agent, the user it acted for, approval, and the reviewer. |
| A15 — Prohibited actions | B | **Met locally.** Privilege promotion and API token/session creation are explicitly blocked. |

Evidence: [Registry](../app/services/admin_mcp/action_registry.rb), [Batches](../app/services/admin_mcp/action_batch.rb), [Approval view](../app/views/admin_mcp/approvals/show.html.erb), [Settings view](../app/views/admin_mcp/settings/index.html.erb), [Request specs](../spec/requests/admin_mcp/actions_and_approvals_spec.rb).

**What changed during the pass.** The one-click setup-and-fund test got far enough to create the organization, then failed on the destination financial freeze. We kept the freeze and added a test that proves the reference is resolved without overriding the prerequisite. Transfer-limit authorization also needed a real reviewer session: a bearer proves which connection requested the change, not that a superadmin is present to approve it.

## Iteration 2C — compatibility and learning log

- **Started at the HTTP boundary.** The installed MCP transport rejects array request bodies because current Streamable HTTP expects one message. A bounded legacy compatibility adapter sends each entry through the same authenticated transport rather than building a second tool-dispatch path. We kept the server stateless: the initialization ID is a client compatibility hint, not a persistent session or a credential.
- **Stopped short of advertising OAuth sign-in.** HCB's OAuth issuer is configured for the customer `mcp` scope, not `admin_mcp`, and Admin MCP only accepts connection bearers. The discovery endpoints and challenge advertise the resource and header method, not an authorization server that cannot mint a usable token. Clients still need a configured connection bearer.
- **Chose friction signals, not claims about intent.** A retry is another matching call on the same connection within 60 seconds. The first pass counted every sequence ending in error as abandoned; that overcounts if the connection later succeeds at that tool, even under a different sequence ID. Calls without a sequence can count as retries but not as abandoned sequences; chains need ten calls. The panel uses the last 30 days, capped at 1,000 calls, rather than implying a lifetime count. The MCP log tool can only read its own connection.
- **Separated accepting an idea from executing it.** An agent can cite its own log rows and submit text for review. A signed-in HCB administrator can approve or reject it; approval records `reviewed_not_applied`, with no code, configuration, or deploy operation. No fresh-agent or human comprehension study has run.

| Area | Iteration 1 independent grade | Iteration 2C self-grade |
| --- | --- | --- |
| W1 — Compatibility | C | **Partly Met.** Tested discovery, the challenge, initialization headers, missing Accept and legacy batches. Full OAuth, persistent sessions, and named client interoperability have not been verified. |
| W2 — Approval URLs | B | **Met locally.** Action and sensitive-data requests return absolute links that open the standalone HCB approval surface. |
| L2 — Friction analytics | C | **Met locally.** The settings panel and staff log tool expose retry, sequence, and error signals on bounded recent data. |
| L3 — Capability gaps | Not supplied | **Met locally.** Settings shows goal, missing capability and attempted workaround as untrusted text, with pagination. |
| L4 — Learning | D | **Partly Met.** Agents can inspect scoped, labeled logs and submit evidence-backed proposals for human review. No independent fresh-agent loop or implementation follow-through was run. |

Evidence: [Compatibility and learning specs](../spec/requests/admin_mcp/compatibility_and_learning_spec.rb), [friction analyzer](../app/services/admin_mcp/friction_analyzer.rb), [proposal tool](../app/services/admin_mcp/tools/propose_server_improvement.rb).

Local verification: the full Admin MCP and customer MCP regression ran 216 examples with no failures, including the compatibility and learning spec. RuboCop, Herb, ERB lint, and Zeitwerk passed. The browser surfaces were request-tested, not visually checked.

## Iteration 3 — independent results and decision log

Three fresh graders tested `96c08ab79` live: **17 of 32 at A**. Below A: R1 B, R4 B, R5 B, R6 B, R7 B, R8 B, UGC labeling B, A1 D, A2 B, A6 B, A8 B, A13 B, A15 B, A16 B, and W1 B. Core jobs: reviewing money B, triage B, reporting B. Two regressions they reported: both pretend modes disclosed the staff-only organization mission, and undoing tag removal changed `tagged_at` and lost MCP provenance. The attached report returned HTTP 401; these are the supplied findings, not a reconstruction of the full grader notes.

### Iteration 3A — record reads, SQL, and grader fixtures

- **Use the dashboard privilege for mission text.** The dashboard wraps the description in `admin_tool`, whose policy is auditor-only and respects pretend mode. Gate the shared Event summary so lists, details, linked organizations, and resource snapshots do not expose the text to regular members or either pretend mode.
- **Complete the review payloads.** Use the actual invoice item description and due date, structured application fields, OCR-suggested receipt memo, reimbursement dates, and dated activity in the transaction's organization context. Keep the grant recipient's billing address behind both profile authorization and approval.
- **Report what changed, not prior values.** SQL exposes an allowlisted changed-field summary instead of raw PaperTrail values and points blocked credential-table requests to reporting aliases. Mark text results based on projected content rather than assuming every column in a query using UGC is itself UGC.
- **Do not make a subscription promise the transport cannot keep.** The Admin endpoint builds a fresh stateless transport per request; it can't retain subscriptions or deliver updates. Retain refreshable resource snapshots and leave R5 partly met rather than returning a no-op success. Tax forms store a TIN comparison hash, not a retrievable raw TIN. Keep the hash out of MCP and support approval for the identifier type and verification status under the form's download policy.
- **Seed reviewable data without sending anything.** The first seed attempt used the synthetic organizer as point of contact and hit the admin-only model validation. Use the existing local admin as contact instead. Seed synthetic provider-facing records without starting their callbacks or workflows. This supplies a funded source and a backlog; it does not bypass the new-organization financial freeze. The full create-then-fund proof and A16 regression remain follow-ups, not regraded as fixed here.

**Local self-grade:** The R8 mission regression and requested record fields are covered by request tests. R4 and UGC output labeling have targeted reporting coverage, not independent Blazer parity; R5 remains partly met (refresh only) and R7 remains partly met (approved TIN status, no raw identifier). The seed ran twice with the same 24 disbursements, including 13 for the target pair. A local request probe found 20 disbursements in 21 calls, verified dated activity on both sides and 12 *other* transfers in the selected pair's truncated history, and returned all five triage categories in ten results. The probe's Rails runner errored during rollback after those assertions; a separate database check found no persisted probe connection.

Admin MCP and customer MCP regression: 220 examples, 0 failures. Repository RuboCop and Zeitwerk passed; the repository's RuboCop configuration excludes Rake tasks, so the seed was checked by running it.

### Iteration 3B — action coverage, undo, and transport

- **Use a separate unfreeze action, not an implicit side effect of funding.** Organization creation still starts frozen and a disbursement still rejects a frozen source or destination. An admin can review creation, unfreeze, and funding in one batch. The funding step shows both the output reference to creation and its dependency on successful unfreeze. This creates a transfer for review; it does not release funds.
- **Restore the original tag link rather than adding a new one.** The MCP marker comes from matching the live link's timestamp to the original add audit. Removal snapshots the timestamp and attribution; undo restores the exact timestamp so the same audit still identifies the tag. It does not create a second add audit.
- **Separate provider deferral from completion.** Advertise the supported actions in the tool schema, leave prohibited names out of the enum, and keep the new ten actions approval-only. Contract comments use the existing comment model, respect the contract scope, and are internal. Scheduled legacy checks can be canceled before processing; Stripe-dependent card, settled donation, and invoice operations defer without changing the record when provider access is unavailable.
- **Keep explicit refusals observable.** Using the discovery enum for request validation initially rejected prohibited names before they reached HCB authorization. Accept those known names for validation only so HCB can log and return `not_authorized`; discovery still lists only supported actions.
- **Audit the created transfer, not the source organization.** Start with empty before-state and record the new disbursement's reviewing status, amount, and destination. The approval page shows each source organization's status and balance once per action.
- **Keep the transport stateless.** GET explicitly advertises POST and DELETE; a POST from an SSE-only client receives JSON, and CORS exposes the compatibility session header. This does not add streaming or resource subscriptions.

**Regrade boundaries:** Local request specs cover the chained funding approval, exact tag undo, contract scope, invoice deferral, action enumeration, and browser-visible headers. Live Stripe/Column execution, named-client interoperability, and independent grades are not established by these checks. Use the local seed procedure below to repeat the money-review and triage scenarios.

## Iteration 4 — independent results and decision log

Three fresh graders used the working seed and tested `e89499e0d` live: **17 of 32 at A**. Below A: R1 B, R4 B, R5 B, R7 B, UGC labeling B, A1 C, A2 B, A6 B, A8 B, A9 B, A12 B, A13 B, A15 B, A16 B, W1 B; money review, triage, and reporting were each B. A9 and A12 went down: high-risk ACH approval did not show the first-time reviewer warning, and agents could not query a request canceled by disconnect. Tax ID approval, subscriptions, OAuth `authorization_servers`, and the two-step create-then-fund flow persisted across two rounds. The graders also found five actions that failed after approval (`cancel_check`, `approve_event_application`, `approve_reimbursement_report`, `approve_disbursement`, `reject_ach_transfer`) and an `internal_error` adding an internal comment to a seeded ledger item. The attachment returned HTTP 401, so this records the findings supplied in the message rather than unseen details.

### Iteration 4A — money review, triage, SQL, and tax ID

- **Follow dashboard field and link behavior.** ACH details include dated activity, the recipient email shown on the dashboard, and the bank name under the dashboard rule; account and routing numbers remain approval-gated. Checks get the payee name from their mailing address record. Expenses have no purchase-date column, so their date is explicitly the expense's creation date. Invoice links use the FriendlyId slug (or numeric ID for records without one), entering the invoice controller's normal redirect to the transaction page.
- **Count only visible records.** Triage reports exact per-category counts under the same scope and authorization as the preview and keeps round-robin selection. Truncated transfer history tells the agent how to page through the organization’s transfers and filter to the pair.
- **Project diffs before SQL can read them.** `versions.object_changes` is a typed allowlist of numeric amount and boolean card-lock changes, not a raw PaperTrail snapshot. Text and other keys remain out of the value projection; `changed_fields` still carries approved field names. Counts, sums, and averages do not become untrusted text just because they are cast. `MIN(name)` and `MAX(name)` can return an actual name verbatim, so text extrema retain the same untrusted marker as a direct read.
- **Approve the dashboard-equivalent tax ID view, not a hash or raw submission.** The aliases `tin` and `tax_id` require both the form's owner-only download rule and the taxpayer-only masked-TIN rule. Approval releases the masked value when available or “Not on file.” HCB stores a matching hash, not the raw identifier, and does not let unrelated admins see even the masked value. A user has no separate raw TIN field.
- **Subscriptions need an actual delivery path.** The compatibility header is not a stateful session, the Admin server and transport are built per request, and GET does not open an event stream. A handler returning `{}` would make discovery claim a capability that cannot send updates. R5 stays open until authorization-aware session and update delivery are designed; refreshable snapshots still work.

### Iteration 4B — exercise dashboard actions on demo records

- **Repair the demo inputs, not the dashboard state machines.** The old Lob `Check` class is explicitly read-only. Retain those rows for historical reads and add pending supported checks (`increase_check`) for `cancel_check`, which uses the same rejection transition as the dashboard and never sends the check. Seed applications in under-review state with a synthetic contract already present, so approval does not need to issue one. Seed reimbursements waiting for staff with an approved, typed expense and a memo; submitted reports wait for team review, and a NULL expense memo cannot create the payout transaction. ACH rejection still runs normal validations, so synthetic ACH fixtures need inert bank-field values. Disbursement approval still requires the signed-in reviewer’s normal transfer limit; the local-only task provisions one for the demo contact only if they have none.
- **Reproduced the ledger comment crash.** The synthetic settled transaction has no HCB code. The comment's parent touch refreshes the ledger item, which regenerates its memo and reached a fee-prefix check on a nil code. The fee check now tolerates the missing code without suppressing the ledger refresh. Internal notifications remain suppressed.
- **Make the human decision and audit easier to read.** Approval shows current and proposed public messages and preserves MCP tag provenance when arriving from the ledger or HCB-code view. High-risk requests also show the reviewing user's first-time warning. The same owner can read a canceled batch from another connection; idempotency-key collisions across connections require a batch ID when the current connection has no match. Invite and comment audit entries summarize the actual change. Comment recovery currently keeps its ID; chained Undo refreshes the preceding entry’s concurrency marker without rewriting its recorded content or timestamps. If recovery changes the ID, earlier active audit entries follow the recovered comment.
- **Review the automatic unfreeze before funding.** A typed funding reference to a newly created destination adds the unfreeze to the reviewed creation step unless a separate preceding action already does it or the caller expressly opts out. The page names the funding step; normal admin authorization and organization validation still apply. Two-step and explicit three-step plans create a reviewing transfer, not an external release.
- **Keep discovery truthful.** Admin CORS preflight advertises POST, DELETE and OPTIONS, not GET. OAuth `authorization_servers` remains absent: the customer OAuth server does not issue tokens accepted by Admin MCP. The user’s Iteration 4B W1 change specifies CORS only. No claim of an independent A is made.
- **Local regrade preparation.** Two seed runs each returned 24 disbursements (13 for supply-lab → robotics). A rollback-only probe used those local demo records to reject a check, approve an application, reimburse a report, move a disbursement to pending, reject an ACH, and successfully add an internal ledger note. Request specs exercise the signed-in approval UI and chained Undo; the HTML was not visually checked.

### Iteration 5A — OAuth discovery and resource subscriptions

- **W1: advertise an issuer only once it works.** Both Admin MCP discovery URLs now point to HCB's existing Doorkeeper server. The shared public MCP OAuth application supports a separate `admin_mcp` scope. Authorization and refresh keep the customer and Admin resources separate; Admin sign-in uses S256 PKCE and a consent screen that explains staff access, reversible internal writes, and separate human approvals. The v4 API rejects both MCP scopes, and customer MCP still requires `mcp`. Static Admin MCP connections still work.
- **Keep authorization settings through OAuth refresh.** Each user/application pair shares one Admin MCP connection and its pretend mode, record scopes, and action policies. Disconnect cancels pending approvals, removes subscriptions, and revokes the application's Admin tokens without revoking customer tokens. A revoked link is not silently reactivated by presenting another OAuth token. There is no OAuth reconnect UI in this MVP; a manually created Admin MCP connection is independent.
- **R5: keep JSON requests stateless, but persist subscriptions.** The MCP gem suppresses the handshake subscription flag for its stateless transport; it has no cross-request delivery path. Instead of switching to process-local sessions or returning a no-op subscription result, Admin MCP keeps the subscription rows in PostgreSQL by connection and session header and delivers the legacy notifications through its own authenticated GET stream. Polling rechecks visibility and compares the authorized snapshot without its changing timestamp. The SSE message contains only the URI: clients read the resource again to get the snapshot. The stream polls every two seconds in a bounded window, and clients can reconnect with the same bearer and session. Subscriptions have a 24-hour lifetime and a 20-row limit per connection. This does not implement modern `subscriptions/listen` or replay.
- **GET can now be used by browser clients.** Restore GET in Admin MCP CORS for SSE; GET without `Accept: text/event-stream` still returns 405 with `Allow: POST, DELETE`.
- **Local verification.** The OAuth request spec uses discovery, registration, browser consent, PKCE code exchange, refresh, and disconnect against the actual endpoints. A local Puma probe opened SSE, then changed a seeded demo organization and received a URI-only notification on the already-open connection. The probe restored the demo field and removed its test connection. Named-client interoperability, production proxy behavior, and independent grading have not been verified.

## Advice & Open Questions

| Question | What we'd keep or change |
| --- | --- |
| How should approved sensitive data be shared? | Keep a separate retrieval tool for flows that truly need machine-readable data. Make the grant narrowly scoped, time-limited, and owner-approved; use a human-only HCB link when the client doesn't need the value. Never put credentials in either path. |
| What's internal and reversible? | Keep explicit add/remove of tags. Require approval whenever an action can notify someone, change access, move money, or destroy information that cannot be reconstructed. Audit comment callbacks and restore semantics before making comment deletion autonomous outside the MVP. |
| Which multi-step plans justify A8? | Start with organization setup followed by initial funding and other recurring workflows with useful independent steps. Add typed output references only for observed workflows; don't turn generic requests into an unconstrained scripting surface. |
| What if steps only make sense together? | Model clearinghouse hops as one HCB operation with all-or-nothing invariants, or a reviewed compensating plan when external settlement prevents atomicity. Don't treat an ordering link as a guarantee of atomicity. |
| How do we prevent rubber-stamping? | Keep the claim separate, highlight the exact amount and recipient, show drift since submission, and elevate the first approval and high-risk money movement. Compare review accuracy and time with human reviewers before adding bulk shortcuts; keep HCB's step-up sign-in for sensitive financial approvals. |
| How much context is enough? | Show a short, job-specific summary first and include counts and clear continuation paths for everything omitted. Keep one-call context for the two sides of a transfer; validate relevance and size on real review tasks. |
| What translates poorly to an agent? | Work requiring judgment from receipts or other attachments, live state across external systems, and reporting questions spanning multiple histories. Keep dashboard deep links and curated analytics in the next iteration; expand coverage based on observed gaps rather than exposing raw tables or every controller action. |

### Iteration 5B — Follow-up on independent Iteration 4 grades

Three fresh graders evaluated `27614d3ed`: **24 of 32 at A**, up from 17. A: R2, R3, R6, R8, content labeling, A2–A5, A7–A17, W2, L1, L3, L4. B: R1, R4, R5, R7, A6, W1, L2. C: A1. Core jobs: triage A; reviewing money, investigating and reporting B. These results predate 5A's OAuth and live subscriptions; there is no independent regrade of 5A yet.

| Finding | Iteration 5B decision |
| --- | --- |
| R1 / reviewing money: missing application funding source, check payment purpose, ACH sent time and dated activity on checks and reimbursements; grant page returned 500 | Match the dashboard fields, including ACH “Sent at” (the dashboard shows the record creation time), and include recent visible transactions on related organizations. Seed the grant's organization settings. |
| R4 / investigating: clock expressions and CTEs failed without guidance; tag, group and referral data missing; Event state diff returned `{}`; no mobile signal | Allow reporting time expressions and non-recursive top-level CTEs without relaxing the SQL projection allowlist. Expose curated relations, more typed version diffs, and coarse mobile/desktop/unknown session platform rather than device strings. Return a schema hint for invalid queries. |
| R5 / W1: subscription/discovery findings were on the pre-5A commit; SSE-only POST returned unframed JSON | Keep 5A's authenticated GET subscriptions and OAuth discovery. Frame SSE-only POST responses; ordinary JSON responses and notification-only acknowledgements are unchanged. |
| R7: review had no audit row until first retrieval | Record approval in the approval transaction, with field names only, and keep the separate retrieval audit. |
| A1: provider-backed approvals deferred, several targets were absent, and rejection/Workspace/check-deposit actions were missing | Add the real dashboard paths for disbursement rejection, queuing Workspace domain verification, and confirming a manually submitted Column check deposit. Keep external deferrals explicit rather than writing local success states for bank or Stripe actions that did not execute. Seed a schedulable ACH plus synthetic cards, a settled donation and a pending wire. |
| A6: cancel-check approval page returned 500 | Serialize both check models explicitly, including the cancellable Increase check. |
| L2 / reporting: a different sequence cleared a failed lookup; tools/list lacked parameter types | Determine abandonment from the last call within each separate connection/sequence, and publish a parameter reference derived from the action registry. |

**Local verification:** Admin MCP, customer MCP and related OAuth specs: 269 examples, zero failures. RuboCop, Herb, ERB lint and Zeitwerk passed. The seed ran twice; an authenticated Rails request returned HTTP 200 for the seeded grant. A rollback-only approval run scheduled the demo ACH and reached explicit provider deferral for the demo wire, donation refund, grant freeze, and card lock. No external financial operations, browser visual check, named-client checks, or independent regrade were performed.

### Iteration 6A — Execute A1 invoice and ACH approvals without synthetic provider success

The Iteration 5 graders were pinned to `df0ad69ea`. Before their grades arrived, we revisited the A1 deferrals. At that commit only ACHs with an existing schedule could execute without a provider; both invoice actions deferred even for invoices never issued through Stripe.

- Use HCB's normal void transition and audit for invoices that have no Stripe invoice ID. For an out-of-band payment, HCB voids the invoice and records the manual payment timestamp, approver, and reason; the dashboard then shows **Paid**. It does not create a Stripe payment or a ledger deposit. A Stripe-linked invoice must still be closed on Stripe and safely defers without usable credentials.
- Seed two providerless invoices so the mutually exclusive transitions can be reviewed independently. Keep the existing pending ACH fixture with a future scheduled date: approval puts it in **Scheduled** without sending it. Unscheduled ACHs still require Column; we do not add a date or mark a transfer sent just to make the local action succeed.
- **Local verification:** 292 examples passed across Admin MCP, customer MCP, related OAuth, and invoice specs. RuboCop, Herb, ERB lint and Zeitwerk passed. A rollback-only run against the actual demo fixtures recorded both invoice transitions and the ACH scheduling as executed and verified the manual payment display state. No live Stripe or Column operation or visual check was performed.

### Iteration 6B — Retry and intent logging, scalar SQL, and proposal navigation

The first independent Iteration 5 report against `df0ad69ea` graded W1, W2, L1, L4 and all four core jobs A. It graded L2, L3 and R4 B; other reads and actions were still being graded.

- Count a retry only when the immediately preceding call in the same connection and sequence used the same tool and failed at most 60 seconds earlier. Calls without a sequence are grouped by connection. Arguments may change between attempts; two successful calls are not a retry.
- Preserve explicit client intent. Infer a description for new calls with omitted or blank intent, using known action names and record types rather than copying caller-supplied free text. Historical nulls remain as recorded.
- Accept scalar subqueries under the same SELECT-only checks and curated projections as the outer query. Preserve untrusted-content labels for scalar text results. Add affiliation and referral attribution IDs, types and timestamps (plus affiliation name); raw affiliation metadata is not exposed.
- Admin settings links to the signed-in admin's pending improvement proposals, with titles marked as untrusted. The per-action parameter description in `tools/list` remains unchanged.
- **Local verification:** 276 Admin MCP, customer MCP and related OAuth examples passed, along with RuboCop, Herb, ERB lint and Zeitwerk. The settings links were request-tested, not visually checked.

### Iteration 6C — Read parity and SQL content labels

The second independent Iteration 5 report against `df0ad69ea` graded R2, R3, R5, R6, R7 and R8 A. R1, R4 and untrusted-content labeling were B. The R4 scalar-subquery finding was addressed in 6B; the actions report was still pending.

- Matched the sampled application, reimbursement and card grant dashboard fields. Where applicable, use the dashboard's model values and access checks: approval totals exclude expense fees, grant balances come from the ledger, and payout labels do not expose payout details.
- Added application reporting fields and used the already-curated `event_affiliations` relation for SQL affiliation joins. Raw affiliation metadata is not projected.
- Propagated untrusted labels through explicit CTE column lists and recognized PostgreSQL `citext` names (such as event group names) without requiring a cast. The tags table exposes `label`, not `name`.
- **Local verification:** 279 Admin MCP, customer MCP and related OAuth examples passed, along with RuboCop, Herb, ERB lint and Zeitwerk. This covers the reported dashboard discrepancies, not a complete audit of every record page.

### Iteration 6D — Approval context and locally executable actions

The complete independent Iteration 5 grade against `df0ad69ea` was **25/32 at A**. R1, R4, content labeling, A6, L2 and L3 were B; A1 was C. All other requirements and all four core jobs were A; the separate Blazer-questions grade was B.

- Fixed approval review for organization membership removals and contract comments. Workspace and check-deposit approval cards now link to the live records and show status, organization balance and the deposit amount where applicable. Grant freeze and unfreeze explain what happens to the issued card.
- Added approval-gated wire rejection (unsent wires only), inbound check rejection (awaiting manual submission only), and revenue fee waiver and reinstatement. The demo includes a Workspace and a manual check deposit with a pending ledger entry. The existing pending wire is usable for rejection.
- Added a synthetic provider adapter for the seeded card and grant freeze/unfreeze, wire send, donation refund, Workspace approval, and check deposit submission. It runs only in local development/test with placeholder or absent credentials and matches synthetic fixture identifiers; it doesn't use provider APIs. Results and audit rows carry `provider_mode: "demo_adapter"` and `provider_sync: "skipped_placeholder_credentials"`. The approval page labels those results as simulations. Other unavailable provider operations still defer, including Stripe-linked invoices. Unlinked invoices use the 6A path.
- Added account lock/unlock using HCB's account workflow and Workspace account-limit editing. The rest of the requested action inventory remains open.

### Iteration 6E — History SQL and dashboard reads

- The jobs, clients and logs graders pinned to `ee4aee38c` gave W1, W2, L1–L4 and all four core jobs A. Blazer questions remained B because curated JSONB history could not be filtered in SQL. The reads grader gave R2–R8 A, with R1 and content labeling B.
- Allow PostgreSQL's JSON extraction operators and `jsonb_typeof` over the existing curated history projection. Resolve content labels through scoped SQL output columns, including derived tables, qualified references, stars, joins, scalar queries, and CTE aliases.
- Include application contract and Airtable sync status for staff; ACH and check ledger links, pending history, receipt state and check display fields; and organization pending transfers, money flow, heatmap count and a dashboard-only bank-details marker. Use the same dashboard computations or explicit field projections. Do not serialize all database attributes by default: key-name filtering does not enforce field-level policy and cannot classify arbitrary stored payloads. This covers the reported gaps, not blanket dashboard field parity. The suggested opt-in batch detail view was not implemented.

### Iteration 6F — Complete the requested dashboard action inventory

- Added 16 approval-only actions, with target and parameter validation, live review facts, and audited outcomes:
  - Cards and grants: `create_card_grant`, `activate_card_grant`, `cancel_card_grant`, `top_up_card_grant`, `withdraw_card_grant`, and `cancel_card`.
  - User safety: `override_phone_verification` sets or clears the card-issuance exception; it does not change sign-in.
  - Outbound checks: `create_check`, `approve_check`, and `stop_check_payment`. Creation requires an existing check recipient on that organization; it does not store new address data in the approval request.
  - Reimbursements and transfers: `retry_reimbursement_payout`, `reverse_reimbursement_payout`, `send_real_time_ach`, `send_wise_transfer`, and `send_paypal_transfer`. Wise records a manual transfer's actual amount and references; PayPal records manual confirmation. Neither sends money through a provider API.
  - Google Workspace: `verify_workspace`.
- Use HCB's dashboard policies, services and transitions for non-demo records. In the local seed, provider-backed results are labeled simulations. The nightly payout run skips the two isolated synthetic reimbursement fixtures so a demo retry cannot generate a real disbursement, even if local provider credentials are subsequently configured.
- For local grading, use the supply lab's saved check recipient, the pending grant, and the distinct Workspace domain ending in `-verify.example.org`. Bypass card phone verification for the synthetic owner before activating the grant. The seeded Wise transfer starts approved; supply synthetic numeric transfer and UUID-shaped recipient references. Set `confirmed_manually_sent: false` on the demo PayPal target; non-demo records require true. Seed is repeatable, not a reset of already exercised actions.
- The combined 6D–6F commit includes the A6 review fixes, local demo transitions, final action inventory, curated JSONB history, scoped SQL content labels, and reported dashboard read fields. It does not include blanket dashboard field parity, batch reads, or a live-provider regrade.

### Iteration 7 — Dashboard and SQL provenance audit

The dashboard parity rule was not closed at `5cd4f9c30`. A record detail read covered a curated projection, while several detail routes redirected to a ledger/HCB-code page with type-specific partials. Other records use admin tabs, embedded provider pages, or associated records with their own policies. A database-attribute sweep would miss computed display values and bypass those access checks.

| Record surface inspected | Findings and changes |
| --- | --- |
| Organization home and heading | Added staff-only service level. The earlier activity, cash-flow, and bank marker remain; lazy-loaded tabs and settings are not represented by the home projection. |
| ACH and both outbound check types, linked-object panels | Added lifecycle labels and check date metadata; contact details outside the approved retrieval workflow are explicitly dashboard-only. Associated payment and provider actions are not represented as record fields. |
| Disbursement detail and canonical transaction detail | Added display status, scheduled date, and authorized transfer-side links for disbursements; transaction display name, code, fee-payment flag, and authorized receipt summaries. |
| Card grant detail, issued-card panel and spending controls | Added grant status/date and visible freeze attribution; card credentials stay out of MCP. |
| Reimbursement report detail | Added the report cap and display status. Expense attachments, nested payout details, and separate approval/history panels were not exhaustively compared. |
| Donation and invoice linked-object panels | Added donor display name with the dashboard anonymity policy, donation state and receipt amount, invoice sponsor/display status and lifecycle metadata. Donor/sponsor contact, payment-card details, and manual payment attachments remain dashboard-only. |
| User admin detail and configuration | Added staff-visible public ID and account lock attribution, and policy-gated balance/phone-verification options. Lazy-loaded account activity tables were not audited row by row. |
| Application submission and summary | Added lifecycle dates, display state, teen-led indicator, and staff-only Airtable ID/status. Co-signer email remains dashboard-only. |
| Receipt details, contract summary and tax-form view | Added receipt upload and extraction metadata, contract agreement/void metadata, and tax-form source/sent date. Receipt payloads, tax documents, and signing links are not serialized. |

SQL already combined set branches by column position and traversed derived tables, ordered CTEs and scalar results. The audit added request coverage for those paths and found gaps in permitted string transforms/aggregates, implicit expression names through nested scopes, and false labels from predicate-only references. Reporting SQL now preserves content provenance through CASE result arms, concatenation, and content-valued aggregates while leaving predicates, counts and numeric results unlabeled. Tests cover UNION, UNION ALL, INTERSECT, EXCEPT, nested derived tables, chained CTEs, and scalar results. These changes preserve the existing curated relation projections, read-only transaction, and function/operator allowlists; they do not claim coverage of PostgreSQL syntax the reader rejects.

### Iteration 7B — JSON history reporting and batch detail reads

- On `5cd4f9c30`, the jobs and logs grader gave W1, W2, L1–L4, triage, reviewing money, and investigating A. Blazer-style reporting remained B: the grader's `?`, `jsonb_extract_path_text`, and `#>>` queries were rejected even though PostgreSQL found matching ACH history. The grader also found empty tag/group joins and again proposed batch detail reads. Reads and actions grades were still pending.
- Support the JSON/JSONB inspection and extraction families: key and containment tests, path operators and functions, extraction, type and length inspection, and object or array iteration in projections or lateral joins. All access still goes through curated `versions.object_changes`. Keep user-defined functions and arbitrary record-return signatures out of the allowlist, and label projected content, not existence tests or ordinality.
- Seed a workshop cohort across the three synthetic organizations, tags linked through both the current ledger join and the legacy HCB-code join, and a synthetic referral attribution. The fixtures can be reseeded without duplicating those joins.
- `list_records` keeps summaries by default. With `expand: true` it returns `get_record` detail under the same policies, redaction, and scope, capped at 20 per page. Follow `next_offset` with the same filters and expansion to continue; one call is enough for up to 20 details.

### Iteration 7C — Read-only query syntax and shared ledger panels

- The reads grader tested `5cd4f9c30`, not the 7A audit commit `09931524b`. R2, R3, R5–R8, and untrusted-content labels were A; R1 and R4 were B. The previously sampled pages were fixed, but the next sample found gaps in disbursements, invoices, card grants, and reimbursement reports. Users and donations passed.
- The SQL syntax allowlist was rejecting valid subquery predicates and windows before PostgreSQL could validate them. Nested SELECTs, nested non-recursive CTEs, windows, aggregate ordering, and expressions now use PostgreSQL's grammar rather than a node or operator name list. Keep curated relation/column projections, read-only transactions, the five-second timeout, and a positive policy for callable built-in functions and types: a read-only transaction does not prevent arbitrary functions from reading privileged information or producing side effects. The 7A/7B string, aggregate, and JSON functions are covered alongside the new constructs. This is not unrestricted PostgreSQL execution.
- Reuse a shared ledger-panel projection for the exposed ACH, check, invoice, donation, canonical transaction, and disbursement records. It supplies authorized ledger links and receipt summaries, with explicit outgoing/incoming disbursement sides. The invoice code and grant creation date already existed in 7A; grant details now include masked card metadata (last four and expiry), never the full card number or CVC. Reimbursement details include the payout transition shown in the timeline and its ledger link when authorized. This covers these shared panels and the reported gaps, not every dashboard tab.

### Iteration 7D — Approval review and dashboard actions

- The actions grader exercised 61 actions on `5cd4f9c30`; 60 changed PostgreSQL state. A3, A5, A7–A14, A16 and A17 received A. A1 and A2 received C; A4 and A6 received B. A15 concerned HCB's impersonation control, outside this MVP; all 12 MCP takeover requests were rejected.
- The approval and settings controllers now reject invalid authenticity tokens. Action requests detect conflicting payloads under a reused idempotency key. Organizer removal identifies grant-backed cards through their association rather than querying a nonexistent card column.
- Review discloses the local demo adapter before approval. Check deposit submission records the reviewed Column ID and validates the dashboard format. Failed reimbursement payouts are queued for retry, and the nightly worker skips a synthetic fixture only when it meets the demo-provider boundary. Recording a PayPal send requires explicit confirmation.
- Approval pages expose action-specific live state and retain execution results when a state transition removes the prior approval capability. The action inventory adds organization settings and event groups, invitation handling, transfer cancellation and Wise review, reimbursement changes, invoice creation and lifecycle operations, recurring donation cancellation, card cash-withdrawal controls, contract void/resend, and Workspace revocation scheduling and bulk verification. These are scoped additions, not exhaustive parity with every admin route.

### Iteration 7E — More dashboard actions

- From the corresponding admin routes, added organization approval/rejection, assignment/unassignment/closure/reopening of organizer-removal requests, pending ACH speed selection, Wise and PayPal failure recording, standalone disbursement fulfillment, payment cancellation, auditor running-balance preference, Workspace revocation immunity/cancellation, card-design visibility, and canonical transaction assignment to an organization. Card-lock suppression now accepts the dashboard duration range (1–720 hours, with a 24-hour default). These actions are approval-gated; the review shows the current state before the action runs.
- **Outside this MVP's action interface:** account/session takeover remains prohibited. Airtable-assisted organization creation depends on a live Airtable record and writes its resulting HCB link back to Airtable. IntraFi and 1099 imports, card-design creation, and payroll/tax forms with document intake use browser file uploads; the action interface has no authorized upload or attachment handoff. Invoice evidence is not exposed: no submission action was found in the invoice routes or controller, and the action interface cannot accept evidence attachments. Raw transaction creation writes bank-source data directly rather than correcting an existing HCB record. All-organization balance exports email an unrestricted artifact outside the connection's record scope. Workspace verification and DKIM keys are left on the dashboard rather than retaining proof-of-domain values in requests and approval history. Destructive Workspace deletion and managed account/alias mutations affect live Google identities and email; the existing demo adapter simulates verification, not identity lifecycle. Legal-entity and payroll mutations stay on the dashboard until the interface can review tax identity, payout ownership and employer authorization.
- **Still open, not declared out of scope:** invitation role/contract edits and removal-request submission; ACH reversal and classification/comments; wire edits and Wise assignment/edits; disbursement categories and repayment splits; payment retry; outbound checks with a new recipient; invoice refunds; non-USD/Wise reimbursement; standalone card issue/activation; linking Wise to a canonical transaction; ledger-audit tasks; contract reissue; and referral creation. These need separate review of the affected parties, coupled records or provider side effects. This iteration does not claim dashboard parity.

### Iteration 8B — Independent grades and follow-up

Three fresh graders tested `246c96a77` before the Iteration 7E changes (`b518397c4)). The reported overall result was **20 of 32 at A**.

| Area | Independent grades |
| --- | --- |
| Reads | R1 C · R2 A · R3 B · R4 C · R5 B · R6 B · R7 D · R8 A · UGC labeling B |
| Actions | A1 B · A2 A · A3 A · A4 B · A5 A · A6 B · A7 A · A8 A · A9 A · A10 A · A11 A · A12 A · A13 A · A14 A · A15 A · A16 A · A17 A |
| Jobs and logs | W1 A · W2 A · L1 B · L2 B · L3 A · L4 A · Triage A · Reviewing money movement A · Investigating an org or user B · Reporting and metrics B |

- **Sensitive sharing:** Only the connection owner can review or decide a sensitive-data batch. For retrieval, an approval already on file must also have been recorded by that owner. Ordinary actions retain cross-user approval when the reviewer is authorized. Sensitive responses identify returned user-supplied fields; approvals still do not expire.
- **Usage logs:** MCP argument-validation failures use the same redacted logging path as dispatched calls. Friction includes unique action batches linked to recent successful requests that are still pending, alongside sequences ending in an error. Batches logged before this change have no request-to-batch link.
- **Reads:** Added wires, Wise and PayPal transfers, check deposits, and Stripe cards. Added team roles, applications, standalone active cards, groups, affiliations, and transfer ledger comments and tags. Outgoing disbursements use either side for event scoping; settings reject unknown scope keys and non-integer IDs. Check recipient contact details require sensitive-data approval and the relevant dashboard permission.
- **SQL:** Safe source projections no longer filter by output alias. Version queries name the curated history keys and now include description changes. Added transfer, check-deposit and sponsor relations, more reporting expressions, and content labeling for ordered-set aggregates and JSON-path table functions. SQL remains a constrained reporting interface, not unrestricted PostgreSQL; recursive queries and unreviewed functions are not supported.
- **Approval review:** Bulk Workspace verification shows the eligible count and audits the exact IDs verified locally; live jobs queue only the reviewed IDs and the approval audit records those queued IDs, not a claim of provider success. Demo payout retries disclose that the worker does not auto-settle the fixture. Wise and PayPal reviews link to live records and show rejection amounts.
- **Still open:** The R5 resource inventory and richer subscriptions, raw JSON scope UI, card-grant hidden-relation markers, internal query count during expanded reads, and dashboard actions still outstanding after 7E were not part of these fixes. The grades above are the independent baseline, not a regrade of 8B.

### Iteration 9A — Reporting rules and more dashboard actions

- **Reporting:** Replaced the reporting-function and cast allowlists with deny rules for system/catalog, configuration, sequence, filesystem, side-effect, and dynamic-query operations. The interface still executes one read-only SELECT with a five-second timeout against curated relations and columns, using PostgreSQL's built-in search path. Recursive CTEs, full-text search, `OVERLAPS`, and declared record-returning functions now run under the same rule; tests cover recursive untrusted-content labeling and rejection of dangerous functions.
- **Dashboard actions:** Added wire and Wise remark edits, ordinary disbursement category changes, event group creation/deletion, referral programs and links, sponsor creation/update/deletion (without invoices), ACH reversal, and invoice refunds. Existing dashboard policies still apply, and provider simulations are limited to synthetic local fixtures. Application activation has a local path for the seeded signed contract; invoice creation checks the selected seeded sponsor rather than the event alone.
- **No PayPal edit handler:** The PayPal transfer routes expose approval, rejection, and failure recording; there is no general update handler to mirror. Wise edits here do not change the amount, which has its own dashboard approval-limit checks, or the recipient. Wire edits do not change routing or account information.
- **Still open, not declared out of scope:** Event group replacement, contract reissue (voids the previous DocuSeal submission and redispatches it to named parties), standalone card issuance and first activation (the current dashboard requires cardholder eligibility and shipping details, and activation verifies the physical card's last four digits), repayment-chain category edits (the controller updates linked transfers), and the other workflows still open after 7E and not named above. This iteration does not claim dashboard parity.
- **Verification:** The targeted Admin MCP, customer MCP, OAuth, and payout-holding suite ran 333 examples with zero failures. RuboCop, Herb, ERB lint, Zeitwerk, and the repeatable demo seed also passed. No live provider calls or visual review were performed.

### Iteration 9B — Independent reports and follow-up

All three independent reports graded `f807efea4`, not the later 9A commit `618e13aab`. The grades below are the graders’ results, not a regrade.

| Reads | Grade | Findings |
|---|---|---|
| R1 | C | Team roles, wire/check/receipt visibility, mission, payment and card details fell short of dashboard parity. Staff also lacked fuller wire/Wise/PayPal detail, pending Wise/PayPal entries, ledger-item lookup, and SQL coverage for recurring donations, Workspace, announcements, documents and organizer roles/invites. Grader verified prior affiliation, application, outgoing disbursement, check markers and comment fixes. |
| R2 | D | Direct credential and catalog checks and bearer redaction held, but attribute-style SQL bypassed the application checks and exposed private tables and DB files. |
| R3 | B | Write permissions, role revocation and user lock held; dashboard read under-access remained. Possible member check/comment disparity was unverified. |
| R4 | D | 67/110 valid SELECTs matched PostgreSQL and 45/45 direct attack queries were rejected. Attribute-style calls bypassed validation; several valid reporting constructs were rejected, wildcard projections narrowed silently and cancellation returned a generic error. |
| R5 | B | Role-filtered reads and SSE notifications worked; resource catalog and metrics were thin, revocation lagged on open SSE streams and the 21st subscription returned an internal error. |
| R6 | C | Invalid scopes and values generally returned 422 and policies only tightened. Unknown action keys saved, scoped request status exposed other connections’ batches, some scoped fields were silently null and settings used raw JSON. |
| R7 | D | Owner-only review and retrieval held, but the SQL bypass exposed sensitive columns without approval. Wire bank/BIC/address and Wise address lacked sharing markers, and org account numbers could not be requested. |
| R8 | B | Pretend mode blocked staff reads except for cross-connection request-status fallback. |
| UGC | B | 126/127 valid SQL shapes, all 20 record types, sensitive retrieval and resources labeled content; the SQL bypass and request summaries/rejection reasons did not. |

OAuth connections, tax ID requests, user-ID scopes and auditor dashboard pages were not covered by the reads grader.

| Jobs and logs | Grade | Findings |
|---|---|---|
| W1 | A | Discovery, DCR, PKCE S256, refresh rotation, SSE and disconnect revocation/cancellation worked. |
| W2 | A | Human review was required; the reviewer, audit row and resulting disbursement matched PostgreSQL. |
| L1 | B | 33/33 usage log rows matched PostgreSQL; unknown-tool failures were absent. |
| L2 | B | Pending batches and long chains counted; changed inputs inflated retries from one to eight, and unknown-tool errors were omitted. |
| L3 | A | Intent, sequence IDs and labeled capability gaps persisted and were visible. |
| L4 | A | Evidence-linked proposals required human review, escaped untrusted content and recorded review without applying the proposal. |
| Triage | B | 46/46 listed entries matched PostgreSQL; pending wire and PayPal and 15 missing receipts were omitted. |
| Reviewing money movement | B | Compact and expanded MCP retrieval worked without client-side N+1; expanding 20 records still produced 2,739 Rails queries (2,618 cached), including 20 uncached pair-history queries. |
| Investigating org/user | B | Event groups and standalone cards were present; Stripe card detail lacked cardholder/grant IDs and event detail lacked pending reimbursement links. |
| Reporting and metrics | B | Six Blazer-style queries and curated history matched PostgreSQL; predicates on out-of-projection history keys silently returned no matches. |

| Actions | Grade | Findings |
|---|---|---|
| A1 | B | 99/101 actions verified. Dashboard handler coverage was incomplete; local application activation and contract resend mail failed, and the invoice demo gate used only the org slug. |
| A2, A3, A5 | A | Five immediate actions; all others required browser approval. Separate authorized reviewer worked, and the claimed reason was separated from live state. |
| A4 | B | Wise/PayPal rejection and demo retry context improved, but Workspace details, payment amount/payee and invoice amount/sponsor were missing. |
| A6 | B | Wise/PayPal processing links worked; recurring donation, organizer removal, card design, payment and individual contract links were missing. |
| A7–A12 | A | Batch and dependency execution, risk thresholds, stale-review handling, immutable requests and status reporting held. |
| A13–A17 | A | Audit history, revocation, excluded takeover actions, undo and idempotency held. Some audit entries omitted changed amounts/recipients or recorded no diff for resends. |

**Review against 9A:** The registry added ACH reversal, wire/Wise edits, ordinary disbursement categories, invoice refund, referrals, and event-group creation/deletion. The 9A local activation branch now requires the seeded signed application, and the invoice gate checks both the demo org and the selected sponsor marker. Remaining A1 gaps include canonical categories and bulk mapping/unmapping, Wise linking, repayment splits, payment retry, new-recipient checks, contract reissue/resend mail, Wise/non-USD reimbursement, standalone card issue/activation, ledger audits, membership changes, and the other unlisted application, org, banking, fees, check-fronting, receipt-SMS and feature-flag handlers. A4 and A6 gaps above remain; the Workspace snapshot still renders a count and the named targets still lack the reported details or links. The resend handler still queues a notification; the older fixture’s failure was not re-run.

**Follow-up:** The grader reported that attribute-style calls bypassed SQL validation. Reporting now rejects non-array indirection in the AST and runs in a read-only transaction under a dedicated PostgreSQL role with curated views and restricted grants. Cancellation has its own error code; literal unsupported version keys in extraction and existence checks against the named history column return a projection error. Scoped and pretend-mode agents no longer fall back to other connections’ requests; summaries and rejection reasons are labeled. Unknown action keys are rejected, unknown tools are logged, and retries require matching redacted operation arguments. Triage and detail responses now include the reported transfer, receipt, card and reimbursement fields. The expanded-read database N+1 remains open.

**Local verification:** 339 examples passed in the Admin MCP, customer MCP, OAuth and payout-holding suite. The request tests check benign attribute rejection, harmless and curated reporting, and restricted PostgreSQL grants. RuboCop, Herb, ERB lint, Zeitwerk and the local demo seed passed. This was not an independent regrade or a replay of the exact grader probes.

### Iteration 9C — Approval details and links

- The Workspace batch lists each currently eligible Workspace ID and domain. Payment cancellation shows the amount, payee, and payment link; invoice archive and unarchive show the amount and sponsor. The review links now lead to the recurring donation, organizer-removal request, card design, and the admin contracts view filtered to the contract being resent.
- **Local MVP database requirement:** The SQL migration was tested against disposable PostgreSQL as an administrator. It modifies database-wide `PUBLIC` grants and is not safe to run unchanged on a shared or managed database without first reviewing the other roles' access and the migration privileges. It has not been verified on a shared deployment.
- Local verification: 339 examples passed in the combined suite; 52 passed in the targeted reads and SQL suite. The SQL request regression checks that rejected attribute syntax returns only the standard error, without a result payload. RuboCop, Herb, ERB lint, Zeitwerk, and demo seeding passed. The exact grader probes were not replayed.

### Iteration 10A — Dashboard reads, resources, and approval actions

- Organization members and readers can look up teammates, mission and description, linked wires and mailed checks, and receipts attached to visible team ledger items. Ledger items can be fetched directly; private bank and address fields still require approval where dashboard rules permit access.
- Added pending money movement and per-type metrics, checked SSE authorization again before each update, and made the subscription cap return an invalid-argument error. Connection settings use structured controls and still accept legacy JSON. Scoped disbursements and grants mark omitted associations.
- Expanded disbursements reuse organization summaries and fetch pair history and recent transactions in batches. Per-record ledger panels and comment queries remain.
- Added approval actions for contact claims, fee-waiver eligibility, manual bank entries, contract reissue, virtual standalone issuance, and first activation of an eligible physical standalone card. Card issuance requires an existing cardholder, activation is owner-only, and replacement cards still use the dashboard. Provider-backed paths require configured credentials. This is not full dashboard parity.

### Iteration 10B — Independent reports and follow-up

All three graders tested `f1e888ee1`, before 10A.

| Report | Grades | Findings |
|---|---|---|
| Actions | A1, A4, A6, A13: B; other 13: A | 112 of 113 actions produced the intended effect. The grader counted 44 absent and 23 partial staff handlers. Contract resend queued mail that failed to render. Remaining review and audit gaps included recurring amounts, provider-mode and Workspace-domain drift, target links, and missing financial or delivery facts. |
| Jobs and logs | W1, W2, L3, L4: A; L1, L2 and all four core jobs: B | Known-tool failures, different-ID retry handling, wires/PayPal/receipts triage, and card IDs were verified. Gaps included unlogged protocol errors, redaction collisions, triage ordering and omissions, expanded SQL fanout, missing card links and user activity, and dynamic queries over projected version fields. |
| Reads | R1: C; R3, R4, R5, R6, R7: B; R2, R8, UGC: A | The grader verified bearer revocation, role and credential isolation, pretend-mode isolation, all 25 UGC projection shapes, and that every SQL boundary probe returned no data. Remaining findings included staff detail and member/reader dashboard parity, wildcard narrowing and over-restrictive harmless composite syntax, thin resources and subscription errors, scoped omissions and raw JSON settings, and missing sensitive-field approval paths. |

10B makes contract mail rendering tolerate missing prefills and records resends as queued, not confirmed delivered. It captures financial audit facts, snapshots Column provider mode and Workspace domains, and adds review links. Triage gives elevated/high approvals and operational blockers priority. Card details link to the visible cardholder and grant, and user detail includes recent dashboard-readable activity. Protocol failures log safe validation messages; retry matching uses a keyed fingerprint without storing raw arguments. Full dashboard handler coverage, wire/PayPal context depth, and dynamic reporting projection remain open.

### Iteration 11A — Staff records, reporting, and approvals

- Staff transfer and card details include more dashboard context; event transfer lists include pending Wise and PayPal ledger items, and invoices report zero receipts when empty.
- Wildcard output explains the curated columns. Version history notices list the actual projected keys, including for dynamic key inspection. A direct composite target on one explicitly aliased curated view is normalized to a qualified column when the field is in that view. Other composite syntax and `TABLESAMPLE` remain unsupported.
- Reporting adds six curated views for recurring donations, Workspace, announcements, documents, memberships and invitations. Installation requires the same local PostgreSQL privileges as the existing boundary migration.
- Approval actions cover atomic group replacement, bulk mapping and unmapping of canonical transactions, Wise settlement linking and USD edits, and audit task review and flagging. These additions do not close all dashboard-handler or member/reader parity gaps.

### Iteration 11B — Independent jobs/logs report and follow-up

The independent grader tested `b50ea6b9a` live with PostgreSQL. The Iteration 11 Reads and Actions reports had not arrived.

| Area | Grade | Evidence and gaps on the graded commit |
| --- | --- | --- |
| W1, W2 | A | OAuth discovery, PKCE, refresh rotation and SSE/disconnect worked; only a signed-in admin could approve the action. |
| L1 | B | Settings matched PostgreSQL (54 of 186 errors); some authenticated transport, resource and envelope failures were absent, and validation/runtime messages were not exported. |
| L2 | B | Tool argument retries, redaction and chain thresholds worked; four different protocol errors collapsed to one abandoned attempt and three retries. |
| L3, L4 | A | Intent, sequence and capability gaps persisted; the fresh agent used exported logs alone to propose structured validation hints. |
| Job 1: Triage | B | Counts matched all 65 records, but many disbursements crowded out other categories and another connection's elevated batches did not lead the queue. |
| Job 2: Money movement | B | Twenty disbursements needed one tool call and 102 SQL statements; four transfer details lacked context and ACH lacked counterparty history. Expanded events still cost 582 queries for 17 rows. |
| Job 3: Investigation | B | Cardholder links and activity worked; inactive/canceled standalone cards disappeared from profiles, and event details only counted grants. |
| Job 4: Reporting | B | All 23 baseline queries matched PostgreSQL; dynamic predicates saw only curated history and common analyst tables were absent. |

11B records authenticated protocol rejections without persisting their payloads, fingerprints rejected operations separately, and exports safe validation hints. Triage prioritizes reviewable elevated/high approvals and operational blockers, then interleaves categories ranked by amount and age. Transfer details use scoped ledger/receipt links and permission-filtered activity and comments. Counterparty matches are same-organization, same-transfer-type recipient name matches, not identity verification; check deposits have no stored payer name and explicitly say why that history is unavailable. Profiles keep inactive and canceled standalone cards, and event details link recent visible cards and grants. Reporting adds curated expenses, fees, raw Stripe transaction metadata, pending canonical transactions, ledgers and mappings. Dynamic history still runs only on the curated projection; the notice now explicitly warns that zero matches do not establish that a change never occurred. Expanded-event query cost was not addressed in this pass.

### Iteration 11C — Independent Actions report and follow-up

The independent grader tested `b50ea6b9a` live with PostgreSQL: **A1 C; A4, A6, A13 B; A2, A3, A5, A7–A12, A14–A17 A**. Of 119 advertised actions, 114 were verified database mutations, two queued and delivered local mail, and three deferred because a provider was unavailable. The broader dashboard inventory had 228 in-scope handlers: 73 covered, 37 partial and 118 absent, plus 56 out of scope.

- Standalone issue and activation update synthetic card state; synthetic contract reissue voids the prior agreement, creates a replacement, and queues reissue mail locally. Approvals show reviewed provider mode or an explicit deferral. No live provider delivery is claimed.
- Approvals link to a specific group, referral program, invitation, member row, or filtered bank ledger as applicable. The demo seed populates a missing recurring-donation URL hash on new or previously seeded data.
- Audit summaries include transfer amounts and parties across money movement and name recipients of invitation and contract mail. Queued mail is not confirmation of delivery.
- Direct-handler follow-up: the two ledger-audit updates, atomic group replacement, bulk mapping and Wise settlement linking landed in 11A; 11C adds creation of a flagged ledger-audit task. Enumerating non-read dashboard routes provides candidates, not a coverage score: shared pages have multiple policy gates and some routes support several verbs. The full shared-page inventory and the partial handler variants remain open; this pass does not claim dashboard mutation parity.

### Iteration 11D — Independent Reads report and follow-up

The independent grader tested `b50ea6b9a` against the running MCP endpoint, PostgreSQL, and rendered dashboard pages: **R1 C; R3–R6 and UGC B; R2, R7, R8 A**. The three independent reports together graded 20 of 32 requirements A. The grader could not open the spec attachments and used the earlier requirement definitions.

- Member and reader Wise/PayPal reads now require access to the transaction's dashboard ledger item. Transfer details use the dashboard-visible recipient fields, a quoted Wise USD amount where needed, and permission-checked check deposit image links. Comments name their authors, and nested associations distinguish out-of-scope or unauthorized values from absent values.
- Added announcement, document, recurring donation, and Workspace record metadata using dashboard permissions. Their curated SQL views already landed in 11A. Event details show visible sub-organizations and label truncation on pending transfers.
- The SSE poll rechecks authorization without the previous membership cache. Pending money movement now also includes mailed checks, check deposits, and disbursements. Approval-gated sensitive reads label bank and other text values as untrusted.
- The reporting projection notice and curated relation field selection landed in 11A. 11D supports literal row fields and text length on literal casts. General expression attribute access, the remaining SQL compatibility examples, and a SQL response byte cap are still open. Full dashboard mutation parity and expanded-event query cost remain open as noted above.

### Iteration 12A — A1 dashboard mutation inventory

The independent 11 Actions report is still the baseline: 228 staff mutations in scope (73 covered, 37 partial, 118 absent), and 56 out. The report did not include its full handler-by-handler classification. The route inventory was deduplicated by `controller#action` across POST, PUT, PATCH, DELETE, and mixed GET/POST routes, then checked against controller branches, policy gates, and the registry for the following families. A route count is not a coverage count: routes include public/API/provider traffic, and a single handler can have several independently gated mutation branches.

| Dashboard handler | Status and variants |
| --- | --- |
| `admin#set_event_multiple_transactions`, `admin#set_wise_transfer`, `admin/event_groups#update_event` | Covered: bulk mapping, Wise settlement link, and atomic group replacement respectively. |
| `admin/ledger_audits/tasks#create`, `#flagged`, `#reviewed` | Covered: flagged task creation and review transitions. |
| `admin/check_deposits#submit`, `#reject`; `admin#ach_approve`, `#ach_reject`, `#ach_send_realtime` | Covered for supported transfer states, subject to the existing provider gates. |
| `documents#update` | Partial in 12A: name/category edit. Moving a document and replacing its uploaded file are open. |
| `documents#toggle_archive`, `documents#destroy` | Covered in 12A: explicit archive, restore, and delete. |
| `documents#create` | Open: upload and scoped organization/common document creation. |
| `reimbursement/expenses#update` | Partial in 12A: staff move into an existing draft report, including a different payee, with approval reset. Ordinary edits, inline new report creation, and the change-organization form branch are open. |
| `reimbursement/expenses#create`, `#destroy`, `#approve`, `#unapprove` | Open: per-expense creation, deletion and review; whole-report approval does not cover these. |
| `reimbursement/reports#admin_approve`, `#retry`, `#reverse`, `#request_changes`, `#reject` | Registry has corresponding report-level actions. |
| `reimbursement/reports#update`, `#update_currency`, `#update_payout_method`, `#admin_send_wise_transfer`, `#convert_to_wise_transfer` | Open: shared report edits and payout variants need separate reviewed state and provider handling. |
| `donations#refund` | Registry has `refund_donation`. |
| `donations#update` | Partial in 12A: one-time donor edits and optional eligible receipt resend; updating recurring donors also synchronizes the Stripe customer and is still open. |
| `event/applications#admin_approve`, `#admin_reject`, `#admin_activate` | Registry has the three staff transitions. |
| `event/applications#archive`, `#unarchive` | Covered in 12A through the model transitions, including their contract behavior. |
| `event/applications#update`, `#resend_to_cosigner`, `#mark_videos_watched` | Text edits are partial in 12A; other application fields, cosigner resend and review of videos remain open. Edits to the applicant's identity/contact record are assessed separately below. |
| `tags#create`, `#update`, `#destroy`, `#set_index` | Metadata create/update/delete in 12A. Creating and attaching a tag in one operation, create-or-reuse behavior, and reordering are open. Existing add/remove actions cover attaching existing tags. |
| `events#toggle_event_tag` | Open: staff classification of organizations is distinct from transaction tags. |
| `organizer_position/spending/controls#create`, `#destroy`; `organizer_position/spending/control/allowances#create` | Open: enabling/disabling an active control and granting an allowance are distinct from Stripe cash-withdrawal controls. |
| `column/account_number#create`, `#update`; `bank_accounts#update` | Open: Column account provisioning and deposit-only changes are separate from toggling bank-account synchronization flags. |
| `fees#create` | Covered in 12A by `charge_standalone_fee`: human-approved amount/memo and fee rate, no settings changes. |
| `events#update`, `#create_sub_organization`, `#remove_background_image`, `#remove_header_image`, `#remove_logo` | Partial: registry covers some settings/name/public message and parent assignment. Remaining settings, creation of a sub-organization, and asset mutations are open. |
| `announcements#create`, `#update`, `#publish`, `#destroy`; `announcements/blocks#create`, `#update` | Open: Reads exposes metadata only; no review/execution contract for publishing or editing content. |

Out-of-scope handlers and branches checked in this pass:

| Dashboard handler | Exclusion reason |
| --- | --- |
| `users#impersonate`, `users#unimpersonate` | Switch browser identity; no delegated impersonation or staff-session switching. |
| `users#generate_totp`, `#enable_totp`, `#disable_totp`, `#generate_backup_codes`, `#activate_backup_codes`, `#disable_backup_codes`, `#start_sms_auth_verification`, `#complete_sms_auth_verification`; `webauthn_credentials#create`, `#destroy` | Enrollment, disabling or replacing sign-in factors and recovery secrets are account-security operations. |
| `logins#create`, `#email`, `#sms`, `#totp`, `#backup_code`, `#security_key`, `#complete`, `#reauthenticate`, `#set_login_preference`; `bank_accounts#reauthenticate` | Browser authentication, second-factor verification, or step-up authentication rather than delegation of a business mutation. |
| `bank_accounts#create` | Plaid Link handoff: consumes a browser-issued authorization token and replaces the stored Plaid credential. Do not accept those tokens through the action contract. |
| `users#logout`, `#logout_all`, `#logout_session`, `#toggle_pretend_is_not_admin` | Session-owner operations; the registry's staff account lock is a separate audited operation, not a general session API. |
| `oauth_applications#create`, `#update`, `#regenerate_secret`, `#destroy`; `oauth_tokens#create`, `#introspect`, `#revoke`; `users#make_oauth_authorization_eternal`, `#revoke_oauth_application` | Credential/client lifecycle and authorization grants use their own authenticated interface; action approval cannot mint or extend credentials. |
| `users#update` identity/access branches; `event/applications#update` applicant phone/birthday fields | Editing sign-in identity, access level or verification factors is prohibited. This does not exclude safe independently authorized business fields on the same routes. |
| `donations#make_donation`; `event/applications#create`, `#submit`, `#unsubscribe` | Donor or applicant workflows, not staff dashboard mutation authority. |
| `stripe#webhook`, `column/webhooks#webhook`, `docuseal#webhook`, `twilio#webhook`, `taxbandits#webhook` | Provider-authenticated callbacks, not staff-initiated writes. |
| `admin#request_balance_export`, `admin#request_canonical_transaction_balance_export` | Launches a report export rather than mutating a business entity; track separately under reporting. |

The table does not reclassify the grader's full 228/56 inventory. Untouched route families and remaining variants above are open, not inferred out of scope. SQL now rejects results above 1 MiB with a narrowing hint, checking both database rows and the serialized structured result. The other SQL compatibility cases and expanded-event query cost remain open.

### Iteration 12B — Independent Jobs/Logs regrade

The independent grader tested `c5aec1bbd` live. W1, W2, L2, L4 and Core Job 3 graded A. L1, L3 and Core Jobs 1, 2 and 4 graded B. The following changes address those gaps:

- L1: invalid resource unsubscriptions and authenticated oversized MCP session headers now produce usage rows; the raw session header is not retained.
- L3: each Settings call entry shows its own sequence ID when provided.
- Core Job 1: high- and elevated-risk approvals still lead. All other candidates compete globally by absolute amount plus a $1-per-hour age weight (time overdue for missing receipts), rather than receiving category slots.
- Core Job 2: ACH, wire, Wise and PayPal histories match normalized recipient names across all visible organizations, including connection scope checks. Name matching is not proof of counterparty identity. Expanded disbursements batch ledger code and comment retrieval.
- Core Job 4: ambiguous whole-document predicates on curated version changes now return a narrowing hint with the supported keys, instead of silently reporting zero matches for the grader's examples.

### Iteration 12C — Independent Reads regrade

The independent grader tested `c5aec1bbd` live: R1 C, R2 B, R3 C, R4 B, R5 B, R6 B, R7 B, R8 B, and UGC A.

- R2/R3/R7/R8: Rails parameter logging filters MCP arguments and static admin bearer-shaped values. PayPal memo is staff-only in detail, summary and text search. Wire, Wise and PayPal recipient emails and event bank details require sensitive-data approval. Pretend mode hides batches whose target or requested fields are not readable; staff action and improvement batches are not shown in pretend mode.
- R1/R5/R6: pending money gives the total and truncation flag for visible disbursements. Out-of-scope reimbursement reviewers and hidden check creators carry explicit markers. Announcement detail includes its rendered body. Check-deposit images follow the dashboard's original versus blurred access rules. Transfers fall back to the dashboard sender display name without exposing an unauthorized user record. Team entries include invite dates and visible inviters, and dashboard-visible teammate email can be requested through approval. Workspace domains and non-anonymous recurring donor names are searchable. Reimbursement detail includes a structured timeline with report changes, expense changes and visible comments, separate from payout details.
- R4: curated relation qualification and composite field projections and two reporting functions are supported; wildcard notices list omitted reporting columns without listing protected columns. The 1 MiB cap already landed in 12A.
- Remaining parity differences: card-grant reader email stays hidden because the current dashboard policy explicitly denies it. The legacy mailed check has a dashboard-visible street address (now approval-gated) but no recipient email in its model or dashboard; the Increase mailed-check variant has an email. A fresh seed reloads the application's contract after insertion.

### Iteration 12D — Action corrections and surface freeze

The independent Actions grader tested `c5aec1bbd`: A1 C; A3, A4, A6, A9, A10 and A13 B; A2, A5, A7, A8, A11, A12 and A14–A17 A. The R2, R3, R7 and R8 disclosure fixes and the fresh-database seed fix already landed in 12C.

- After twelve rounds without converging, no more actions, record types, response fields or SQL views are being added. A1 inventory expansion is paused. Until Ian resolves the R1/A1 scope question, only the named spec workflows are in scope; the inventory above does not claim full dashboard parity.
- Fix confirmed authorization, disclosure and state defects before other parity gaps. Prefer reusable enforcement: approval-gated and dashboard-only values are stripped at the record serialization boundary, hidden associations carry a consistent reason, and the high-risk amount threshold applies independently of whether an action is classified as money movement.
- A3: check and wire rejections use the dashboard policies for the reviewer. A4/A6: approval pages distinguish execution effect from demo or unavailable-provider mode, disclose when approval assigns the reviewer, and show live counterparties and human-readable transaction and organization details. A10: a provider deferral has an explicit item status and still cannot satisfy a dependent step. A13: amount and recipient summaries no longer suppress the recorded field diff.
- The independently authored acceptance suite will be supplied separately and must run before pushing. No builder-authored rubric was added.

### Iteration 13A — Independent acceptance fixes

The independent suite's first report at `9dd63225a` recorded 119 PASS, 34 FAIL, 84 ERROR (unverified), and 765 MANUAL. The surface remains frozen. R5-02, R6-03 and R7-15 are known checklist mismatches and were not changed.

- R2-03: reporting SQL containing a recognized Admin MCP credential is omitted from the Active Record debug log. Arguments and usage metadata continue to use the existing redaction rule.
- R4-29 and R4-55: accept PostgreSQL text-array literals for curated JSONB history paths and restore database EXECUTE grants for the two already-allowed reporting functions, `pg_typeof` and `pg_column_size`.
- R7-05 and UGC-03: ACH recipient email follows the same hidden-marker and sensitive approval flow as other transfer email fields; HTML review now labels rejection reasons untrusted, matching tool status.
- W1-04 and L1-02–28: every tool catalog entry has schema and annotations; authenticated resource and transport operations produce scoped usage observations; protocol error latency is measured; malformed requests are no longer treated as accepted notifications.
- Full `run_suite.py` against local Rails, from an unchanged out-of-tree snapshot of the shared suite: **151 PASS, 3 FAIL, 83 ERROR, 765 MANUAL**. Every targeted check passed, including L1-01–28. Remaining failures: R3-02 (the suite reports a private target still identifiable in prior status after demotion; outside this fix set), plus the known R6-03 and R7-15 mismatches. R5-02 passed in this run.

### Iteration 13B — Reauthorize saved request status

- R3-02: ownership alone no longer grants access to saved status. `get_request_status` checks the current effective user, dashboard policies and connection scopes for the batch's targets, including linked records used in summaries and execution results. If a target is no longer readable, the whole batch returns `not_found` rather than leaking metadata from otherwise readable steps. Sensitive requests still require the current field-level permissions.
- Request specs cover scope narrowing, demotion with access preserved by membership, membership removal, and a private disbursement destination.
- Full local `run_suite.py` from a fresh out-of-tree snapshot: **153 PASS, 1 FAIL, 83 ERROR, 765 MANUAL**. R3-02, R5-02 and R7-15 passed. R6-03 remained the only failure: the same owner's unscoped, authorized sibling connection can still read status under the existing cross-connection policy. The snapshot included the updated module-aware runner, but no `checks_*.py` files were available. No shared suite files were modified.

### Iteration 13C — Jobs acceptance and dashboard links

- L1-01/L1-03: unknown-tool usage now records a safe diagnostic alongside its existing error code and latency. The request regression checks the diagnostic through `get_usage_logs`.
- J1-05: the application dashboard no longer asks DocuSeal to synchronize an unsent contract without a submission. Model specs cover the unsent and missing-ID cases and confirm that a completed DocuSeal submission still marks its party signed.
- J3-03 expects the ordinary member credential to open the demo organizer's user record, but the fixture does not give the organizer or the member a shared organization membership. The endpoint correctly returns `not_found`; the check needs a real teammate or self lookup to exercise hidden fields.
- W1-04 passed. W1-02 and W1-08 passed before W1-08 disconnected the test account's shared OAuth link; a repeat on that same account returned 401 even for newly issued tokens. Reused state, not a PKCE or consent failure, explains the differing results. This MVP intentionally does not reactivate a disconnected link automatically.
- J4-04 passed the full 36-shape comparison in one run; another run overlapped with checks that changed the data after the SQL oracle snapshot. J4-06 passed in the jobs run; a concurrent run correctly refused approval when a separate check renamed the source organization after the request. No drift checks were relaxed.
- The final jobs-only run reported **73 PASS, 3 FAIL, 0 ERROR, 6 MANUAL**. The three failures were W1-02, W1-08, and J3-03.
- The Admin MCP surface is unchanged. The snapshot's `run_suite.py` requires a `run_checks(ctx)` module entry point that `checks_jobs.py` does not export, so the jobs script runs directly and the base runner uses a separate local snapshot without the module. Shared suite files were not changed.
- The base runner reported **153 PASS, 1 FAIL, 83 ERROR, 765 MANUAL**. The sole failure was the existing R6-03 mismatch: the same owner's authorized, unscoped sibling connection can read the status. The errors were checks without complete live coverage or a required fixture.

### Iteration 13D — Status after target changes and OAuth stream disconnect

- Action status still checks current read access to each target and related record. If successful execution itself makes a previously readable target disappear or become unreadable, the requesting connection can still read the saved outcome while it retains the role, scope, and organization access it had at execution. The exception does not apply to unrelated deletions, sibling connections, or sensitive-data requests. Request specs cover deletion on approval and access loss; the existing R3-02 guards remain in place.
- A14-02 passed against the unchanged `a6ee7cf88` server and in the focused post-fix run. Browser disconnect revoked the connection and deleted its subscriptions in one transaction; the next uncached stream poll saw the revocation and ended the response. A request spec disconnects the OAuth connection after the stream starts and checks that it emits no further frames. No SSE production change was needed for the behavior reproduced here.
- Standalone actions: **527 PASS, 0 FAIL, 1 ERROR, 1 MANUAL**. All seven reported A1 regressions and A14-02 passed. A1-485 did not run the action because its shared admin fixture lacks a Stripe cardholder.
- Standalone jobs: **71 PASS, 1 FAIL, 4 ERROR, 6 MANUAL**. J1-05 followed a synthetic check deposit without image attachments; the normal dashboard assumes the images required at creation are present. L1-36, L3-01, L3-02, and L3-04 timed out. No checks or fixtures were changed.
- Announcement reads now use the same visibility policy as the dashboard, including a published announcement in a private organization. Connection scope still applies; reading the announcement does not grant access to the organization or a draft. This addresses R1-35 and R1-306 without adding fields.
- R1-02 expects `fee_waiver_applied`, which is not on the frozen organization detail surface. R1-05 searches for “Acceptance donor,” but the selected recurring-donation fixture is the existing “Admin MCP Demo recurring donor.” Neither check was worked around.
- The merged run before the announcement change reached **773 PASS, 10 FAIL, 0 ERROR, 274 MANUAL**. R3-02, all seven A1 regressions, and A14-02 passed. The focused reads rerun then passed R1-35 and R1-306, confirmed `fee_waiver_applied` was the only missing R1-02 field, and found the recurring donation when searched by its actual fixture name.

### Iteration 13E — Staff fee waiver and check deposit fixture attribution

- R1-02: staff organization detail now includes the existing `fee_waiver_applied` flag. Non-staff detail does not expose the value, and organization summaries are unchanged.
- J1-05 follows all dashboard links in the triage queue. The prior HTTP 500 was for check deposit #2 ($9.50), an attachment-less action-oracle fixture on an acceptance-only organization, not the demo seed's check deposit #1 ($54.25). No seed or dashboard behavior was changed for this failure.
- Targeted R1-02 and J1-05 passed. A direct authenticated GET confirmed HTTP 200 and both download links for #1; #2 still reproduced HTTP 500 when opened directly.

### Iteration 13F — Metrics and named read routes

- R5-01 compared the metrics resource's count of non-deleted organizations to the curated SQL `events` view, which included soft-deleted organizations. The existing reporting view now excludes soft-deleted organizations, matching the resource and record lookup without broadening visibility or adding an SQL view.
- The 69 failing inventory rows marked “named in spec/handoff” in the supplied report did not identify a missing field. The comparator reported no comparable fixture field, a dashboard HTTP 500, no route-specific SQL assertion, or a mismatch between a subroute and generic record authorization. R1-02 separately named the actual missing organization field and was handled in 13E. Dashboard-only rows were not changed.
- The focused live run passed R1-02, R5-01, and J1-05. PostgreSQL and the metrics resource both counted 485 organizations (the old view counted 490, including five soft-deleted organizations). Four sampled inventory rows still fail: R1-62 and R1-66 did not compare the dashboard's rendered amounts; R1-169 and R1-187 require generic private-organization detail from an outsider who can read only the published announcements. The merged suite was not rerun.

### Iteration 13G — Stream revocation and staff invoice detail

- A14-02: an open SSE stream now rechecks its uncached connection and OAuth token every 250 ms between resource polls, and rechecks access during a batch and before emitting another heartbeat or notification. Resource polling stays at two seconds; an invalid connection ends the Rack response body.
- R1-269: staff user detail includes up to ten recent, readable invoices with ID, amount in cents, and dashboard status. The section follows the dashboard policy and connection event scope, exposes no sponsor details, and is hidden in non-staff detail.
- R1-287 exercises browser sign-in options, not a user-record field. The one-time WebAuthn challenge belongs to the browser login session. R1-137, R1-237, and R1-238 are classified as dashboard-only in the supplied checklist and were not changed.
- The focused live run recorded 4 PASS / 6 FAIL / 0 ERROR: A14-02 passed three consecutive times (EOF reads of 112, 16, and 115 ms after the disconnect response), and R1-269 passed for all three staff roles. R1-79, R1-168, R1-202, and R1-212 still failed in dashboard rendering before comparing MCP. R1-250 returned HTTP 429 with the stats endpoint disabled; R1-287 still expects a browser authentication route in MCP. The full merged suite was not rerun.

### Iteration 13H — Dashboard read parity and live OAuth disconnect

- Existing record details now include dashboard event balances and totals, contractor review counts, card charge merchant and category, and the editable Stripe card name. Shipping addresses and tracking numbers are explicitly dashboard-only for authorized users and hidden from other users.
- User detail includes the scoped Emburse card and received payment rows, names on readable reimbursement report links, and policy-gated account preferences and payout method labels. Teammate-only profiles explicitly mark the private creation date, audit history, and transfer limit as hidden.
- The unchanged targeted A14-02 runner reproduced the failure on the older local server. Its browser POST took 25.4673 seconds; the stream kept polling until the disconnect committed, and both requests finished in the same second. A14-02 stops after eight lines even if all eight were buffered before disconnect, so this failure does not prove a late EOF. A14-02 passed both targeted runs on the documented acceptance Rack server without changing the SSE controller.
- The combined targeted run was 20 PASS / 1 FAIL / 0 ERROR. R1-207 returned HTTP 500 before comparing MCP detail: the dashboard team partial calls `created_at` on a missing organizer invitation. R1-133 is labeled dashboard-only and was not changed.

### Iteration 13I — Organization audit names

- R1-174: staff organization change history includes the before and after names for name updates and marks the history as untrusted content. Other audit fields and the existing visibility rules are unchanged.
- The targeted live run finished 1 PASS / 0 FAIL / 0 ERROR. Dashboard, PostgreSQL, and MCP comparisons passed for admin, auditor, and superadmin.

### J3-02 — Staff organization detail on a mismatched schema

- Staff organization detail now returns an unknown (`null`) fee-waiver status when the Event model does not expose the attribute. It still returns the stored boolean when available and hides the field from non-staff.
- The manual-check environment raised `NoMethodError` on the missing attribute. The branch includes the migration and schema definition, and the local database had both the migration recorded and the physical column. The reason the other environment did not expose it was not established.

### Main integration — Teen fee waiver retired

- Main removed the expired teen fee-waiver perk in #16739, dropped both Event columns in #16740, and lifted the temporary model ignore in #16741. There is no replacement flag or eligibility toggle. Existing pricing plans remain separate from this retired perk.
- Organization detail no longer exposes the retired `fee_waiver_applied` field. The action catalog no longer advertises `toggle_fee_waiver_eligibility`. A migration removes only saved overrides for that action so existing connections can still be edited or disconnected.
- R1-02 still expects the removed field or a visibility marker. A1-482 still calls `Event#fee_waiver_eligible?` in `RegistryScenario#event_fixture` (`actions_oracle.rb:240`) before issuing any MCP action request. These checks need to be updated for main; the shared suite was not changed.

### Acceptance scope and known dashboard-only gaps

Ian’s decision: R1 and A1 acceptance is limited to workflows named in the spec and handoff. Dashboard-only pages are known gaps, not implementation work. The MVP surface remains frozen.

The final whole-suite run on `138f67b6d` reported **946 PASS / 89 FAIL / 0 ERROR / 10 N/A / 12 MANUAL**. All 89 failures were in the dashboard-only R1 inventory. The spec/handoff-named R1 route inventory reported **115 PASS / 0 FAIL / 0 ERROR / 4 N/A / 3 MANUAL**, and the full A1 group reported **492 PASS / 0 FAIL / 0 ERROR**.

The table lists every dashboard-only R1 row marked FAIL in that run. A row may represent a partial MCP projection or an unverified dashboard comparison, not just a route with no MCP mapping.

| Check | Dashboard route(s) | Handler or view |
|---|---|---|
| R1-41 | `GET /admin/account_numbers` | `admin#account_numbers` |
| R1-44 | `GET /admin/active_teenagers_leaderboard` | `admin#active_teenagers_leaderboard` |
| R1-46 | `GET /audit` | `admin#audit` |
| R1-48 | `GET /admin/bank_accounts` | `admin#bank_accounts` |
| R1-49 | `GET /admin/bank_fees` | `admin#bank_fees` |
| R1-53 | `GET /admin/disbursement_new` | `admin#disbursement_new` |
| R1-57 | `GET /admin/email` | `admin#email` |
| R1-58 | `GET /admin/email_html` | `admin#email_html` |
| R1-59 | `GET /admin/emails` | `admin#emails` |
| R1-60 | `GET /admin/employee_payments` | `admin#employee_payments` |
| R1-61 | `GET /admin/employees` | `admin#employees` |
| R1-63 | `GET /admin/event_new` | `admin#event_new` |
| R1-64 | `GET /admin/event_new_from_airtable` | `admin#event_new_from_airtable` |
| R1-69 | `GET /admin/fee_revenues` | `admin#fee_revenues` |
| R1-76 | `GET /admin/home`; `GET /admin` | `admin#index` |
| R1-82 | `GET /admin/merchant_memo_check` | `admin#merchant_memo_check` |
| R1-83 | `GET /my_ip` | `admin#my_ip` |
| R1-84 | `GET /admin/nav` | `admin#nav` |
| R1-85 | `GET /negative_events` | `admin#negative_events` |
| R1-86 | `GET /admin/new_teenagers_leaderboard` | `admin#new_teenagers_leaderboard` |
| R1-90 | `GET /admin/pinned_cards` | `admin#pinned_cards` |
| R1-91 | `GET /admin/raw_intrafi_transactions` | `admin#raw_intrafi_transactions` |
| R1-92 | `GET /admin/raw_transaction_new` | `admin#raw_transaction_new` |
| R1-98 | `GET /admin/sponsors` | `admin#sponsors` |
| R1-99 | `GET /admin/stripe_card_personalization_design_new` | `admin#stripe_card_personalization_design_new` |
| R1-100 | `GET /admin/stripe_card_personalization_designs` | `admin#stripe_card_personalization_designs` |
| R1-102 | `GET /admin_task_size` | `admin#task_size` |
| R1-104 | `GET /admin/unknown_merchants` | `admin#unknown_merchants` |
| R1-114 | `GET /admin/column_statements/:column_statement_id/bank_account_summary_report` | `admin/column_statements#bank_account_summary_report` |
| R1-115 | `GET /admin/column_statements` | `admin/column_statements#index` |
| R1-116 | `GET /admin/event_groups/events/:event_id` | `admin/event_groups#event` |
| R1-117 | `GET /admin/event_groups` | `admin/event_groups#index` |
| R1-118 | `GET /admin/event_groups/:id/statement_of_activity` | `admin/event_groups#statement_of_activity` |
| R1-119 | `GET /admin/ledger_audits` | `admin/ledger_audits#index` |
| R1-120 | `GET /admin/ledger_audits/:id` | `admin/ledger_audits#show` |
| R1-121 | `GET /admin/ledger_audits/tasks` | `admin/ledger_audits/tasks#index` |
| R1-122 | `GET /admin/ledger_audits/tasks/:id` | `admin/ledger_audits/tasks#show` |
| R1-123 | `GET /admin/legal_entities` | `admin/legal_entities#index` |
| R1-124 | `GET /admin/payments` | `admin/payments#index` |
| R1-125 | `GET /admin/payroll_positions` | `admin/payroll_positions#index` |
| R1-126 | `GET /admin/tax1099_imports/legal_entities` | `admin/tax1099_imports#legal_entities` |
| R1-127 | `GET /admin/tax1099_imports/new` | `admin/tax1099_imports#new` |
| R1-129 | `GET /admin/w9s` | `admin/w9s#index` |
| R1-130 | `GET /admin/w9s/new` | `admin/w9s#new` |
| R1-131 | `GET /admin/mcp/approvals/:id` | `admin_mcp/approvals#show` |
| R1-132 | `GET /admin/mcp/settings` | `admin_mcp/settings#index` |
| R1-133 | `GET /announcements/:id/edit` | `announcements#edit` |
| R1-137 | `GET /announcements/blocks/:id` | `announcements/blocks#show` |
| R1-138 | `GET /bank_accounts` | `bank_accounts#index` |
| R1-139 | `GET /bank_accounts/new` | `bank_accounts#new` |
| R1-140 | `GET /bank_accounts/:id` | `bank_accounts#show` |
| R1-141 | `GET /canonical_pending_transactions/:id` | `canonical_pending_transactions#show` |
| R1-150 | `GET /comments/:id/edit` | `comments#edit` |
| R1-151 | `GET /users/:user_id/comments/new`; `GET /organizer_position_deletion_requests/:organizer_position_deletion_request_id/comments/new`; `GET /disbursements/:disbursement_id/comments/new`; `GET /hcb/:hcb_code_id/comments/new`; `GET /reimbursements/reports/:reimbursement_report_id/comments/new`; `GET /transactions/:ledger_item_id/comments/new`; `GET /payments/:payment_id/comments/new`; `GET /payroll_invoices/:payroll_invoice_id/comments/new`; `GET /grants/:card_grant_id/comments/new`; `GET /:event_id/comments/new` | `comments#new` |
| R1-162 | `GET /employees/:id` | `employees#show` |
| R1-221 | `GET /hcb/:id/edit` | `hcb_codes#edit` |
| R1-222 | `GET /hcb/:id` | `hcb_codes#show` |
| R1-228 | `GET /legal_entities/:id` | `legal_entities#show` |
| R1-229 | `GET /organizer_position_deletion_requests` | `organizer_position_deletion_requests#index` |
| R1-230 | `GET /organizer_positions/:organizer_id/organizer_position_deletion_requests/new`; `GET /:event_id/team/:organizer_position_id/removal-requests/new` | `organizer_position_deletion_requests#new` |
| R1-231 | `GET /organizer_position_deletion_requests/:id` | `organizer_position_deletion_requests#show` |
| R1-232 | `GET /:event_id/invites/new` | `organizer_position_invites#new` |
| R1-233 | `GET /invites/:id` | `organizer_position_invites#show` |
| R1-234 | `GET /:event_id/payees` | `payees#index` |
| R1-235 | `GET /:event_id/payments/new` | `payments#new` |
| R1-236 | `GET /payments/:id` | `payments#show` |
| R1-237 | `GET /recurring/:id/edit` | `recurring_donations#edit` |
| R1-238 | `GET /recurring/:id` | `recurring_donations#show` |
| R1-239 | `GET /referrals/:id`; `GET /from/*slug/:id` | `referral/links#show` |
| R1-242 | `GET /search` | `search#index` |
| R1-243 | `GET /contacts/:id/edit` | `sponsors#edit` |
| R1-244 | `GET /:event_id/contacts` | `sponsors#event_index` |
| R1-245 | `GET /contacts` | `sponsors#index` |
| R1-246 | `GET /contacts/new` | `sponsors#new` |
| R1-247 | `GET /contacts/:id` | `sponsors#show` |
| R1-257 | `GET /tax_forms/:id/download` | `tax/forms#download` |
| R1-259 | `GET /deprecated/transactions/:id/edit` | `transactions#edit` |
| R1-260 | `GET /deprecated/transactions` | `transactions#index` |
| R1-261 | `GET /deprecated/transactions/:id` | `transactions#show` |
| R1-293 | `GET /admin/home`; `GET /admin/nav` | `app/views/layouts/admin.html.erb` |
| R1-294 | `GET /admin/home`; `GET /admin/nav` | `app/views/layouts/admin.html+sidebar.erb` |
| R1-295 | `GET /admin/home`; `GET /admin/nav` | `app/views/admin/_nav.html.erb` |
| R1-296 | `GET /admin/home`; `GET /admin/nav` | `app/views/admin/_nav.html+sidebar.erb` |
| R1-297 | `GET /sidekiq` | `Sidekiq::Web` |
| R1-298 | `GET /maintenance_tasks` | `MaintenanceTasks::Engine` |
| R1-299 | `GET /flipper` | `Flipper::UI` |
| R1-300 | `GET /pghero` | `PgHero::Engine` |
| R1-301 | `GET /console` | `Audits1984::Engine` |
| R1-303 | `GET /schema` | `SchemaEndpoint` |

## How to Run & Test

From the repository root with the usual HCB local services and dependencies running:

```sh
RAILS_ENV=test DATABASE_URL=postgres://postgres:postgres@127.0.0.1:5432/bank_test bin/rails db:prepare
DATABASE_URL=postgres://postgres:postgres@127.0.0.1:5432/bank_test bundle exec rspec spec/models/admin_mcp/ spec/requests/admin_mcp/ spec/services/admin_mcp/
```

For local reporting after a development `db:schema:load`, run `bin/rails admin_mcp:install_sql_boundary` against that database. The migration must run as the PostgreSQL administrator because it changes catalog grants. It changes `PUBLIC` privileges in that database; review grants for any additional database users before installing outside the standalone demo. Rails’ Ruby schema dump does not include these ACLs and views.

The model specs are in `spec/models/admin_mcp/`; there is no aggregate file named `spec/models/admin_mcp_spec.rb`. Use a disposable test database URL instead if your local `bank_test` is labeled for a different Rails environment. To reproduce the 194-example regression run, append `spec/requests/mcp/` to the RSpec command.

```sh
bin/rails db:migrate
yarn build && yarn build:css
bin/rails server -p 3000
```

1. Sign in with a local HCB staff account and open [Agent connection settings](http://localhost:3000/admin/mcp/settings).
2. Create a connection. Copy the bearer token when it's displayed; HCB will not display it again. Leave pretend mode off and the record scope empty if you want to test SQL. Don't paste the token into logs or issues.
3. In Bash, enter the token when prompted and send JSON-RPC requests. `whoami` works without needing fixture IDs; the last call lists up to two organizations visible to your connection.

For independent grading, run the seed twice against a **local disposable** `bank_development` with `bin/rails db:seed` already run (so a local admin exists):

```sh
DATABASE_URL=postgres://postgres:postgres@127.0.0.1:5432/bank_development bin/rails admin_mcp:seed_demo
```

Use the `Admin MCP Demo` prefix to find the fixture records. The supply-lab organization has 24 reviewable disbursements, including 13 to robotics, plus dated ledger activity. Use `list_records` for `disbursement` with that prefix and a limit of 20, then `get_record` for each result and check pair-history truncation on a robotics transfer (12 other transfers; the selected transfer is excluded). Run `triage_queue` as staff for pending ACH transfers, reimbursement requests, applications under review, and both historical and pending checks. For cancellation select a pending `increase_check`, not a legacy `check`. An invoice, receipt, contract, and grant supply additional read cases. These are synthetic database fixtures, not provider sandbox transactions; do not use them to test external execution. The seed does not reset records that have already been approved or canceled.

To repeat the chained approval, use the funded supply-lab organization as the source. Request `create_organization` with a new name, then `create_disbursement` with the source organization as target and `destination_event_id: "$step.0.id"`. The approval page explains that the new organization is unfrozen before funding. For the three-step form, insert `unfreeze_organization` with `target_id: "$step.0.id"` and add `depends_on_index: 1` to the funding step. Approve the batch once as an admin and check that the disbursement is reviewing.

```sh
read -rsp 'Admin MCP token: ' HCB_ADMIN_MCP_TOKEN; printf '\n'

mcp() {
  curl -fsS http://localhost:3000/admin/mcp \
    -H "Authorization: Bearer $HCB_ADMIN_MCP_TOKEN" \
    -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' \
    -H 'MCP-Protocol-Version: 2025-06-18' \
    --data "$1"
}

mcp '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"hcb-mvp-smoke","version":"1.0"}}}'
mcp '{"jsonrpc":"2.0","method":"notifications/initialized"}'
mcp '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
mcp '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"whoami","arguments":{}}}'
mcp '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_records","arguments":{"record_type":"event","limit":2}}}'
unset HCB_ADMIN_MCP_TOKEN
```

For an approval smoke test, set `{"add_internal_comment":"require_approval"}` in the connection's action permissions before requesting an internal comment on a local event. Open the returned `approval_url` while signed in, inspect the claim and the live record, approve or reject, and use `get_request_status` to see the outcome. Avoid live financial operations when testing this MVP.

For a provider-free ACH approval, use the demo transfer whose payment purpose is `Admin MCP Demo scheduled vendor bill`: approval transitions it to scheduled, not sent. For `void_invoice` and `mark_invoice_paid`, use separate open invoices from the demo sponsor: `Admin MCP Demo workshop sponsorship` and `Admin MCP Demo workshop reimbursement sponsorship`. These invoices have no Stripe invoice ID. Use placeholders for Stripe, Column and Google verification in local grading. The demo-specific results are simulations, not confirmations from a live or sandbox provider. To check POST framing, use the same JSON-RPC curl request with `Accept: text/event-stream` only; the response is one SSE `message` frame containing the JSON-RPC payload.
