-- =====================================================================
-- "Your bill today" on the customer's order page
-- =====================================================================
-- Run ONCE in Supabase: Dashboard -> SQL Editor -> New query -> paste -> Run.
-- Safe to run again.
--
-- Given one order, returns all orders placed the same day (India time)
-- with the same mobile number: the same grouping as the bill in Admin.
-- The customer's order page uses it to add their orders up into one bill,
-- even orders placed from a different phone.
--
-- Only order number, status, payment status, total and time are returned:
-- no names, phone numbers or items. It needs the order's private ID (the
-- long code in the tracking link), which only the customer has.
-- =====================================================================

create or replace function public.get_customer_bill(p_order_id uuid) returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  with me as (
    select customer_phone,
           (created_at at time zone 'Asia/Kolkata')::date as day
    from orders
    where id = p_order_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', o.id,
           'order_no', o.order_no,
           'status', case o.status when 'awaiting_payment' then 'received'
                                   when 'paid' then 'confirmed'
                                   else o.status end,
           'payment_status', o.payment_status,
           'total', o.total,
           'created_at', o.created_at
         ) order by o.created_at), '[]'::jsonb)
  from orders o, me
  where me.customer_phone is not null
    and o.customer_phone = me.customer_phone
    and (o.created_at at time zone 'Asia/Kolkata')::date = me.day;
$$;

grant execute on function public.get_customer_bill(uuid) to anon, authenticated;

notify pgrst, 'reload schema';
