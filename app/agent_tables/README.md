# Agent tables

Each class here is one table in the agents database: a second Postgres that
HCB fills and agents query with SQL. Agents never touch HCB's own database.

A table is a view of HCB written for someone who has never seen our schema.
Rails renders each row (the same models and methods the website uses), stores
it, and renders it again when the record changes.

## Adding a table

Write one class in this folder. There's no migration.

```ruby
class CardGrantsTable < ApplicationTable
  description "Money an organization set aside for one person to spend on a virtual card. One row per grant."

  source { CardGrant.includes(:event, :user) }  # one row per record
  stale_after 10.minutes                         # older than this, agents are warned

  team_rows(:reader) { |grant| grant.event_id }  # who in an organization sees the row
  own_rows(as: :member) { |grant| grant.user_id } # and the person it belongs to

  # Other models' saves change these rows: say which, and how to find the row.
  refresh_when "CardGrant::PreAuthorization", via: :card_grant_id
  refresh_when("StripeCard") { |cards| CardGrant.where(stripe_card_id: cards.select(:id)).pluck(:id) }
  # And which models it reads but doesn't follow, and why that's all right.
  refresh_ignores "Event", "Only its ID is read."

  id "The grant's ID, like cdg_Xk3p."
  url { |grant| urls.card_grant_url(grant) }

  column :amount_cents, :bigint, "What the grant was for, in cents.", team: :reader
  column(:recipient_email, :text, "The address it was sent to.", team: :member, policy: [CardGrantPolicy, :email]) { |grant| grant.email }
  column :risk_note, :text, "Staff's note on the grant."        # staff only: the default
  sensitive :shipping_address, "Where the card was mailed."     # declared, never stored
end
```

Then:

```bash
bin/rails agent_db:sync
```

```bash
TABLE=card_grants bin/rails agent_db:rebuild
```

Deploys run `agent_db:sync`. A table whose file changed is rebuilt by the next
sweep on its own.

`sync` checks its own work and fails if a tier's login role can reach anything
it shouldn't. On a server where the loader isn't a superuser, a superuser runs
`bin/rails agent_db:lock_down` once first (see `AgentDb::Schema`).

## Who sees what

Nothing is visible unless you say so.

| You write | Who sees the column |
| --- | --- |
| nothing | HCB staff (admins and auditors) |
| `staff: :admin` | admins only |
| `team: :reader` / `:member` / `:manager` | staff, and people with that role or higher in the row's organization |
| `sensitive` | nobody. The column is listed so agents know it exists, and never stored |

A table with no `team_rows` or `own_rows` doesn't exist for non-staff at all.

If a policy already has a rule for the field, name it with `policy: [SomePolicy, :field]`.
`spec/agent_db/tables_spec.rb` then fails when the column and the policy disagree.

### Rows that belong to more than one organization

Say `team_rows` once per organization and name each:

```ruby
team_rows(:reader, as: :sender)   { |transfer| transfer.source_event_id }
team_rows(:reader, as: :receiver) { |transfer| transfer.event_id }

column :amount_cents, :bigint, "…", team: :reader                # anyone who sees the row
column :approval_note, :text, "…", team: :manager                # a manager of either
column :sender_memo, :text, "…", team: :manager, of: :sender     # a manager of the sender
```

Someone in either organization sees the row, once. A column is masked by the
highest role they hold in any of the row's organizations. A column about one
side's business says `of:`, and then only their role in that organization
counts, even for the row's owner.

## Rules for columns

- Name things as the website does, not as the database does: `organizations`, not `events`.
- Give agents facts, not conclusions: `receipt_count`, not `is_suspicious`.
- IDs are public IDs (`org_…`, `cdg_…`). Use `public_id_of(Model, id)`.
- Money is `_cents` and `:bigint`. Times end in `_at`.
- Mark text a person typed with `user_written: true`. Agents are told to treat it as data.
- Compute values with the code the website uses. Don't re-derive a balance in SQL.
- Load what a batch needs once with `batch { |records| … }`, not once per row.

## Keeping rows fresh

- A save to the source model, or to a model named in `refresh_when`, re-renders the row within seconds.
- Every minute a sweep re-renders records whose `updated_at` moved, which catches `update_all`.
- Every night the table is rebuilt, which catches everything else, including deleted records.

Every model a table reads has to be in `refresh_when` or `refresh_ignores`.
`spec/agent_db/tables_spec.rb` fails if one is in neither, so a new `includes`
can't quietly add something the table doesn't follow.

Prefer `refresh_when "Model", via: :foreign_key` to a block. It's read off the
record as it's saved, so it still works when the record is destroyed, and it
finds the row the record pointed at before a change as well as after. A block
only sees records as they are now.

### Rows that depend on other tables' rows

A column with `references: :other_table` ties the two rows together. When a
row's reference changes (a transaction moves to another organization), or the
row appears or goes away, the rows on both ends are redone. Nothing to write.

A figure that should equal a sum over another table gets a check:

