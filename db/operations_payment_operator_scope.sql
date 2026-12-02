begin;

CREATE OR REPLACE FUNCTION public.coach_orders()
 RETURNS TABLE(id bigint, order_code text, kind text, item_name text, amount_krw integer, depositor_name text, cash_receipt text, member_name text, created_at timestamp with time zone, expires_at timestamp with time zone, expired boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select o.id, o.order_code, o.kind, o.item_name, o.amount_krw, o.depositor_name, o.cash_receipt,
    coalesce(nullif(u.raw_user_meta_data->>'full_name',''), u.raw_user_meta_data->>'name'),
    o.created_at, o.expires_at, o.expires_at <= now()
  from public.orders o join auth.users u on u.id = o.user_id
  where o.status = 'pending' and o.created_at > now() - interval '14 days'
    and (admin_private.is_operator() or (o.kind = 'membership' and payments_private.is_coach())
      or (o.kind = 'class' and payments_private.coaches_season(o.season_id)))
  order by o.expires_at <= now(), o.created_at;
$function$;

CREATE OR REPLACE FUNCTION public.confirm_order(p_order bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.orders;
begin
  select * into o from public.orders where id = p_order;
  if not found or not (admin_private.is_operator() or (o.kind = 'membership' and payments_private.is_coach())
                       or (o.kind = 'class' and payments_private.coaches_season(o.season_id))) then
    raise exception '담당 코치나 운영자 계정으로 다시 시도해 주세요.' using errcode = '42501';
  end if;
  if o.method <> 'bank-transfer' then
    raise exception '계좌이체 주문만 입금 확인할 수 있어요.' using errcode = '23514';
  end if;
  -- Recruitment before order, matching create_class_order's lock order.
  if o.kind = 'class' then
    perform 1 from public.pilot_recruitment where season_id = o.season_id for update;
  end if;
  perform payments_private.mark_paid(p_order, auth.uid());
end;
$function$;

notify pgrst,'reload schema';
commit;
