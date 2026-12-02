begin;

create or replace function public.operation_open_curriculum_group(p_request uuid,p_class uuid,p_season text,
  p_starts_at timestamptz,p_curriculum uuid,p_start_week integer,p_session_count integer)
returns uuid language plpgsql security definer set search_path='' as $$
begin
  if not class_plans_private.can_manage_class(p_class) then raise exception '담당 코치나 운영자만 그룹을 열 수 있어요.' using errcode='42501'; end if;
  if not admin_private.is_operator() and not exists(
    select from curriculum_private.class_access where curriculum_id=p_curriculum and class_id=p_class
  ) then raise exception '운영진에게 이 클래스의 과정 연결을 요청해 주세요.' using errcode='42501'; end if;
  if p_request is null or p_starts_at is null or p_starts_at<=now() or coalesce(length(btrim(p_season)),0) not between 1 and 60
    or (select count(*) from curriculum_private.weeks where curriculum_id=p_curriculum)<>12 then
    raise exception '12주 과정과 첫 수업 일정을 확인해 주세요.' using errcode='22023';
  end if;
  if p_start_week is null or p_session_count is null or not (
    (p_start_week=1 and p_session_count=12) or
    (p_start_week between 1 and 9 and p_session_count=4)
  ) then raise exception '시즌 안에서 시작 주차와 수업 횟수를 골라 주세요.' using errcode='22023'; end if;
  insert into public.pilot_seasons(id,class_id,name,schedule_months,schedule_weekdays,curriculum_id)
  values(p_request,p_class,btrim(p_season),p_session_count/4,array[extract(isodow from p_starts_at at time zone 'Asia/Seoul')::integer],p_curriculum)
  on conflict(id) do nothing;
  if not found then
    if exists(select from public.pilot_seasons where id=p_request and class_id=p_class and curriculum_id=p_curriculum
      and schedule_months=p_session_count/4)
      and (select count(*) from public.pilot_sessions where season_id=p_request
        and curriculum_week between p_start_week and p_start_week+p_session_count-1)=p_session_count
      and exists(select from public.pilot_sessions where season_id=p_request and curriculum_week=p_start_week and starts_at=p_starts_at)
    then return p_request; end if;
    raise exception '이미 다른 그룹이 있어요. 새로 열어 주세요.' using errcode='23514';
  end if;
  insert into public.pilot_sessions(season_id,starts_at,check_in_closes_at,curriculum_week)
  select p_request, at_time, at_time+interval '15 minutes', p_start_week+n-1
  from generate_series(1,p_session_count) n
  cross join lateral (select ((p_starts_at at time zone 'Asia/Seoul')+make_interval(days=>(n-1)*7)) at time zone 'Asia/Seoul' as at_time) slot;
  return p_request;
end;
$$;

create or replace function public.operation_open_curriculum_group(p_request uuid,p_class uuid,p_season text,
  p_starts_at timestamptz,p_curriculum uuid)
returns uuid language sql set search_path='' as $$
  select public.operation_open_curriculum_group(p_request,p_class,p_season,p_starts_at,p_curriculum,1,12);
$$;

revoke all on function public.operation_open_curriculum_group(uuid,uuid,text,timestamptz,uuid,integer,integer) from public,anon,authenticated;
grant execute on function public.operation_open_curriculum_group(uuid,uuid,text,timestamptz,uuid,integer,integer) to authenticated;
notify pgrst,'reload schema';
commit;
