-- Tasks and the bowl: FR-10–FR-17, BR-02–BR-06, BR-11
-- Pair A: alice (slot 1), bob (slot 2), Europe/Kyiv. Monday 2026-12-07.
select set_config('test.file', '20_tasks_and_bowl', false);
\set alice   'a0000000-0000-0000-0000-000000000001'
\set bob     'a0000000-0000-0000-0000-000000000002'
select test.at('2026-12-07 10:00+02');
select pair_id as pair_a from pair_members where user_id = :'alice' and left_at is null \gset

select test.login(:'alice');

-- Validation
select test.throws($$select upsert_task('me', '   ')$$, 'validation_error', 'empty title is rejected');
select test.throws($$select upsert_task('someone', 'X')$$, 'validation_error', 'unknown owner is rejected');
select test.throws($$select upsert_task('me', 'X', p_repeat => 'custom')$$, 'validation_error', 'custom repeat needs weekdays');
select test.throws($$select upsert_task('me', 'X', p_repeat => 'daily', p_repeat_days => '{1}')$$, 'validation_error', 'weekdays only with custom repeat');

-- Tasks for me, for the partner, shared
select (upsert_task('me', 'Workout', p_repeat => 'daily')).id as t_workout \gset
select (upsert_task('partner', 'Yoga', p_repeat => 'daily')).id as t_yoga \gset
select (upsert_task('shared', 'Clean the kitchen')).id as t_kitchen \gset
select test.is((select owner_slot from tasks where id = :'t_workout'), 1::smallint, '"me" maps to the caller''s slot');
select test.is((select owner_slot from tasks where id = :'t_yoga'), 2::smallint, '"partner" maps to the other slot (FR-10)');
select test.is((select owner_slot from tasks where id = :'t_kitchen'), null::smallint, 'shared task has no slot');

-- Only the owner completes or edits a personal task
select test.throws(format('select complete_task(%L, gen_random_uuid())', :'t_yoga'), 'not_owner', 'alice cannot complete bob''s task');
select test.throws(format($q$select upsert_task('partner', 'Yoga!', p_id => %L)$q$, :'t_yoga'), 'not_owner', 'alice cannot edit bob''s task');

-- Completing a personal task feeds the owner's half (FR-15, US-02)
\set c1 'c0000000-0000-0000-0000-000000000001'
select complete_task(:'t_workout', :'c1');
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_1, 1::smallint, 'personal task adds a portion to the owner''s half');
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_2, 0::smallint, 'partner''s half is untouched');

-- Idempotency and once-per-period
select complete_task(:'t_workout', :'c1');
select complete_task(:'t_workout', gen_random_uuid());
select test.is((select count(*) from completions where task_id = :'t_workout'), 1::bigint, 'retries and repeat taps create one completion per day');
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_1, 1::smallint, 'and add the portion only once');

-- Shared task feeds both halves, once (BR-03, US-03)
select test.login(:'bob');
select complete_task(:'t_kitchen', gen_random_uuid());
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_1, 2::smallint, 'shared task adds to half 1');
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_2, 1::smallint, 'shared task adds to half 2');
select test.is((select user_id from completions where task_id = :'t_kitchen')::text, :'bob', 'completion records who did it');
select test.login(:'alice');
select complete_task(:'t_kitchen', gen_random_uuid());
select test.is((select count(*) from completions where task_id = :'t_kitchen'), 1::bigint, 'second member completing a shared task does not duplicate it');
select test.is((select user_id from completions where task_id = :'t_kitchen')::text, :'bob', 'the original completer is kept');
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_1, 2::smallint, 'no extra portion for the repeat');

-- Cap of 3 per half (BR-02)
select (upsert_task('me', 'Extra 1')).id as t_x1 \gset
select (upsert_task('me', 'Extra 2')).id as t_x2 \gset
select (upsert_task('me', 'Extra 3')).id as t_x3 \gset
select complete_task(:'t_x1', gen_random_uuid());
select complete_task(:'t_x2', gen_random_uuid());
select complete_task(:'t_x3', gen_random_uuid());
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_1, 3::smallint, 'half is capped at 3 (BR-02)');
select test.is((select count(*) from completions c join tasks t on t.id = c.task_id
                 where c.counted_date = '2026-12-07' and (t.owner_slot = 1 or t.owner = 'shared')), 5::bigint,
               'completions beyond the cap are still recorded');

