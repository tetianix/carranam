-- Carranam: initial schema, access control and domain functions.
-- Implements docs/TECH_SPEC.md sections 5–8 and 11.

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------------
-- Time. All domain functions read the clock through app_now(). In production
-- it is plain now(); the test bootstrap replaces it with a controllable clock.
-- ---------------------------------------------------------------------------
create or replace function app_now() returns timestamptz
language sql stable as $$ select now(); $$;

-- ---------------------------------------------------------------------------
-- Types
-- ---------------------------------------------------------------------------
create type task_owner  as enum ('member', 'shared');
create type repeat_kind as enum ('none', 'daily', 'weekly', 'custom');

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------
create table app_config (
  id                 boolean primary key default true check (id),
  recovery_enabled   boolean not null default false     -- streak recovery ships in v0.3
);
insert into app_config default values;

create table profiles (
  id            uuid primary key references auth.users on delete cascade,
  display_name  text not null check (char_length(btrim(display_name)) between 1 and 40),
  color         text not null check (color in ('pink', 'blue')),
  locale        text not null default 'uk' check (locale in ('uk', 'en')),
  created_at    timestamptz not null default now()
);

create table pairs (
  id                 uuid primary key default gen_random_uuid(),
  pet_name           text not null default 'Murzik' check (char_length(btrim(pet_name)) between 1 and 24),
  timezone           text not null,
  last_rolled_date   date not null,
  created_at         timestamptz not null default now(),
  archived_at        timestamptz
);

create table pair_members (
  pair_id           uuid not null references pairs on delete cascade,
  user_id           uuid not null references profiles on delete cascade,
  slot              smallint not null check (slot in (1, 2)),
  partner_nickname  text check (char_length(partner_nickname) <= 40),
  joined_at         timestamptz not null default now(),
  left_at           timestamptz,
  primary key (pair_id, user_id),
  unique (pair_id, slot)
);
create unique index one_active_pair_per_user on pair_members (user_id) where left_at is null;

create table invites (
  code         text primary key,
  pair_id      uuid not null references pairs on delete cascade,
  created_by   uuid references profiles on delete set null,
  expires_at   timestamptz not null,
  used_at      timestamptz
);

create table tasks (
  id            uuid primary key default gen_random_uuid(),
  pair_id       uuid not null references pairs on delete cascade,
  owner         task_owner not null,
  owner_slot    smallint check (owner_slot in (1, 2)),
  title         text not null check (char_length(btrim(title)) between 1 and 120),
  icon          text not null default 'heart',
  note          text check (char_length(note) <= 1000),
  due_date      date,
  remind_time   time,
  repeat        repeat_kind not null default 'none',
  repeat_days   smallint[],
  goal_count    integer not null default 1 check (goal_count between 1 and 10000),
  goal_unit     text check (char_length(goal_unit) <= 20),
  created_by    uuid references profiles on delete set null,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz,
  check ((owner = 'member') = (owner_slot is not null)),
  check ((repeat = 'custom') = (coalesce(cardinality(repeat_days), 0) > 0)),
  check (repeat_days is null or repeat_days <@ array[1,2,3,4,5,6,7]::smallint[])
);
create index on tasks (pair_id) where deleted_at is null;

create table completions (
  id             uuid primary key,
  task_id        uuid not null references tasks on delete cascade,
  pair_id        uuid not null references pairs on delete cascade,
  user_id        uuid references profiles on delete set null,
  period_key     date not null,
  progress       integer not null default 1 check (progress >= 0),
  completed      boolean not null default false,
  counted_date   date,
  updated_at     timestamptz not null default now(),
  unique (task_id, period_key),
  check (completed = (counted_date is not null))
);
create index on completions (pair_id, counted_date);

create table daily_bowls (
  pair_id     uuid not null references pairs on delete cascade,
  date        date not null,
  portions_1  smallint not null default 0 check (portions_1 between 0 and 6),
  portions_2  smallint not null default 0 check (portions_2 between 0 and 6),
  capacity    smallint not null default 3 check (capacity in (3, 6)),
  is_full     boolean generated always as (portions_1 >= capacity and portions_2 >= capacity) stored,
  primary key (pair_id, date)
);

create table pet_state (
  pair_id           uuid primary key references pairs on delete cascade,
  level_days        integer not null default 0,
  streak            integer not null default 0,
  best_streak       integer not null default 0,
  sad_on            date,
  last_recovery_on  date,
  recovery_for      date,
  accessories       text[] not null default '{}'
);

