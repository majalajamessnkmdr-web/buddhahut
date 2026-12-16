-- Buddha Hut — QR takeaway ordering (order.html)
-- Run this once in the Supabase SQL editor AFTER schema.sql.
-- Safe to re-run: every statement is idempotent.
--
-- Adds:
--   * items.is_sold_out             -> "Sold out" badge on the digital menu
--   * orders.customer_phone etc.    -> takeaway checkout details + payment tracking
--   * orders.order_type / table_no  -> dine-in or takeaway (table number optional)
--   * Order status flow:  received -> confirmed -> preparing -> ready -> completed
--                         (or cancelled at any point before completed)
--   * place_takeaway_order()        -> prices/totals computed server-side
--   * get_takeaway_order()          -> customer's live status page (by unguessable id)
--   * switch_order_to_counter()     -> customer abandons online payment, pays at counter
--   * Locks down public SELECT on orders (orders now contain phone numbers).

-- ---------------------------------------------------------------- items
alter table items add column if not exists is_sold_out boolean not null default false;

-- ---------------------------------------------------------------- orders
alter table orders add column if not exists customer_phone   text;
alter table orders add column if not exists payment_method   text not null default 'counter'; -- online | counter
alter table orders add column if not exists payment_status   text not null default 'pending'; -- pending | paid
alter table orders add column if not exists payment_ref      text;   -- Razorpay payment id
alter table orders add column if not exists gateway_order_id text;   -- Razorpay order id
alter table orders add column if not exists source           text not null default 'website'; -- website | qr
alter table orders add column if not exists status_updated_at timestamptz not null default now();
alter table orders add column if not exists order_type       text not null default 'takeaway'; -- takeaway | dine_in
alter table orders add column if not exists table_no         text;   -- optional, dine-in only
alter table orders alter column upi_link drop not null;

create index if not exists orders_gateway_order_idx on orders (gateway_order_id);

-- Bring older orders onto the new status flow.
--   awaiting_payment -> received (payment still pending)
--   paid             -> confirmed (payment received)
update orders set payment_status = 'paid', status = 'confirmed' where status = 'paid';
update orders set status = 'received' where status = 'awaiting_payment';
-- Older orders that recorded a UPI preference.
update orders set payment_method = 'upi' where coalesce(upi_link, '') <> '' and payment_method = 'counter';

-- Keep status_updated_at fresh so the customer page can say "updated 2 min ago".
create or replace function orders_touch_status() returns trigger
language plpgsql as $$
begin
  if new.status is distinct from old.status then
    new.status_updated_at := now();
  end if;
  return new;
end;
$$;

drop trigger if exists orders_touch_status on orders;
create trigger orders_touch_status before update on orders
  for each row execute function orders_touch_status();

create sequence if not exists order_no_seq start 1001;

-- ---------------------------------------------------------------- place order
-- The browser sends only item ids + quantities. Names and prices are read
-- from the items table here, so a customer cannot change what they pay.
-- Older 5-argument version (before dine-in) is replaced by the one below.
drop function if exists place_takeaway_order(jsonb, text, text, text, text);

