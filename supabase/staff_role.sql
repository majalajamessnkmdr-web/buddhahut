-- =====================================================================
-- Staff (employee) login: Prep List only
-- =====================================================================
-- Run this ONCE in Supabase: Dashboard -> SQL Editor -> New query ->
-- paste this whole file -> Run. It is safe to run again.
--
-- Before running: create the staff login in
--   Authentication -> Users -> Add user -> Create new user
--   Email: staff@buddhahut.in   Password: (anything you choose)
--   tick "Auto Confirm User"
--
-- What this changes:
--   * Until now every logged-in user was treated as the admin.
--   * After this, only the admin email can read/change orders, menu
--     items, news, hall slots and quotes.
--   * Any other logged-in user (the staff login) can only use the Prep
--     List: see what to cook (item names + quantities, no customer names
--     or phone numbers) and tick items off.
--
-- If the admin email ever changes, update it in is_admin() below AND in
-- ADMIN_EMAIL in index.html.
-- =====================================================================

-- ---------------------------------------------------------------- who is admin
create or replace function public.is_admin() returns boolean
language sql
stable
as $$
  select lower(coalesce(auth.jwt() ->> 'email', '')) = 'watermoon4477@gmail.com';
$$;

grant execute on function public.is_admin() to anon, authenticated;

-- ---------------------------------------------------------------- items (menu)
-- "Public can read active items" stays: staff (like customers) still see the
-- active menu, which the Prep List uses for combo descriptions.
drop policy if exists "Admin can read all items" on items;
create policy "Admin can read all items" on items
  for select to authenticated using (public.is_admin());

drop policy if exists "Admin can insert items" on items;
create policy "Admin can insert items" on items
  for insert to authenticated with check (public.is_admin());

drop policy if exists "Admin can update items" on items;
create policy "Admin can update items" on items
  for update to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "Admin can delete items" on items;
create policy "Admin can delete items" on items
  for delete to authenticated using (public.is_admin());

-- ---------------------------------------------------------------- orders
-- Orders hold customer names and phone numbers: admin only.
-- ("Public can create orders" for checkout is left as it is.)
drop policy if exists "Admin can read orders" on orders;
create policy "Admin can read orders" on orders
  for select to authenticated using (public.is_admin());

drop policy if exists "Admin can update orders" on orders;
create policy "Admin can update orders" on orders
  for update to authenticated using (public.is_admin()) with check (public.is_admin());

-- ---------------------------------------------------------------- news & events
drop policy if exists "Admin can read all news_events" on news_events;
create policy "Admin can read all news_events" on news_events
  for select to authenticated using (public.is_admin());

drop policy if exists "Admin can insert news_events" on news_events;
create policy "Admin can insert news_events" on news_events
  for insert to authenticated with check (public.is_admin());

drop policy if exists "Admin can update news_events" on news_events;
create policy "Admin can update news_events" on news_events
  for update to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "Admin can delete news_events" on news_events;
create policy "Admin can delete news_events" on news_events
  for delete to authenticated using (public.is_admin());

-- ---------------------------------------------------------------- hall availability
drop policy if exists "Admin can insert hall_availability" on hall_availability;
create policy "Admin can insert hall_availability" on hall_availability
  for insert to authenticated with check (public.is_admin());

drop policy if exists "Admin can update hall_availability" on hall_availability;
create policy "Admin can update hall_availability" on hall_availability
  for update to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "Admin can delete hall_availability" on hall_availability;
create policy "Admin can delete hall_availability" on hall_availability
  for delete to authenticated using (public.is_admin());

-- ---------------------------------------------------------------- quotes
drop policy if exists "Admin can read all quotes" on quotes;
create policy "Admin can read all quotes" on quotes
  for select to authenticated using (public.is_admin());

drop policy if exists "Admin can insert quotes" on quotes;
create policy "Admin can insert quotes" on quotes
  for insert to authenticated with check (public.is_admin());

drop policy if exists "Admin can update quotes" on quotes;
create policy "Admin can update quotes" on quotes
  for update to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "Admin can delete quotes" on quotes;
create policy "Admin can delete quotes" on quotes
  for delete to authenticated using (public.is_admin());

-- ---------------------------------------------------------------- prep list
-- The Prep List reads active orders through this function instead of the
-- orders table, so it gets only what the kitchen needs: no customer name,
-- phone, totals or payment details. Admin and staff can both call it.
-- Only today's orders (India time): the admin page closes leftovers from
-- earlier days, but staff can't, so old ones are skipped here instead.
create or replace function public.prep_active_orders()
returns table (id uuid, created_at timestamptz, status text, items jsonb)
language sql
stable
security definer
set search_path = public
as $$
  select o.id, o.created_at, o.status, o.items
  from orders o
  where o.status not in ('cancelled', 'completed', 'ready')
    and o.created_at >= (date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata')
  order by o.created_at desc;
$$;

-- Supabase gives "anon" its own execute grant on new functions, so revoke
-- that explicitly too: logged-in users (admin + staff) only.
revoke all on function public.prep_active_orders() from public, anon;
grant execute on function public.prep_active_orders() to authenticated;

-- prep_adjust_qty / prep_mark_item_done / prep_mark_all_done are set up
-- for logged-in users only by supabase/prep_functions.sql.

-- ---------------------------------------------------------------- check
-- After running, this should list only policies that use is_admin() for the
-- "authenticated" role. Any other row for authenticated with qual = 'true'
-- was added by hand at some point and would still let staff in: drop it.
select tablename, policyname, cmd, roles, qual
from pg_policies
where schemaname = 'public'
order by tablename, policyname;
