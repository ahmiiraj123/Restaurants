alter table public.restaurants add column if not exists favicon_url text;
alter table public.restaurants add constraint restaurant_brand_name_valid check (char_length(btrim(name)) between 1 and 80 and name !~ '[[:cntrl:]]');
alter table public.restaurants add constraint restaurant_brand_logo_png check (logo_url is null or (octet_length(logo_url) <= 430000 and logo_url ~ '^data:image/png;base64,iVBORw0KGgo[A-Za-z0-9+/]*={0,2}$'));
alter table public.restaurants add constraint restaurant_brand_favicon_png check (favicon_url is null or (octet_length(favicon_url) <= 32768 and favicon_url ~ '^data:image/png;base64,iVBORw0KGgo[A-Za-z0-9+/]*={0,2}$'));
create or replace function public.update_restaurant_branding(p_restaurant_id uuid,p_name text,p_logo_url text,p_favicon_url text)
returns table(name text,logo_url text,favicon_url text)
language plpgsql security invoker set search_path = '' as $$
begin
 if (select auth.uid()) is null or not public.is_restaurant_member(p_restaurant_id, array['owner','manager']::text[]) then
  raise exception 'Only an active owner or manager can update restaurant branding.' using errcode='42501';
 end if;
 return query
  update public.restaurants as r
     set name=btrim(p_name),logo_url=p_logo_url,favicon_url=p_favicon_url,updated_at=now()
   where r.id=p_restaurant_id and r.is_active
   returning r.name,r.logo_url,r.favicon_url;
end;
$$;
revoke all on function public.update_restaurant_branding(uuid,text,text,text) from PUBLIC, anon, authenticated;
grant execute on function public.update_restaurant_branding(uuid,text,text,text) to authenticated;
notify pgrst, 'reload schema';
