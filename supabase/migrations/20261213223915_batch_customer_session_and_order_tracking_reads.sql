-- Batch only the existing token-gated read APIs; no new data privileges.
create or replace function public.get_tt_session_watch(
 p_qr_token uuid,p_session_id uuid,p_include_extras boolean default false
) returns jsonb
language sql stable security invoker set search_path = ''
as $$
 with session_state as materialized (
  select s.session_id,s.session_status,s.order_id,s.order_number,s.order_status,s.ended_at
  from public.get_table_session_live_state(p_qr_token,p_session_id) s
 )
 select jsonb_build_object(
  'state',to_jsonb(s),
  'extras',case when p_include_extras and s.session_status='active' and s.ended_at is null then
   jsonb_build_object(
    'permission',(select to_jsonb(p) from public.get_table_session_order_permission(p_qr_token,p_session_id) p limit 1),
    'guests',(select to_jsonb(g) from public.get_table_session_guests(p_qr_token,p_session_id) g limit 1),
    'cart',(select coalesce(jsonb_agg(to_jsonb(c) - 'ordinality' order by c.ordinality),'[]'::jsonb)
            from public.get_table_session_cart(p_qr_token,p_session_id) with ordinality c))
   else null end
 )
 from session_state s
$$;
revoke all on function public.get_tt_session_watch(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.get_tt_session_watch(uuid,uuid,boolean) to anon,authenticated;

create or replace function public.get_tt_tracking_snapshot(
 p_order_id uuid,p_qr_token uuid default null,p_access_token uuid default null
) returns jsonb
language sql stable security invoker set search_path = ''
as $$
 with tracked_order as materialized (
  select to_jsonb(q) as item from public.get_qr_order_status(p_order_id,p_qr_token) q where p_qr_token is not null
  union all
  select to_jsonb(a) as item from public.get_order_status_by_access_token(p_order_id,p_access_token) a
   where p_qr_token is null and p_access_token is not null
 )
 select jsonb_build_object('order',item,'payment',public.get_order_payment_status(p_order_id,p_qr_token,p_access_token))
 from tracked_order limit 1
$$;
revoke all on function public.get_tt_tracking_snapshot(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.get_tt_tracking_snapshot(uuid,uuid,uuid) to anon,authenticated;
