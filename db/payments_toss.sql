-- Toss Payments (card, easy pay) for the same orders. Run once AFTER db/payments.sql and db/trial_class.sql.
-- Safe to run again.
--
-- Flow: the page creates an order with method 'toss' (30-minute hold), opens the Toss
-- payment widget with order_code as orderId, Toss sends the member back with paymentKey,
-- and the Edge Function supabase/functions/toss-confirm confirms it with the secret key
-- and calls public.toss_mark_paid (service role only), which runs the same mark_paid path
-- as the coach's "입금 확인" button.

begin;

drop function if exists public.create_class_order(uuid, text, text);
drop function if exists public.create_membership_order(integer, text, text);

create or replace function payments_private.hold_until(p_method text, p_first timestamptz)
returns timestamptz language sql stable set search_path = '' as $$
  select case
    when p_method = 'toss' then now() + interval '30 minutes'
    when p_first > now() then least(now() + interval '24 hours', p_first)
    else now() + interval '24 hours' end;
$$;

create or replace function public.create_class_order(p_season uuid, p_depositor text default null, p_cash_receipt text default null, p_method text default 'bank-transfer')
returns public.orders language plpgsql security definer set search_path = '' as $$
declare r public.pilot_recruitment; v_taken integer; v_credit integer; o public.orders; v_today date := (now() at time zone 'Asia/Seoul')::date;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if p_method is null or p_method not in ('bank-transfer','toss') then raise exception 'Invalid method' using errcode = '22023'; end if;
  if p_method = 'bank-transfer' and char_length(trim(coalesce(p_depositor,''))) = 0 then raise exception 'Depositor name required' using errcode = '22023'; end if;
  select * into r from public.pilot_recruitment where season_id = p_season for update;
  if not found or not r.pay_on_site or r.fee_krw is null
     or r.opens_on > v_today or (r.closes_on is not null and r.closes_on < v_today) then
    raise exception 'This group is not taking applications here' using errcode = '22023';
  end if;
  if exists (select 1 from public.pilot_enrollments e where e.season_id = p_season and e.student_id = auth.uid()) then
    raise exception 'Already enrolled' using errcode = '23505';
  end if;
  -- One open application per group. Switching method replaces the old hold.
  select * into o from public.orders where user_id = auth.uid() and season_id = p_season and not is_trial and status = 'pending' and expires_at > now();
  if found and o.method = p_method then return o; end if;
  if found then update public.orders set status = 'canceled' where id = o.id; end if;
  if r.capacity is not null then
    select (select count(*) from public.pilot_enrollments e where e.season_id = p_season)
         + (select count(*) from public.orders x where x.season_id = p_season and x.status = 'pending' and x.expires_at > now()
              and not (x.is_trial and x.user_id = auth.uid()))
      into v_taken;
    if v_taken >= r.capacity then raise exception 'Group is full' using errcode = '53400'; end if;
  end if;
  -- A paid first-class trial for this group comes off the fee (db/trial_class.sql).
  select coalesce(sum(x.amount_krw),0) into v_credit from public.orders x
  where x.user_id = auth.uid() and x.season_id = p_season and x.is_trial and x.status = 'paid';
  insert into public.orders (user_id, kind, season_id, item_name, amount_krw, method, depositor_name, cash_receipt, refund_consent_at, expires_at)
  values (auth.uid(), 'class', p_season, r.title || case when v_credit > 0 then ' (체험비 차감)' else '' end, greatest(r.fee_krw - v_credit, 0), p_method, nullif(trim(coalesce(p_depositor,'')),''),
    nullif(regexp_replace(coalesce(p_cash_receipt,''),'[^0-9-]','','g'),''), now(), payments_private.hold_until(p_method, r.first_session))
  returning * into o;
  update public.orders set order_code = 'OPL-' || lpad(o.id::text, 6, '0') where id = o.id returning * into o;
  return o;
end;
$$;

