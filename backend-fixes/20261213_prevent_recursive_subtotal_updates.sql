-- Last updated: 2026-12-13 16:35:32 UTC
-- A kitchen-stage change does not alter the financial total.
-- Compare base fields because generated line_total can trigger recalculation
-- even when only kitchen_status is updated by an order BEFORE trigger.
CREATE OR REPLACE FUNCTION public.recalculate_order_subtotal_from_items()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
declare target_id uuid;
begin
 if TG_OP='UPDATE'
    and new.order_id is not distinct from old.order_id
    and new.item_status is not distinct from old.item_status
    and new.quantity is not distinct from old.quantity
    and new.unit_price is not distinct from old.unit_price then
   return new;
 end if;
 target_id:=case when TG_OP='DELETE' then old.order_id else new.order_id end;
 update public.orders o
 set subtotal=coalesce((select sum(oi.line_total) from public.order_items oi where oi.order_id=target_id and oi.item_status='accepted'),0),
     updated_at=now()
 where o.id=target_id;
 if TG_OP='UPDATE' and old.order_id is distinct from new.order_id then
   update public.orders o
   set subtotal=coalesce((select sum(oi.line_total) from public.order_items oi where oi.order_id=old.order_id and oi.item_status='accepted'),0),
       updated_at=now()
   where o.id=old.order_id;
 end if;
 if TG_OP='DELETE' then return old; end if;
 return new;
end;
$function$;
CREATE OR REPLACE TRIGGER trg_recalculate_order_subtotal_from_items
AFTER INSERT OR DELETE OR UPDATE OF item_status, quantity, unit_price, order_id ON public.order_items
FOR EACH ROW EXECUTE FUNCTION public.recalculate_order_subtotal_from_items();
