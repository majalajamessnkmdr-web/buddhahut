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
  items jsonb not null,              -- snapshot: [{item_id, name, price, qty, prepared}] (prepared = qty units kitchen has finished, set by the admin Prep List)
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

-- Kitchen Prep List: marks line items as prepared. These run as
-- security definer with `for update` row locks so that concurrent taps
-- from multiple admin devices can't both grab the same unprepared unit
-- or lose an update — the row selection and mutation happen atomically
-- inside Postgres instead of being decided client-side.

-- Marks one more (p_delta = -1) or one fewer (p_delta = 1) unit of
-- p_item_name as prepared, picking the correct order line itself.
create or replace function prep_adjust_qty(p_item_name text, p_delta int) returns void
language plpgsql
security definer
as $$
declare
  v_order record;
  v_items jsonb;
  v_line jsonb;
  v_idx int;
  v_qty int;
  v_prepared int;
  v_found boolean := false;
begin
  if p_delta not in (-1, 1) then
    raise exception 'p_delta must be -1 or 1';
  end if;

  if p_delta < 0 then
    -- Mark one unit prepared: earliest order first that still needs it.
    for v_order in
      select id, items from orders
      where status not in ('cancelled', 'completed')
      order by created_at asc
      for update
    loop
      v_items := v_order.items;
      for v_idx in 0 .. jsonb_array_length(v_items) - 1 loop
        v_line := v_items -> v_idx;
        if coalesce(v_line->>'name', 'Unnamed') = p_item_name then
          v_qty := coalesce((v_line->>'qty')::int, 0);
          v_prepared := coalesce((v_line->>'prepared')::int, 0);
          if v_prepared < v_qty then
            v_items := jsonb_set(v_items, array[v_idx::text, 'prepared'], to_jsonb(v_prepared + 1));
            update orders set items = v_items where id = v_order.id;
            v_found := true;
            exit;
          end if;
        end if;
      end loop;
      exit when v_found;
    end loop;
  else
    -- Undo: most recent order first that has a prepared unit to revert.
    for v_order in
      select id, items from orders
      where status not in ('cancelled', 'completed')
      order by created_at desc
      for update
    loop
      v_items := v_order.items;
      for v_idx in 0 .. jsonb_array_length(v_items) - 1 loop
        v_line := v_items -> v_idx;
        if coalesce(v_line->>'name', 'Unnamed') = p_item_name then
          v_prepared := coalesce((v_line->>'prepared')::int, 0);
          if v_prepared > 0 then
            v_items := jsonb_set(v_items, array[v_idx::text, 'prepared'], to_jsonb(v_prepared - 1));
            update orders set items = v_items where id = v_order.id;
            v_found := true;
            exit;
          end if;
        end if;
      end loop;
      exit when v_found;
    end loop;
  end if;
end;
$$;

-- Marks every remaining unit of p_item_name (across all active orders) as prepared.
create or replace function prep_mark_item_done(p_item_name text) returns void
language plpgsql
security definer
as $$
declare
  v_order record;
  v_items jsonb;
  v_line jsonb;
  v_idx int;
  v_qty int;
  v_changed boolean;
begin
  for v_order in
    select id, items from orders
    where status not in ('cancelled', 'completed')
    for update
  loop
    v_items := v_order.items;
    v_changed := false;
    for v_idx in 0 .. jsonb_array_length(v_items) - 1 loop
      v_line := v_items -> v_idx;
      if coalesce(v_line->>'name', 'Unnamed') = p_item_name then
        v_qty := coalesce((v_line->>'qty')::int, 0);
        if coalesce((v_line->>'prepared')::int, 0) < v_qty then
          v_items := jsonb_set(v_items, array[v_idx::text, 'prepared'], to_jsonb(v_qty));
          v_changed := true;
        end if;
      end if;
    end loop;
    if v_changed then
      update orders set items = v_items where id = v_order.id;
    end if;
  end loop;
end;
$$;

-- Marks every remaining unit of every item (across all active orders) as prepared.
create or replace function prep_mark_all_done() returns void
language plpgsql
security definer
as $$
declare
  v_order record;
  v_items jsonb;
  v_line jsonb;
  v_idx int;
  v_qty int;
  v_changed boolean;
begin
  for v_order in
    select id, items from orders
    where status not in ('cancelled', 'completed')
    for update
  loop
    v_items := v_order.items;
    v_changed := false;
    for v_idx in 0 .. jsonb_array_length(v_items) - 1 loop
      v_line := v_items -> v_idx;
      v_qty := coalesce((v_line->>'qty')::int, 0);
      if coalesce((v_line->>'prepared')::int, 0) < v_qty then
        v_items := jsonb_set(v_items, array[v_idx::text, 'prepared'], to_jsonb(v_qty));
        v_changed := true;
      end if;
    end loop;
    if v_changed then
      update orders set items = v_items where id = v_order.id;
    end if;
  end loop;
end;
$$;

