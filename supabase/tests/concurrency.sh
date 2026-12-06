#!/usr/bin/env bash
# Two sessions write to the same pair at the same time (BR-03 and bowl consistency).
set -euo pipefail
U1=a0000000-0000-0000-0000-000000000012
U2=a0000000-0000-0000-0000-000000000013
NOW="2027-03-01 10:00+02"

$PSQL <<SQL
insert into auth.users (id) values ('$U1'), ('$U2');
select set_config('test.file', 'concurrency', false);
select test.at('$NOW');
select test.login('$U1');
select create_profile('Nina', 'pink');
select (r->'invite'->>'code') as code from (select create_pair('Europe/Kyiv') r) x \gset
select test.login('$U2');
select create_profile('Oleg', 'blue');
select join_pair(:'code');
select test.login('$U1');
select upsert_task('me', 'P0');
select upsert_task('me', 'P1');
select upsert_task('shared', 'S');
select test.login('$U2');
select upsert_task('me', 'P2');
SQL

task() { $PSQL -At -c "select id from tasks where title = '$1' and created_at = timestamptz '$NOW'"; }
P0=$(task P0); P1=$(task P1); P2=$(task P2); S=$(task S)
PAIR=$($PSQL -At -c "select pair_id from tasks where id = '$P1'")

session() {  # user, task, sleep-before-commit
  $PSQL <<SQL
begin;
select test.at('$NOW');
select test.login('$1');
select complete_task('$2', gen_random_uuid());
select pg_sleep($3);
commit;
SQL
}

# Make sure today's bowl row already exists, so the sessions really race on it.
session "$U1" "$P0" 0 >/dev/null

# Different tasks, overlapping transactions: both portions must land.
session "$U1" "$P1" 2 >/dev/null & a=$!
sleep 0.5
session "$U2" "$P2" 0 >/dev/null & b=$!
wait $a $b

$PSQL <<SQL
select set_config('test.file', 'concurrency', false);
select test.is((test.bowl('$PAIR', '2027-03-01')).portions_1, 2::smallint, 'overlapping completions of different tasks: half 1 = P0 + P1');
select test.is((test.bowl('$PAIR', '2027-03-01')).portions_2, 1::smallint, 'overlapping completions of different tasks: half 2 = P2');
SQL

# The same shared task from both members at once: one completion, one portion per half.
session "$U1" "$S" 2 >/dev/null & a=$!
sleep 0.5
session "$U2" "$S" 0 >/dev/null & b=$!
wait $a $b

$PSQL <<SQL
select set_config('test.file', 'concurrency', false);
select test.is((test.bowl('$PAIR', '2027-03-01')).portions_1, 3::smallint, 'concurrent completions: half 1 = P0 + P1 + shared');
select test.is((test.bowl('$PAIR', '2027-03-01')).portions_2, 2::smallint, 'concurrent completions: half 2 = P2 + shared');
select test.is((select count(*) from completions where task_id = '$S'), 1::bigint, 'a shared task completed by both at once is stored once');
SQL