```ruby
reconcile "balance_cents plus uncharged_fee_cents equals the sum of the organization's transactions", <<~SQL
  SELECT o._source_id FROM data.organizations o … WHERE o.balance_cents + o.uncharged_fee_cents IS DISTINCT FROM …
SQL
```

The SQL runs in the agents database after every sweep and returns the rows
that disagree. They're redone. If any still disagree, the count shows as
`unreconciled_rows` in `table_freshness`, answers that use the table carry a
warning, and the error tracker hears about it.

A write that skips both callbacks and `updated_at` (`update_columns`) waits for the
nightly rebuild. If that's too long for a column, add `touch` where the write happens.

## What a query may do

A query is one `SELECT` over the tables its tier can see, calling functions
from the list in `AgentDb::Allowlist`. Operators, casts, `CASE`, `COALESCE`
and the like all work. Anything else is refused, twice:

- **In Rails, before it runs.** `AgentDb::Allowlist.check!` reads the query
  with Postgres's own parser (the `pg_query` gem) and refuses a table, schema
  or function that isn't allowed, wherever in the query it is. The refusal
  names what was refused, so the agent can write the query another way, and
  is kept in `meta.query_log`.
- **In Postgres, on its own.** A tier's login role can read the views in its
  schema and nothing in `pg_catalog` or `information_schema`. It can call the
  listed functions, the ones behind operators and casts, and no others. It's
  read-only, times out, and Postgres doesn't keep the text of what it runs
  (`track_activities = off`), so one session can't read another's SQL.

Either is enough by itself. There are two so a mistake in one opens nothing.
`spec/agent_db/tiers_spec.rb` tries every attack both ways.

A harmless function that isn't listed is refused until someone adds it. Add
its name to `AgentDb::Allowlist::FUNCTIONS` and run `agent_db:sync` (as a
superuser, or `agent_db:lock_down` where the loader isn't one). Both layers
read that one list.

## The server it runs on

The second layer needs a superuser once: only one can take Postgres's own
catalog and functions away from a role. So the agents database runs on a
Postgres server we run ourselves, where we hold that login. A managed
Postgres usually doesn't give one out. Without it the Rails check still
works, and that is one layer, not two.

Set it up the way HCB's other Postgres servers are, following the
[Postgres runbook](https://hcb-developers.pages.dev/production/postgres):
Postgres 15 from the PGDG apt packages, run by systemd, on a server of its
own. These are the steps that differ, and why.

1. **Its own server, not HCB's database server.** An agent's query is
   somebody's arbitrary SQL. If one goes wrong it should have nothing of
   HCB's to slow down or take with it.
2. **On the private network, with no public port.** Only Rails connects.
   Set `listen_addresses` to the private address, allow only the app
   servers' private addresses in `pg_hba.conf` (with `scram-sha-256`), and
   leave 5432 closed in the firewall.
3. **Make the database and the loader's login.** As `postgres`:

   ```sql
   CREATE ROLE hcb_agent_loader LOGIN PASSWORD '…';
   CREATE DATABASE hcb_agents OWNER hcb_agent_loader;
   ```

   The loader owns the database and is the only login that writes. It isn't
   a superuser.
4. **Lock it down, once, as the superuser.** From a machine with HCB's code
   and `secret_key_base` (the tiers' passwords are derived from it):

   ```bash
   AGENT_DATABASE_URL=postgres://postgres:…@<server>/hcb_agents bin/rails agent_db:lock_down
   ```

   This makes the three tier logins and takes the catalog and every
   function off the list away from them. Run it again after a Postgres
   major upgrade, and after adding a function to the list.
5. **Give Rails the loader's URL, and nothing else.** Set
   `AGENT_DATABASE_URL` to the loader's login in HCB's environment. Rails
   works out the tiers' logins from it. The superuser's password never goes
   in the app.
6. **Sync.** `bin/rails agent_db:sync` runs on every deploy. It builds the
   tables and views and then checks the lock-down from the outside: it
   fails, naming what's reachable, if a tier can read any catalog table or
   call any function that isn't on the list.
7. **Cap memory, so one query can't take the server down.** `work_mem` and
   the 15-second timeout limit a query, but a single large value can still
   ask for a lot of memory at once. Put a limit on each Postgres process
   and on the service as a whole with a systemd drop-in
   (`systemctl edit postgresql@15-main`):

   ```ini
   [Service]
   LimitAS=900M
   MemoryMax=6G
   ```

   `LimitAS` is per process and has to leave room for `shared_buffers`: 900M
   goes with `shared_buffers = 128MB`. With it, a runaway query gets an
   "out of memory" error and other sessions carry on. `MemoryMax` is the
   backstop for the whole service; set it below the server's memory.
   Then lower `AGENT_DATABASE_ROLE_CONNECTIONS` (10 by default, per tier)
   until that many queries at the cap fit in `MemoryMax`, and run
   `agent_db:lock_down` again to apply it.

   **Not tested here.** A per-process address-space limit was tried by hand
   on Linux with `ulimit -v`. This systemd unit was not, and nothing in the
   specs covers it (macOS doesn't enforce the limit). Try a query that
   builds a very large value on the real server before relying on it.
