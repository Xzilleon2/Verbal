-- Migration: support for the transcription queue (replaces the Firestore
-- layout that CloudStore, UsageLimiter and AppData used)
--
--   users/{uid}/jobs/{id}            -> recordings            (already exists)
--   users/{uid}/jobs/{id}/parts/{n}  -> recording_segments    (new, 1 row/job)
--   usage/{uid}                      -> usage                 (new)
--
-- Needs the earlier migrations (profiles, recordings, delete_my_account).

-- ---------------------------------------------------------------------------
-- 1. recordings: queue ids are not uuids, and deletes are soft
-- ---------------------------------------------------------------------------
-- The queue makes its own ids (DateTime.microsecondsSinceEpoch), so the id
-- column becomes text. New rows created by the database still get a uuid.
alter table public.recordings alter column id drop default;
alter table public.recordings alter column id type text using id::text;
alter table public.recordings alter column id set default gen_random_uuid()::text;

-- Soft delete: a marker stays so other devices learn about the deletion and
-- cannot upload the job again (same idea as the Firestore `deleted: true`).
alter table public.recordings
  add column if not exists deleted    boolean not null default false,
  add column if not exists deleted_at timestamptz;

alter table public.recordings drop constraint if exists recordings_status_check;
alter table public.recordings
  add constraint recordings_status_check
  check (status in ('queued', 'done', 'failed', 'deleted'));

create index if not exists recordings_deleted_idx
  on public.recordings (user_id, deleted_at)
  where deleted;

-- ---------------------------------------------------------------------------
-- 2. recording_segments: transcript segments with word timings
-- ---------------------------------------------------------------------------
-- Kept apart from `recordings` so the list and the realtime stream stay small.
create table if not exists public.recording_segments (
  recording_id text primary key
               references public.recordings (id) on delete cascade,
  segments     jsonb not null default '[]'::jsonb,
  updated_at   timestamptz not null default now()
);

drop trigger if exists recording_segments_set_updated_at
  on public.recording_segments;
create trigger recording_segments_set_updated_at
  before update on public.recording_segments
  for each row execute function public.set_updated_at();

alter table public.recording_segments enable row level security;

drop policy if exists "segments_select_own" on public.recording_segments;
create policy "segments_select_own"
  on public.recording_segments for select
  to authenticated
  using (exists (
    select 1 from public.recordings r
    where r.id = recording_id and r.user_id = (select auth.uid())
  ));

drop policy if exists "segments_insert_own" on public.recording_segments;
create policy "segments_insert_own"
  on public.recording_segments for insert
  to authenticated
  with check (exists (
    select 1 from public.recordings r
    where r.id = recording_id and r.user_id = (select auth.uid())
  ));

drop policy if exists "segments_update_own" on public.recording_segments;
create policy "segments_update_own"
  on public.recording_segments for update
  to authenticated
  using (exists (
    select 1 from public.recordings r
    where r.id = recording_id and r.user_id = (select auth.uid())
  ))
  with check (exists (
    select 1 from public.recordings r
    where r.id = recording_id and r.user_id = (select auth.uid())
  ));

drop policy if exists "segments_delete_own" on public.recording_segments;
create policy "segments_delete_own"
  on public.recording_segments for delete
  to authenticated
  using (exists (
    select 1 from public.recordings r
    where r.id = recording_id and r.user_id = (select auth.uid())
  ));

-- ---------------------------------------------------------------------------
-- 3. usage: daily audio seconds and kept uploads, per user
-- ---------------------------------------------------------------------------
create table if not exists public.usage (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  day        date not null default ((now() at time zone 'utc')::date),
  seconds    double precision not null default 0 check (seconds >= 0),
  uploads    integer not null default 0 check (uploads >= 0),
  updated_at timestamptz not null default now()
);

alter table public.usage enable row level security;

-- Users may only READ their row. Every change goes through the functions
-- below (they run as the table owner), so a user cannot write their own
-- counters directly.
drop policy if exists "usage_select_own" on public.usage;
create policy "usage_select_own"
  on public.usage for select
  to authenticated
  using ((select auth.uid()) = user_id);