create table achievements (
  pair_id      uuid not null references pairs on delete cascade,
  code         text not null,
  progress     integer not null default 0,
  unlocked_at  timestamptz,
  primary key (pair_id, code)
);

create table push_subscriptions (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references profiles on delete cascade,
  endpoint    text not null unique,
  p256dh      text not null,
  auth        text not null,
  user_agent  text,
  created_at  timestamptz not null default now()
);

create table notification_prefs (
  user_id         uuid primary key references profiles on delete cascade,
  task_reminders  boolean not null default true,
  partner_done    boolean not null default true,
  evening_nudge   boolean not null default true,
  quiet_from      time not null default '22:30',
  quiet_to        time not null default '08:00'
);

create table notification_queue (
  id          bigserial primary key,
  user_id     uuid not null references profiles on delete cascade,
  kind        text not null check (kind in ('task_reminder', 'partner_done', 'evening_nudge')),
  dedupe_key  text not null,
  payload     jsonb not null,
  send_after  timestamptz not null,
  sent_at     timestamptz,
  attempts    smallint not null default 0,
  unique (user_id, dedupe_key)
);
create index on notification_queue (send_after) where sent_at is null;

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
create or replace function fail(code text) returns void
language plpgsql as $$
begin
  raise exception '%', code using errcode = 'P0001', hint = code;
end $$;

create or replace function is_pair_member(p uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from pair_members
                 where pair_id = p and user_id = auth.uid() and left_at is null);
$$;

create or replace function pair_today(p uuid) returns date
language sql stable as $$
  select (app_now() at time zone timezone)::date from pairs where id = p;
$$;

create or replace function my_membership() returns pair_members
language plpgsql stable security definer set search_path = public as $$
declare m pair_members;
begin
  if auth.uid() is null then perform fail('not_authenticated'); end if;
  select * into m from pair_members where user_id = auth.uid() and left_at is null;
  if not found then perform fail('not_member'); end if;
  return m;
end $$;

create or replace function period_key(t tasks, today date) returns date
language sql stable as $$
  select case t.repeat
           when 'weekly' then date_trunc('week', today)::date
           when 'none'   then coalesce(t.due_date,
                                       (t.created_at at time zone (select timezone from pairs where id = t.pair_id))::date)
           else today
         end;
$$;

create or replace function can_act_on(t tasks, m pair_members) returns boolean
language sql immutable as $$
  select t.owner = 'shared' or t.owner_slot = m.slot;
$$;

-- ---------------------------------------------------------------------------
-- Bowl
-- ---------------------------------------------------------------------------
create or replace function recompute_bowl(p uuid, d date) returns daily_bowls
language plpgsql security definer set search_path = public as $$
declare
  b    daily_bowls;
  c1   integer;
  c2   integer;
  m    pair_members;
  tz   text;
begin
  insert into daily_bowls (pair_id, date) values (p, d) on conflict do nothing;
  -- Lock first, count in a later statement so the count sees every committed completion.
  select * into b from daily_bowls where pair_id = p and date = d for update;

  select count(*) filter (where t.owner = 'shared' or t.owner_slot = 1),
         count(*) filter (where t.owner = 'shared' or t.owner_slot = 2)
    into c1, c2
    from completions c join tasks t on t.id = c.task_id
   where c.pair_id = p and c.counted_date = d and c.completed;

  update daily_bowls
     set portions_1 = least(b.capacity, c1), portions_2 = least(b.capacity, c2)
   where pair_id = p and date = d
  returning * into b;

  -- "Partner filled their half": notify the other member once per day.
  select timezone into tz from pairs where id = p;
  if d = (app_now() at time zone tz)::date then
    for m in select * from pair_members where pair_id = p and left_at is null loop
      if (m.slot = 1 and b.portions_2 >= b.capacity and b.portions_1 < b.capacity)
         or (m.slot = 2 and b.portions_1 >= b.capacity and b.portions_2 < b.capacity) then
        insert into notification_queue (user_id, kind, dedupe_key, payload, send_after)
        select m.user_id, 'partner_done', format('partner_done:%s:%s', p, d),
               jsonb_build_object('pair_id', p, 'date', d,
                                  'remaining', b.capacity - case m.slot when 1 then b.portions_1 else b.portions_2 end),
               app_now()
         where coalesce((select partner_done from notification_prefs where user_id = m.user_id), true)
        on conflict (user_id, dedupe_key) do nothing;
      end if;
    end loop;
  end if;
  return b;
