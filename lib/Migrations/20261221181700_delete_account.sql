-- Migration: `delete_my_account()`
--
-- Lets a signed-in user delete their own account from the client:
--   await supabase.rpc('delete_my_account');
--
-- Deleting the auth user cascades to public.profiles and from there to
-- public.recordings (both use ON DELETE CASCADE).

create or replace function public.delete_my_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
begin
  if uid is null then
    raise exception 'Not signed in' using errcode = '28000';
  end if;

  delete from auth.users where id = uid;
end;
$$;

-- Only signed-in users may call it.
revoke all on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;