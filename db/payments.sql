-- Payments for own classes and the letter membership.
-- Run once in the Supabase SQL editor of project eaizxggeubggjzqidmcj, BEFORE db/letters_access.sql.
-- Safe to run again.
--
-- One table, public.orders, holds every payment: class fees and the letter membership.
-- Today: bank transfer. The member applies, sees the account and a deadline, sends money;
--        a coach taps "입금 확인" and the member is enrolled (class) or unlocked (membership).
-- Later: Toss Payments. Same table with method = 'toss'; a server function verifies the
--        payment and calls the same payments_private.mark_paid(), so nothing else changes.
--
-- An unpaid application holds a seat until expires_at (24 hours, or the first class if sooner).
-- After that it no longer counts toward capacity and the member can apply again. No cron needed.

begin;

create schema if not exists payments_private;
revoke all on schema payments_private from public;
grant usage on schema payments_private to authenticated;

-- Which recruitment groups take payment on this site (own classes). Center classes stay off.
alter table public.pilot_recruitment add column if not exists pay_on_site boolean not null default false;
comment on column public.pilot_recruitment.pay_on_site is 'true: members apply and pay on this site (orders). false: application_url (center or external form).';
grant select (pay_on_site) on public.pilot_recruitment to anon, authenticated;
grant insert (pay_on_site), update (pay_on_site) on public.pilot_recruitment to authenticated;

-- Letter membership: one row per member, extended by each paid order.
create table if not exists public.memberships (
  user_id uuid primary key references auth.users(id) on delete cascade,
  plan text not null default 'letters-monthly' check (plan in ('letters-monthly')),
  status text not null default 'active' check (status in ('active','canceled')),
  current_period_end timestamptz not null,
  provider text not null default 'bank-transfer' check (provider in ('bank-transfer','toss','comp')),
  provider_ref text check (char_length(provider_ref) <= 200),
  approved_by uuid references auth.users(id),
  updated_at timestamptz not null default now()
);
comment on table public.memberships is 'Letter membership. Written only by payments_private.mark_paid (coach confirm or payment webhook).';

create table if not exists public.orders (
  id bigint generated always as identity primary key,
  order_code text unique,
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in ('class','membership')),
  season_id uuid references public.pilot_seasons(id),
  months integer check (months in (1,3)),
  item_name text not null check (char_length(item_name) <= 150),
  amount_krw integer not null check (amount_krw between 0 and 10000000),
  method text not null default 'bank-transfer' check (method in ('bank-transfer','toss')),
  status text not null default 'pending' check (status in ('pending','paid','canceled','refunded')),
  depositor_name text check (char_length(depositor_name) between 1 and 40),
  cash_receipt text check (char_length(cash_receipt) <= 20 and cash_receipt ~ '^[0-9-]*$'),
  refund_consent_at timestamptz not null,
  expires_at timestamptz not null,
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  confirmed_by uuid references auth.users(id),
  provider_ref text check (char_length(provider_ref) <= 200),
  check ((kind = 'class' and season_id is not null) or (kind = 'membership' and months is not null))
);
comment on table public.orders is 'Class fees and letter membership payments. Bank transfer now, Toss later (method). Written only through RPCs.';
comment on column public.orders.cash_receipt is 'Phone or business number for a cash receipt. Empty: for 100,000원 and above the business self-issues (010-000-1234).';
create index if not exists orders_status_idx on public.orders (status, created_at);
create index if not exists orders_user_idx on public.orders (user_id);
create index if not exists orders_season_idx on public.orders (season_id) where kind = 'class';

alter table public.memberships enable row level security;
alter table public.orders enable row level security;
revoke all on public.memberships, public.orders from anon, authenticated;
grant select on public.memberships, public.orders to authenticated;

-- Narrowed to operators by db/audit_fixes_2026_12.sql (run after operator_members.sql).
create or replace function payments_private.is_coach()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.pilot_classes c where c.coach_id = (select auth.uid()));
$$;

create or replace function payments_private.coaches_season(p_season uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.pilot_seasons s join public.pilot_classes c on c.id = s.class_id
    where s.id = p_season and c.coach_id = (select auth.uid()));
$$;

drop policy if exists "Read own membership" on public.memberships;
create policy "Read own membership" on public.memberships for select to authenticated
  using (user_id = (select auth.uid()) or payments_private.is_coach());

drop policy if exists "Read own or coached orders" on public.orders;
create policy "Read own or coached orders" on public.orders for select to authenticated
  using (user_id = (select auth.uid())
    or (kind = 'membership' and payments_private.is_coach())
    or (kind = 'class' and payments_private.coaches_season(season_id)));