end $$;

create or replace function today_state(p uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'today',      pair_today(p),
    'portions_1', coalesce(b.portions_1, 0),
    'portions_2', coalesce(b.portions_2, 0),
    'capacity',   coalesce(b.capacity, 3),
    'is_full',    coalesce(b.is_full, false),
    'streak',     s.streak,
    'level_days', s.level_days,
    'sad_on',     s.sad_on)
  from pet_state s
  left join daily_bowls b on b.pair_id = s.pair_id and b.date = pair_today(p)
  where s.pair_id = p;
$$;

-- ---------------------------------------------------------------------------
-- Notifications
-- ---------------------------------------------------------------------------
create or replace function enqueue_task_reminder(t tasks, d date) returns void
language plpgsql security definer set search_path = public as $$
declare
  tz  text;
  at  timestamptz;
  m   pair_members;
begin
  if t.remind_time is null or t.deleted_at is not null then return; end if;
  -- Only on days the task is scheduled.
  if t.repeat = 'custom' and not (extract(isodow from d)::smallint = any (t.repeat_days)) then return; end if;
  if t.repeat = 'none' and t.due_date is not null and t.due_date <> d then return; end if;
  select timezone into tz from pairs where id = t.pair_id;
  at := (d + t.remind_time) at time zone tz;
  if at <= app_now() then return; end if;
  for m in select * from pair_members where pair_id = t.pair_id and left_at is null loop
    if t.owner = 'shared' or t.owner_slot = m.slot then
      insert into notification_queue (user_id, kind, dedupe_key, payload, send_after)
      select m.user_id, 'task_reminder', format('task_reminder:%s:%s', t.id, d),
             jsonb_build_object('task_id', t.id, 'title', t.title), at
       where coalesce((select task_reminders from notification_prefs where user_id = m.user_id), true)
      on conflict (user_id, dedupe_key) do update set send_after = excluded.send_after, sent_at = null;
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Profiles and pairing
-- ---------------------------------------------------------------------------
create or replace function create_profile(p_display_name text, p_color text, p_locale text default 'uk')
returns profiles language plpgsql security definer set search_path = public as $$
declare r profiles;
begin
  if auth.uid() is null then perform fail('not_authenticated'); end if;
  if exists (select 1 from profiles where id = auth.uid()) then perform fail('profile_exists'); end if;
  insert into profiles (id, display_name, color, locale)
  values (auth.uid(), btrim(p_display_name), p_color, p_locale) returning * into r;
  insert into notification_prefs (user_id) values (auth.uid());
  return r;
end $$;

create or replace function update_profile(p_display_name text default null, p_color text default null,
                                          p_locale text default null)
returns profiles language plpgsql security definer set search_path = public as $$
declare r profiles;
begin
  if auth.uid() is null then perform fail('not_authenticated'); end if;
  if p_color is not null and exists (
       select 1 from pair_members me
       join pair_members other on other.pair_id = me.pair_id and other.user_id <> me.user_id and other.left_at is null
       join profiles op on op.id = other.user_id
      where me.user_id = auth.uid() and me.left_at is null and op.color = p_color) then
    perform fail('color_taken');
  end if;
  update profiles set display_name = coalesce(btrim(p_display_name), display_name),
                      color = coalesce(p_color, color),
                      locale = coalesce(p_locale, locale)
   where id = auth.uid() returning * into r;
  return r;
end $$;

create or replace function new_invite_code() returns text
language plpgsql volatile as $$
declare
  alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  bytes bytea := gen_random_bytes(6);
  code text := '';
begin
  for i in 0..5 loop
    code := code || substr(alphabet, get_byte(bytes, i) % length(alphabet) + 1, 1);
  end loop;
  return code;
end $$;

create or replace function create_invite() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  m    pair_members := my_membership();
  c    text;
  exp  timestamptz := app_now() + interval '24 hours';
begin
  if (select count(*) from pair_members where pair_id = m.pair_id and left_at is null) >= 2 then
    perform fail('pair_full');
  end if;
  loop
    c := new_invite_code();
    begin
      insert into invites (code, pair_id, created_by, expires_at) values (c, m.pair_id, auth.uid(), exp);
      exit;
    exception when unique_violation then
      -- extremely rare collision: try another code
    end;
  end loop;
  return jsonb_build_object('code', c, 'expires_at', exp);
