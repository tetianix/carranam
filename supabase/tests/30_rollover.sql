-- Daily rollover: BR-01, BR-07, BR-08, BR-09, growth stages (FR-33/34)
select set_config('test.file', '30_rollover', false);
\set hank 'a0000000-0000-0000-0000-000000000006'
\set iris 'a0000000-0000-0000-0000-000000000007'
\set jack 'a0000000-0000-0000-0000-000000000008'
\set kim  'a0000000-0000-0000-0000-000000000009'
\set carol 'a0000000-0000-0000-0000-000000000003'

-- Pair C in Kyiv, created Monday 2026-12-07
select test.at('2026-12-07 09:00+02');
select test.login(:'hank');
select create_profile('Hank', 'pink');
select (r->>'pair_id') as pair_c, (r->'invite'->>'code') as code_c from (select create_pair('Europe/Kyiv') r) x \gset
select test.login(:'iris');
select create_profile('Iris', 'blue');
select join_pair(:'code_c');
reset role;

-- Three full days, then rollover on day four
select test.set_bowl(:'pair_c', '2026-12-07', 3, 3);
select test.set_bowl(:'pair_c', '2026-12-08', 3, 3);
select test.set_bowl(:'pair_c', '2026-12-09', 3, 3);
select test.at('2026-12-10 00:05+02');
select rollover_due_pairs();
select test.is((test.pet(:'pair_c')).streak, 3, 'three full days give a streak of 3');
select test.is((test.pet(:'pair_c')).level_days, 3, 'and a level of 3');
select test.is((select last_rolled_date from pairs where id = :'pair_c'), date '2026-12-09', 'yesterday is marked as closed');

select rollover_due_pairs();
select test.is((test.pet(:'pair_c')).streak, 3, 'running rollover again changes nothing (idempotent)');

-- Missed day: streak resets, level stays (BR-07, BR-08, US-08)
select test.at('2026-12-11 00:05+02');
select rollover_due_pairs();
select test.is((test.pet(:'pair_c')).streak, 0, 'a missed day resets the streak');
select test.is((test.pet(:'pair_c')).level_days, 3, 'a missed day keeps the level');
select test.is((test.pet(:'pair_c')).sad_on, date '2026-12-11', 'the pet is sad the day after a miss');
select test.is((test.pet(:'pair_c')).recovery_for, null::date, 'no recovery while the feature flag is off');

-- Backlog: four full days processed in one run, growth stage reached
select test.set_bowl(:'pair_c', '2026-12-11', 3, 3);
select test.set_bowl(:'pair_c', '2026-12-12', 3, 3);
select test.set_bowl(:'pair_c', '2026-12-13', 3, 3);
select test.set_bowl(:'pair_c', '2026-12-14', 3, 3);
select test.at('2026-12-15 08:00+02');
select rollover_due_pairs();
select test.is((test.pet(:'pair_c')).level_days, 7, 'several days are processed in one run');
select test.is((test.pet(:'pair_c')).streak, 4, 'streak counts only the days after the miss');
select test.ok('bow' = any ((test.pet(:'pair_c')).accessories), 'level 7 unlocks the bow (Teen)');
select test.ok(not ('scarf' = any ((test.pet(:'pair_c')).accessories)), 'scarf is not unlocked yet');

-- Time zones (BR-01): at 23:30 UTC it is already tomorrow in Kyiv but not in Los Angeles
select pair_id as pair_b from pair_members where user_id = :'carol' and left_at is null \gset
select test.at('2026-12-20 23:30+00');
select rollover_due_pairs();
select test.is((select last_rolled_date from pairs where id = :'pair_c'), date '2026-12-20', 'Kyiv pair has closed Dec 20 (local time 01:30 Dec 21)');
select test.is((select last_rolled_date from pairs where id = :'pair_b'), date '2026-12-19', 'Los Angeles pair has not closed Dec 20 yet (local time 15:30)');
select test.at('2026-12-21 08:30+00');
select rollover_due_pairs();
select test.is((select last_rolled_date from pairs where id = :'pair_b'), date '2026-12-20', 'Los Angeles pair closes Dec 20 after its own midnight');