-- Shared by the coach confirm button now and the Toss webhook later.
create or replace function payments_private.mark_paid(p_order bigint, p_by uuid, p_ref text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare o public.orders; v_name text;
begin
  update public.orders set status = 'paid', paid_at = now(), confirmed_by = p_by, provider_ref = coalesce(p_ref, provider_ref)
  where id = p_order and status = 'pending'
  returning * into o;
  if not found then raise exception 'Order not pending' using errcode = '22023'; end if;
  if o.kind = 'class' then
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

-- Member: apply for a class group. Returns the order so the page can show the deposit guide.
create or replace function public.create_class_order(p_season uuid, p_depositor text, p_cash_receipt text default null)
returns public.orders language plpgsql security definer set search_path = '' as $$
declare r public.pilot_recruitment; v_taken integer; o public.orders; v_today date := (now() at time zone 'Asia/Seoul')::date;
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
  select * into o from public.orders where user_id = auth.uid() and season_id = p_season and status = 'pending' and expires_at > now();
  if found then return o; end if;
  if r.capacity is not null then
    select (select count(*) from public.pilot_enrollments e where e.season_id = p_season)
         + (select count(*) from public.orders x where x.season_id = p_season and x.status = 'pending' and x.expires_at > now())
      into v_taken;
    if v_taken >= r.capacity then raise exception 'Group is full' using errcode = '53400'; end if;
  end if;
  insert into public.orders (user_id, kind, season_id, item_name, amount_krw, depositor_name, cash_receipt, refund_consent_at, expires_at)
  values (auth.uid(), 'class', p_season, r.title, r.fee_krw, trim(p_depositor), nullif(regexp_replace(coalesce(p_cash_receipt,''),'[^0-9-]','','g'),''), now(),
    case when r.first_session > now() then least(now() + interval '24 hours', r.first_session) else now() + interval '24 hours' end)
  returning * into o;
  update public.orders set order_code = 'OPL-' || lpad(o.id::text, 6, '0') where id = o.id returning * into o;
  return o;
end;
$$;

-- Member: letter membership, 1 or 3 months.
create or replace function public.create_membership_order(p_months integer, p_depositor text, p_cash_receipt text default null)
returns public.orders language plpgsql security definer set search_path = '' as $$
declare o public.orders;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if p_months is null or p_months not in (1,3) then raise exception 'Months must be 1 or 3' using errcode = '22023'; end if;
  if char_length(trim(coalesce(p_depositor,''))) = 0 then raise exception 'Depositor name required' using errcode = '22023'; end if;
  select * into o from public.orders where user_id = auth.uid() and kind = 'membership' and status = 'pending' and expires_at > now();
  if found then return o; end if;
  insert into public.orders (user_id, kind, months, item_name, amount_krw, depositor_name, cash_receipt, refund_consent_at, expires_at)
  values (auth.uid(), 'membership', p_months, '레터 멤버십 ' || p_months || '개월', 4900 * p_months, trim(p_depositor),
    nullif(regexp_replace(coalesce(p_cash_receipt,''),'[^0-9-]','','g'),''), now(), now() + interval '24 hours')
  returning * into o;
  update public.orders set order_code = 'OPL-' || lpad(o.id::text, 6, '0') where id = o.id returning * into o;
  return o;
end;
$$;

-- Member: withdraw an unpaid application.
create or replace function public.cancel_my_order(p_order bigint)
returns void language sql security definer set search_path = '' as $$
  update public.orders set status = 'canceled' where id = p_order and user_id = auth.uid() and status = 'pending';
$$;

-- Coach: deposit seen in the bank account.
create or replace function public.confirm_order(p_order bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare o public.orders;
begin
  select * into o from public.orders where id = p_order;
  if not found or not ((o.kind = 'membership' and payments_private.is_coach())
                       or (o.kind = 'class' and payments_private.coaches_season(o.season_id))) then
    raise exception 'Coaches only' using errcode = '42501';
  end if;
  perform payments_private.mark_paid(p_order, auth.uid());
end;
$$;

-- Coach: drop an application (no deposit) or record a refund already sent (removes the enrollment or the months).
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
  -- A refund also takes back what the payment opened.
  if p_status = 'refunded' and o.kind = 'class' then
    delete from public.pilot_enrollments where season_id = o.season_id and student_id = o.user_id;
  elsif p_status = 'refunded' then
    update public.memberships set current_period_end = greatest(now(), current_period_end - make_interval(months => o.months)), updated_at = now()
    where user_id = o.user_id;
  end if;
end;
$$;

-- Coach screen: open applications (newest deadline first) with the member's name.
create or replace function public.coach_orders()
returns table (id bigint, order_code text, kind text, item_name text, amount_krw integer, depositor_name text,
  cash_receipt text, member_name text, created_at timestamptz, expires_at timestamptz, expired boolean)
language sql stable security definer set search_path = '' as $$
  select o.id, o.order_code, o.kind, o.item_name, o.amount_krw, o.depositor_name, o.cash_receipt,
    coalesce(nullif(u.raw_user_meta_data->>'full_name',''), u.raw_user_meta_data->>'name'),
    o.created_at, o.expires_at, o.expires_at <= now()
  from public.orders o join auth.users u on u.id = o.user_id
  where o.status = 'pending' and o.created_at > now() - interval '14 days'
    and ((o.kind = 'membership' and payments_private.is_coach())
      or (o.kind = 'class' and payments_private.coaches_season(o.season_id)))
  order by o.expires_at <= now(), o.created_at;
$$;

revoke all on function public.create_class_order(uuid, text, text), public.create_membership_order(integer, text, text),
  public.cancel_my_order(bigint), public.confirm_order(bigint), public.close_order(bigint, text), public.coach_orders() from public, anon;
grant execute on function public.create_class_order(uuid, text, text), public.create_membership_order(integer, text, text),
  public.cancel_my_order(bigint), public.confirm_order(bigint), public.close_order(bigint, text), public.coach_orders() to authenticated;
revoke all on function payments_private.is_coach(), payments_private.coaches_season(uuid) from public, anon;
grant execute on function payments_private.is_coach(), payments_private.coaches_season(uuid) to authenticated;

-- Own classes pay on this site; center classes keep their own application page.
update public.pilot_recruitment set pay_on_site = true
where replace(title,' ','') like '%호신복싱%' and not pay_on_site;

notify pgrst, 'reload schema';
commit;