end $$;

create or replace function create_pair(p_timezone text, p_pet_name text default 'Murzik')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  pid  uuid;
  inv  jsonb;
begin
  if auth.uid() is null then perform fail('not_authenticated'); end if;
  if not exists (select 1 from profiles where id = auth.uid()) then perform fail('profile_required'); end if;
  if exists (select 1 from pair_members where user_id = auth.uid() and left_at is null) then
    perform fail('already_in_pair');
  end if;
  if not exists (select 1 from pg_timezone_names where name = p_timezone) then perform fail('invalid_timezone'); end if;

  insert into pairs (pet_name, timezone, last_rolled_date)
  values (btrim(p_pet_name), p_timezone, (app_now() at time zone p_timezone)::date - 1)
  returning id into pid;
  insert into pair_members (pair_id, user_id, slot) values (pid, auth.uid(), 1);
  insert into pet_state (pair_id) values (pid);
  inv := create_invite();
  return jsonb_build_object('pair_id', pid, 'invite', inv);
end $$;

create or replace function join_pair(p_code text, p_partner_nickname text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  inv    invites;
  other  pair_members;
  mine   profiles;
begin
  if auth.uid() is null then perform fail('not_authenticated'); end if;
  select * into mine from profiles where id = auth.uid();
  if not found then perform fail('profile_required'); end if;

  select * into inv from invites where code = upper(btrim(p_code)) for update;
  if not found or inv.used_at is not null then perform fail('invalid_code'); end if;
  if inv.expires_at < app_now() then perform fail('expired_code'); end if;
  if (select archived_at from pairs where id = inv.pair_id) is not null then perform fail('invalid_code'); end if;
  if exists (select 1 from pair_members where user_id = auth.uid() and left_at is null) then
    perform fail('already_in_pair');
  end if;

  perform 1 from pairs where id = inv.pair_id for update;   -- serialize joins to one pair
  if (select count(*) from pair_members where pair_id = inv.pair_id and left_at is null) >= 2 then
    perform fail('pair_full');
  end if;

  select * into other from pair_members where pair_id = inv.pair_id and left_at is null;
  -- The second person gets the color that is still free.
  update profiles set color = case (select color from profiles where id = other.user_id)
                                when 'pink' then 'blue' else 'pink' end
   where id = auth.uid();

  insert into pair_members (pair_id, user_id, slot, partner_nickname)
  values (inv.pair_id, auth.uid(), case other.slot when 1 then 2 else 1 end,
          nullif(btrim(p_partner_nickname), ''));
  update invites set used_at = app_now() where code = inv.code;
  return inv.pair_id;
end $$;

create or replace function set_partner_nickname(p_nickname text) returns void
language plpgsql security definer set search_path = public as $$
declare m pair_members := my_membership();
begin
  update pair_members set partner_nickname = nullif(btrim(p_nickname), '')
   where pair_id = m.pair_id and user_id = m.user_id;
end $$;

create or replace function leave_pair() returns void
language plpgsql security definer set search_path = public as $$
declare m pair_members := my_membership();
begin
  update pairs set archived_at = app_now() where id = m.pair_id;
  update pair_members set left_at = app_now() where pair_id = m.pair_id and left_at is null;
end $$;

create or replace function rename_pet(p_name text) returns void
language plpgsql security definer set search_path = public as $$
declare m pair_members := my_membership();
begin
  update pairs set pet_name = btrim(p_name) where id = m.pair_id;
end $$;

-- ---------------------------------------------------------------------------
-- Tasks
-- ---------------------------------------------------------------------------
create or replace function upsert_task(
  p_owner        text,                 -- 'me' | 'partner' | 'shared'
  p_title        text,
  p_id           uuid default null,
  p_icon         text default 'heart',
  p_note         text default null,
  p_due_date     date default null,
  p_remind_time  time default null,
  p_repeat       repeat_kind default 'none',
  p_repeat_days  smallint[] default null,
  p_goal_count   integer default 1,
  p_goal_unit    text default null)
returns tasks language plpgsql security definer set search_path = public as $$
declare
  m        pair_members := my_membership();
  t        tasks;
  v_owner  task_owner;
  v_slot   smallint;
begin
  case p_owner
    when 'me'      then v_owner := 'member'; v_slot := m.slot;
    when 'partner' then v_owner := 'member'; v_slot := case m.slot when 1 then 2 else 1 end;
    when 'shared'  then v_owner := 'shared'; v_slot := null;
    else perform fail('validation_error');
  end case;
  if p_title is null or char_length(btrim(p_title)) = 0 then perform fail('validation_error'); end if;
  if (p_repeat = 'custom') <> (coalesce(cardinality(p_repeat_days), 0) > 0) then perform fail('validation_error'); end if;

  if p_id is null then
    insert into tasks (pair_id, owner, owner_slot, title, icon, note, due_date, remind_time,
                       repeat, repeat_days, goal_count, goal_unit, created_by, created_at, updated_at)
    values (m.pair_id, v_owner, v_slot, btrim(p_title), p_icon, p_note, p_due_date, p_remind_time,
            p_repeat, p_repeat_days, p_goal_count, p_goal_unit, auth.uid(), app_now(), app_now())
    returning * into t;
  else
    select * into t from tasks where id = p_id and pair_id = m.pair_id for update;
    if not found or t.deleted_at is not null then perform fail('not_found'); end if;
    if not can_act_on(t, m) then perform fail('not_owner'); end if;
    update tasks set owner = v_owner, owner_slot = v_slot, title = btrim(p_title), icon = p_icon,
                     note = p_note, due_date = p_due_date, remind_time = p_remind_time, repeat = p_repeat,
                     repeat_days = p_repeat_days, goal_count = p_goal_count, goal_unit = p_goal_unit,
                     updated_at = app_now()
     where id = p_id returning * into t;
  end if;
  perform enqueue_task_reminder(t, pair_today(m.pair_id));
  return t;
end $$;

create or replace function delete_task(p_task_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  m pair_members := my_membership();
  t tasks;
begin
  select * into t from tasks where id = p_task_id and pair_id = m.pair_id for update;
  if not found or t.deleted_at is not null then perform fail('not_found'); end if;
  if not can_act_on(t, m) then perform fail('not_owner'); end if;
  update tasks set deleted_at = app_now() where id = p_task_id;
  -- Portions already earned stay in the bowl; pending reminders are dropped.
  delete from notification_queue
   where kind = 'task_reminder' and sent_at is null and payload->>'task_id' = p_task_id::text;
end $$;

create or replace function complete_task(p_task_id uuid, p_completion_id uuid, p_progress integer default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  m      pair_members := my_membership();
  t      tasks;
  today  date;
  pk     date;
  prog   integer;
  c      completions;
begin
  select * into t from tasks where id = p_task_id and pair_id = m.pair_id for update;
  if not found then perform fail('not_found'); end if;
  if t.deleted_at is not null then perform fail('task_deleted'); end if;
  if not can_act_on(t, m) then perform fail('not_owner'); end if;

  -- Retried call with the same id: no further effect.
  if exists (select 1 from completions where id = p_completion_id) then
    return jsonb_build_object('state', today_state(m.pair_id));
  end if;

  today := pair_today(m.pair_id);
  if t.repeat = 'custom' and not (extract(isodow from today)::smallint = any (t.repeat_days)) then
    perform fail('not_scheduled');
  end if;
  pk   := period_key(t, today);
  prog := greatest(0, coalesce(p_progress, t.goal_count));

  insert into completions (id, task_id, pair_id, user_id, period_key, progress, completed, counted_date, updated_at)
  values (p_completion_id, t.id, t.pair_id, auth.uid(), pk, prog, prog >= t.goal_count,
          case when prog >= t.goal_count then today end, app_now())
  on conflict (task_id, period_key) do update
     set progress     = case when completions.completed then completions.progress else excluded.progress end,
         completed    = completions.completed or excluded.completed,
         counted_date = coalesce(completions.counted_date, excluded.counted_date),
         user_id      = case when completions.completed then completions.user_id else excluded.user_id end,
         updated_at   = app_now()
  returning * into c;

  if c.counted_date = today then
    perform recompute_bowl(t.pair_id, today);
  end if;
  return jsonb_build_object('completion', to_jsonb(c), 'state', today_state(m.pair_id));
end $$;

create or replace function undo_completion(p_task_id uuid, p_progress integer default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  m      pair_members := my_membership();
  t      tasks;
  today  date;
  c      completions;
begin
  select * into t from tasks where id = p_task_id and pair_id = m.pair_id for update;
  if not found then perform fail('not_found'); end if;
  if not can_act_on(t, m) then perform fail('not_owner'); end if;
  today := pair_today(m.pair_id);

  select * into c from completions where task_id = t.id and period_key = period_key(t, today) for update;
  if not found then perform fail('not_found'); end if;

  if p_progress is null or p_progress <= 0 then
    delete from completions where id = c.id;
  else
    update completions
       set progress = p_progress,
           completed = p_progress >= t.goal_count,
           counted_date = case when p_progress >= t.goal_count then counted_date end,
           updated_at = app_now()
     where id = c.id;
  end if;

  if c.counted_date = today then
    perform recompute_bowl(t.pair_id, today);
  end if;
  return jsonb_build_object('state', today_state(m.pair_id));
end $$;

-- ---------------------------------------------------------------------------
-- Daily rollover (pg_cron every 10 minutes)
-- ---------------------------------------------------------------------------
create or replace function rollover_pair(p uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  pr        pairs;
  s         pet_state;
  b         daily_bowls;
  d         date;
  today     date;
  recovery  boolean := (select recovery_enabled from app_config);
  t         tasks;
  m         pair_members;
begin
  select * into pr from pairs where id = p for update;
  if pr.archived_at is not null then return; end if;
  today := (app_now() at time zone pr.timezone)::date;
  if pr.last_rolled_date >= today - 1 then return; end if;
  select * into s from pet_state where pair_id = p for update;

  for d in select generate_series(pr.last_rolled_date + 1, today - 1, interval '1 day')::date loop
    select * into b from daily_bowls where pair_id = p and date = d;
    if found and b.is_full then
      s.level_days  := s.level_days + 1;
      s.streak      := s.streak + 1;
      s.best_streak := greatest(s.best_streak, s.streak);
      if b.capacity = 6 then s.recovery_for := null; end if;
    elsif s.recovery_for = d - 1 and found and b.capacity = 6 then
      s.streak := 0;
      s.recovery_for := null;
      s.sad_on := d + 1;
    elsif recovery and s.streak > 0
          and (s.last_recovery_on is null or d - s.last_recovery_on >= 7) then
      s.recovery_for := d;
      s.last_recovery_on := d;
      insert into daily_bowls (pair_id, date, capacity) values (p, d + 1, 6)
      on conflict (pair_id, date) do update set capacity = 6;
      perform recompute_bowl(p, d + 1);
      s.sad_on := d + 1;
    else
      s.streak := 0;
      s.recovery_for := null;
      s.sad_on := d + 1;
    end if;
  end loop;

  s.accessories := array(select distinct unnest(s.accessories ||
                     case when s.level_days >= 7   then array['bow']   else '{}'::text[] end ||
                     case when s.level_days >= 30  then array['scarf'] else '{}'::text[] end ||
                     case when s.level_days >= 100 then array['crown'] else '{}'::text[] end) order by 1);

  update pet_state
     set level_days = s.level_days, streak = s.streak, best_streak = s.best_streak, sad_on = s.sad_on,
         last_recovery_on = s.last_recovery_on, recovery_for = s.recovery_for, accessories = s.accessories
   where pair_id = p;
  update pairs set last_rolled_date = today - 1 where id = p;

  -- Notifications for the new day.
  for t in select * from tasks where pair_id = p and deleted_at is null and remind_time is not null loop
    perform enqueue_task_reminder(t, today);
  end loop;
  for m in select * from pair_members where pair_id = p and left_at is null loop
    insert into notification_queue (user_id, kind, dedupe_key, payload, send_after)
    select m.user_id, 'evening_nudge', format('evening_nudge:%s:%s', p, today),
           jsonb_build_object('pair_id', p, 'date', today, 'slot', m.slot),
           (today + time '20:30') at time zone pr.timezone
     where coalesce((select evening_nudge from notification_prefs where user_id = m.user_id), true)
    on conflict (user_id, dedupe_key) do nothing;
  end loop;
end $$;

create or replace function rollover_due_pairs() returns integer
language plpgsql security definer set search_path = public as $$
declare
  p uuid;
  n integer := 0;
begin
  for p in select id from pairs
            where archived_at is null
              and last_rolled_date < (app_now() at time zone timezone)::date - 1 loop
    perform rollover_pair(p);
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------------------------------------------------------------------------
-- Statistics
-- ---------------------------------------------------------------------------
create or replace function get_stats(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare m pair_members := my_membership();
begin
  return (
    select jsonb_build_object(
      'completed_slot_1', count(*) filter (where t.owner = 'member' and t.owner_slot = 1),
      'completed_slot_2', count(*) filter (where t.owner = 'member' and t.owner_slot = 2),
      'completed_shared', count(*) filter (where t.owner = 'shared'),
      'full_bowls', (select count(*) from daily_bowls
                      where pair_id = m.pair_id and date between p_from and p_to and is_full))
    from completions c join tasks t on t.id = c.task_id
    where c.pair_id = m.pair_id and c.completed and c.counted_date between p_from and p_to);
end $$;

-- ---------------------------------------------------------------------------
-- Views (security_invoker: the caller's RLS applies)
-- ---------------------------------------------------------------------------
create view v_today with (security_invoker = true) as
select p.id as pair_id,
       (app_now() at time zone p.timezone)::date as today,
       coalesce(b.portions_1, 0) as portions_1, coalesce(b.portions_2, 0) as portions_2,
       coalesce(b.capacity, 3)   as capacity,   coalesce(b.is_full, false) as is_full,
       s.streak, s.level_days, s.sad_on, s.recovery_for, s.accessories, p.pet_name
from pairs p
join pet_state s on s.pair_id = p.id
left join daily_bowls b on b.pair_id = p.id and b.date = (app_now() at time zone p.timezone)::date;

create view v_week with (security_invoker = true) as
select p.id as pair_id, d::date as date,
       coalesce(b.is_full, false) as is_full,
       coalesce(b.portions_1, 0) + coalesce(b.portions_2, 0) as portions,
       coalesce(b.capacity, 3) as capacity
from pairs p
cross join lateral generate_series((app_now() at time zone p.timezone)::date - 6,
                                   (app_now() at time zone p.timezone)::date, interval '1 day') d
left join daily_bowls b on b.pair_id = p.id and b.date = d::date;

-- ---------------------------------------------------------------------------
-- Row-level security
-- ---------------------------------------------------------------------------
alter table app_config          enable row level security;
alter table profiles            enable row level security;
alter table pairs               enable row level security;
alter table pair_members        enable row level security;
alter table invites             enable row level security;
alter table tasks               enable row level security;
alter table completions         enable row level security;
alter table daily_bowls         enable row level security;
alter table pet_state           enable row level security;
alter table achievements        enable row level security;
alter table push_subscriptions  enable row level security;
alter table notification_prefs  enable row level security;
alter table notification_queue  enable row level security;

create policy profiles_read on profiles for select to authenticated using (
  id = auth.uid() or exists (
    select 1 from pair_members me join pair_members other on other.pair_id = me.pair_id
     where me.user_id = auth.uid() and me.left_at is null
       and other.user_id = profiles.id and other.left_at is null));
create policy pairs_read        on pairs        for select to authenticated using (is_pair_member(id));
create policy members_read      on pair_members for select to authenticated using (is_pair_member(pair_id));
create policy invites_read      on invites      for select to authenticated using (created_by = auth.uid());
create policy tasks_read        on tasks        for select to authenticated using (is_pair_member(pair_id));
create policy completions_read  on completions  for select to authenticated using (is_pair_member(pair_id));
create policy bowls_read        on daily_bowls  for select to authenticated using (is_pair_member(pair_id));
create policy pet_read          on pet_state    for select to authenticated using (is_pair_member(pair_id));
create policy achievements_read on achievements for select to authenticated using (is_pair_member(pair_id));
create policy push_own  on push_subscriptions for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy prefs_own on notification_prefs for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

revoke all on all tables in schema public from anon, authenticated;
grant select on profiles, pairs, pair_members, invites, tasks, completions, daily_bowls, pet_state,
                achievements, v_today, v_week to authenticated;
grant select, insert, update, delete on push_subscriptions, notification_prefs to authenticated;

revoke execute on all functions in schema public from public, anon;
grant execute on function create_profile, update_profile, create_pair, create_invite, join_pair,
                          set_partner_nickname, leave_pair, rename_pet, upsert_task, delete_task,
                          complete_task, undo_completion, get_stats, app_now, pair_today, is_pair_member
  to authenticated;