-- Streak recovery (BR-09), feature flag on
update app_config set recovery_enabled = true;
select test.at('2027-01-04 09:00+02');            -- Monday
select test.login(:'jack');
select create_profile('Jack', 'pink');
select (r->>'pair_id') as pair_d, (r->'invite'->>'code') as code_d from (select create_pair('Europe/Kyiv') r) x \gset
select (upsert_task('me', 'Stretch', p_repeat => 'daily')).id as t_stretch \gset
select test.login(:'kim');
select create_profile('Kim', 'blue');
select join_pair(:'code_d');
reset role;
select test.set_bowl(:'pair_d', '2027-01-04', 3, 3);
select test.set_bowl(:'pair_d', '2027-01-05', 3, 3);
select test.set_bowl(:'pair_d', '2027-01-06', 3, 3);
select test.at('2027-01-07 08:00+02');
select rollover_due_pairs();
-- Jan 7 is missed. Jack completes a task on Jan 8 just after midnight, before the rollover runs.
select test.at('2027-01-08 00:02+02');
select test.login(:'jack');
select complete_task(:'t_stretch', gen_random_uuid());
reset role;
select test.is((test.bowl(:'pair_d', '2027-01-08')).capacity, 3::smallint, 'before rollover the new day has a normal bowl');
select test.at('2027-01-08 00:10+02');
select rollover_due_pairs();
select test.is((test.pet(:'pair_d')).streak, 3, 'during recovery the streak keeps its value');
select test.is((test.pet(:'pair_d')).recovery_for, date '2027-01-07', 'recovery is offered for the missed day');
select test.is((test.bowl(:'pair_d', '2027-01-08')).capacity, 6::smallint, 'the existing bowl becomes a double bowl');
select test.is((test.bowl(:'pair_d', '2027-01-08')).portions_1, 1::smallint, 'portions already earned that day are kept');
select test.is((test.pet(:'pair_d')).sad_on, date '2027-01-08', 'the pet is sad on the recovery day');

select test.set_bowl(:'pair_d', '2027-01-08', 6, 6);
select test.at('2027-01-09 00:10+02');
select rollover_due_pairs();
select test.is((test.pet(:'pair_d')).streak, 4, 'successful recovery continues the streak');
select test.is((test.pet(:'pair_d')).level_days, 4, 'the recovery day counts toward the level');
select test.is((test.pet(:'pair_d')).recovery_for, null::date, 'recovery is closed');

-- A second miss within 7 days is not recoverable
select test.at('2027-01-10 00:10+02');
select rollover_due_pairs();
select test.is((test.pet(:'pair_d')).streak, 0, 'second miss within 7 days resets the streak');
select test.is((test.pet(:'pair_d')).recovery_for, null::date, 'no second recovery within 7 days');

-- Failed recovery
select test.set_bowl(:'pair_d', '2027-01-10', 3, 3);
select test.set_bowl(:'pair_d', '2027-01-11', 3, 3);
select test.set_bowl(:'pair_d', '2027-01-12', 3, 3);
select test.set_bowl(:'pair_d', '2027-01-13', 3, 3);
select test.at('2027-01-15 00:10+02');       -- Jan 14 missed, 7 days after the last recovery
select rollover_due_pairs();
select test.is((test.pet(:'pair_d')).recovery_for, date '2027-01-14', 'recovery is offered again after 7 days');
select test.set_bowl(:'pair_d', '2027-01-15', 3, 3);   -- not enough for a double bowl
select test.at('2027-01-16 00:10+02');
select rollover_due_pairs();
select test.is((test.pet(:'pair_d')).streak, 0, 'failed recovery resets the streak');
select test.is((test.pet(:'pair_d')).sad_on, date '2027-01-16', 'and the pet is sad the next day');
select test.is((test.pet(:'pair_d')).recovery_for, null::date, 'recovery is closed after failing');
select test.is((test.pet(:'pair_d')).level_days, 8, 'level counts every full day: 3 + 1 + 4');

update app_config set recovery_enabled = false;
select test.at('2026-12-07 10:00+02');
