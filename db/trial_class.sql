-- First-class trial (첫 수업 체험) for own classes that take payment on the site.
-- Run once in the Supabase SQL editor, after db/payments.sql. Safe to run again.
--
-- A group offers a trial when pilot_recruitment.trial_fee_krw is set (operators set it in 운영 > 모집).
-- A paid trial does NOT enroll the member in the group: they come to one class, and the coach sees
-- the deposit in the 입금 확인 list. When they then sign up for the same group, the paid trial fee
-- is taken off the class fee automatically (create_class_order below).

alter table public.pilot_recruitment add column if not exists trial_fee_krw integer
  check (trial_fee_krw is null or trial_fee_krw between 0 and 10000000);
alter table public.orders add column if not exists is_trial boolean not null default false;

-- Yangjae 호신복싱 groups: 30,000원 trial (user, 2026-11-30).
update public.pilot_recruitment set trial_fee_krw = 30000
where pay_on_site and fee_krw > 0 and title like '호신복싱%' and trial_fee_krw is null;

-- Member: book a trial class. One trial per member per group.
create or replace function public.create_trial_order(p_season uuid, p_depositor text, p_cash_receipt text default null)
returns public.orders language plpgsql security definer set search_path = '' as $$
declare r public.pilot_recruitment; v_taken integer; o public.orders; v_today date := (now() at time zone 'Asia/Seoul')::date;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if char_length(trim(coalesce(p_depositor,''))) = 0 then raise exception 'Depositor name required' using errcode = '22023'; end if;
  select * into r from public.pilot_recruitment where season_id = p_season for update;
  if not found or not r.pay_on_site or r.trial_fee_krw is null or r.trial_fee_krw <= 0
     or r.opens_on > v_today or (r.closes_on is not null and r.closes_on < v_today) then
    raise exception 'This group is not taking trials here' using errcode = '22023';
  end if;
  if exists (select 1 from public.pilot_enrollments e where e.season_id = p_season and e.student_id = auth.uid()) then
    raise exception 'Already enrolled' using errcode = '23505';
  end if;
  select * into o from public.orders where user_id = auth.uid() and season_id = p_season and is_trial and status = 'pending' and expires_at > now();
  if found then return o; end if;
  if exists (select 1 from public.orders x where x.user_id = auth.uid() and x.season_id = p_season and x.is_trial and x.status = 'paid') then
    raise exception 'Trial already used' using errcode = '23505';
  end if;
  if r.capacity is not null then
    select (select count(*) from public.pilot_enrollments e where e.season_id = p_season)
         + (select count(*) from public.orders x where x.season_id = p_season and x.status = 'pending' and x.expires_at > now())
      into v_taken;
    if v_taken >= r.capacity then raise exception 'Group is full' using errcode = '53400'; end if;
  end if;
  insert into public.orders (user_id, kind, season_id, item_name, amount_krw, depositor_name, cash_receipt, refund_consent_at, expires_at, is_trial)
  values (auth.uid(), 'class', p_season, r.title || ' 첫 수업 체험', r.trial_fee_krw, trim(p_depositor),
    nullif(regexp_replace(coalesce(p_cash_receipt,''),'[^0-9-]','','g'),''), now(), now() + interval '24 hours', true)
  returning * into o;
  update public.orders set order_code = 'OPL-' || lpad(o.id::text, 6, '0') where id = o.id returning * into o;
  return o;
end;
$$;
revoke all on function public.create_trial_order(uuid, text, text) from public, anon;
grant execute on function public.create_trial_order(uuid, text, text) to authenticated;

-- Full sign-up: same as db/payments.sql, plus (1) a pending trial is not mistaken for the class
-- application and (2) a paid trial for the same group comes off the fee.
create or replace function public.create_class_order(p_season uuid, p_depositor text, p_cash_receipt text default null)
returns public.orders language plpgsql security definer set search_path = '' as $$
declare r public.pilot_recruitment; v_taken integer; v_credit integer; o public.orders; v_today date := (now() at time zone 'Asia/Seoul')::date;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if char_length(trim(coalesce(p_depositor,''))) = 0 then raise exception 'Depositor name required' using errcode = '22023'; end if;
  select * into r from public.pilot_recruitment where season_id = p_season for update;
  if not found or not r.pay_on_site or r.fee_krw is null
     or r.opens_on > v_today or (r.closes_on is not null and r.closes_on < v_today) then
    raise exception 'This group is not taking applications here' using errcode = '22023';
  end if;
  if exists (select 1 from public.pilot_enrollments e where e.season_id = p_season and e.student_id = auth.uid()) then
    raise exception 'Already enrolled' using errcode = '23505';
  end if;
  select * into o from public.orders where user_id = auth.uid() and season_id = p_season and not is_trial and status = 'pending' and expires_at > now();
  if found then return o; end if;
  if r.capacity is not null then
    select (select count(*) from public.pilot_enrollments e where e.season_id = p_season)
         + (select count(*) from public.orders x where x.season_id = p_season and x.status = 'pending' and x.expires_at > now()
              and not (x.is_trial and x.user_id = auth.uid()))
      into v_taken;
    if v_taken >= r.capacity then raise exception 'Group is full' using errcode = '53400'; end if;
  end if;
  select coalesce(sum(x.amount_krw),0) into v_credit from public.orders x
  where x.user_id = auth.uid() and x.season_id = p_season and x.is_trial and x.status = 'paid';
  insert into public.orders (user_id, kind, season_id, item_name, amount_krw, depositor_name, cash_receipt, refund_consent_at, expires_at)
  values (auth.uid(), 'class', p_season, r.title || case when v_credit > 0 then ' (체험비 차감)' else '' end,
    greatest(r.fee_krw - v_credit, 0), trim(p_depositor), nullif(regexp_replace(coalesce(p_cash_receipt,''),'[^0-9-]','','g'),''), now(),
    case when r.first_session > now() then least(now() + interval '24 hours', r.first_session) else now() + interval '24 hours' end)
  returning * into o;
  update public.orders set order_code = 'OPL-' || lpad(o.id::text, 6, '0') where id = o.id returning * into o;
  return o;
end;
$$;

-- Confirming a deposit: a trial does not enroll; everything else is unchanged.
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
    insert into public.pilot_enrollments (season_id, student_id, display_name)
    values (o.season_id, o.user_id, coalesce(v_name, o.depositor_name, '오운랩 회원'))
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

-- Refunding a trial must not remove an enrollment the member paid for separately.
create or replace function public.close_order(p_order bigint, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
declare o public.orders;
begin
  if p_status not in ('canceled','refunded') then raise exception 'Invalid status' using errcode = '22023'; end if;
  select * into o from public.orders where id = p_order for update;
  if not found or not ((o.kind = 'membership' and payments_private.is_coach())
                       or (o.kind = 'class' and payments_private.coaches_season(o.season_id))) then
    raise exception 'Coaches only' using errcode = '42501';
  end if;
  if (p_status = 'canceled' and o.status <> 'pending') or (p_status = 'refunded' and o.status <> 'paid') then
    raise exception 'Order is %', o.status using errcode = '22023';
  end if;
  update public.orders set status = p_status where id = p_order;
  if p_status = 'refunded' and o.kind = 'class' and not o.is_trial then
    delete from public.pilot_enrollments where season_id = o.season_id and student_id = o.user_id;
  elsif p_status = 'refunded' and o.kind = 'membership' then
    update public.memberships set current_period_end = greatest(now(), current_period_end - make_interval(months => o.months)), updated_at = now()
    where user_id = o.user_id;
  end if;
end;
$$;
