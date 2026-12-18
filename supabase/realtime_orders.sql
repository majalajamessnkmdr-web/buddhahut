-- =====================================================================
-- Live orders: push new / changed orders to the admin page instantly
-- =====================================================================
-- Run ONCE in Supabase: Dashboard -> SQL Editor -> New query -> paste -> Run.
-- Safe to run again.
--
-- Without this the admin page still updates, just through its 10-second
-- check instead of instantly.
--
-- Realtime follows the table's access rules, so only the admin login gets
-- these updates (customer details never go to the staff login); the staff
-- Prep List keeps using the 10-second check.
-- =====================================================================

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'orders'
  ) then
    alter publication supabase_realtime add table public.orders;
  end if;
end $$;

-- Should show one row for "orders":
select * from pg_publication_tables where pubname = 'supabase_realtime';
