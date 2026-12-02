begin;

-- Apply the same reservation lock used when a member opens a class order.
create or replace function payments_private.check_order_confirmation()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_capacity integer;
begin
  if old.status = 'paid' or new.status <> 'paid' then
    return new;
  end if;
  if new.kind = 'class' then
    select r.capacity into v_capacity from public.pilot_recruitment r
    where r.season_id = new.season_id for update;
  end if;
  if new.method = 'bank-transfer' and new.expires_at <= clock_timestamp() then
    raise exception '입금 기한이 지났어요. 이미 이체했다면 입금 내역을 확인해 주세요.' using errcode = '23514';
  end if;
  if v_capacity is not null and not new.is_trial
    and not exists (select from public.pilot_enrollments e where e.season_id = new.season_id and e.student_id = new.user_id)
    and (select count(*) from public.pilot_enrollments e where e.season_id = new.season_id) >= v_capacity then
    raise exception '남은 자리가 없어요. 이미 이체했다면 입금 내역을 확인해 주세요.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function payments_private.check_order_confirmation() from public, anon, authenticated;

drop trigger if exists check_order_confirmation on public.orders;
create trigger check_order_confirmation before update of status on public.orders
  for each row execute function payments_private.check_order_confirmation();

create or replace function public.confirm_order(p_order bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare o public.orders;
begin
  select * into o from public.orders where id = p_order;
  if not found or not ((o.kind = 'membership' and payments_private.is_coach())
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
$$;

-- Only expire bank transfers. Card orders require provider reconciliation.
create or replace function payments_private.expire_bank_transfer_orders()
returns void language sql set search_path = '' as $$
  update public.orders set status = 'canceled'
  where status = 'pending' and method = 'bank-transfer' and expires_at <= statement_timestamp();
$$;
revoke all on function payments_private.expire_bank_transfer_orders() from public, anon, authenticated;

select cron.schedule('expire-bank-transfer-orders', '* * * * *',
  'select payments_private.expire_bank_transfer_orders()');

notify pgrst, 'reload schema';
commit;
