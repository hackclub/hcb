# Admin MCP: technical spec

Status: draft for review. Compiled from three calls in late December 2026 (the
architecture call, the reader-restrictions sync, and the team call) and checked
against the work in progress on the `agents-database` branch.

## 1. Summary

HCB staff get an MCP server whose main tool is SQL. The SQL never runs against
HCB's database. It runs against the **Agent Query Replica (AQR)**: a second
Postgres, on its own server, that Rails fills with a small set of tables written
for agents. Rails renders each row from HCB's models, stores it, and renders it
again when the record changes.

The first release is for admins and auditors only. It is built so the same
tables, access rules and tools can later serve ordinary users, because an admin
MCP that cannot become the user MCP would have to be thrown away.

## 2. Goals and non-goals

Goals for v1:

- Staff agents can answer ad hoc questions with joins, filters and aggregates
  (`COUNT`, `SUM`, `GROUP BY`) in one query, without pulling rows into context.
- Agents see HCB as the website shows it: public IDs, computed values such as
  balances and memos, website names (`organizations`, not `events`).
- Nothing an agent runs can reach, slow down or change HCB's database.
- Row access is decided the same way for staff and for users, so turning on the
  user tier is a switch and a review, not a rewrite.
- A row reflects a change to its record within seconds.

Not in v1:

