-- Access control: section 6 of the specification
select set_config('test.file', '40_access_control', false);
\set alice 'a0000000-0000-0000-0000-000000000001'
\set bob   'a0000000-0000-0000-0000-000000000002'
\set carol 'a0000000-0000-0000-0000-000000000003'
\set eve   'a0000000-0000-0000-0000-000000000005'
select test.at('2026-12-07 10:00+02');
select pair_id as pair_a from pair_members where user_id = :'alice' and left_at is null \gset
select pair_id as pair_b from pair_members where user_id = :'carol' and left_at is null \gset
select id as t_a from tasks where pair_id = :'pair_a' and title = 'Laundry' \gset
select id as t_a_personal from tasks where pair_id = :'pair_a' and title = 'Workout' \gset

-- Carol (pair B) sees nothing of pair A
select test.login(:'carol');
select test.is((select count(*) from tasks where pair_id = :'pair_a'), 0::bigint, 'tasks of another pair are invisible');
select test.is((select count(*) from completions where pair_id = :'pair_a'), 0::bigint, 'completions of another pair are invisible');
select test.is((select count(*) from daily_bowls where pair_id = :'pair_a'), 0::bigint, 'bowls of another pair are invisible');
select test.is((select count(*) from pet_state where pair_id = :'pair_a'), 0::bigint, 'pet of another pair is invisible');
select test.is((select count(*) from pairs where id = :'pair_a'), 0::bigint, 'another pair is invisible');
select test.is((select count(*) from v_today), 1::bigint, 'v_today shows only the caller''s pair');
select test.is((select pair_id from v_today)::text, :'pair_b', 'and it is the right pair');
select test.is((select count(*) from v_week), 7::bigint, 'v_week shows seven days of the caller''s pair only');
select test.is((select count(*) from profiles), 2::bigint, 'only own and partner''s profiles are visible');
select test.is((select count(*) from profiles where id = :'alice'), 0::bigint, 'a stranger''s profile is invisible');

-- No direct writes; RPCs reject other pairs' rows
select test.throws(format($q$insert into tasks (pair_id, owner, title) values (%L, 'shared', 'x')$q$, :'pair_b'),
                   'permission denied for table tasks', 'tasks cannot be inserted directly');
select test.throws(format($q$update daily_bowls set portions_1 = 3 where pair_id = %L$q$, :'pair_b'),
                   'permission denied for table daily_bowls', 'the bowl cannot be edited directly');
select test.throws($$update pet_state set streak = 100$$, 'permission denied for table pet_state', 'the streak cannot be edited directly');
select test.throws($$update pair_members set slot = 1$$, 'permission denied for table pair_members', 'membership cannot be edited directly');
select test.throws($$select * from notification_queue$$, 'permission denied for table notification_queue', 'the notification queue is private');
select test.throws(format('select complete_task(%L, gen_random_uuid())', :'t_a'), 'not_found', 'a task of another pair cannot be completed');
select test.throws(format('select delete_task(%L)', :'t_a_personal'), 'not_found', 'a task of another pair cannot be deleted');
select test.throws(format('select recompute_bowl(%L, %L)', :'pair_a', '2026-12-07'), 'permission denied for function recompute_bowl', 'internal functions are not callable');
select test.throws($$select rollover_due_pairs()$$, 'permission denied for function rollover_due_pairs', 'rollover is not callable by users');

-- Own data is writable through allowed paths
select test.lives($$update notification_prefs set evening_nudge = false where user_id = auth.uid()$$, 'own notification settings can be changed');
select test.is((select count(*) from notification_prefs), 1::bigint, 'only own notification settings are visible');

-- A user without a pair
select test.login(:'eve');
select test.is((select count(*) from tasks), 0::bigint, 'a member of another pair sees none of these tasks');

-- Anonymous role
select set_config('role', 'anon', false);
select test.throws($$select * from tasks$$, 'permission denied for table tasks', 'anonymous users cannot read tasks');
select test.throws($$select create_pair('Europe/Kyiv')$$, 'permission denied for function create_pair', 'anonymous users cannot call RPCs');
reset role;
