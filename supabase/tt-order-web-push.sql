-- Customer Web Push; subscriptions, endpoints, and delivery state are private.
create extension if not exists pg_net with schema extensions;
create schema if not exists tt_order_push_private;
revoke all on schema tt_order_push_private from public, anon, authenticated;

create table tt_order_push_private.subscriptions (
 id uuid primary key default gen_random_uuid(),
 order_id uuid references public.orders(id) on delete cascade,
 test_user uuid,
 endpoint text not null,
 p256dh text not null,
 auth_key text not null,
 qr_token uuid,
 access_token uuid,
 session_id uuid,
 expires_at timestamptz not null,
 created_at timestamptz not null default now(),
 check ((order_id is null) <> (test_user is null))
);
create unique index tt_push_order_endpoint on tt_order_push_private.subscriptions(order_id,endpoint) where order_id is not null;
create unique index tt_push_test_endpoint on tt_order_push_private.subscriptions(test_user,endpoint) where test_user is not null;
create index tt_push_subscriptions_expire on tt_order_push_private.subscriptions(expires_at);

create table tt_order_push_private.jobs (
 id uuid primary key default gen_random_uuid(),
 subscription_id uuid not null references tt_order_push_private.subscriptions(id) on delete cascade,
 status text not null,
 created_at timestamptz not null default now(),
 next_at timestamptz not null default now(),
 lease_id uuid,
 lease_until timestamptz,
 attempts smallint not null default 0,
 done_at timestamptz
);
create unique index tt_push_once_per_status on tt_order_push_private.jobs(subscription_id,status) where status <> 'test';
create index tt_push_pending on tt_order_push_private.jobs(next_at,created_at) where done_at is null;
alter table tt_order_push_private.subscriptions enable row level security;
alter table tt_order_push_private.jobs enable row level security;
revoke all on all tables in schema tt_order_push_private from public,anon,authenticated;

create function tt_order_push_private.valid_device(p_endpoint text,p_p256dh text,p_auth text)
returns boolean language sql immutable set search_path='' as $$
 select coalesce(
   char_length(p_endpoint) between 25 and 1800 and
   p_endpoint ~ '^https://(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|push\.services\.mozilla\.com|web\.push\.apple\.com|[a-z0-9-]+\.push\.apple\.com|[a-z0-9.-]+\.notify\.windows\.com)/[^[:space:]#]+$'
   and p_p256dh ~ '^B[A-Za-z0-9_-]{86}$' and p_auth ~ '^[A-Za-z0-9_-]{22}$',false)
$$;

create function tt_order_push_private.can_follow_order(o public.orders,p_qr_token uuid,p_access_token uuid,p_session_id uuid,p_active boolean)
returns boolean language sql stable set search_path='' as $$
 select o.restaurant_id='3280f6c9-8d02-4091-bdd5-9e342b573706'::uuid and (
   (p_access_token is not null and o.customer_access_token=p_access_token)
   or (p_qr_token is not null and exists(
    select 1 from public.dining_tables t join public.table_sessions s on s.table_id=t.id
    where t.id=o.table_id and t.is_active and t.qr_token=p_qr_token and s.restaurant_id=o.restaurant_id
      and (s.id=o.session_id or s.order_id=o.id) and (p_session_id is null or s.id=p_session_id)
      and (not p_active or (s.status='active' and s.expires_at>now()))
   ))
 )
$$;

create function public.tt_push_public_key()
returns text language sql stable security definer set search_path='' as $$
 select decrypted_secret from vault.decrypted_secrets where name='tt_order_push_vapid_public' limit 1
$$;
revoke all on function public.tt_push_public_key() from public,anon,authenticated;
grant execute on function public.tt_push_public_key() to anon,authenticated;

create function public.tt_push_watch(p_order_id uuid,p_qr_token uuid,p_access_token uuid,p_session_id uuid,
 p_endpoint text,p_p256dh text,p_auth text)
