#!/usr/bin/env bash
# Wake Postgres and check the schema in one connection. An unavailable database
# must never be confused with a new preview that needs its initial seed data.
set -euo pipefail
export PGCONNECT_TIMEOUT=3
until versions=$(psql -XwqAt -v ON_ERROR_STOP=1 "$DATABASE_URL" <<'SQL'
SELECT to_regclass('schema_migrations') IS NOT NULL AS initialized \gset
\if :initialized
SELECT version FROM schema_migrations ORDER BY version COLLATE "C";
\else
SELECT 'new';
\endif
SQL
); do
  if (( SECONDS >= 120 )); then
    echo "[railway] Postgres unavailable after 120s" >&2
    exit 1
  fi
  sleep 0.2
done

if [[ $versions == new ]]; then
  echo "[railway] preparing new database"
  export SCHEMA=.railway/schema.rb
  exec ruby -r./.railway/preload.rb bin/rails db:prepare
fi

# Use the same byte ordering as the SQL query. An empty migrations table
# still needs db:migrate when the image includes migrations.
pending=$(find db/migrate -maxdepth 1 -name '[0-9]*_*.rb' -printf '%f\n' |
  cut -d_ -f1 | LC_ALL=C sort -u | LC_ALL=C comm -23 - <(printf '%s\n' "$versions"))
if [[ -n $pending ]]; then
  echo "[railway] migrating database"
  exec ruby -r./.railway/preload.rb bin/rails db:migrate
fi
echo "[railway] schema up to date"
