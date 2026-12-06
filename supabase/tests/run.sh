#!/usr/bin/env bash
# Runs the database test suite against a fresh local Postgres (16+).
# Usage: supabase/tests/run.sh            (needs initdb/pg_ctl/psql on PATH or PG_BIN set)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
PG_BIN="${PG_BIN:-$(dirname "$(command -v initdb || echo /usr/lib/postgresql/16/bin/initdb)")}"
work="$(mktemp -d)"
port="${PGPORT_TEST:-55432}"
trap '"$PG_BIN/pg_ctl" -D "$work/data" stop -m fast >/dev/null 2>&1 || true; rm -rf "$work"' EXIT

"$PG_BIN/initdb" -D "$work/data" -A trust -U postgres >/dev/null
"$PG_BIN/pg_ctl" -D "$work/data" -o "-p $port -k $work" -l "$work/log" start >/dev/null
psql_run() { psql -h "$work" -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -q "$@"; }

psql_run -f "$here/local/00_supabase_stubs.sql"
for f in "$here"/../migrations/*.sql; do psql_run -f "$f"; done
psql_run -f "$here/00_harness.sql"
for f in "$here"/[1-9]*.sql; do psql_run -f "$f" >/dev/null || { echo "FAIL | $(basename "$f") | test file aborted with an unexpected error"; exit 1; }; done

# Concurrency: two sessions complete tasks of the same pair at the same time.
if [ -f "$here/concurrency.sh" ]; then
  PSQL="psql -h $work -p $port -U postgres -d postgres -v ON_ERROR_STOP=1 -q" bash "$here/concurrency.sh" >/dev/null
fi

psql_run -At -F ' | ' -c "select case when ok then 'ok  ' else 'FAIL' end, file, description, coalesce(detail, '')
                         from test.results order by n" > "$work/results.txt"
cat "$work/results.txt"
total=$(wc -l < "$work/results.txt")
failed=$(grep -c '^FAIL' "$work/results.txt" || true)
echo
echo "$((total - failed)) passed, $failed failed, $total total"
[ "$failed" -eq 0 ]