returns boolean language plpgsql security definer set search_path='' as $$
declare v_order public.orders%rowtype; v_until timestamptz;
begin
 if not tt_order_push_private.valid_device(p_endpoint,p_p256dh,p_auth) then
  raise exception 'Unsupported push subscription.' using errcode='22023';
 end if;
 select * into v_order from public.orders o where o.id=p_order_id
  and o.status not in ('completed','cancelled')
  and tt_order_push_private.can_follow_order(o,p_qr_token,p_access_token,p_session_id,true);
 if not found then raise exception 'This order cannot accept notification subscriptions.' using errcode='42501'; end if;
 v_until:=least(now()+interval '24 hours',v_order.created_at+interval '48 hours');
 if v_until<=now() then raise exception 'This order is too old to follow.' using errcode='22023'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_order_id::text,714013));
 if (select count(*) from tt_order_push_private.subscriptions where order_id=p_order_id and expires_at>now())>=24
  and not exists(select 1 from tt_order_push_private.subscriptions where order_id=p_order_id and endpoint=p_endpoint) then
  raise exception 'Too many devices are following this order.' using errcode='22023';
 end if;
 insert into tt_order_push_private.subscriptions(order_id,endpoint,p256dh,auth_key,qr_token,access_token,session_id,expires_at)
 values(p_order_id,p_endpoint,p_p256dh,p_auth,p_qr_token,
   case when p_access_token=v_order.customer_access_token then p_access_token end,p_session_id,v_until)
 on conflict (order_id,endpoint) where order_id is not null do update
 set p256dh=excluded.p256dh,auth_key=excluded.auth_key,qr_token=excluded.qr_token,
 access_token=excluded.access_token,session_id=excluded.session_id,expires_at=excluded.expires_at;
 return true;
end;
$$;
revoke all on function public.tt_push_watch(uuid,uuid,uuid,uuid,text,text,text) from public,anon,authenticated;
grant execute on function public.tt_push_watch(uuid,uuid,uuid,uuid,text,text,text) to anon,authenticated;

create function public.tt_push_unwatch(p_order_id uuid,p_qr_token uuid,p_access_token uuid,p_session_id uuid,p_endpoint text)
returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.orders o where o.id=p_order_id
  and tt_order_push_private.can_follow_order(o,p_qr_token,p_access_token,p_session_id,false)) then
  raise exception 'This order could not be verified.' using errcode='42501';
 end if;
 delete from tt_order_push_private.subscriptions where order_id=p_order_id and endpoint=p_endpoint;
 return true;
end;
$$;
revoke all on function public.tt_push_unwatch(uuid,uuid,uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.tt_push_unwatch(uuid,uuid,uuid,uuid,text) to anon,authenticated;

create function tt_order_push_private.kick()
returns void language plpgsql security definer set search_path='' as $$
declare k text;
begin
 if current_setting('tt.push_kicked',true)='1' then return; end if;
 select decrypted_secret into k from vault.decrypted_secrets where name='tt_order_push_job_token' limit 1;
 if k is null or not exists(select 1 from tt_order_push_private.jobs where done_at is null and next_at<=now()
   and (lease_until is null or lease_until<=now()) and attempts<5 and created_at>now()-interval '25 minutes') then return; end if;
 perform set_config('tt.push_kicked','1',true);
 perform net.http_post(
  url:='https://khmooxevdkoaayfvbaki.supabase.co/functions/v1/tt-order-push',
  headers:=jsonb_build_object('content-type','application/json','x-tt-job-token',k),
  body:='{}'::jsonb,timeout_milliseconds:=15000);
exception when others then
 -- Delivery must never block or abort a real order/status change; Cron retries.
 return;
end;
$$;

create function public.tt_push_test(p_endpoint text,p_p256dh text,p_auth text)
returns boolean language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); sub_id uuid;
begin
 if actor is null or not exists(select 1 from public.restaurant_members
   where restaurant_id='3280f6c9-8d02-4091-bdd5-9e342b573706'::uuid and user_id=actor and is_active and role in ('owner','manager')) then
  raise exception 'Owner or manager access is required.' using errcode='42501';
 end if;
 if not tt_order_push_private.valid_device(p_endpoint,p_p256dh,p_auth) then
  raise exception 'Unsupported push subscription.' using errcode='22023';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(actor::text,714014));
 if exists(select 1 from tt_order_push_private.jobs j join tt_order_push_private.subscriptions d on d.id=j.subscription_id
   where d.test_user=actor and j.created_at>now()-interval '30 seconds') then
  raise exception 'Wait 30 seconds before sending another test.' using errcode='22023';
 end if;
 insert into tt_order_push_private.subscriptions(test_user,endpoint,p256dh,auth_key,expires_at)
 values(actor,p_endpoint,p_p256dh,p_auth,now()+interval '10 minutes')
 on conflict (test_user,endpoint) where test_user is not null do update
 set p256dh=excluded.p256dh,auth_key=excluded.auth_key,expires_at=excluded.expires_at returning id into sub_id;
 insert into tt_order_push_private.jobs(subscription_id,status) values(sub_id,'test');
 perform tt_order_push_private.kick();
 return true;
end;
$$;
revoke all on function public.tt_push_test(text,text,text) from public,anon,authenticated;
grant execute on function public.tt_push_test(text,text,text) to authenticated;

