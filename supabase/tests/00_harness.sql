-- Test harness: a small pgTAP-style assertion set that runs on any Postgres.
-- It also replaces app_now() with a controllable clock (test databases only).

create or replace function public.app_now() returns timestamptz
language sql stable as $$
  select coalesce(nullif(current_setting('app.now', true), '')::timestamptz, now());
$$;

create schema test;
create table test.results (
  n            serial primary key,
  file         text,
  ok           boolean not null,
  description  text not null,
  detail       text
);

create or replace function test.record(cond boolean, descr text, detail text default null) returns void
language sql as $$
  insert into test.results (file, ok, description, detail)
  values (current_setting('test.file', true), coalesce(cond, false), descr, detail);
$$;

create or replace function test.ok(cond boolean, descr text) returns void
language sql as $$ select test.record(cond, descr); $$;

create or replace function test.is(got anyelement, want anyelement, descr text) returns void
language plpgsql as $$
begin
  perform test.record(got is not distinct from want, descr, format('got %s, expected %s', got, want));
end $$;

-- Passes when the statement raises an error whose message equals code (domain errors)
-- or starts with it (Postgres errors such as 'permission denied').
create or replace function test.throws(q text, code text, descr text) returns void
language plpgsql as $$
declare msg text;
begin
  begin
    execute q;
    perform test.record(false, descr, format('no error, expected %s', code));
  exception when others then
    get stacked diagnostics msg = message_text;
    perform test.record(msg = code or msg like code || '%', descr, format('got "%s", expected "%s"', msg, code));
  end;
end $$;

create or replace function test.lives(q text, descr text) returns void
language plpgsql as $$
declare msg text;
begin
  begin
    execute q;
    perform test.record(true, descr);
  exception when others then
    get stacked diagnostics msg = message_text;
    perform test.record(false, descr, format('unexpected error "%s"', msg));
  end;
end $$;

-- Session context
create or replace function test.login(u uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', u::text, false);
  perform set_config('role', 'authenticated', false);
end $$;

create or replace function test.at(ts text) returns void
language sql as $$ select set_config('app.now', ts, false); $$;

-- Admin helper: set a bowl directly (used to drive rollover scenarios).
create or replace function test.set_bowl(p uuid, d date, p1 int, p2 int) returns void
language sql security definer as $$
  insert into public.daily_bowls (pair_id, date, portions_1, portions_2) values (p, d, p1, p2)
  on conflict (pair_id, date) do update set portions_1 = excluded.portions_1, portions_2 = excluded.portions_2;
$$;

create or replace function test.bowl(p uuid, d date) returns public.daily_bowls
language sql security definer as $$
  select * from public.daily_bowls where pair_id = p and date = d;
$$;

create or replace function test.pet(p uuid) returns public.pet_state
language sql security definer as $$ select * from public.pet_state where pair_id = p; $$;

grant usage on schema test to authenticated, anon;
grant all on all tables in schema test to authenticated, anon;
grant all on all sequences in schema test to authenticated, anon;
grant execute on all functions in schema test to authenticated, anon;

-- Fixed test users
insert into auth.users (id) values
  ('a0000000-0000-0000-0000-000000000001'),  -- alice   pair A, slot 1
  ('a0000000-0000-0000-0000-000000000002'),  -- bob     pair A, slot 2
  ('a0000000-0000-0000-0000-000000000003'),  -- carol   pair B, slot 1
  ('a0000000-0000-0000-0000-000000000004'),  -- dave    pair B, slot 2
  ('a0000000-0000-0000-0000-000000000005'),  -- eve     outsider
  ('a0000000-0000-0000-0000-000000000006'),  -- hank    pair C
  ('a0000000-0000-0000-0000-000000000007'),  -- iris    pair C
  ('a0000000-0000-0000-0000-000000000008'),  -- jack    pair D
  ('a0000000-0000-0000-0000-000000000009'),  -- kim     pair D
  ('a0000000-0000-0000-0000-000000000010'),  -- liam    pair E
  ('a0000000-0000-0000-0000-000000000011');  -- mia     pair E