create or replace function place_takeaway_order(
  p_items          jsonb,   -- [{"item_id": "<uuid>", "qty": 2}, ...]
  p_customer_name  text,
  p_customer_phone text,
  p_payment_method text,    -- 'online' | 'counter'
  p_customer_note  text default null,
  p_order_type     text default 'takeaway', -- 'takeaway' | 'dine_in'
  p_table_no       text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_line     jsonb;
  v_item     items%rowtype;
  v_qty      int;
  v_snapshot jsonb := '[]'::jsonb;
  v_total    numeric(10,2) := 0;
  v_name     text;
  v_phone    text;
  v_note     text;
  v_order_no text;
  v_id       uuid;
begin
  -- Name and mobile are optional: the order number identifies the order.
  v_name := left(nullif(btrim(coalesce(p_customer_name, '')), ''), 60);

  v_phone := regexp_replace(coalesce(p_customer_phone, ''), '\D', '', 'g');
  if length(v_phone) = 12 and left(v_phone, 2) = '91' then v_phone := right(v_phone, 10); end if;
  if length(v_phone) = 11 and left(v_phone, 1) = '0' then v_phone := right(v_phone, 10); end if;
  if v_phone = '' then
    v_phone := null;
  elsif v_phone !~ '^[6-9][0-9]{9}$' then
    raise exception 'Please enter a valid 10-digit mobile number';
  end if;

  if p_payment_method not in ('online', 'counter') then
    raise exception 'Invalid payment method';
  end if;

  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Your cart is empty';
  end if;
  if coalesce(p_order_type, 'takeaway') not in ('takeaway', 'dine_in') then
    raise exception 'Invalid order type';
  end if;

  if jsonb_array_length(p_items) > 40 then
    raise exception 'Too many different items in one order';
  end if;

  for v_line in select value from jsonb_array_elements(p_items)
  loop
    v_qty := (v_line->>'qty')::int;
    if v_qty is null or v_qty < 1 or v_qty > 50 then
      raise exception 'Invalid quantity';
    end if;

    select * into v_item from items where items.id = (v_line->>'item_id')::uuid;
    if not found or not v_item.is_active then
      raise exception '% is no longer on the menu', coalesce(v_item.name, 'An item in your cart');
    end if;
    if v_item.is_sold_out then
      raise exception '% is sold out', v_item.name;
    end if;

    v_snapshot := v_snapshot || jsonb_build_object(
      'item_id', v_item.id,
      'name', v_item.name,
      'price', v_item.price,
      'qty', v_qty,
      'description', case when v_item.category = 'Combos' then v_item.description end
    );
    v_total := v_total + v_item.price * v_qty;
  end loop;

  v_note := left(nullif(btrim(coalesce(p_customer_note, '')), ''), 300);
  v_order_no := 'BH-' || nextval('order_no_seq');

  insert into orders (order_no, items, total, status, upi_link, customer_name, customer_phone,
                      customer_note, payment_method, payment_status, source, order_type, table_no)
  values (v_order_no, v_snapshot, v_total, 'received', '', v_name, v_phone,
          v_note, p_payment_method, 'pending', 'qr', coalesce(p_order_type, 'takeaway'),
          case when p_order_type = 'dine_in' then left(nullif(btrim(coalesce(p_table_no, '')), ''), 10) end)
  returning orders.id into v_id;

  return jsonb_build_object('id', v_id, 'order_no', v_order_no, 'total', v_total);
end;
$$;

-- ---------------------------------------------------------------- status lookup
-- Customers track an order by its uuid (in their tracking link), which
-- cannot be guessed. Only what the status page needs is returned.
create or replace function get_takeaway_order(p_order_id uuid) returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select jsonb_build_object(
    'id', o.id,
    'order_no', o.order_no,
    'status', case o.status when 'awaiting_payment' then 'received'
                            when 'paid' then 'confirmed'
                            else o.status end,
    'payment_method', o.payment_method,
    'payment_status', o.payment_status,
    'total', o.total,
    'items', (select coalesce(jsonb_agg(jsonb_build_object(
                'name', l->>'name', 'qty', (l->>'qty')::int, 'price', (l->>'price')::numeric)), '[]'::jsonb)
              from jsonb_array_elements(o.items) l),
    'customer_name', o.customer_name,
    'order_type', o.order_type,
    'table_no', o.table_no,
    'created_at', o.created_at,
    'status_updated_at', o.status_updated_at
  )
  from orders o
  where o.id = p_order_id;
$$;

-- Customer gave up on online payment: let them pay at the counter instead.
create or replace function switch_order_to_counter(p_order_id uuid) returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  update orders
  set payment_method = 'counter'
  where id = p_order_id
    and payment_method = 'online'
    and payment_status <> 'paid'
    and status not in ('cancelled', 'completed');
end;
$$;

grant execute on function place_takeaway_order(jsonb, text, text, text, text, text, text) to anon, authenticated;
grant execute on function get_takeaway_order(uuid) to anon, authenticated;
grant execute on function switch_order_to_counter(uuid) to anon, authenticated;

-- ---------------------------------------------------------------- RLS
-- Orders now hold customer phone numbers, so the anon key must no longer be
-- able to list them. Customers read their own order through
-- get_takeaway_order(); the logged-in admin reads everything.
drop policy if exists "Public can read orders by id" on orders;

drop policy if exists "Admin can read orders" on orders;
create policy "Admin can read orders" on orders
  for select to authenticated using (true);

drop policy if exists "Admin can update orders" on orders;
create policy "Admin can update orders" on orders
  for update to authenticated using (true) with check (true);
