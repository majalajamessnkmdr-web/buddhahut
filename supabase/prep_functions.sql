-- =====================================================================
-- Kitchen Prep List buttons:  −  +  ✓  and "All Done"
-- =====================================================================
-- Run ONCE in Supabase: Dashboard -> SQL Editor -> New query -> paste -> Run.
-- Safe to run again.
--
-- Why: the live database was missing prep_mark_item_done and
-- prep_mark_all_done (✓ and All Done did nothing), and prep_adjust_qty
-- (− / +) could be called by anyone without logging in. This creates all
-- three and allows them only for logged-in users (admin and staff).
--
--   −   marks ONE unit of that item as made (earliest order first)
--   +   undo: marks one made unit as not made again
--   ✓   marks ALL units of that item as made
--   All Done   marks everything on the list as made
-- =====================================================================

-- Marks one more (p_delta = -1) or one fewer (p_delta = 1) unit of
-- p_item_name as prepared, picking the correct order line itself.
create or replace function prep_adjust_qty(p_item_name text, p_delta int) returns void
language plpgsql
security definer
set search_path = public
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
  if auth.uid() is null then
    raise exception 'Please log in';
  end if;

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
set search_path = public
as $$
declare
  v_order record;
  v_items jsonb;
  v_line jsonb;
  v_idx int;
  v_qty int;
  v_changed boolean;
begin
  if auth.uid() is null then
    raise exception 'Please log in';
  end if;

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
set search_path = public
as $$
declare
  v_order record;
  v_items jsonb;
  v_line jsonb;
  v_idx int;
  v_qty int;
  v_changed boolean;
begin
  if auth.uid() is null then
    raise exception 'Please log in';
  end if;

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

-- Logged-in users only (admin + staff). Supabase gives "anon" its own
-- execute grant on new functions, so it is revoked explicitly as well.
revoke all on function prep_adjust_qty(text, int) from public, anon;
grant execute on function prep_adjust_qty(text, int) to authenticated;

revoke all on function prep_mark_item_done(text) from public, anon;
grant execute on function prep_mark_item_done(text) to authenticated;

revoke all on function prep_mark_all_done() from public, anon;
grant execute on function prep_mark_all_done() to authenticated;

-- Make the new functions visible to the website straight away.
notify pgrst, 'reload schema';
