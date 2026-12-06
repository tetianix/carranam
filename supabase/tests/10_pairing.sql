-- Pairing: FR-01–FR-06, BR-10
select set_config('test.file', '10_pairing', false);
\set alice   'a0000000-0000-0000-0000-000000000001'
\set bob     'a0000000-0000-0000-0000-000000000002'
\set carol   'a0000000-0000-0000-0000-000000000003'
\set dave    'a0000000-0000-0000-0000-000000000004'
\set eve     'a0000000-0000-0000-0000-000000000005'

select test.at('2026-12-07 10:00+02');

-- Unauthenticated calls are rejected
select set_config('request.jwt.claim.sub', '', false), set_config('role', 'authenticated', false);
select test.throws($$select create_profile('X', 'pink')$$, 'not_authenticated', 'create_profile requires a signed-in user');

-- Alice creates a profile and a pair
select test.login(:'alice');
select test.lives($$select create_profile('Alice', 'pink')$$, 'alice creates a profile');
select test.throws($$select create_profile('Alice', 'pink')$$, 'profile_exists', 'a second profile is rejected');
select test.throws($$select create_pair('Mars/Base')$$, 'invalid_timezone', 'an unknown time zone is rejected');
select (r->>'pair_id') as pair_a, (r->'invite'->>'code') as code_a from (select create_pair('Europe/Kyiv') r) x \gset
select test.is((select slot from pair_members where user_id = :'alice'), 1::smallint, 'creator gets slot 1');
select test.is(char_length(:'code_a'), 6, 'invite code has 6 characters');
select test.ok(:'code_a' ~ '^[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{6}$', 'invite code uses the unambiguous alphabet');
select test.throws($$select create_pair('Europe/Kyiv')$$, 'already_in_pair', 'a member cannot create a second pair');
select test.is((select last_rolled_date from pairs where id = :'pair_a'), date '2026-12-06', 'new pair starts with yesterday as last closed day');
select test.ok((select count(*) = 1 from pet_state where pair_id = :'pair_a'), 'pet_state is created with the pair');

-- Bob joins with the same color: he receives the free one
select test.login(:'bob');
select create_profile('Bob', 'pink');
select test.throws($$select join_pair('ZZZZZZ')$$, 'invalid_code', 'unknown code is rejected');
select test.is(join_pair(lower(:'code_a'), '  Alex  ')::text, :'pair_a', 'bob joins with the code (case-insensitive)');
select test.is((select color from profiles where id = :'bob'), 'blue', 'second member gets the free color (BR-10)');
select test.is((select slot from pair_members where user_id = :'bob'), 2::smallint, 'second member gets slot 2');
select test.is((select partner_nickname from pair_members where user_id = :'bob'), 'Alex', 'nickname is trimmed and stored on the setter''s row');
select test.is((select partner_nickname from pair_members where user_id = :'alice'), null::text, 'alice''s row is unaffected by bob''s nickname');

-- Used code, full pair
select test.login(:'eve');
select create_profile('Eve', 'pink');
select test.throws(format('select join_pair(%L)', :'code_a'), 'invalid_code', 'a used code cannot be reused');
select test.login(:'alice');
select test.throws($$select create_invite()$$, 'pair_full', 'a full pair cannot create invites');

-- Color change cannot collide with the partner
select test.throws($$select update_profile(p_color => 'blue')$$, 'color_taken', 'colors stay unique within a pair (BR-10)');
select test.lives($$select update_profile(p_display_name => 'Tania')$$, 'name can be changed');
select test.lives($$select set_partner_nickname('Kate')$$, 'alice sets her own nickname for bob');
select test.is((select partner_nickname from pair_members where user_id = :'alice'), 'Kate', 'alice''s nickname is stored on her row');
select test.is((select partner_nickname from pair_members where user_id = :'bob'), 'Alex', 'bob''s nickname is unchanged');

-- Invite expiry
select test.login(:'carol');
select create_profile('Carol', 'blue');
select (r->>'pair_id') as pair_b, (r->'invite'->>'code') as code_b from (select create_pair('America/Los_Angeles') r) x \gset
select test.login(:'dave');
select create_profile('Dave', 'blue');
select test.at('2026-12-08 10:01+02');
select test.throws(format('select join_pair(%L)', :'code_b'), 'expired_code', 'invite expires after 24 hours');
select test.login(:'carol');
select (create_invite()->>'code') as code_b2 \gset
select test.login(:'dave');
select test.is(join_pair(:'code_b2')::text, :'pair_b', 'a fresh invite works');
select test.is((select color from profiles where id = :'dave'), 'pink', 'dave gets the color carol does not use');

-- One active pair per user is enforced by the database itself
select test.login(:'eve');
select (create_pair('Europe/Kyiv')->>'pair_id') as pair_x \gset
reset role;
select test.throws(format($q$insert into pair_members (pair_id, user_id, slot) values (%L, %L, 2)$q$, :'pair_x', :'alice'),
                   'duplicate key value violates unique constraint "one_active_pair_per_user"',
                   'unique index blocks a second active membership');
select test.at('2026-12-07 10:00+02');