-- Checks the allowance and holds one upload slot plus p_seconds of audio time.
-- Atomic (row lock), so several files at once cannot slip past the caps.
-- Returns {ok, reason ('uploads' | 'seconds' | null), used_seconds, used_uploads}.
create or replace function public.reserve_usage(
  p_seconds       double precision,
  p_max_uploads   integer,
  p_daily_seconds double precision
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  v_today date := (now() at time zone 'utc')::date;
  u       public.usage%rowtype;
  v_used  double precision;
begin
  if v_uid is null then
    raise exception 'Not signed in' using errcode = '28000';
  end if;

  insert into public.usage (user_id, day) values (v_uid, v_today)
  on conflict (user_id) do nothing;

  select * into u from public.usage where user_id = v_uid for update;

  -- Audio time is daily: a new day starts from zero.
  v_used := case when u.day = v_today then u.seconds else 0 end;

  -- Upload slots are not daily: always carried over.
  if u.uploads >= p_max_uploads then
    return jsonb_build_object('ok', false, 'reason', 'uploads',
      'used_seconds', v_used, 'used_uploads', u.uploads);
  end if;

  if v_used + p_seconds > p_daily_seconds then
    return jsonb_build_object('ok', false, 'reason', 'seconds',
      'used_seconds', v_used, 'used_uploads', u.uploads);
  end if;

  update public.usage
     set day = v_today,
         seconds = v_used + p_seconds,
         uploads = u.uploads + 1,
         updated_at = now()
   where user_id = v_uid;

  return jsonb_build_object('ok', true, 'reason', null,
    'used_seconds', v_used + p_seconds, 'used_uploads', u.uploads + 1);
end;
$$;

-- Adds or removes seconds / upload slots (settle, refund, release).
-- Upload slots are always adjusted; seconds only for today's counter.
-- Returns true when something was written.
create or replace function public.adjust_usage(
  p_delta_seconds double precision,
  p_delta_uploads integer
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := (select auth.uid());
  v_today   date := (now() at time zone 'utc')::date;
  u         public.usage%rowtype;
  v_seconds double precision;
  v_uploads integer;
  v_changed boolean := false;
begin
  if v_uid is null then
    raise exception 'Not signed in' using errcode = '28000';
  end if;

  select * into u from public.usage where user_id = v_uid for update;
  if not found then
    return false;
  end if;

  v_seconds := u.seconds;
  v_uploads := u.uploads;

  if p_delta_uploads <> 0 then
    v_uploads := greatest(u.uploads + p_delta_uploads, 0);
    v_changed := true;
  end if;

  if p_delta_seconds <> 0 and u.day = v_today then
    v_seconds := greatest(u.seconds + p_delta_seconds, 0);
    v_changed := true;
  end if;

  if v_changed then
    update public.usage
       set seconds = v_seconds, uploads = v_uploads, updated_at = now()
     where user_id = v_uid;
  end if;

  return v_changed;
end;
$$;

-- Sets the upload counter to the number of finished recordings the user
-- really has (repairs a drifted counter). Returns true when it wrote.
create or replace function public.sync_uploads(p_target integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid    uuid := (select auth.uid());
  v_target integer := greatest(p_target, 0);
  v_cur    integer;
begin
  if v_uid is null then
    raise exception 'Not signed in' using errcode = '28000';
  end if;

  select uploads into v_cur from public.usage where user_id = v_uid for update;
  if found and v_cur = v_target then
    return false;
  end if;

  insert into public.usage (user_id, uploads) values (v_uid, v_target)
  on conflict (user_id) do update
    set uploads = excluded.uploads, updated_at = now();
  return true;
end;
$$;

-- For "12 of 40 min used today" and "7 of 10 uploads" in the UI.
create or replace function public.get_usage()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  v_today date := (now() at time zone 'utc')::date;
  u       public.usage%rowtype;
begin
  if v_uid is null then
    raise exception 'Not signed in' using errcode = '28000';
  end if;

  select * into u from public.usage where user_id = v_uid;
  if not found then
    return jsonb_build_object('seconds', 0, 'uploads', 0);
  end if;

  return jsonb_build_object(
    'seconds', case when u.day = v_today then u.seconds else 0 end,
    'uploads', u.uploads
  );
end;
$$;

-- Only signed-in users may call them.
revoke all on function public.reserve_usage(double precision, integer, double precision) from public, anon;
revoke all on function public.adjust_usage(double precision, integer) from public, anon;
revoke all on function public.sync_uploads(integer) from public, anon;
revoke all on function public.get_usage() from public, anon;
grant execute on function public.reserve_usage(double precision, integer, double precision) to authenticated;
grant execute on function public.adjust_usage(double precision, integer) to authenticated;
grant execute on function public.sync_uploads(integer) to authenticated;
grant execute on function public.get_usage() to authenticated;

-- ---------------------------------------------------------------------------
-- 4. Realtime: the queue listens to changes made on other devices
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'recordings'
  ) then
    alter publication supabase_realtime add table public.recordings;
  end if;
end;
$$;