create or replace function public.create_membership_order(p_months integer, p_depositor text default null, p_cash_receipt text default null, p_method text default 'bank-transfer')
returns public.orders language plpgsql security definer set search_path = '' as $$
declare o public.orders;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if p_months is null or p_months not in (1,3) then raise exception 'Months must be 1 or 3' using errcode = '22023'; end if;
  if p_method is null or p_method not in ('bank-transfer','toss') then raise exception 'Invalid method' using errcode = '22023'; end if;
  if p_method = 'bank-transfer' and char_length(trim(coalesce(p_depositor,''))) = 0 then raise exception 'Depositor name required' using errcode = '22023'; end if;
  select * into o from public.orders where user_id = auth.uid() and kind = 'membership' and status = 'pending' and expires_at > now();
  if found and o.method = p_method and o.months = p_months then return o; end if;
  if found then update public.orders set status = 'canceled' where id = o.id; end if;
  insert into public.orders (user_id, kind, months, item_name, amount_krw, method, depositor_name, cash_receipt, refund_consent_at, expires_at)
  values (auth.uid(), 'membership', p_months, '레터 멤버십 ' || p_months || '개월', 4900 * p_months, p_method, nullif(trim(coalesce(p_depositor,'')),''),
    nullif(regexp_replace(coalesce(p_cash_receipt,''),'[^0-9-]','','g'),''), now(), payments_private.hold_until(p_method, null))
  returning * into o;
  update public.orders set order_code = 'OPL-' || lpad(o.id::text, 6, '0') where id = o.id returning * into o;
  return o;
end;
$$;

-- Called only by the toss-confirm Edge Function (service role) after Toss confirmed the payment.
-- A confirmed payment is honoured even if the 30-minute hold ran out.
create or replace function public.toss_mark_paid(p_order_code text, p_payment_key text, p_amount integer)
returns public.orders language plpgsql security definer set search_path = '' as $$
declare o public.orders;
begin
  select * into o from public.orders where order_code = p_order_code for update;
  if not found then raise exception 'Unknown order' using errcode = '22023'; end if;
  if o.status = 'paid' and o.provider_ref = p_payment_key then return o; end if;
  if o.method <> 'toss' or o.amount_krw <> p_amount or o.status not in ('pending','canceled') then
    raise exception 'Order does not match' using errcode = '22023';
  end if;
  update public.orders set status = 'pending' where id = o.id;
  perform payments_private.mark_paid(o.id, null, p_payment_key);
  select * into o from public.orders where id = o.id;
  return o;
end;
$$;

-- Coach list: card payments confirm themselves, so only bank transfers wait for a coach.
create or replace function public.coach_orders()
returns table (id bigint, order_code text, kind text, item_name text, amount_krw integer, depositor_name text,
  cash_receipt text, member_name text, created_at timestamptz, expires_at timestamptz, expired boolean)
language sql stable security definer set search_path = '' as $$
  select o.id, o.order_code, o.kind, o.item_name, o.amount_krw, o.depositor_name, o.cash_receipt,
    coalesce(nullif(u.raw_user_meta_data->>'full_name',''), u.raw_user_meta_data->>'name'),
    o.created_at, o.expires_at, o.expires_at <= now()
  from public.orders o join auth.users u on u.id = o.user_id
  where o.status = 'pending' and o.method = 'bank-transfer' and o.created_at > now() - interval '14 days'
    and ((o.kind = 'membership' and payments_private.is_coach())
      or (o.kind = 'class' and payments_private.coaches_season(o.season_id)))
  order by o.expires_at <= now(), o.created_at;
$$;

revoke all on function public.create_class_order(uuid, text, text, text), public.create_membership_order(integer, text, text, text),
  public.toss_mark_paid(text, text, integer), payments_private.hold_until(text, timestamptz) from public, anon, authenticated;
grant execute on function public.create_class_order(uuid, text, text, text), public.create_membership_order(integer, text, text, text) to authenticated;
grant execute on function payments_private.hold_until(text, timestamptz) to authenticated;
grant execute on function public.toss_mark_paid(text, text, integer) to service_role;

notify pgrst, 'reload schema';
commit;
