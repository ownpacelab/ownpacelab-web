begin;
alter table public.pilot_enrollments add column if not exists source_order_id bigint references public.orders(id);
create unique index if not exists pilot_enrollment_source_order on public.pilot_enrollments(source_order_id) where source_order_id is not null;
alter table public.orders add column if not exists cash_receipt_status text not null default 'pending'
  check(cash_receipt_status in ('pending','issued','cancel_required','cancelled')),
  add column if not exists cash_receipt_updated_at timestamptz,
  add column if not exists cash_receipt_updated_by uuid references auth.users(id) on delete set null;
alter table ops_private.enrollment_log add column if not exists source_order_id bigint,
  add column if not exists removal_reason text;

-- Match old paid orders to registrations only when the original transaction
-- timestamps agree and one order is identifiable.
with matches as (
  select e.season_id,e.student_id,min(o.id) as order_id
  from public.pilot_enrollments e join public.orders o
    on o.season_id=e.season_id and o.user_id=e.student_id and o.kind='class' and not o.is_trial
    and o.status='paid' and abs(extract(epoch from e.created_at-o.paid_at))<1
  where e.source_order_id is null
  group by e.season_id,e.student_id having count(*)=1
)
update public.pilot_enrollments e set source_order_id=m.order_id from matches m
where e.season_id=m.season_id and e.student_id=m.student_id and e.source_order_id is null;

create or replace function ops_private.log_enrollment_removal()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into ops_private.enrollment_log(season_id,student_id,display_name,enrolled_at,removed_by,source_order_id,removal_reason)
  values(old.season_id,old.student_id,old.display_name,old.created_at,auth.uid(),old.source_order_id,
    case when exists(select from public.orders where id=old.source_order_id and status='refunded')
         then 'refund' else 'removed' end);
  return old;
end;
$$;

create or replace function public.operation_paid_orders()
returns table(id bigint,kind text,is_trial boolean,item_name text,amount_krw integer,depositor_name text,method text,
  paid_at timestamptz,status text,cash_receipt_status text)
language sql stable security definer set search_path='' as $$
  select o.id,o.kind,o.is_trial,o.item_name,o.amount_krw,o.depositor_name,o.method,o.paid_at,o.status,o.cash_receipt_status
  from public.orders o where auth.uid() is not null
    and (admin_private.is_operator() or (o.kind='class' and payments_private.coaches_season(o.season_id)))
    and ((o.status='paid' and o.paid_at>=now()-interval '60 days') or o.cash_receipt_status='cancel_required')
  order by (o.cash_receipt_status='cancel_required') desc,o.paid_at desc limit 100
$$;
revoke all on function public.operation_paid_orders() from public,anon,authenticated;
grant execute on function public.operation_paid_orders() to authenticated;

create or replace function public.operation_set_receipt(p_order bigint,p_status text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not admin_private.is_operator() then
    raise exception '운영자만 현금영수증 상태를 기록할 수 있어요.' using errcode='42501';
  end if;
  update public.orders set cash_receipt_status=p_status,cash_receipt_updated_at=now(),cash_receipt_updated_by=auth.uid()
  where id=p_order and method='bank-transfer' and
    ((status='paid' and cash_receipt_status='pending' and p_status='issued') or
     (status='refunded' and cash_receipt_status='cancel_required' and p_status='cancelled'));
  if not found then raise exception '현재 주문과 영수증 상태를 다시 확인해 주세요.' using errcode='23514'; end if;
end;
$$;
revoke all on function public.operation_set_receipt(bigint,text) from public,anon,authenticated;
grant execute on function public.operation_set_receipt(bigint,text) to authenticated;

create or replace function public.cancel_my_order(p_order bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.orders set status='canceled'
  where id=p_order and user_id=auth.uid() and status='pending' and method='bank-transfer';
  if not found then raise exception '입금 대기 중인 신청만 취소할 수 있어요.' using errcode='23514'; end if;
end;
$$;

create or replace function payments_private.mark_paid(p_order bigint, p_by uuid, p_ref text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare o public.orders; v_name text;
begin
  update public.orders set status = 'paid', paid_at = now(), confirmed_by = p_by, provider_ref = coalesce(p_ref, provider_ref)
  where id = p_order and status = 'pending'
  returning * into o;
  if not found then raise exception 'Order not pending' using errcode = '22023'; end if;
  if o.kind = 'class' and o.is_trial then
    return;
  elsif o.kind = 'class' then
    select coalesce(nullif(u.raw_user_meta_data->>'full_name',''), nullif(u.raw_user_meta_data->>'name',''), o.depositor_name, '오운랩 회원')
      into v_name from auth.users u where u.id = o.user_id;
    insert into public.pilot_enrollments (season_id, student_id, display_name, source_order_id)
    values (o.season_id, o.user_id, coalesce(v_name, o.depositor_name, '오운랩 회원'),o.id)
    on conflict (season_id, student_id) do nothing;
  else
    insert into public.memberships as m (user_id, status, current_period_end, provider, provider_ref, approved_by, updated_at)
    values (o.user_id, 'active', now() + make_interval(months => o.months), o.method, p_ref, p_by, now())
    on conflict (user_id) do update set status = 'active',
      current_period_end = greatest(m.current_period_end, now()) + make_interval(months => o.months),
      provider = o.method, provider_ref = coalesce(p_ref, m.provider_ref), approved_by = p_by, updated_at = now();
  end if;
end;
$$;
revoke all on function payments_private.mark_paid(bigint, uuid, text) from public, anon, authenticated;

create or replace function public.close_order(p_order bigint, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
declare o public.orders;
begin
  if p_status not in ('canceled','refunded') then raise exception 'Invalid status' using errcode = '22023'; end if;
  select * into o from public.orders where id=p_order;
  if o.kind='class' then
    perform 1 from public.pilot_recruitment where season_id=o.season_id for update;
  end if;
  select * into o from public.orders where id=p_order for update;
  if not found or not (admin_private.is_operator() or (o.kind = 'membership' and payments_private.is_coach())
                       or (o.kind = 'class' and payments_private.coaches_season(o.season_id))) then
    raise exception 'Coaches only' using errcode = '42501';
  end if;
  if o.status=p_status then return; end if;
  if (p_status = 'canceled' and o.status <> 'pending') or (p_status = 'refunded' and o.status <> 'paid') then
    raise exception 'Order is %', o.status using errcode = '22023';
  end if;
  if p_status='refunded' and o.kind='class' and not o.is_trial and exists (
    select from public.pilot_enrollments e where e.season_id=o.season_id and e.student_id=o.user_id
      and e.source_order_id is null
  ) then
    raise exception '기존 수강 등록과 이 주문의 연결을 먼저 확인해 주세요.' using errcode='23514';
  end if;
  update public.orders set status=p_status,
    cash_receipt_status=case when p_status='refunded' and cash_receipt_status='issued' then 'cancel_required' else cash_receipt_status end
  where id=p_order;
  if p_status = 'refunded' and o.kind = 'class' and not o.is_trial then
    delete from public.pilot_enrollments where season_id=o.season_id and student_id=o.user_id and source_order_id=o.id;
  elsif p_status = 'refunded' and o.kind = 'membership' then
    update public.memberships set current_period_end = greatest(now(), current_period_end - make_interval(months => o.months)), updated_at = now()
    where user_id = o.user_id;
  end if;
end;
$$;
notify pgrst,'reload schema';
commit;
