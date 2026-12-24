#!/usr/bin/env bash
# Exercise the startup decisions without using a real Rails app or database.
set -euo pipefail
prepare=$(realpath "$(dirname "$0")/prepare-db.sh")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
mkdir -p bin db/migrate
touch db/migrate/{100_one,200_two}.rb
unset SCHEMA
export PATH="$work/bin:$PATH" DATABASE_URL=unused

cat >bin/psql <<'PSQL'
#!/usr/bin/env bash
cat >/dev/null
if [[ -e asleep ]]; then
  rm asleep
  exit 2
fi
cat versions
PSQL
cat >bin/ruby <<'RAILS'
#!/usr/bin/env bash
[[ $1 == -r./.railway/preload.rb && $2 == bin/rails ]] || exit 2
echo "$3${SCHEMA:+ $SCHEMA}" >>actions
[[ ! -e fail ]]
RAILS
chmod +x bin/{psql,ruby}

check() {
  : >actions
  printf '%s\n' "$1" >versions
  bash "$prepare"
  [[ $(cat actions) == "$2" ]]
}

check new 'db:prepare .railway/schema.rb'
check '' db:migrate
check 100 db:migrate
touch asleep
check $'100\n200\n300' ''
[[ ! -e asleep ]]

# A failed migration must keep the server from starting.
touch fail
echo 100 >versions
if bash "$prepare"; then exit 1; fi
echo ok