-- Undo recomputes: a capped completion refills the freed portion (US-05)
select undo_completion(:'t_x1');
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_1, 3::smallint, 'undo with a spare completion keeps the half full');
select undo_completion(:'t_x2');
select undo_completion(:'t_x3');
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_1, 2::smallint, 'undo removes portions once no spare remains');
select test.throws(format('select undo_completion(%L)', :'t_x1'), 'not_found', 'undoing a task that is not done fails');

-- Quantity goals (FR-13, US-07)
select test.login(:'bob');
select (upsert_task('me', 'Read', p_goal_count => 5, p_goal_unit => 'chapters')).id as t_read \gset
select complete_task(:'t_read', gen_random_uuid(), 2);
select test.is((select completed from completions where task_id = :'t_read'), false, '2/5 is not complete');
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_2, 1::smallint, 'partial progress adds no portion');
select complete_task(:'t_read', gen_random_uuid(), 5);
select test.is((select progress from completions where task_id = :'t_read'), 5, 'progress can be raised to the goal');
select test.is((select completed from completions where task_id = :'t_read'), true, '5/5 is complete');
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_2, 2::smallint, 'reaching the goal adds a portion');
select undo_completion(:'t_read', 3);
select test.is((select completed from completions where task_id = :'t_read'), false, 'lowering progress un-completes');
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_2, 1::smallint, 'and removes the portion');

-- Custom repeat is only completable on its weekdays
select (upsert_task('me', 'Wednesday gym', p_repeat => 'custom', p_repeat_days => '{3}')).id as t_wed \gset
select test.throws(format('select complete_task(%L, gen_random_uuid())', :'t_wed'), 'not_scheduled', 'custom task cannot be completed on another weekday');

-- Delete permissions (BR-11)
select test.throws(format('select delete_task(%L)', :'t_workout'), 'not_owner', 'bob cannot delete alice''s personal task');
select test.lives(format('select delete_task(%L)', :'t_kitchen'), 'either member can delete a shared task');
select test.throws(format('select complete_task(%L, gen_random_uuid())', :'t_kitchen'), 'task_deleted', 'a deleted task cannot be completed');
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_2, 1::smallint, 'portions already earned stay after deleting the task');

-- One-off and weekly period keys; past days are frozen (BR-04, BR-06)
select test.login(:'alice');
select (upsert_task('me', 'Buy a gift')).id as t_gift \gset
select (upsert_task('me', 'Laundry', p_repeat => 'weekly')).id as t_laundry \gset
select complete_task(:'t_gift', gen_random_uuid());
select complete_task(:'t_laundry', gen_random_uuid());
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_1, 3::smallint, 'monday: workout, kitchen, gift, laundry capped at 3');

select test.at('2026-12-08 10:00+02');   -- Tuesday
select complete_task(:'t_workout', gen_random_uuid());
select complete_task(:'t_gift', gen_random_uuid());
select complete_task(:'t_laundry', gen_random_uuid());
select test.is((select count(*) from completions where task_id = :'t_workout'), 2::bigint, 'daily task gets a new completion on a new day');
select test.is((select count(*) from completions where task_id = :'t_gift'), 1::bigint, 'one-off task cannot be completed a second time');
select test.is((select count(*) from completions where task_id = :'t_laundry'), 1::bigint, 'weekly task is completed once per week');
select test.is((test.bowl(:'pair_a', '2026-12-08')).portions_1, 1::smallint, 'tuesday bowl counts only tuesday''s new completion');

select undo_completion(:'t_gift');
select test.is((select count(*) from completions where task_id = :'t_gift'), 0::bigint, 'one-off completion can be undone later');
select test.is((test.bowl(:'pair_a', '2026-12-07')).portions_1, 3::smallint, 'monday''s bowl is not changed by a later undo (BR-06)');

select test.at('2026-12-14 10:00+02');   -- next Monday
select complete_task(:'t_laundry', gen_random_uuid());
select test.is((select count(*) from completions where task_id = :'t_laundry'), 2::bigint, 'weekly task can be completed again the next week');
select test.at('2026-12-07 10:00+02');
reset role;