- Non-staff access. The member tier is built and tested but closed.
- Transparency mode (public data of organizations the caller isn't in).
- Writes through SQL. Writes stay separate tools; see section 9.
- Account and routing numbers, card secrets, check images, documents and other
  files. These never go in the AQR.
- A natural-language query tool, or a classifier that vets queries.

## 3. Decisions

| # | Decision | Why |
| --- | --- | --- |
| D1 | Agents never query HCB's main Postgres, not even through restricted roles or a plain read replica. | Public IDs and computed values don't exist there. Business logic (the transaction engine) would have to be rebuilt in SQL. Tables would become a public interface with no view layer. The blast radius of a Postgres or row-security bug is the bank's data, and HCB is a few major versions behind. |
| D2 | The query language is SQL. GraphQL is ruled out, pending one last look at the demo. | GraphQL has no aggregates, no ad hoc joins, no standard filter or sort syntax, and returns trees only. Every one of those would be a custom field we build and maintain. |
| D3 | The AQR is a separate, transformed database, written by Rails. | Data has to pass through Rails to be correct, so it has to be stored somewhere else. |
| D4 | Rows are stored when records change, not computed when read. | Anything an agent filters or sorts by has to be a stored column. A balance that is only a Ruby method sends the agent hunting for it. |
| D5 | One shared Postgres database, not one per user or organization. DuckDB and SQLite files are ruled out. | One change to a large organization would have to reach 80 or more copies, fast. Staff would need a database of everything anyway. Removing a person is no easier with a file per person. |
| D6 | The AQR is its own Postgres instance on its own server. | Its own connection limits and memory caps, and a runaway query has nothing of HCB's to take down. |
| D7 | A caller sees a whole record or none of it. No cell-level security. A field that needs a different audience goes in its own table. | Postgres row security is well supported. Column security per row is not, and it multiplies the rules to get wrong. The AQR's schema is ours to shape, so one HCB model can become two tables. |
| D8 | Inherently sensitive values are left out of the AQR entirely. An agent that needs one fetches it through a separate, single-record tool. | They should never be bulk-queryable, and leaving them out removes most of the need for column rules. |
| D9 | Each row stores access tokens: the organizations whose teams can see it, and the user who owns it where there is one. It does not store a list of user IDs. | An organization token covers about 80 people. Changing someone's role rewrites no rows, so removal takes effect at once. |
| D10 | At query time, HCB works out which tokens the caller holds, from HCB's own database, and the AQR returns only rows carrying one of them. | Nothing about who can see what goes stale inside the AQR. |
| D11 | Action Policy stays the source of truth. A redundancy check expands each row's tokens into users, runs the real policy for each, and alerts on any mismatch. It runs nightly, or after writes. | Tokens duplicate a little policy logic. The check makes drift loud instead of silent. |
| D12 | Authorizing after the query, by checking the rows it returned or touched, is ruled out. | A query can test a value through a join without returning it, and can rename anything it does return. A refused query also can't tell the agent which row was the problem, and a list can't be filtered that way. |
| D13 | Row security is one layer of several. The MCP tool checks the caller is staff on every call, every query goes through the app server, and each layer has its own kill switch. | A hole in one layer should open nothing. |
| D14 | Tables are declared in a Ruby DSL, one class per table: source model, who sees the rows, which other models' changes redo them, and columns with a description for the agent. | It is to the AQR what Jbuilder is to the v4 API. The declared dependencies do three jobs: preloading, knowing when to redo a row, and bounding what a table may read. |
| D15 | The primary key agents see is the public ID. | It is the ID every other surface of HCB uses. |
| D16 | Transparency mode is not supported. | An agent works in the context of its person's organizations. A bulk query surface over every transparent organization is not something we want to ship. |
| D17 | The admin MCP must be able to act as the user MCP. "Pretend not to be an admin" makes a staff member an ordinary user here too. | Permissions are solved once. Wrapping Blazer in a tool call would work for staff and teach us nothing about users. |
| D18 | Writes are requests with a status: `requested`, `approved`, `written`. `written` is set only once the AQR reflects the change. | Agents write and then read back to check. With an asynchronous copy, the read can miss the write unless the status says when it is safe. |
| D19 | Nothing on the Stripe webhook path writes to the AQR inline. Rows are redone in background jobs. | The webhook has to stay fast. |
| D20 | The architecture and the library matter more than the DSL's syntax. The DSL can be redone cheaply. | Most of the time so far went to decisions, not code. |

## 4. How it fits together

```
HCB models ──save──▶ after_commit ──▶ RefreshJob ──▶ AQR base tables (schema: data)
                       minute sweep ─┘                       │
                       nightly rebuild ┘                     ▼
                                              views per tier (admin, auditor, member)
                                                             ▲
agent ──MCP──▶ HCB app server ──▶ staff check ──▶ query check ──▶ tier's read-only login
```

- `app/agent_tables/*_table.rb`: the table classes.
- `AgentDb::Schema`: turns the classes into base tables, views and roles. No migrations.
- `AgentDb::Refresher`, `AgentDb::Watcher`, the sweep and rebuild jobs: keep rows current.
- `AgentDb::Access`: which organizations the caller can read, asked live.
- `AgentDb::Allowlist`, `AgentDb::Query`: check and run one `SELECT`.
- `AgentDb::Tools`: the MCP tools.

## 5. Tables

Rules for every table:

- Named and shaped for someone who has never seen HCB's schema.
- Computed with the code the website uses. No balance is re-derived in SQL.
- Facts, not conclusions (`receipt_count`, not `is_suspicious`).
- Money is `_cents`, times end in `_at`, IDs are public IDs.
- Text a person typed is marked, and agents are told to treat it as data.
- Every model a table reads is either followed or explicitly ignored with a
  reason. A spec fails otherwise.

Built so far: `organizations`, `transactions`, `card_grants`. Staff need much
wider coverage before this is useful; the order is an open item (section 12).

Reader-level restrictions to carry into table design, from the reader sync:
readers cannot see check deposit images, payment details on transfers,
organization account and routing numbers, or payment recipients. They can see
documents and the contractor list. Images and account numbers are out of the
AQR under D8. A payment without its payment details is close to the ledger item
readers already see, so the likely answer is that readers get no payments
table at all.

## 6. Access

Tiers, each its own Postgres login and its own schema of views:

| Tier | Who | Rows |
| --- | --- | --- |
| `admin` | HCB admins | all |
| `auditor` | HCB auditors | all |
| `member` | everyone else (closed in v1) | rows carrying a token they hold |

For the member tier:

1. When a row is rendered, its tokens are stored with it: the organization IDs
   whose teams see it, and the owning user ID if any (a card grant's recipient).
2. When a query runs, Rails reads the caller's organizations and roles from
   HCB's database, including inherited access through parent organizations, and
   hands them to that one transaction under a random, short-lived key.
3. The tier's views return only rows with a matching token.

Staff status is read on every call, so losing a role applies to the next query.

Things that will not fit two kinds of token forever:

- Rows in two organizations (transfers). Handled by naming each side.
- Reimbursements, owned by a user and an organization.
- Legal entity ledgers, which some ledgers hang off instead of an organization.
  This is a third kind of owner and is not designed yet.

Longer term, policies written as scopes (given a user, the records they can
reach, entirely in SQL) would answer both "can this user see this record" and
"who can see this record" from one definition. That is a direction to explore,
not part of v1. The constraints if it is tried: ActiveRecord may generate the
SQL but the check must run wholly in SQL, and the joins must be generated, not
written by hand, so both directions always agree. Bloom filters were considered
for membership and dropped: a false positive is not acceptable here.

## 7. Sensitive and encrypted data

HCB encrypts some columns in Rails, so its Postgres never sees the plain value.
The AQR is a less protected place than the main database.

- Left out under D8: account and routing numbers, card numbers and CVCs, check
  images, documents and other files. A table can list such a column so agents
  know it exists and say "withheld", without storing it.
- Pointers or encrypted placeholders that are swapped for values in the result
  were considered and dropped: agents concatenate, split and search values, and
  a placeholder breaks all three.
- Comments are the hard case. Their text is encrypted in HCB, and searching
  them is a real use ("find the repayments for these donations"). Search needs
  plain text in the AQR. This is not decided; see section 12.

## 8. Freshness

- A save to a table's source model, or to a model it follows, redoes the row
  in a background job within seconds.
- A sweep every minute catches writes that skip callbacks but move `updated_at`.
- A nightly rebuild catches everything else, including deletions.
- Sums that should agree across tables are checked after each sweep, and rows
  that disagree are redone. This also covers a row rendered in the middle of a
  transaction-engine run.
- Every answer says how old its tables are. A table too stale to trust is
  refused rather than answered from.
- `refresh_record` re-renders up to 50 named rows on demand, for an agent about
  to rely on something that may have just changed.

The bar we named: when a cardholder sees "approved" on the terminal, their
agent can see the transaction. Today's path is seconds, not instant, and
`refresh_record` is the bridge. Whether that is enough is open.

## 9. Writes

Out of v1's SQL surface, and designed so they fit later:

- A write is a request. It moves `requested` → `approved` → `written`.
- `approved`: the change is in HCB's database. `written`: the AQR row has been
  redone. The agent polls the request's status, since MCP has no webhooks.
- The regeneration is a background job, so approving stays fast.

## 10. What a query may do

One `SELECT`, over the caller's tier's tables, calling only functions on an
allowlist. Enforced twice, independently:

- In Rails, with Postgres's own parser, before the query runs. The refusal
  names what was refused so the agent can rewrite.
- In Postgres: the tier's login reads only its views, sees none of the catalog,
  calls only listed functions, is read-only, and has a 15-second timeout plus
  memory and connection caps.

Results are capped at 1,000 rows or 256 KB. Every call is logged with the
agent's stated goal, the SQL, the row count and any refusal.

Tools: `describe_data`, `query`, `refresh_record`.

## 11. Deployment and kill switches

- The AQR runs on its own server, private network only, reachable only from
  the app servers. Rails holds the loader's login and never a superuser's.
- The feature is off unless `AGENT_DATABASE_URL` is set.
- Kill switches, any one of which is enough: take the tools out of the MCP
  server, refuse in the app server, shut off the AQR.
- New code must not hurt the rest of HCB: refresh jobs are debounced and must
  not crowd out other queues.

## 12. Where the branch differs from what was decided

| Decided | On the branch | What to do |
| --- | --- | --- |
| D7: whole record or nothing. | Staff tiers follow it: a column a tier can't see doesn't exist in its views. The member tier does not: columns are masked to `NULL` per row by the caller's role, with a `redacted` column naming them. | Nothing for v1, since the member tier is closed. Before opening it, either move role-restricted columns into their own tables, or reverse D7 on purpose. |
| D11: a nightly or after-write check of tokens against Action Policy. | Specs hold the access query to `Authz::Membership`, and hold a column's audience to its policy rule. Nothing checks live data. | Build the nightly check and its alert. |
| D13: a kill switch at the tool layer. | The tools are not registered in the MCP server, and the database URL is the only switch. | Add a feature flag checked on every call before registering the tools. |
| Research Neon as the host. | The second enforcement layer needs a superuser once, which managed Postgres usually doesn't give. The branch assumes a server we run. | Confirm with Neon. If there is no superuser, choose between self-hosting and one layer. |
| D18: write statuses. | Not started. Read tools only. | Spec separately with the write tools. |
| The per-process memory cap on the AQR server. | Written down, never tried on the real systemd unit. | Test on the server before launch. |

## 13. Open questions

1. Can readers see the recipient's email on a card grant? The branch follows
   today's policy (members and above). A Slack thread on why is said to exist.
2. Do comments go in the AQR in plain text? If so, what protects them there:
   Postgres-side column encryption, stricter hosting, or staff-only at first?
3. Does direct SQL leak anything row filtering doesn't cover: timing, row
   counts, gaps in IDs? Needs research before the member tier opens.
4. Is "seconds" fresh enough for the card-approved case, or does that path
   need something faster?
5. How are legal entity ledgers authorized?
6. Is there anything in the Elasticsearch or Typesense model (sync, access
   control) worth borrowing? Not a blocker.
7. Which tables come next, and in what order, for staff coverage?
8. Does the GraphQL demo have an answer to aggregates, filters and joins that
   changes D2? Expected answer: no.

## 14. Next steps

- Build the D11 check and the tool-layer flag (Ian).
- Post this spec to Linear and the engineering channel (Ian).
- Review the library and DSL (Manu).
- Find the card grant email thread (Luke).
- Sync with Kashyap and hand off table-building, now that the shape is settled (Ian).
- Vet Neon against section 12.
- Talk to Sam Potter about running a reporting database at Ambrook (Ian).
