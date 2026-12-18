-- =====================================================================
-- Admin can change the kitchen staff password from the admin page
-- =====================================================================
-- Run ONCE in Supabase: Dashboard -> SQL Editor -> New query -> paste -> Run.
-- Safe to run again. Needs supabase/staff_role.sql (for is_admin()) first.
--
-- Admin page -> Password card -> "Kitchen staff password" calls this.
-- Only the admin login may run it, and it can only change the password of
-- the staff login (staff@buddhahut.in): never the admin's or anyone else's.
-- Staff who are logged in are logged out, so they must use the new password.
--
-- If the staff email ever changes, update it below AND STAFF_EMAIL in
-- index.html.
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

create or replace function public.admin_set_staff_password(p_new_password text) returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_staff_id uuid;
begin
  if not public.is_admin() then
    raise exception 'Only the admin can change the staff password';
  end if;
  if p_new_password is null or length(p_new_password) < 6 then
    raise exception 'The new password must be at least 6 characters';
  end if;

  select id into v_staff_id from auth.users where lower(email) = 'staff@buddhahut.in';
  if v_staff_id is null then
    raise exception 'No staff login yet. Create staff@buddhahut.in in Supabase -> Authentication -> Users first';
  end if;

  update auth.users
     set encrypted_password = extensions.crypt(p_new_password, extensions.gen_salt('bf')),
         updated_at = now()
   where id = v_staff_id;

  -- Log the staff out everywhere, so the old password stops working at once.
  delete from auth.sessions where user_id = v_staff_id;
end;
$$;

revoke all on function public.admin_set_staff_password(text) from public, anon;
grant execute on function public.admin_set_staff_password(text) to authenticated;

notify pgrst, 'reload schema';
