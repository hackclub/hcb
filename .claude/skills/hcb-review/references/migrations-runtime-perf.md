# Migrations, Runtime, Database & Performance Invariants

No guide in `docs/` owns migrations; `strong_migrations` is configured (`config/initializers/strong_migrations.rb`) and CI runs each new migration plus its rollback.

## Zero-Downtime Schema Migrations (`db/migrate/`, `db/functions/`)
Always test every migration against one question: **will the previous deploy's running code continue working during and after the migration?**
- **Indexes:** Require `disable_ddl_transaction!` and `algorithm: :concurrently`; `if_not_exists: true` is preferred (`P3` if missing). When adding a concurrent index that could have failed earlier, drop any leftover invalid index first (otherwise `if_not_exists` skips it). Before adding `unique: true` on a populated table, verify existing duplicates are cleaned up and check whether `WHERE deleted_at IS NULL` is needed for `acts_as_paranoid` models.
- **Foreign keys:** Add with `validate: false`, then `validate_foreign_key` as a separate step (a later migration, or later in the same migration under `disable_ddl_transaction!`, as recent HCB migrations do).
- **`NOT NULL` on existing tables:** Add an unvalidated `CHECK (col IS NOT NULL)` constraint → validate it → `change_column_null` → drop the check constraint.
- **Removing columns:** Staged across deploys — stop reading/writing and add to `self.ignored_columns` in deploy 1; `remove_column` (with `safety_assured` + deploy-order comment) in deploy 2. Never add, backfill, and drop a live column in one deploy.
- **Data backfills:** Never run unbatched `UPDATE`s or live application-model backfills inside `db/migrate/`. Large or slow backfills belong in `app/tasks/maintenance/` (`MaintenanceTasks`); a small, batched, migration-local-model backfill that must ship with the schema change is acceptable when the migration explains why.
- **SQL functions (`fx` gem):** Stored as versioned files under `db/functions/*_vNN.sql`. Changes must create a new version file — **never** edit an existing version file in place.

## Request Timeouts, Outbound Clients & Rate Limiting
- **30-second `Rack::Timeout`:** Active outside development. Slow third-party or LLM calls belong in background jobs. Any new or changed synchronous outbound call on a request path must set an explicit timeout under 30s and handle errors; do not assume the client sets one, and note that HCB configures RubyLLM's request timeout to 60s (`config/initializers/squishling.rb`). `Rack::Timeout`'s error is not a `StandardError`, so `rescue => e` does not catch it: an external POST cut off this way has an unknown outcome, which is another reason sends need deterministic idempotency keys.
- **Coolhand capture privacy:** Global `capture` defaults to `false` (off in test). Never enable capture on calls sending PII, credentials, or signed file URLs.
- **`Rack::Attack` (`config/initializers/rack_attack.rb`):** Enabled in production, or when `RACK_ATTACK_ENABLED` is set; its specs turn it on with `Rack::Attack.enabled = true`. Rules key on `action_dispatch.remote_ip` and string cookie keys. Any new expensive unauthenticated or public endpoint needs an explicit throttle, with a spec.

## ActiveRecord, Callbacks, Bulk Writes & Soft-Deletes
- **Helper scoping:** `include_all_helpers = false` (explicit includes live in `ApplicationHelper` or the specific controller).
- **Bulk writes bypass invariants:** `update_column(s)`, `update_all`, `insert_all`, `upsert_all`, and `delete_all` skip validations, callbacks, `PaperTrail` versions, AASM guards, counter caches, and `Ledger::Item#refresh!`. Verify no downstream invariant depends on skipped hooks.
- **Callback & commit ordering:** `after_create_commit` / `after_commit` runs after the **outermost** transaction commits; verify enqueued jobs or post-commit hooks do not rely on sibling records created later or miss uncommitted state.
- **Encrypted & soft-deleted queries:** `order`, `LIKE`, raw SQL, or (without a `blind_index`) `where`/uniqueness validations on Lockbox encrypted attributes query nonexistent columns (P1); see `false-positives.md` for what does work. `acts_as_paranoid` hides soft-deleted rows from associations, joins, uniqueness validations, and ActiveJob GlobalID deserialization (`DeserializationError` if soft-deleted before job runs).
- **Dev/maintenance scripts:** Scripts that mutate or delete data must guard against non-local `DATABASE_URL` hosts, not just `Rails.env.development?`.

## Query Performance, Pagination & Caching
- **CI never catches N+1s:** `action_on_strict_loading_violation = :log` only logs and Bullet runs in development only. Inspect loops over associations and per-record balance/count calls manually on tables that grow with org history.
- **Unbounded in-memory work:** Flag loading full org-wide collections into Ruby (`.to_a`, `.sort_by`, per-row balance queries). In API v4, `paginate_cursor` performs an `Array#index` scan over the materialized collection — inputs must already be bounded and ordered.
- **Pagination stability & indexes:** Kaminari offset paging over changing sets (running balances, merged pending/settled lists) can skip or duplicate rows; ensure deterministic tie-breakers. New filters, sorts, or incremental `updated_at`/FK reads on large tables need a supporting index.
- **Cache key completeness (`Rails.cache.fetch`):** Every input that changes the cached output — viewer role/permissions, public vs private org visibility, filters, locale/format — must be part of the cache key.
