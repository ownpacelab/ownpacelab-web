begin;

create or replace function public.operation_receipt_number(p_order bigint)
returns text language plpgsql stable security definer set search_path='' as $$
declare number text;
begin
  if auth.uid() is null or not admin_private.is_operator() then
    raise exception '운영자만 발급 번호를 볼 수 있어요.' using errcode='42501';
  end if;
  select o.cash_receipt into number from public.orders o
  where o.id=p_order and o.method='bank-transfer' and o.status='paid'
    and o.cash_receipt_status='pending' and o.paid_at>=now()-interval '60 days';
  if not found then
    raise exception '발급을 기다리는 주문을 확인해 주세요.' using errcode='23514';
  end if;
  return number;
end;
$$;
revoke all on function public.operation_receipt_number(bigint) from public,anon,authenticated;
grant execute on function public.operation_receipt_number(bigint) to authenticated;

create or replace function public.operation_group_roster(p_group uuid, p_session uuid default null)
returns table(student_id uuid, display_name text, nickname text, phone text, experience text,
  needs_care boolean, payment_status text, receipt_status text, attendance_status text,
  attended integer, enrolled boolean, first_week integer)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not (admin_private.is_operator() or payments_private.coaches_season(p_group)) then
    raise exception '담당 코치나 운영자만 명단을 볼 수 있어요.' using errcode='42501';
  end if;
  if p_session is not null and not exists (
    select from public.pilot_sessions s where s.id=p_session and s.season_id=p_group
  ) then raise exception '이 그룹의 회차를 선택해 주세요.' using errcode='22023'; end if;

  return query
  with students as (
    select e.student_id, e.display_name, true as active,
           coalesce((to_jsonb(e)->>'first_curriculum_week')::integer,1) as starts
    from public.pilot_enrollments e where e.season_id=p_group
    union all
    select o.user_id, coalesce(max(nullif(o.depositor_name,'')),'오운랩 회원'), false, 1
    from public.orders o
    where p_session is null and o.season_id=p_group and o.kind='class' and o.user_id is not null and not o.is_trial
      and o.status in ('pending','canceled','refunded')
      and not exists(select from public.pilot_enrollments e where e.season_id=p_group and e.student_id=o.user_id)
    group by o.user_id
  )
  select m.student_id,m.display_name,p.nickname,
    case when m.active and p_session is null then d.phone end,case when m.active and p_session is null then d.experience end,
    m.active and d.health_consented_at is not null and nullif(btrim(d.health_note),'') is not null,
    case when m.active and o.status is distinct from 'paid' then 'manual'
         when o.status='pending' and o.expires_at<=now() then 'canceled' else o.status end,
    case when o.id is not null then coalesce(to_jsonb(o)->>'cash_receipt_status','pending') end,
    a.status,
    (select count(*)::integer from public.pilot_attendance h join public.pilot_sessions s on s.id=h.session_id
     where s.season_id=p_group and h.student_id=m.student_id and h.status='present'),
    m.active,m.starts
  from students m
  left join public.profiles p on p.user_id=m.student_id
  left join public.member_details d on d.user_id=m.student_id and m.active
  left join lateral (
    select x.* from public.orders x where x.season_id=p_group and x.kind='class'
      and x.user_id=m.student_id and not x.is_trial
    order by (m.active and x.status='paid') desc, x.created_at desc,x.id desc limit 1
  ) o on true
  left join public.pilot_attendance a on a.session_id=p_session and a.student_id=m.student_id
  where p_session is null or m.starts <= coalesce(
    (select (to_jsonb(s)->>'curriculum_week')::integer from public.pilot_sessions s where s.id=p_session),12)
  order by m.active desc, m.display_name,m.student_id;
end;
$$;

notify pgrst,'reload schema';
commit;
