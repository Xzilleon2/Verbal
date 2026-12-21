-- Migration: create `profiles` (replaces Firestore `users/{uid}`)
--
-- Maps the Dart `User` model:
--   uid           -> id (same uuid as auth.users.id)
--   email         -> email
--   displayName   -> display_name
--   createdAt     -> created_at
--   lastLoginAt   -> last_login_at
--   termsVersion  -> terms_version
--
-- Passwords are never stored here; Supabase Auth keeps only a hash.

-- ---------------------------------------------------------------------------
-- Table
-- ---------------------------------------------------------------------------
create table if not exists public.profiles (
  id            uuid primary key references auth.users (id) on delete cascade,
  email         text,
  display_name  text,
  terms_version text,
  created_at    timestamptz not null default now(),
  last_login_at timestamptz,
  updated_at    timestamptz not null default now()
);

comment on table public.profiles is
  'App-level user profile. One row per auth.users row.';

-- ---------------------------------------------------------------------------
-- updated_at maintenance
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

drop trigger if exists profiles_set_updated_at on public.profiles;
create trigger profiles_set_updated_at
  before update on public.profiles
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------------------
-- Auto-create a profile when an auth user is created
-- (works even when "Confirm email" is ON and the client has no session yet)
-- ---------------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, email, display_name, created_at, last_login_at)
  values (
    new.id,
    new.email,
    coalesce(
      nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''),
      split_part(coalesce(new.email, ''), '@', 1)
    ),
    coalesce(new.created_at, now()),
    new.last_sign_in_at
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------------
-- Keep last_login_at in sync server-side (clients can't fake it)
-- ---------------------------------------------------------------------------
create or replace function public.handle_user_login()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.profiles
     set last_login_at = new.last_sign_in_at
   where id = new.id;
  return new;
end;
$$;

drop trigger if exists on_auth_user_login on auth.users;
create trigger on_auth_user_login
  after update of last_sign_in_at on auth.users
  for each row
  when (old.last_sign_in_at is distinct from new.last_sign_in_at)
  execute function public.handle_user_login();

-- ---------------------------------------------------------------------------
-- Row Level Security: a user can only touch their own row
-- ---------------------------------------------------------------------------
alter table public.profiles enable row level security;

drop policy if exists "profiles_select_own" on public.profiles;
create policy "profiles_select_own"
  on public.profiles for select
  to authenticated
  using ((select auth.uid()) = id);

drop policy if exists "profiles_insert_own" on public.profiles;
create policy "profiles_insert_own"
  on public.profiles for insert
  to authenticated
  with check ((select auth.uid()) = id);

drop policy if exists "profiles_update_own" on public.profiles;
create policy "profiles_update_own"
  on public.profiles for update
  to authenticated
  using ((select auth.uid()) = id)
  with check ((select auth.uid()) = id);

-- No delete policy: rows are removed via ON DELETE CASCADE when the auth
-- user is deleted.

-- ---------------------------------------------------------------------------
-- Backfill profiles for any auth users that already exist
-- ---------------------------------------------------------------------------
insert into public.profiles (id, email, display_name, created_at, last_login_at)
select
  u.id,
  u.email,
  coalesce(
    nullif(trim(u.raw_user_meta_data ->> 'display_name'), ''),
    split_part(coalesce(u.email, ''), '@', 1)
  ),
  u.created_at,
  u.last_sign_in_at
from auth.users u
on conflict (id) do nothing;