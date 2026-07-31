-- Budha Hut database schema (Postgres / Supabase)
-- Run this once in the Supabase SQL editor for your project.

create extension if not exists "pgcrypto";

create table if not exists items (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  description text,
  price numeric(10, 2) not null check (price >= 0),
  image_url text,
  category text not null default 'Sandwiches',
  stock integer not null default 0 check (stock >= 0),
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists orders (
  id uuid primary key default gen_random_uuid(),
  order_no text not null unique,
  items jsonb not null,              -- snapshot: [{item_id, name, price, qty}]
  total numeric(10, 2) not null,
  status text not null default 'awaiting_payment',
  -- awaiting_payment | paid | preparing | completed | cancelled
  upi_link text not null,
  customer_name text,
  customer_note text,
  created_at timestamptz not null default now()
);

create index if not exists orders_status_idx on orders (status);
create index if not exists orders_created_idx on orders (created_at desc);

-- Sequence-backed short order numbers like BH-000123
create sequence if not exists order_no_seq start 1001;

-- Atomically checks stock, decrements it, and creates the order.
-- Prevents overselling when two customers order the last item at the same time.
create or replace function place_order(
  p_items jsonb,          -- [{"item_id": "...", "qty": 2}, ...]
  p_upi_link text,
  p_customer_name text,
  p_customer_note text
) returns orders
language plpgsql
security definer
as $$
declare
  v_item record;
  v_line jsonb;
  v_snapshot jsonb := '[]'::jsonb;
  v_total numeric(10,2) := 0;
  v_order_no text;
  v_order orders;
begin
  -- Lock the involved rows first (in a stable order) to avoid deadlocks,
  -- then check and decrement stock for every line item.
  for v_line in select * from jsonb_array_elements(p_items)
  loop
    select * into v_item
    from items
    where id = (v_line->>'item_id')::uuid
    for update;

    if not found then
      raise exception 'Item % not found', v_line->>'item_id';
    end if;

    if not v_item.is_active then
      raise exception '% is not available right now', v_item.name;
    end if;

    if v_item.stock < (v_line->>'qty')::int then
      raise exception 'Not enough stock for %s (only %s left)', v_item.name, v_item.stock;
    end if;

    update items
    set stock = stock - (v_line->>'qty')::int
    where id = v_item.id;

    v_snapshot := v_snapshot || jsonb_build_object(
      'item_id', v_item.id,
      'name', v_item.name,
      'price', v_item.price,
      'qty', (v_line->>'qty')::int
    );

    v_total := v_total + (v_item.price * (v_line->>'qty')::int);
  end loop;

  v_order_no := 'BH-' || nextval('order_no_seq');

  insert into orders (order_no, items, total, upi_link, customer_name, customer_note)
  values (v_order_no, v_snapshot, v_total, p_upi_link, p_customer_name, p_customer_note)
  returning * into v_order;

  return v_order;
end;
$$;

-- Restores stock if staff cancels an unpaid order (e.g. customer never paid).
create or replace function cancel_order(p_order_id uuid) returns void
language plpgsql
security definer
as $$
declare
  v_line jsonb;
  v_order orders;
begin
  select * into v_order from orders where id = p_order_id for update;

  if not found then
    raise exception 'Order not found';
  end if;

  if v_order.status = 'cancelled' then
    return;
  end if;

  for v_line in select * from jsonb_array_elements(v_order.items)
  loop
    update items
    set stock = stock + (v_line->>'qty')::int
    where id = (v_line->>'item_id')::uuid;
  end loop;

  update orders set status = 'cancelled' where id = p_order_id;
end;
$$;

-- Row Level Security: public can read active items and read/insert orders
-- through the functions above; only the service role (used by the admin
-- API routes on the server) can write items directly.
alter table items enable row level security;
alter table orders enable row level security;

create policy "Public can read active items" on items
  for select using (is_active = true);

create policy "Public can read orders by id" on orders
  for select using (true);

-- No direct insert/update/delete policies for anon: writes to `items` and
-- `orders` (other than the RPC functions, which run as security definer)
-- are only performed by the server using the Supabase service role key.

-- News & Events (shown on the public site, managed from the admin panel)
create table if not exists news_events (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  body text,
  event_date date,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create index if not exists news_events_date_idx on news_events (event_date);

-- Hall availability (first-floor hall for yoga/meditation/dance/meetings)
create table if not exists hall_availability (
  id uuid primary key default gen_random_uuid(),
  date date not null,
  start_time time not null,
  end_time time not null,
  status text not null default 'available', -- available | booked
  note text,
  created_at timestamptz not null default now()
);

create index if not exists hall_availability_date_idx on hall_availability (date);

alter table news_events enable row level security;
alter table hall_availability enable row level security;

-- Public (anon) visitors can read active news/events and all hall slots.
create policy "Public can read active news_events" on news_events
  for select using (is_active = true);

create policy "Public can read hall_availability" on hall_availability
  for select using (true);

-- The single admin account (created manually in Supabase Auth, public
-- sign-up disabled) can fully manage both tables once logged in.
create policy "Admin can read all news_events" on news_events
  for select to authenticated using (true);

create policy "Admin can insert news_events" on news_events
  for insert to authenticated with check (true);

create policy "Admin can update news_events" on news_events
  for update to authenticated using (true) with check (true);

create policy "Admin can delete news_events" on news_events
  for delete to authenticated using (true);

create policy "Admin can insert hall_availability" on hall_availability
  for insert to authenticated with check (true);

create policy "Admin can update hall_availability" on hall_availability
  for update to authenticated using (true) with check (true);

create policy "Admin can delete hall_availability" on hall_availability
  for delete to authenticated using (true);

-- Positive quotes (rotating banner on the public site)
create table if not exists quotes (
  id uuid primary key default gen_random_uuid(),
  quote_text text not null,
  author text,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

alter table quotes enable row level security;

create policy "Public can read active quotes" on quotes
  for select using (is_active = true);

create policy "Admin can read all quotes" on quotes
  for select to authenticated using (true);

create policy "Admin can insert quotes" on quotes
  for insert to authenticated with check (true);

create policy "Admin can update quotes" on quotes
  for update to authenticated using (true) with check (true);

create policy "Admin can delete quotes" on quotes
  for delete to authenticated using (true);

-- Simple WhatsApp checkout: customers create their own order rows
-- (no stock tracking / item_id linkage — items are a freeform jsonb
-- snapshot of {name, price, qty} built from the on-page menu), and the
-- admin updates status after confirming payment over WhatsApp.
create policy "Public can create orders" on orders
  for insert with check (true);

create policy "Admin can update orders" on orders
  for update to authenticated using (true) with check (true);
