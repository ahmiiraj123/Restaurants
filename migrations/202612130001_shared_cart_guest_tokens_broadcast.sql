-- Shared cart identity and realtime Broadcast notifications.
-- No table_sessions policies or completed-order database fixes are changed here.

drop function if exists public.change_table_session_cart_item(uuid, uuid, uuid, integer, text);
create function public.change_table_session_cart_item(
  p_qr_token uuid,
  p_session_id uuid,
  p_menu_item_id uuid,
  p_delta integer,
  p_guest_label text default null,
  p_guest_token text default null
)
returns table(cart_quantity integer, order_id uuid)
language plpgsql
security definer
set search_path = public
as $function$
declare
  t public.dining_tables%rowtype;
  s public.table_sessions%rowtype;
  mi public.menu_items%rowtype;
  v_name text;
  v_guest_key text;
  old_qty integer;
  new_qty integer;
  has_live_order boolean;
begin
  select * into t from public.dining_tables where qr_token=p_qr_token and is_active=true;
  if not found then raise exception 'Invalid table QR code'; end if;

  select * into s from public.table_sessions
   where id=p_session_id and table_id=t.id and status='active' and expires_at>now()
   for update;
  if not found then raise exception 'This table session has ended. Scan the QR code again.'; end if;

  has_live_order:=s.order_id is not null and exists(
    select 1 from public.orders where id=s.order_id and status not in ('served','completed','cancelled')
  );
  if t.availability_status in ('unavailable','needs_cleaning','cleaning','recently_served') and not has_live_order then
    raise exception 'This table is no longer accepting additions. Please ask staff.';
  end if;
  if s.order_id is not null and exists(
    select 1 from public.orders where id=s.order_id and status in ('served','completed','cancelled')
  ) then raise exception 'This table session has ended.'; end if;
  if p_delta=0 or p_delta>20 or p_delta< -20 then raise exception 'Invalid basket quantity change.'; end if;

  select * into mi from public.menu_items
   where id=p_menu_item_id and restaurant_id=t.restaurant_id and is_available=true;
  if not found then raise exception 'This menu item is unavailable.'; end if;

  v_name:=coalesce(nullif(left(trim(coalesce(p_guest_label,'')),80),''),'Guest');
  -- The private browser-generated guest token is the row identity. Names are display-only.
  v_guest_key:=coalesce(nullif(left(trim(coalesce(p_guest_token,'')),160),''),v_name);

  if p_delta>0 then
    insert into public.table_session_cart_items(session_id,menu_item_id,quantity,added_by,guest_key)
    values(s.id,mi.id,p_delta,v_name,v_guest_key)
    on conflict(session_id,menu_item_id,guest_key) do update
      set quantity=public.table_session_cart_items.quantity+excluded.quantity,
          updated_at=now(),
          added_by=excluded.added_by
    returning quantity into new_qty;
    if new_qty>20 then raise exception 'Maximum quantity per menu item per person is 20.'; end if;
  else
    select ci.quantity into old_qty
      from public.table_session_cart_items ci
     where ci.session_id=s.id and ci.menu_item_id=mi.id and ci.guest_key=v_guest_key
     for update;
    if not found then
      new_qty:=0;
    elsif old_qty+p_delta<=0 then
      delete from public.table_session_cart_items ci
       where ci.session_id=s.id and ci.menu_item_id=mi.id and ci.guest_key=v_guest_key;
      new_qty:=0;
    else
      update public.table_session_cart_items ci
         set quantity=old_qty+p_delta,updated_at=now(),added_by=v_name
       where ci.session_id=s.id and ci.menu_item_id=mi.id and ci.guest_key=v_guest_key
      returning quantity into new_qty;
    end if;
  end if;

  update public.table_sessions ts
     set basket=coalesce((
       select jsonb_agg(jsonb_build_object(
         'menu_item_id',ci.menu_item_id,
         'quantity',ci.quantity,
         'purchaser_name',coalesce(nullif(ci.added_by,''),'Guest')
       ) order by ci.created_at)
       from public.table_session_cart_items ci where ci.session_id=s.id
     ),'[]'::jsonb),
     updated_at=now()
   where ts.id=s.id;

  return query select coalesce(new_qty,0),s.order_id;
end;
$function$;

grant execute on function public.change_table_session_cart_item(uuid,uuid,uuid,integer,text,text) to anon, authenticated;

-- Return the stable guest row key along with the display name so guests with
-- identical names still get separate baskets and their own +/- controls.
drop function if exists public.get_table_session_cart(uuid, uuid);
create function public.get_table_session_cart(p_qr_token uuid, p_session_id uuid)
returns table(
  menu_item_id uuid,
  quantity integer,
  item_name text,
  unit_price numeric,
  image_url text,
  order_id uuid,
  purchaser_name text,
  guest_token text
)
language plpgsql
stable
security definer
set search_path = public
as $function$
declare
  t public.dining_tables%rowtype;
  s public.table_sessions%rowtype;
begin
  select * into t from public.dining_tables where qr_token=p_qr_token and is_active=true;
  if not found then raise exception 'Invalid table QR code'; end if;
  select * into s from public.table_sessions
   where id=p_session_id and table_id=t.id and status='active' and expires_at>now();
  if not found then raise exception 'This table session has ended. Scan the QR code again.'; end if;

  return query
  select mi.id,ci.quantity,mi.name,mi.price,mi.image_url,s.order_id,
         coalesce(nullif(ci.added_by,''),'Guest'),ci.guest_key
    from public.table_session_cart_items ci
    join public.menu_items mi on mi.id=ci.menu_item_id
   where ci.session_id=s.id and mi.is_available
   order by mi.sort_order,mi.name,ci.created_at;
end;
$function$;

grant execute on function public.get_table_session_cart(uuid,uuid) to anon, authenticated;

-- Broadcast cart changes without requiring clients to SELECT from the cart table.
create or replace function public.broadcast_table_session_cart_change()
returns trigger
language plpgsql
security definer
set search_path = public, realtime
as $function$
declare
  v_session_id uuid;
begin
  v_session_id:=case when tg_op='DELETE' then old.session_id else new.session_id end;
  perform realtime.send(
    jsonb_build_object('session_id',v_session_id),
    'cart_changed',
    'table-session-cart:'||v_session_id::text,
    false
  );
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$function$;

drop trigger if exists table_session_cart_items_broadcast on public.table_session_cart_items;
create trigger table_session_cart_items_broadcast
after insert or update or delete on public.table_session_cart_items
for each row execute function public.broadcast_table_session_cart_change();