create function tt_order_push_private.queue_status()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.restaurant_id<>'3280f6c9-8d02-4091-bdd5-9e342b573706'::uuid or new.status is not distinct from old.status
   or new.status not in ('accepted','preparing','prepared','ready','served','completed','cancelled') then return new; end if;
 insert into tt_order_push_private.jobs(subscription_id,status)
 select s.id,new.status from tt_order_push_private.subscriptions s
 where s.order_id=new.id and s.expires_at>now()
 on conflict do nothing;
 if found then perform tt_order_push_private.kick(); end if;
 return new;
exception when others then
 -- Fail open for ordering, not for push delivery.
 return new;
end;
$$;
create trigger tt_push_order_status_changed after update of status on public.orders for each row execute function tt_order_push_private.queue_status();

create function public.tt_push_claim(p_job_token text,p_limit integer default 12)
returns jsonb language plpgsql security definer set search_path='' as $$
declare k text; v_pub text; v_priv text; result jsonb;
begin
 select decrypted_secret into k from vault.decrypted_secrets where name='tt_order_push_job_token' limit 1;
 if k is null or p_job_token is null or k<>p_job_token then raise exception 'Not authorised' using errcode='42501'; end if;
 select decrypted_secret into v_pub from vault.decrypted_secrets where name='tt_order_push_vapid_public' limit 1;
 select decrypted_secret into v_priv from vault.decrypted_secrets where name='tt_order_push_vapid_private' limit 1;
 if v_pub is null or v_priv is null then raise exception 'Delivery is not configured.'; end if;
 with selection as (
  select j.id from tt_order_push_private.jobs j
  join tt_order_push_private.subscriptions s on s.id=j.subscription_id
  left join public.orders o on o.id=s.order_id
  where j.done_at is null and j.next_at<=now() and (j.lease_until is null or j.lease_until<=now())
   and j.attempts<5 and j.created_at>now()-interval '25 minutes' and s.expires_at>now()
   and (j.status='test' or o.status=j.status)
  order by j.next_at,j.created_at limit least(20,greatest(1,coalesce(p_limit,12))) for update of j skip locked
 ), claimed as (
  update tt_order_push_private.jobs j set lease_id=gen_random_uuid(),lease_until=now()+interval '50 seconds',attempts=j.attempts+1
  from selection a where j.id=a.id returning j.*
 )
 select coalesce(jsonb_agg(jsonb_build_object(
  'id',j.id,'lease',j.lease_id,'status',j.status,'endpoint',s.endpoint,'p256dh',s.p256dh,'auth',s.auth_key,
  'order_id',s.order_id,'order_number',o.order_number,'qr_token',s.qr_token,'access_token',s.access_token,'session_id',s.session_id
 )), '[]'::jsonb)
 into result from claimed j join tt_order_push_private.subscriptions s on s.id=j.subscription_id left join public.orders o on o.id=s.order_id;
 return jsonb_build_object('public_key',v_pub,'private_key',v_priv,'jobs',result);
end;
$$;
revoke all on function public.tt_push_claim(text,integer) from public,anon,authenticated;
grant execute on function public.tt_push_claim(text,integer) to service_role;

create function public.tt_push_finish(p_id uuid,p_lease uuid,p_result text)
returns void language plpgsql security definer set search_path='' as $$
declare s_id uuid;
begin
 if p_result is null or p_result not in ('ok','drop','gone','retry') then raise exception 'Invalid delivery result.' using errcode='22023'; end if;
 if p_result='gone' then
  select subscription_id into s_id from tt_order_push_private.jobs where id=p_id and lease_id=p_lease and done_at is null;
  if found then delete from tt_order_push_private.subscriptions where id=s_id; end if;
 elsif p_result='retry' then
  update tt_order_push_private.jobs
  set lease_id=null,lease_until=null,next_at=now()+make_interval(secs=>least(480,20*(1<<attempts))),
      done_at=case when attempts>=5 then now() else null end
  where id=p_id and lease_id=p_lease and done_at is null;
 else
  update tt_order_push_private.jobs set done_at=now(),lease_id=null,lease_until=null where id=p_id and lease_id=p_lease and done_at is null;
 end if;
end;
$$;
revoke all on function public.tt_push_finish(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.tt_push_finish(uuid,uuid,text) to service_role;

-- Catch interrupted deliveries and expire old subscriptions. These run even when all customer tabs are closed.
select cron.schedule('tt-order-push-retry','* * * * *',$job$select tt_order_push_private.kick()$job$);
select cron.schedule('tt-order-push-retention','13 * * * *',$job$
 delete from tt_order_push_private.subscriptions where expires_at<now();
 delete from tt_order_push_private.jobs where created_at<now()-interval '2 days'
$job$);
