-- Notifications (section 11) and pair lifecycle (FR-06, account deletion)
select set_config('test.file', '50_notifications_and_lifecycle', false);
\set liam 'a0000000-0000-0000-0000-000000000010'
\set mia  'a0000000-0000-0000-0000-000000000011'

select test.at('2027-02-01 09:00+02');   -- Monday
select test.login(:'liam');
select create_profile('Liam', 'pink');
select (r->>'pair_id') as pair_e, (r->'invite'->>'code') as code_e from (select create_pair('Europe/Kyiv') r) x \gset
select test.login(:'mia');
select create_profile('Mia', 'blue');
select join_pair(:'code_e');

-- Reminders go to the owner of a personal task and to both members for a shared task
select test.login(:'liam');
select (upsert_task('me', 'Meds', p_remind_time => '18:00', p_repeat => 'daily')).id as t_meds \gset
select (upsert_task('shared', 'Groceries', p_remind_time => '19:00')).id as t_groc \gset
select (upsert_task('me', 'Too late', p_remind_time => '08:00')).id as t_late \gset
reset role;
select test.is((select count(*) from notification_queue where payload->>'task_id' = :'t_meds'), 1::bigint, 'personal reminder is queued once');
select test.is((select user_id from notification_queue where payload->>'task_id' = :'t_meds')::text, :'liam', 'personal reminder goes to the owner only');
select test.is((select send_after from notification_queue where payload->>'task_id' = :'t_meds'), timestamptz '2027-02-01 18:00+02', 'reminder time is in the pair''s time zone');
select test.is((select count(*) from notification_queue where payload->>'task_id' = :'t_groc'), 2::bigint, 'shared reminder goes to both members');
select test.is((select count(*) from notification_queue where payload->>'task_id' = :'t_late'), 0::bigint, 'a reminder time already past today is not queued');

-- Editing the reminder time moves the queued reminder instead of duplicating it
select test.login(:'liam');
select upsert_task('me', 'Meds', p_id => :'t_meds', p_remind_time => '20:00', p_repeat => 'daily');
reset role;
select test.is((select count(*) from notification_queue where payload->>'task_id' = :'t_meds'), 1::bigint, 'editing does not duplicate the reminder');
select test.is((select send_after from notification_queue where payload->>'task_id' = :'t_meds'), timestamptz '2027-02-01 20:00+02', 'editing moves the reminder');

-- Deleting a task drops its pending reminder
select test.login(:'liam');
select delete_task(:'t_groc');
reset role;
select test.is((select count(*) from notification_queue where payload->>'task_id' = :'t_groc'), 0::bigint, 'deleting a task drops its reminders');

-- Partner filled their half
select test.login(:'mia');
select (upsert_task('me', 'A')).id as m1 \gset
select (upsert_task('me', 'B')).id as m2 \gset
select (upsert_task('me', 'C')).id as m3 \gset
select complete_task(:'m1', gen_random_uuid());
select complete_task(:'m2', gen_random_uuid());
reset role;
select test.is((select count(*) from notification_queue where kind = 'partner_done' and payload->>'pair_id' = :'pair_e'), 0::bigint, 'no partner notification before the half is full');
select test.login(:'mia');
select complete_task(:'m3', gen_random_uuid());
reset role;
select test.is((select count(*) from notification_queue where kind = 'partner_done' and user_id = :'liam'), 1::bigint, 'liam is told that mia filled her half');
select test.is((select count(*) from notification_queue where kind = 'partner_done' and user_id = :'mia'), 0::bigint, 'mia is not notified about herself');
select test.login(:'mia');
select undo_completion(:'m3');
select complete_task(:'m3', gen_random_uuid());
reset role;
select test.is((select count(*) from notification_queue where kind = 'partner_done' and payload->>'pair_id' = :'pair_e'), 1::bigint, 'the partner notification is sent at most once a day');

-- Evening nudge is queued by the rollover for each member, respecting preferences
update notification_prefs set evening_nudge = false where user_id = :'mia';
select test.at('2027-02-02 00:10+02');
select rollover_due_pairs();
select test.is((select count(*) from notification_queue where kind = 'evening_nudge' and user_id = :'liam'), 1::bigint, 'evening nudge is queued');
select test.is((select send_after from notification_queue where kind = 'evening_nudge' and user_id = :'liam'), timestamptz '2027-02-02 20:30+02', 'at 20:30 pair time');
select test.is((select count(*) from notification_queue where kind = 'evening_nudge' and user_id = :'mia'), 0::bigint, 'a member who turned it off gets none');
select test.is((select count(*) from notification_queue where payload->>'task_id' = :'t_meds' and dedupe_key like '%2027-02-02'), 1::bigint, 'rollover queues the day''s reminders for repeating tasks');

-- Leaving a pair (FR-06)
select test.login(:'liam');
select leave_pair();
reset role;
select test.ok((select archived_at is not null from pairs where id = :'pair_e'), 'leaving archives the pair');
select test.is((select count(*) from pair_members where pair_id = :'pair_e' and left_at is null), 0::bigint, 'both memberships are closed');
select test.login(:'mia');
select test.is((select count(*) from tasks where pair_id = :'pair_e'), 0::bigint, 'archived data is no longer shown in the app');
select test.lives($$select create_pair('Europe/Kyiv')$$, 'a member can start a new pair after leaving');
reset role;
select test.at('2027-02-05 00:10+02');
select test.ok((select last_rolled_date from pairs where id = :'pair_e') = date '2027-02-01', 'archived pairs are skipped by the rollover');
select rollover_due_pairs();
select test.ok((select last_rolled_date from pairs where id = :'pair_e') = date '2027-02-01', 'archived pairs stay untouched');

-- Account deletion keeps the partner's history intact
select test.lives(format('delete from auth.users where id = %L', :'liam'), 'a user with history can be deleted');
select test.is((select count(*) from completions where pair_id = :'pair_e' and user_id is null), 0::bigint, 'mia''s completions are unaffected');
select test.is((select count(*) from tasks where pair_id = :'pair_e' and created_by is null), 3::bigint, 'liam''s tasks remain with an empty author');
select test.at('2026-12-07 10:00+02');