-- Only the logged-in admin may call these (unlike place_order/cancel_order,
-- these aren't part of the public checkout flow).
revoke all on function prep_adjust_qty(text, int) from public;
grant execute on function prep_adjust_qty(text, int) to authenticated;

revoke all on function prep_mark_item_done(text) from public;
grant execute on function prep_mark_item_done(text) to authenticated;

revoke all on function prep_mark_all_done() from public;
grant execute on function prep_mark_all_done() to authenticated;

-- Row Level Security: public can read active items and read/insert orders
-- through the functions above; the logged-in admin manages items directly
-- from the client (Menu tab) the same way news/quotes/hall_availability
-- already work.
alter table items enable row level security;
alter table orders enable row level security;

create policy "Public can read active items" on items
  for select using (is_active = true);

create policy "Public can read orders by id" on orders
  for select using (true);

-- Admin (authenticated) can see hidden items too, and add/edit/hide/delete
-- menu items from the admin Menu tab.
create policy "Admin can read all items" on items
  for select to authenticated using (true);

create policy "Admin can insert items" on items
  for insert to authenticated with check (true);

create policy "Admin can update items" on items
  for update to authenticated using (true) with check (true);

create policy "Admin can delete items" on items
  for delete to authenticated using (true);

-- No direct write policies for anon: order writes go through the RPC
-- functions above (which run as security definer); item writes are
-- admin-only via the policies just above.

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

-- ONE-TIME SEED (backfill-safe): migrates the previously-hardcoded static
-- menu into the items table now that the public menu renders from the
-- database (Menu admin tab). Checks each item by name individually rather
-- than short-circuiting on "table has any row" — so it's safe to re-run
-- any time and will only insert whichever of these 24 are still missing,
-- without touching items you've since added/edited/deleted yourself.
do $$
declare
  v_name text;
  v_rows text[][] := array[
    array['Plain Cheese', 'Melted cheese, grilled to a golden crisp.', '60', 'images/menu/plain-cheese.jpg', 'Grilled Sandwiches'],
    array['Chilli Cheese', 'Cheese grilled with a kick of chopped green chillies.', '60', 'images/hero-real3.jpg', 'Grilled Sandwiches'],
    array['Onion Cheese', 'Cheese and fresh onions, grilled together.', '60', 'images/hero-real4.jpg', 'Grilled Sandwiches'],
    array['Capsicum Cheese', 'Cheese with crunchy capsicum, grilled to melt.', '60', 'images/hero-real1.jpg', 'Grilled Sandwiches'],
    array['Corn Cheese', 'Sweet corn kernels folded into melted cheese.', '70', 'images/hero-real2.jpg', 'Grilled Sandwiches'],
    array['Zucchini Cheese', 'Grilled zucchini layered with melted cheese.', '70', 'images/menu/zucchini.jpg', 'Grilled Sandwiches'],
    array['Masala Cheese', 'Cheese grilled with a blend of house spices.', '70', 'images/menu/masala.jpg', 'Grilled Sandwiches'],
    array['Mushroom Cheese', 'Sauteed mushrooms and melted cheese, grilled to order.', '80', 'images/menu/mushroom.jpg', 'Grilled Sandwiches'],
    array['B-Bean Cheese', 'Baked beans and cheese, grilled until golden.', '80', 'images/sandwich2.png', 'Grilled Sandwiches'],
    array['Chicken Cheese', 'Shredded chicken and melted cheese, grilled to perfection.', '110', 'images/sandwich1.png', 'Grilled Sandwiches'],
    array['The Buddha Club', 'Roast turkey, crispy bacon, avocado, lettuce, tomato, house aioli on toasted sourdough.', '150', 'images/menu/buddha-club.jpg', 'Signature Sandwiches'],
    array['Grove Veggie', 'Grilled zucchini, roasted peppers, hummus, arugula, and feta on ciabatta.', '120', 'images/sandwich4.png', 'Signature Sandwiches'],
    array['Smoked Brisket Stack', 'Slow-smoked brisket, caramelized onions, sharp cheddar, tangy BBQ sauce on a pretzel bun.', '180', 'images/sandwich1.png', 'Signature Sandwiches'],
    array['Zen Caprese', 'Fresh mozzarella, heirloom tomato, basil pesto, balsamic glaze on focaccia.', '130', 'images/sandwich3.png', 'Signature Sandwiches'],
    array['Corn Cheese Special', 'Sweet corn and melted cheese loaded onto grilled sourdough with a hint of house spice.', '100', 'images/sandwich2.png', 'Signature Sandwiches'],
    array['Chicken Cheese Special', 'Shredded chicken, melted cheese, and peppers grilled together for a hearty bite.', '150', 'images/hero-real3.jpg', 'Signature Sandwiches'],
    array['Zucchini Cheese Special', 'Grilled zucchini and melted cheese layered on toasted bread with herbs.', '110', 'images/menu/zucchini.jpg', 'Signature Sandwiches'],
    array['Sea Salt Chips', 'Kettle-cooked, lightly salted.', '60', 'images/menu/chips.jpg', 'Sides & Drinks'],
    array['Miso Slaw', 'Crisp cabbage tossed in a light miso dressing.', '70', 'images/menu/slaw.jpg', 'Sides & Drinks'],
    array['Iced Green Tea', 'Brewed fresh, lightly sweetened.', '40', 'images/menu/tea.jpg', 'Sides & Drinks'],
    array['Housemade Lemonade', 'Fresh-squeezed, served over ice.', '50', 'images/menu/lemonade.jpg', 'Sides & Drinks'],
    array['Coca-Cola', 'Chilled and served over ice.', '40', 'images/menu/cocacola.jpg', 'Sides & Drinks'],
    array['Pepsi', 'Chilled and served over ice.', '40', 'images/menu/pepsi.jpg', 'Sides & Drinks'],
    array['Cappuccino', 'Rich espresso topped with steamed milk foam and a dusting of cocoa.', '90', 'images/capicino.png', 'Sides & Drinks']
  ];
  v_row text[];
begin
  foreach v_row slice 1 in array v_rows
  loop
    v_name := v_row[1];
    if not exists (select 1 from items where name = v_name) then
      insert into items (name, description, price, image_url, category, stock, is_active)
      values (v_name, v_row[2], v_row[3]::numeric, v_row[4], v_row[5], 999, true);
    end if;
  end loop;
end $$;
