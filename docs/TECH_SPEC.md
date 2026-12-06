# Carranam: Technical Specification

> **Version:** 1.2 · December 2026
> **Reference implementation:** [`supabase/migrations/0001_init.sql`](../supabase/migrations/0001_init.sql), verified by the tests in [`supabase/tests`](../supabase/tests) and [`app/src/features/pet`](../app/src/features/pet)
> **Related documents:** [Business analysis](BA.md) · [Design guide](../design/DESIGN.md)
> **Scope:** MVP (v0.1), with data structures prepared for v0.2–v0.3

## Contents

1. [Purpose and scope](#1-purpose-and-scope)
2. [Architecture](#2-architecture)
3. [Technology stack](#3-technology-stack)
4. [Project structure](#4-project-structure)
5. [Data model](#5-data-model)
6. [Access control](#6-access-control)
7. [Domain logic](#7-domain-logic)
8. [Server API](#8-server-api)
9. [Real-time sync](#9-real-time-sync)
10. [Offline support](#10-offline-support)
11. [Notifications](#11-notifications)
12. [Frontend](#12-frontend)
13. [Authentication and onboarding](#13-authentication-and-onboarding)
14. [Non-functional requirements](#14-non-functional-requirements)
15. [Analytics](#15-analytics)
16. [Testing](#16-testing)
17. [Environments and delivery](#17-environments-and-delivery)
18. [Milestones](#18-milestones)
19. [Open technical questions](#19-open-technical-questions)

---

## 1. Purpose and scope

This document describes how to build Carranam: a Progressive Web App in which two partners share a task list and a virtual cat, Murzik, whose daily bowl fills as they complete tasks. Product rules and their rationale are defined in the [business analysis](BA.md); this document turns them into an implementable design. Where the two disagree, the business analysis defines **what** the product does and this document defines **how**.

**In scope for MVP (v0.1)**
- Accounts, pairing by invite, names, colors and nicknames
- Tasks: create, edit, delete, repeat, complete, undo, filter
- Daily split bowl, six moods, eating reaction
- Streak and weekly strip
- Task reminders via Web Push
- Real-time sync between partners and offline completion

**Prepared but not delivered in MVP:** quantity goals, growth stages and accessories, monthly calendar, statistics, achievements, streak recovery. The schema in section 5 already supports them, so later releases do not require breaking migrations.

## 2. Architecture

```
┌──────────────────────────────┐        ┌───────────────────────────────────────┐
│  PWA (React, TypeScript)     │        │  Supabase                             │
│                              │ HTTPS  │                                       │
│  UI ── TanStack Query ───────┼───────►│  PostgREST  (tables, views)           │
│        │                     │        │  RPC        (Postgres functions)      │
│        ▼                     │  WSS   │  Realtime   (pair channel)            │
│  IndexedDB outbox ◄──────────┼◄──────►│  Auth       (magic link, Apple, Google)│
│        │                     │        │  Postgres + RLS                       │
│  Service worker (Workbox)    │        │  pg_cron ──► rollover, reminders      │
│   ├─ asset cache             │  Push  │  Edge Functions ──► Web Push (VAPID)  │
│   └─ push handler ◄──────────┼────────┤                                       │
└──────────────────────────────┘        └───────────────────────────────────────┘
```

Key decisions:

- **Postgres is the source of truth for all game state.** Portions, the bowl, streak and level are computed in database functions and triggers, never on the client. Clients render server state and apply optimistic updates that are reconciled on the next sync.
- **Writes go through RPC functions**, not direct table inserts, so every business rule is enforced in one place and in one transaction.
- **Time is evaluated in the pair's time zone** in the database. Clients never decide which day a completion belongs to.
- **No custom backend server.** Scheduled work runs in `pg_cron`; side effects that need the network (push delivery) run in Edge Functions.

## 3. Technology stack

| Layer | Choice | Notes |
|---|---|---|
| Language | TypeScript (strict mode) | Shared types generated from the database schema |
| UI | React, Vite | SPA with client-side routing |
| Routing | React Router | Routes listed in section 12.1 |
| Server state | TanStack Query | Caching, optimistic updates, retries |
| Local UI state | Zustand | Filters, sheets, onboarding progress |
| Styling | CSS Modules with CSS custom properties | Variables generated from `design/tokens.json` |
| Animation | CSS transitions and keyframes | Respects `prefers-reduced-motion` |
| i18n | i18next | `uk` and `en` |
| PWA | vite-plugin-pwa (Workbox) | Precache, runtime cache, push handler |
| Local storage | IndexedDB via `idb` | Offline outbox and query cache persistence |
| Backend | Supabase: Postgres, Auth, Realtime, Edge Functions, pg_cron | Managed |
| Push | Web Push with VAPID keys | Sent from an Edge Function |
| Hosting | Vercel (frontend), Supabase Cloud (backend) | Preview deployments per pull request |
| Testing | Vitest, Testing Library, Playwright, SQL test harness | See section 16 |
| Quality | ESLint, Prettier, TypeScript `noEmit` check | Run in CI |

Use the latest stable release of each dependency at project start and pin versions in the lockfile.

## 4. Project structure

```
/
├─ app/                         Frontend
│  ├─ public/                   Icons, manifest assets (from design/app-icon)
│  ├─ src/
│  │  ├─ app/                   Router, providers, layout, bottom navigation
│  │  ├─ features/
│  │  │  ├─ today/              Today screen, week strip, pet card
│  │  │  ├─ tasks/              Task list, filters, task card, task editor
│  │  │  ├─ pet/                Mood logic, growth screen, character assets
│  │  │  ├─ progress/           Calendar, statistics, achievements
│  │  │  ├─ pairing/            Onboarding, invite, join
│  │  │  └─ settings/           Profile, nickname, notifications
│  │  ├─ lib/
│  │  │  ├─ supabase.ts         Client
│  │  │  ├─ db.types.ts         Generated types
│  │  │  ├─ outbox.ts           Offline queue
│  │  │  ├─ push.ts             Subscription handling
│  │  │  └─ time.ts             Pair-time helpers (display only)
│  │  ├─ styles/tokens.css      Generated from design/tokens.json
│  │  ├─ i18n/{uk,en}.json
│  │  └─ sw.ts                  Service worker
│  └─ tests/
├─ supabase/
│  ├─ migrations/               SQL migrations, one file per change
│  ├─ functions/
│  │  ├─ send-push/             Delivers queued notifications
│  │  └─ delete-account/        Full account deletion
│  ├─ tests/                    Database tests and run.sh
│  └─ seed.sql                  Demo pair for local development
├─ design/                      Design assets (existing)
└─ docs/                        BA, this specification
```

## 5. Data model

### 5.1 Overview

```
auth.users 1──1 profiles 1──* pair_members *──1 pairs 1──* tasks 1──* completions
                                                   │
                                                   ├──* daily_bowls
                                                   ├──1 pet_state
                                                   ├──* achievements
                                                   └──* invites
profiles 1──* push_subscriptions
pairs    1──* notification_queue
```

Each pair has exactly two members, identified by **slot** 1 or 2. Slots let the bowl store two halves without a join, and keep a member's color and position stable for both partners.

### 5.2 Tables

The authoritative schema is [`supabase/migrations/0001_init.sql`](../supabase/migrations/0001_init.sql); the tables below are copied from it.

```sql
create type task_owner  as enum ('member', 'shared');
create type repeat_kind as enum ('none', 'daily', 'weekly', 'custom');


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
```

### 5.3 Derived views

Both views are created with `security_invoker = true`. Without it a view runs with its owner's rights and **bypasses row-level security**, so every user would see every pair. A test in `40_access_control.sql` guards this.

```sql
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
```

## 6. Access control

Row-level security is enabled on every table. The helper below is used by all policies.

```sql
create function is_pair_member(p uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from pair_members
                 where pair_id = p and user_id = auth.uid() and left_at is null);
$$;
```

Grants: `authenticated` gets `select` on the readable tables and views, full access to its own `push_subscriptions` and `notification_prefs`, and `execute` only on the public RPCs in section 8. Internal functions (`recompute_bowl`, `rollover_due_pairs`, `enqueue_task_reminder`) are not executable by users. `anon` gets nothing.

| Table | Select | Insert / update / delete |
|---|---|---|
| `profiles` | self, and the partner in the same pair | RPC only (`create_profile`, `update_profile`), so color uniqueness within a pair is always checked |
| `pairs`, `pet_state`, `daily_bowls`, `achievements` | `is_pair_member(pair_id)` | RPC only (no direct writes) |
| `pair_members` | `is_pair_member(pair_id)` | RPC only (`set_partner_nickname` changes the caller's own row) |
| `tasks` | `is_pair_member(pair_id)` | RPC only |
| `completions` | `is_pair_member(pair_id)` | RPC only |
| `invites` | creator only | RPC only |
| `push_subscriptions`, `notification_prefs` | self only | self only |
| `notification_queue` | none | service role only |

All RPC functions are `security definer`, check `auth.uid()` and active pair membership on entry, and run with a fixed `search_path`. Tables that Realtime streams (`tasks`, `completions`, `daily_bowls`, `pet_state`) are added to the `supabase_realtime` publication; Realtime applies the same select policies.

**Nickname privacy (BR-10).** `partner_nickname` is stored on the row of the member who set it and describes the *other* member. The client shows the partner as `my_row.partner_nickname ?? partner_profile.display_name`.

## 7. Domain logic

### 7.1 Pair-local time

All domain functions read the clock through `app_now()`. In production it returns `now()`; the test harness replaces it with a clock that tests can move (`set app.now = '…'`). The override exists only in test databases, so users can never change the server's notion of time.

```sql
create function pair_today(p uuid) returns date language sql stable as $$
  select (app_now() at time zone timezone)::date from pairs where id = p;
$$;
```

- **Period key** decides how often a task can be completed:

  | `repeat` | `period_key` | Effect |
  |---|---|---|
  | `daily`, `custom` | `pair_today` | once per day |
  | `weekly` | `date_trunc('week', pair_today)::date` (ISO week, Monday) | once per week |
  | `none` | `coalesce(due_date, created_at in pair time)` (constant) | once ever |

- **Task visibility on Today.** A non-deleted task is shown when:
  - `daily`: every day;
  - `custom`: when today's ISO weekday is in `repeat_days`;
  - `weekly`: every day of the week until it is completed, and on the day it was completed (shown as done);
  - `none`: when `due_date` is null or `due_date <= today`, until it is completed, and on the day it was completed (shown as done). Overdue one-off tasks stay on Today until done.

### 7.2 Completing a task

`complete_task(task_id uuid, completion_id uuid, progress int default null)`

1. Lock the task row; verify membership (a task of another pair is reported as `not_found`) and that the task is not deleted (`task_deleted`).
2. For a member task, verify `owner_slot` equals the caller's slot (`not_owner`). Either member can complete a shared task (BR-03).
3. If a completion with this `completion_id` already exists, return the current state without changes (retry).
4. For a `custom` task, reject the call on weekdays not in `repeat_days` (`not_scheduled`). One-off tasks may be completed before their due date.
5. Compute `period_key` (7.1).
6. Upsert into `completions` on `(task_id, period_key)`:
   - `progress` defaults to `goal_count` (a one-tap completion); for quantity goals the client sends the new total.
   - `completed = progress >= goal_count`; `counted_date = today` when it becomes completed.
   - If the existing row is already completed (for example the partner completed the shared task a moment earlier), it is left as it is, including who completed it.
7. If `counted_date = today`, call `recompute_bowl(pair, today)`.
8. Return the completion and the Today state.

`recompute_bowl(pair, date)` locks the bowl row (creating it with `capacity = 3` if it does not exist) and sets each half from scratch:

```sql
portions_n = least(capacity, count(*) of completed completions with counted_date = date
                             whose task is shared or belongs to slot n)
```

Recomputing instead of incrementing keeps the bowl correct under concurrent completions, retries and undo. Completions beyond the cap still count in statistics (BR-02). The bowl row must be locked **before** the count, in a separate statement, so the count sees every completion committed by the other partner; the concurrency test fails if this order is reversed.

`recompute_bowl` also queues the `partner_done` notification when one half has just become full and the other has not (section 11).

Deleting a task keeps the portions it already earned and drops its pending reminders.

### 7.3 Undoing a completion

`undo_completion(task_id uuid, progress int default null)`

- Deletes the completion for the current `period_key`. For a quantity goal with a `progress` argument it lowers `progress` instead; if the task is no longer complete, `completed` becomes false and `counted_date` is cleared.
- If the removed completion had `counted_date = pair_today`, it calls `recompute_bowl(pair, today)`. If another completion beyond the cap exists, it now fills the freed portion.
- Completions whose `counted_date` is in the past cannot change that day's bowl (BR-06); undo removes them from statistics only.
- Permissions follow 7.2: only the owner undoes a personal task; either member undoes a shared task.

### 7.4 Daily rollover

A `pg_cron` job runs every 10 minutes and calls `rollover_due_pairs()`. For each active pair where `pair_today` is later than `last_rolled_date`, it processes every unclosed date `d` (from `last_rolled_date + 1` to yesterday) in order:

```
bowl = daily_bowls[pair, d]   (missing row = empty bowl)

if bowl.is_full:
    level_days += 1
    streak     += 1
    best_streak = max(best_streak, streak)
    if bowl.capacity = 6:                 -- a successful recovery day
        recovery_for = null
elif recovery_for = d - 1 and bowl.capacity = 6:
    streak = 0                            -- recovery attempt failed
    recovery_for = null
    sad_on = d + 1
elif streak > 0 and (last_recovery_on is null or d - last_recovery_on >= 7):
    -- offer recovery: tomorrow needs a double bowl
    recovery_for     = d
    last_recovery_on = d
    upsert daily_bowls (pair, d + 1) set capacity = 6   -- the row may already exist
    recompute_bowl(pair, d + 1)
    sad_on = d + 1
else:
    streak = 0
    recovery_for = null
    sad_on = d + 1

last_rolled_date = d
evaluate growth stages and achievements
queue today's task reminders and evening nudges
```

On a successful recovery the missed day is skipped: the streak continues from its value before the miss, plus the recovery day itself. While recovery is pending, the streak keeps its old value and the Today screen shows "Fill a double bowl today to keep your N-day streak".

The rollover is idempotent: it only processes dates after `last_rolled_date`, inside one transaction per pair. Archived pairs are skipped. `create_pair` creates the `pet_state` row and sets `last_rolled_date` to the day before creation, so the first processed date is the creation day.

Recovery (BR-09) ships in v0.3. Until then the branch that offers recovery is disabled by a feature flag and a missed day always resets the streak.

### 7.5 Mood

Mood is derived on the client from server state and the current pair-local time. It is not stored.

```ts
function petMood(s: TodayState, now: PairTime, justCompletedAt?: number): PetMood {
  if (justCompletedAt !== undefined && now.epochMs - justCompletedAt >= 0
      && now.epochMs - justCompletedAt < 1300) return 'eating';
  if (now.hour >= 23 || now.hour < 7) return 'sleeping';
  if (s.isFull) return 'happy';
  const total = s.portions1 + s.portions2;
  if (s.sadOn === now.date && total === 0) return 'sad';
  if (total <= (2 * s.capacity) / 3) return 'hungry';
  return 'waiting';
}
```

The full implementation, including `pairTime` (pair-local date and hour via `Intl`) and the perspective-aware hint text, is in [`app/src/features/pet/logic.ts`](../app/src/features/pet/logic.ts).

Thresholds scale with `capacity`, so a recovery day (capacity 6) behaves the same way as a normal day. The eating state is triggered on both devices: locally on tap, and on the partner's device when the Realtime event for the completion arrives.

### 7.6 Growth and accessories

| Stage | `level_days` | Accessory added |
|---|---|---|
| Kitten | 0–6 | none |
| Teen | 7–29 | `bow` |
| Adult | 30–99 | `scarf` |
| King | 100+ | `crown` |

Stages are evaluated during rollover. `accessories` only grows; the user can toggle visibility in a later release.

### 7.7 Achievements (v0.3)

| Code | Condition | Progress source |
|---|---|---|
| `first_week` | streak reaches 7 | `streak` |
| `bowls_10` | 10 full bowls | `level_days` |
| `shared_100` | 100 completed shared tasks | count of `completions` on shared tasks |

## 8. Server API

All writes are Postgres functions called with `supabase.rpc(...)`. Reads use the generated client against tables and views, subject to RLS.

| Function | Arguments | Returns | Errors |
|---|---|---|---|
| `create_profile` | `display_name, color, locale` | profile | `profile_exists` |
| `update_profile` | `display_name?, color?, locale?` | profile | `color_taken` |
| `create_pair` | `timezone, pet_name?` | `{ pair_id, invite }` | `profile_required`, `already_in_pair`, `invalid_timezone` |
| `create_invite` | — | `{ code, url, expires_at }` (24 h) | `pair_full`, `not_member` |
| `join_pair` | `code` (case-insensitive), `partner_nickname?` | pair id | `invalid_code` (unknown, used or archived), `expired_code`, `pair_full`, `already_in_pair`; the joiner's color is switched to the free one |
| `set_partner_nickname` | `nickname` | member | — |
| `leave_pair` | — | — | archives the pair and closes both memberships (`left_at`); the data is kept for export, and each person can start a new pair |
| `upsert_task` | `owner` (`'me'`, `'partner'` or `'shared'`), `title`, `id?, icon?, note?, due_date?, remind_time?, repeat?, repeat_days?, goal_count?, goal_unit?` | task | `validation_error`, `not_found`, `not_owner` (a personal task is edited only by its owner, though either partner may create one for the other) |
| `delete_task` | `task_id` | — | `not_found`, `not_owner` (BR-11) |
| `complete_task` | `task_id, completion_id, progress?` | `{ completion, state }` | `not_found`, `not_owner`, `task_deleted`, `not_scheduled` |
| `undo_completion` | `task_id, progress?` | `{ state }` | `not_found`, `not_owner` |
| `rename_pet` | `name` | pair | — |
| `get_stats` | `from, to` | per-member totals, shared total, full bowls | — |

Errors are raised as Postgres exceptions whose message and `HINT` are the stable code; the client maps codes to translated messages. Every call without a signed-in user fails with `not_authenticated`, and calls that need a pair fail with `not_member`.

**Edge Functions**

| Function | Trigger | Purpose |
|---|---|---|
| `send-push` | `pg_cron` every minute (via `pg_net`) | Sends due rows from `notification_queue` and records the result |
| `delete-account` | client call | Archives the user's pair, deletes the user and their subscriptions; their past completions remain with `user_id = null` so the partner's history stays intact |

## 9. Real-time sync

- Each client subscribes to one Realtime channel per pair: `pair:<pair_id>`.
- Postgres changes are broadcast for `tasks`, `completions`, `daily_bowls` and `pet_state`, filtered by `pair_id`.
- On each event the client invalidates the matching TanStack Query keys (`['today', pairId]`, `['tasks', pairId]`, `['week', pairId]`).
- Target latency from a partner's tap to the update on the other device: **≤ 2 s** (FR-60).
- On reconnect the client refetches `v_today` and the task list instead of replaying missed events.

## 10. Offline support

- **App shell.** Workbox precaches the built assets and character images, so the app opens without a network.
- **Read cache.** TanStack Query persists its cache to IndexedDB; the last known Today state is shown offline with an "Offline" indicator.
- **Outbox.** `complete_task`, `undo_completion`, `upsert_task` and `delete_task` calls made offline are stored in an IndexedDB outbox with their arguments and a client-generated id, and the UI updates optimistically.
- **Replay.** On reconnect (and on app start) the outbox is replayed in order. Idempotency ids prevent duplicates. Network errors keep the call in the outbox and retry with backoff; a business error (for example `task_deleted`) drops the call, rolls back the optimistic change and shows a short message ("Couldn't sync 'Workout'").
- **Day boundary.** The server assigns `period_key` when the call arrives, so an offline completion made before midnight and synced after it counts for the new day. This is an accepted MVP limitation; see section 19.

## 11. Notifications

### 11.1 Subscription
- Ask for permission only after the user creates their first task with a reminder, not on first launch.
- On iOS, push works only for an app installed to the home screen (iOS 16.4+). If the app runs in a Safari tab, show an install guide instead of the permission prompt.
- Store the `PushSubscription` in `push_subscriptions`; remove it when the push service returns 404 or 410.

### 11.2 Notification types

| Kind | When it is queued | Example text (en) |
|---|---|---|
| `task_reminder` | Rollover (for the new day) and `upsert_task` queue a reminder at `remind_time` in pair time, only on days the task is scheduled and only if that time is still ahead; personal tasks notify the owner, shared tasks both members. Editing a task moves its reminder; deleting it drops the reminder | "Workout · Murzik is waiting" |
| `partner_done` | Trigger when a member's half reaches capacity and the other half is not full | "Alex filled their half. 2 portions to go" |
| `evening_nudge` | Queued by the rollover for 20:30 pair time for each member who has it enabled; skipped at send time if the recipient's half is full | "Murzik is still hungry" |

- Before sending, `send-push` re-checks the condition: a `task_reminder` is dropped if the task is completed or deleted, and an `evening_nudge` if the half is already full.
- Quiet hours are interpreted in the pair's time zone. A notification that falls inside them is delayed until `quiet_to`; a delayed `evening_nudge` is dropped instead, since it is no longer relevant the next morning.
- `dedupe_key` (for example `task_reminder:<task_id>:<date>`) prevents duplicates; `partner_done` is sent at most once per pair per day.
- Copy never blames the partner (BA risk R-2).

## 12. Frontend

### 12.1 Routes

| Route | Screen | Notes |
|---|---|---|
| `/` | Today | Week strip, pet card, today's tasks |
| `/tasks` | Tasks | Filter control, sections Today / This week / Later |
| `/tasks/new`, `/tasks/:id` | Task editor | Presented as a sheet over the current screen |
| `/pet` | Murzik | Stage, progress to next stage, moods |
| `/progress` | Progress | Month calendar, contribution, achievements |
| `/settings` | Settings | Profile, partner nickname, notifications, account |
| `/welcome`, `/join/:code` | Onboarding | Section 13 |

Bottom navigation: Today · Tasks · Add · Murzik · Progress, as in the [design guide](../design/DESIGN.md). Settings open from the avatars in the Today header.

### 12.2 Components

| Component | Behaviour |
|---|---|
| `TaskCard` | 64 px; background fill width = `progress / goal_count`, 450 ms transition; check button 44 px; tapping the title opens the editor |
| `PetCard` | Character image for the current mood, streak, hint text, two rows of bowl segments (`capacity` segments each) |
| `WeekStrip` | Seven days; past days show the happy or sad face, today shows a conic-gradient ring of `(p1 + p2) / (2 × capacity)` |
| `Segmented` | Accessible radio group with arrow-key navigation |
| `OwnerChip` | Text label plus color, never color alone |
| `Sheet` | Bottom sheet for the task editor, focus-trapped, closes on swipe or Escape |

### 12.3 Perspective and color

- The current user is always shown as "Me" / "я". The partner is shown by nickname (section 6).
- Colors come from `profiles.color` and are applied by user, not by slot or by "me". In `design/tokens.json` the `owner.me` group holds the pink palette and `owner.partner` the blue one (names from the mockups); in code map them by color, for example `color.pink.fill` and `color.blue.fill`.
- Hint text is generated from the viewer's perspective: `"{mine} more from you and {theirs} from {partner}"`.

### 12.4 Assets
- Character moods: `design/murzik/murzik-<mood>.png`, served as WebP at 1x and 2x.
- Accessories: `design/accessories/*.svg`, layered over the character in the same `viewBox 0 0 676 596`.
- Icons: `design/icons/*.svg`, imported as React components with `currentColor`.
- App icons and manifest: `design/app-icon/*`.

### 12.5 Copy and localization
- All strings are in `i18n/uk.json` and `i18n/en.json`; no hard-coded text in components.
- Ukrainian plurals use i18next plural rules (`one`, `few`, `many`).
- Dates and times are formatted with `Intl.DateTimeFormat` in the pair's time zone.

## 13. Authentication and onboarding

1. **Sign in.** Email magic link, Sign in with Apple or Google (Supabase Auth). Sessions persist; refresh tokens are handled by the client.
2. **Profile.** Name and color. MVP offers pink and blue; the person who joins second gets the color that is still free.
3. **Create or join.**
   - *Create:* time zone is detected from the device and editable; the app shows an invite link and a 6-character code with a share button.
   - *Join:* entering a code or opening `/join/:code` joins the pair, then asks "What do you call your partner?" to set the nickname.
4. **Waiting state.** Until the partner joins, the Today screen works for one person and shows a card inviting the partner.
5. **Install prompt.** On iOS in a browser tab, a one-time guide explains "Add to Home Screen" for notifications and offline use.

Invite codes use the alphabet `ABCDEFGHJKMNPQRSTUVWXYZ23456789`, expire after 24 hours and are single-use.

## 14. Non-functional requirements

| Area | Requirement | How it is verified |
|---|---|---|
| Performance | First contentful paint ≤ 2 s on a mid-range phone over 4G; tap-to-feedback ≤ 100 ms | Lighthouse CI; Playwright timing on task completion |
| Bundle size | Initial JS ≤ 200 KB gzipped | Size check in CI |
| Real-time | Partner update visible in ≤ 2 s | Two-browser Playwright test |
| Availability | Supabase and Vercel managed SLAs; no single custom server | — |
| Accessibility | WCAG 2.1 AA: contrast ≥ 4.5:1, targets ≥ 44 px, labelled controls, focus order, reduced motion | axe in Playwright, manual VoiceOver and TalkBack pass |
| Security | RLS on every table; RPC-only writes; views with `security_invoker`; HTTPS; the client holds only the public anon key, never the service role key | `40_access_control.sql`; dependency audit in CI |
| Privacy | Minimal data; account export (JSON) and deletion | `delete-account` function test |
| Compatibility | iOS Safari 16.4+, Android Chrome 110+, latest desktop Chrome, Safari, Firefox | Playwright device profiles |

## 15. Analytics

Privacy-friendly product analytics (for example PostHog with IP anonymisation), enabled only after the user agrees in onboarding, and no third-party advertising trackers. Events support the metrics in the business analysis:

| Event | Properties |
|---|---|
| `pair_created`, `pair_joined` | time from sign-up |
| `task_created` | owner type, repeat, has reminder, has goal |
| `task_completed`, `task_uncompleted` | owner type, offline, portions after |
| `bowl_filled` | local time, which partner completed last |
| `streak_lost`, `streak_recovered` | streak length |
| `notification_opened` | kind |
| `pwa_installed` | platform |

## 16. Testing

### 16.1 Test levels

| Level | Tooling | Coverage |
|---|---|---|
| Database | SQL test harness in the style of pgTAP (`supabase/tests`), runs on any Postgres 16+ | Every RPC: happy path and each error; access control; rollover across midnight in several time zones; portion cap; undo recomputation; idempotent completion; recovery; notifications; concurrency |
| Unit | Vitest | `petMood`, `pairTime`, hint text for both perspectives, ring progress, partner label; later outbox replay and i18n plurals |
| Component | Testing Library | TaskCard fill and states, PetCard per mood, Segmented keyboard support |
| End-to-end | Playwright | Onboarding and pairing with two browser contexts; partner sync; offline complete and replay; reminders with a mocked push service |
| Accessibility | axe-core in Playwright | All routes |

### 16.2 What is already implemented and passing

156 database checks and 19 client checks, all passing.

| Suite | File | Checks |
|---|---|---|
| Pairing, profiles, invites, colors, nicknames | `supabase/tests/10_pairing.sql` | 27 |
| Tasks, completions, bowl, cap, undo, goals, period keys | `supabase/tests/20_tasks_and_bowl.sql` | 44 |
| Rollover, streak, level, growth, time zones, recovery | `supabase/tests/30_rollover.sql` | 31 |
| Access control (RLS, grants, views) | `supabase/tests/40_access_control.sql` | 24 |
| Notifications, leaving a pair, account deletion | `supabase/tests/50_notifications_and_lifecycle.sql` | 25 |
| Two sessions writing at the same time | `supabase/tests/concurrency.sh` | 5 |
| Pet logic on the client | `app/src/features/pet/logic.test.ts` | 19 |

Run them with `supabase/tests/run.sh` (starts a throwaway Postgres, applies the migration and all suites) and `npm test` in `app/`.

The suites were checked by **mutation testing**: deliberately breaking the portion cap, the streak reset, the owner check, the access policy and the lock order in `recompute_bowl` each makes the suite fail.

### 16.3 Required rule tests

Each maps to the business analysis and is covered in 16.2:
- BR-01: pairs in `America/Los_Angeles` and `Europe/Kyiv` roll over at their own midnights.
- BR-02: completions beyond 3 leave the half at 3 and are still recorded; undo refills from a spare completion.
- BR-03: two members completing the same shared task at the same moment produce one completion and one portion per half.
- BR-04: daily, weekly and one-off tasks are completed once per day, week and ever, respectively.
- BR-05: a quantity goal adds a portion only at N/N.
- BR-06: undoing an earlier day's completion does not change that day's bowl.
- BR-07 / BR-08: a missed day resets the streak but not `level_days`.
- BR-09: recovery is offered at most once in any 7-day window; success continues the streak, failure resets it.
- BR-10: colors are unique within a pair; nicknames are stored per viewer.
- BR-11: only the owner deletes or edits a personal task; either member deletes a shared task.

## 17. Environments and delivery

| Environment | Frontend | Backend | Data |
|---|---|---|---|
| Local | `vite dev` | Supabase CLI (Docker) | `seed.sql` demo pair |
| Preview | Vercel preview per pull request | Shared staging project | Synthetic |
| Production | Vercel production | Supabase production project | Real users |

**CI on every pull request:** lint, type check, unit and component tests, `supabase/tests/run.sh` against a fresh database with all migrations, Playwright smoke tests on the preview URL, bundle size check.

**Release:** merging to `main` deploys the frontend; database migrations run first through the Supabase CLI. Migrations must be backward compatible with the previous frontend version for one release.

**Secrets:** VAPID keys and the service role key live only in Supabase and Vercel environment settings.

## 18. Milestones

| # | Milestone | Deliverables | Done when |
|---|---|---|---|
| M1 | Foundation | Repository setup, CI, tokens to CSS, Supabase project, schema and RLS, auth | A user can sign in and create a profile; the database test suite runs in CI |
| M2 | Pairing | Create pair, invite, join, nicknames, colors | Two accounts share one pair and see each other's names from their own perspective |
| M3 | Tasks | Task editor, list, filters, repeat rules, complete and undo | All task stories in the business analysis pass end to end |
| M4 | Bowl and pet | Portions, Today screen, moods, week strip, rollover, streak | BR-01 to BR-08 tests pass; the pet reacts within 100 ms of a tap |
| M5 | Sync and offline | Realtime channel, outbox, service worker | Two-device sync ≤ 2 s; offline completion replays correctly |
| M6 | Notifications | Subscriptions, reminders, quiet hours, install guide | Reminders arrive on Android and on iOS from the home screen |
| M7 | MVP hardening | Accessibility pass, performance budget, analytics, Ukrainian and English copy | Non-functional checks in section 14 pass; v0.1 released |

v0.2 (growth stages, quantity goals, calendar, statistics) and v0.3 (achievements, recovery, partner notifications) follow as separate milestones on the same schema.

## 19. Open technical questions

| # | Question | Current proposal |
|---|---|---|
| T-1 | Offline completions synced after midnight count for the new day. Should the client's timestamp be trusted instead? | Keep server time for MVP; consider accepting a client timestamp within a 2-hour grace window in v0.2 |
| T-2 | Partners in different time zones see the day end at different local times. | Use the pair time zone everywhere and show "Murzik's day ends in X h" on the Today screen |
| T-3 | Should reminders for repeating tasks be generated by rollover or computed on demand? | Rollover enqueues the next 24 hours; edits to a task re-enqueue its reminders |
| T-4 | Push delivery for users on iOS who never install the PWA. | Accept the limitation; show the install guide and rely on in-app state |
| T-5 | Is "Carranam" safe to use as a public product name? | Run a trademark check before any public launch (BA Q-1) |
