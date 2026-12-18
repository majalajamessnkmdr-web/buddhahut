-- =====================================================================
-- Kitchen staff: today's orders, move their status, mark them paid
-- =====================================================================
-- Run in Supabase: Dashboard -> SQL Editor -> New query -> paste -> Run.
-- Safe to run again. Needs supabase/staff_role.sql first.
--
-- The staff login can't read or change the orders table directly. These
-- functions give the kitchen page what it needs, for today's orders only:
--
--   staff_today_orders()            today's orders (India time), same details
--                                   the admin sees: items with prices, total,
--                                   customer name and mobile, payment.
--   staff_set_order_status(id, s)   Confirmed / Preparing / Ready / Completed.
--                                   Staff can't cancel orders (admin only), and
--                                   can't change a cancelled or completed order.
--   staff_mark_paid(ids)            mark today's orders paid (cash / UPI at the
--                                   counter). Not cancelled ones.
--
-- All work for any logged-in user (admin and staff), never for customers.
-- ---------------------------------------------------------------------

-- The columns returned changed, so the old version must go first.
drop function if exists public.staff_today_orders();

create or replace function public.staff_today_orders()
returns table (
  id uuid,
  order_no text,
  created_at timestamptz,
  status text,
  status_updated_at timestamptz,
  order_type text,
  table_no text,
  source text,
  customer_name text,
  customer_phone text,
  customer_note text,
  items jsonb,
  total numeric,
  payment_method text,
  payment_status text,
  upi_link text
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    raise exception 'Please log in';
  end if;

  return query
  select o.id, o.order_no, o.created_at, o.status, o.status_updated_at,
         o.order_type, o.table_no, o.source, o.customer_name, o.customer_phone,
         o.customer_note, o.items, o.total, o.payment_method, o.payment_status,
         o.upi_link
  from orders o
  where o.created_at >= (date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata')
  order by o.created_at desc;
end;
$$;

create or replace function public.staff_set_order_status(p_order_id uuid, p_status text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_order orders%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Please log in';
  end if;

  if p_status not in ('confirmed', 'preparing', 'ready', 'completed') then
    raise exception 'Status % is not allowed here', p_status;
  end if;

  select * into v_order from orders where id = p_order_id for update;
  if not found then
    raise exception 'Order not found';
  end if;
  if v_order.status in ('cancelled', 'completed') then
    raise exception 'Order % is already %', v_order.order_no, v_order.status;
  end if;

  if p_status in ('ready', 'completed') then
    -- The kitchen is done with it: clear it off the Prep List too.
    update orders
    set status = p_status,
        items = coalesce((
          select jsonb_agg(l || jsonb_build_object('prepared', coalesce((l->>'qty')::int, 0)) order by n)
          from jsonb_array_elements(v_order.items) with ordinality as e(l, n)
        ), '[]'::jsonb)
    where id = p_order_id;
  else
    update orders set status = p_status where id = p_order_id;
  end if;
end;
$$;

create or replace function public.staff_mark_paid(p_order_ids uuid[])
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  v_count int;
begin
  if auth.uid() is null then
    raise exception 'Please log in';
  end if;

  update orders
  set payment_status = 'paid'
  where id = any(p_order_ids)
    and status <> 'cancelled'
    and payment_status <> 'paid'
    and created_at >= (date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata');
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Supabase gives "anon" its own execute grant on new functions, so revoke
-- that explicitly: logged-in users (admin + staff) only.
revoke all on function public.staff_today_orders() from public, anon;
grant execute on function public.staff_today_orders() to authenticated;
revoke all on function public.staff_set_order_status(uuid, text) from public, anon;
grant execute on function public.staff_set_order_status(uuid, text) to authenticated;
revoke all on function public.staff_mark_paid(uuid[]) from public, anon;
grant execute on function public.staff_mark_paid(uuid[]) to authenticated;
