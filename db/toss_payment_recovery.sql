begin;

-- Apply after payments_toss.sql, when card processing is configured.
create table if not exists payments_private.toss_attempts (
  order_id bigint primary key references public.orders(id) on delete cascade,
  payment_key text not null unique check (char_length(payment_key) between 1 and 200),
  created_at timestamptz not null default now()
);
alter table payments_private.toss_attempts enable row level security;
revoke all on payments_private.toss_attempts from public, anon, authenticated;

create or replace function public.toss_record_attempt(p_user uuid,p_order_code text,p_key text,p_amount integer)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders;
  v_key text;
begin
  select * into v_order from public.orders
  where order_code=p_order_code and user_id=p_user and method='toss'
    and amount_krw=p_amount and status in ('pending','paid') for update;
  if not found then raise exception 'Order unavailable' using errcode='42501'; end if;

  insert into payments_private.toss_attempts(order_id,payment_key) values(v_order.id,p_key)
  on conflict(order_id) do nothing;
  select payment_key into v_key from payments_private.toss_attempts where order_id=v_order.id;
  if v_key is distinct from p_key or (v_order.status='paid' and v_order.provider_ref is distinct from p_key) then
    raise exception 'Payment key does not match' using errcode='23514';
  end if;
end;
$$;
revoke all on function public.toss_record_attempt(uuid,text,text,integer) from public,anon,authenticated;
grant execute on function public.toss_record_attempt(uuid,text,text,integer) to service_role;

create or replace function public.toss_open_attempts(p_user uuid)
returns table(order_code text,payment_key text,amount_krw integer)
language sql stable security definer set search_path = '' as $$
  select o.order_code,a.payment_key,o.amount_krw
  from payments_private.toss_attempts a join public.orders o on o.id=a.order_id
  where o.user_id=p_user and o.method='toss' and o.status in ('pending','canceled')
  order by a.created_at desc limit 10
$$;
revoke all on function public.toss_open_attempts(uuid) from public,anon,authenticated;
grant execute on function public.toss_open_attempts(uuid) to service_role;

create or replace function public.toss_mark_paid(p_order_code text,p_payment_key text,p_amount integer)
returns public.orders language plpgsql security definer set search_path = '' as $$
declare o public.orders;
begin
  -- Take the same locks in the same order as class order creation.
  select * into o from public.orders where order_code=p_order_code and method='toss';
  if not found then raise exception 'Order unavailable' using errcode='22023'; end if;
  if o.kind='class' then
    perform 1 from public.pilot_recruitment where season_id=o.season_id for update;
  end if;
  select * into o from public.orders where id=o.id for update;
  if o.status='paid' and o.provider_ref=p_payment_key and o.amount_krw=p_amount then return o; end if;
  if o.amount_krw<>p_amount or o.status not in ('pending','canceled') or not exists (
    select from payments_private.toss_attempts where order_id=o.id and payment_key=p_payment_key
  ) then
    raise exception 'Payment does not match order' using errcode='23514';
  end if;
  if o.status='canceled' then update public.orders set status='pending' where id=o.id; end if;
  perform payments_private.mark_paid(o.id,null,p_payment_key);
  select * into o from public.orders where id=o.id;
  return o;
end;
$$;
revoke all on function public.toss_mark_paid(text,text,integer) from public,anon,authenticated;
grant execute on function public.toss_mark_paid(text,text,integer) to service_role;

notify pgrst,'reload schema';
commit;
