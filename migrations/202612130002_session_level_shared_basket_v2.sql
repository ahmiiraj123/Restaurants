-- One canonical quantity per menu item for each table session.
-- Guests all read and mutate this shared basket; the legacy per-guest cart remains untouched.
create table if not exists public.table_session_shared_basket (
  session_id uuid not null references public.table_sessions(id) on delete cascade,
  menu_item_id uuid not null references public.menu_items(id) on delete cascade,
  quantity integer not null default 1 check (quantity > 0 and quantity <= 99),
  updated_by text not null default 'Guest',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (session_id, menu_item_id)
);

alter table public.table_session_shared_basket enable row level security;
revoke all on public.table_session_shared_basket from anon, authenticated;
grant select, insert, update, delete on public.table_session_shared_basket to service_role;

create or replace function public.get_table_session_shared_basket(p_qr_token uuid, p_session_id uuid)
returns table(menu_item_id uuid, quantity integer, item_name text, unit_price numeric, image_url text, order_id uuid, purchaser_name text, guest_token text)
language plpgsql stable security definer set search_path=public
as $$
declare t public.dining_tables%rowtype; s public.table_sessions%rowtype;
begin
 select * into t from public.dining_tables where qr_token=p_qr_token and is_active=true;
 if not found then raise exception 'Invalid table QR code'; end if;
 select * into s from public.table_sessions where id=p_session_id and table_id=t.id and status='active' and expires_at>now();
 if not found then raise exception 'This table session has ended. Scan the QR code again.'; end if;
 return query
 select b.menu_item_id,b.quantity,mi.name,mi.price,mi.image_url,s.order_id,
        'Shared table basket'::text,'shared-table'::text
 from public.table_session_shared_basket b
 join public.menu_items mi on mi.id=b.menu_item_id
 where b.session_id=s.id
 order by mi.sort_order,mi.name;
end;
$$;

create or replace function public.change_table_session_shared_basket_item(
 p_qr_token uuid, p_session_id uuid, p_menu_item_id uuid, p_delta integer, p_guest_label text default null
)
returns table(cart_quantity integer, order_id uuid)
language plpgsql security definer set search_path=public
as $$
declare t public.dining_tables%rowtype; s public.table_sessions%rowtype; mi public.menu_items%rowtype;
 v_qty integer; v_name text;
begin
 select * into t from public.dining_tables where qr_token=p_qr_token and is_active=true;
 if not found then raise exception 'Invalid table QR code'; end if;
 select * into s from public.table_sessions
 where id=p_session_id and table_id=t.id and status='active' and expires_at>now() for update;
 if not found then raise exception 'This table session has ended. Scan the QR code again.'; end if;
 if s.order_id is not null and exists(select 1 from public.orders where id=s.order_id and status in ('served','completed','cancelled')) then
   raise exception 'This table session has ended.';
 end if;
 if p_delta not in (-1,1) then raise exception 'Basket changes must be plus or minus one.'; end if;
 select * into mi from public.menu_items where id=p_menu_item_id and restaurant_id=t.restaurant_id and is_available=true;
 if not found then raise exception 'This menu item is unavailable.'; end if;
 v_name:=coalesce(nullif(left(trim(coalesce(p_guest_label,'')),80),''),'Guest');
 if p_delta=1 then
   insert into public.table_session_shared_basket(session_id,menu_item_id,quantity,updated_by)
   values(s.id,mi.id,1,v_name)
   on conflict(session_id,menu_item_id) do update
   set quantity=public.table_session_shared_basket.quantity+1,updated_by=excluded.updated_by,updated_at=now()
   returning quantity into v_qty;
   if v_qty>99 then raise exception 'Maximum quantity for this menu item is 99.'; end if;
 else
   select quantity into v_qty from public.table_session_shared_basket
   where session_id=s.id and menu_item_id=mi.id for update;
   if not found then v_qty:=0;
   elsif v_qty<=1 then
     delete from public.table_session_shared_basket where session_id=s.id and menu_item_id=mi.id;
     v_qty:=0;
   else
     update public.table_session_shared_basket set quantity=quantity-1,updated_by=v_name,updated_at=now()
     where session_id=s.id and menu_item_id=mi.id returning quantity into v_qty;
   end if;
 end if;
 return query select coalesce(v_qty,0),s.order_id;
end;
$$;

create or replace function public.broadcast_table_session_shared_basket_change()
returns trigger language plpgsql security definer set search_path=public
as $$
declare v_session_id uuid;
begin
 if tg_op='DELETE' then v_session_id:=old.session_id; else v_session_id:=new.session_id; end if;
 perform realtime.send(
   jsonb_build_object('session_id',v_session_id,'changed_at',clock_timestamp()),
   'cart_changed',
   'table-session-cart:'||v_session_id::text,
   false
 );
 if tg_op='DELETE' then return old; end if;
 return new;
end;
$$;

drop trigger if exists table_session_shared_basket_broadcast on public.table_session_shared_basket;
create trigger table_session_shared_basket_broadcast
after insert or update or delete on public.table_session_shared_basket
for each row execute function public.broadcast_table_session_shared_basket_change();

revoke all on function public.get_table_session_shared_basket(uuid,uuid) from public;
revoke all on function public.change_table_session_shared_basket_item(uuid,uuid,uuid,integer,text) from public;
grant execute on function public.get_table_session_shared_basket(uuid,uuid) to anon, authenticated;
grant execute on function public.change_table_session_shared_basket_item(uuid,uuid,uuid,integer,text) to anon, authenticated;
