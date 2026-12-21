-- Migration: create `recordings` (replaces Firestore `users/{uid}/jobs/{id}`)
--
-- Maps the Dart `Recording` model:
--   id           -> id
--   (parent doc) -> user_id (was the users/{uid} path segment)
--   title        -> title
--   transcript   -> text        (the Dart map key was already 'text')
--   status       -> status      ('queued' | 'done' | 'failed')
--   createdAt    -> created_at
--   finishedAt   -> finished_at
--   durationSec  -> duration_sec
--   language     -> language
--   sizeBytes    -> size_bytes
--   error        -> error

-- ---------------------------------------------------------------------------
-- Table
-- ---------------------------------------------------------------------------
create table if not exists public.recordings (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references public.profiles (id) on delete cascade,
  title        text,
  text         text,
  status       text not null default 'queued'
               check (status in ('queued', 'done', 'failed')),
  created_at   timestamptz not null default now(),
  finished_at  timestamptz,
  duration_sec double precision check (duration_sec is null or duration_sec >= 0),
  language     text,
  size_bytes   bigint check (size_bytes is null or size_bytes >= 0),
  error        text,
  updated_at   timestamptz not null default now()
);

comment on table public.recordings is
  'One transcription job per row: a recorded or imported file and its text.';

-- ---------------------------------------------------------------------------
-- Indexes
-- ---------------------------------------------------------------------------
-- Main list query: a user's recordings, newest first.
create index if not exists recordings_user_created_idx
  on public.recordings (user_id, created_at desc);

-- Filtering by status (e.g. polling queued jobs).
create index if not exists recordings_user_status_idx
  on public.recordings (user_id, status);

-- ---------------------------------------------------------------------------
-- updated_at maintenance (function created in the profiles migration;
-- redefined here so this file also works on its own)
-- ---------------------------------------------------------------------------
create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists recordings_set_updated_at on public.recordings;
create trigger recordings_set_updated_at
  before update on public.recordings
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------------------
-- Row Level Security: a user can only access their own recordings
-- ---------------------------------------------------------------------------
alter table public.recordings enable row level security;

drop policy if exists "recordings_select_own" on public.recordings;
create policy "recordings_select_own"
  on public.recordings for select
  to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists "recordings_insert_own" on public.recordings;
create policy "recordings_insert_own"
  on public.recordings for insert
  to authenticated
  with check ((select auth.uid()) = user_id);

drop policy if exists "recordings_update_own" on public.recordings;
create policy "recordings_update_own"
  on public.recordings for update
  to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists "recordings_delete_own" on public.recordings;
create policy "recordings_delete_own"
  on public.recordings for delete
  to authenticated
  using ((select auth.uid()) = user_id);