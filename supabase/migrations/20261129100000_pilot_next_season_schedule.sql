alter table public.pilot_seasons
  add column if not exists schedule_months integer check (schedule_months between 1 and 6),
  add column if not exists schedule_weekdays integer[];
CREATE OR REPLACE FUNCTION public.pilot_open_class_schedule(p_request uuid, p_organization text, p_name text, p_season text, p_starts_at timestamp with time zone, p_weekdays integer[], p_months integer)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  local_start timestamp := p_starts_at at time zone 'Asia/Seoul';
  new_class_id uuid;
  new_season_id uuid;
begin
  if p_months is null or p_months not between 1 and 6
    or coalesce(cardinality(p_weekdays), 0) not between 1 and 7
    or exists (select 1 from unnest(p_weekdays) day_number where day_number is null or day_number not between 1 and 7)
    or cardinality(p_weekdays) <> (select count(distinct day_number) from unnest(p_weekdays) day_number)
    or not coalesce(extract(isodow from local_start)::integer = any(p_weekdays), false) then
    raise exception 'Invalid weekly schedule' using errcode = '22023';
  end if;
  new_class_id := public.pilot_open_class(p_request, p_organization, p_name, p_season, p_starts_at);
  select s.id into strict new_season_id
  from public.pilot_seasons s
  where s.class_id = new_class_id and s.name = trim(p_season)
    and (select min(x.starts_at) from public.pilot_sessions x where x.season_id = s.id) = p_starts_at;
  update public.pilot_seasons
  set schedule_months = p_months, schedule_weekdays = p_weekdays
  where id = new_season_id;
  insert into public.pilot_sessions (season_id, starts_at, check_in_closes_at)
  select new_season_id, occurrence, occurrence + interval '15 minutes'
  from (
    select local_day at time zone 'Asia/Seoul' as occurrence
    from generate_series(local_start, local_start + make_interval(months => p_months), interval '1 day') local_day
    where local_day < local_start + make_interval(months => p_months)
      and extract(isodow from local_day)::integer = any(p_weekdays)
  ) slots
  on conflict (season_id, starts_at) do nothing;
  return new_class_id;
end;
$function$
;

create or replace function public.pilot_open_next_season(p_request uuid, p_class uuid, p_season text,
  p_starts_at timestamptz, p_weekdays integer[], p_months integer)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  local_start timestamp := p_starts_at at time zone 'Asia/Seoul';
  new_season_id uuid := p_request;
begin
  if auth.uid() is null or not exists (
    select from public.pilot_classes where id = p_class and coach_id = auth.uid()
  ) then
    raise exception 'Coach access required' using errcode = '42501';
  end if;
  if p_months is null or p_months not between 1 and 6
    or coalesce(cardinality(p_weekdays), 0) not between 1 and 7
    or exists (select 1 from unnest(p_weekdays) day_number where day_number is null or day_number not between 1 and 7)
    or cardinality(p_weekdays) <> (select count(distinct day_number) from unnest(p_weekdays) day_number)
    or not coalesce(extract(isodow from local_start)::integer = any(p_weekdays), false) then
    raise exception 'Invalid weekly schedule' using errcode = '22023';
  end if;
  if p_request is null or p_starts_at <= statement_timestamp()
    or coalesce(char_length(trim(p_season)),0) not between 1 and 60 then
    raise exception 'Invalid season details' using errcode = '22023';
  end if;

  insert into public.pilot_seasons(id,class_id,name,schedule_months,schedule_weekdays)
  values (new_season_id,p_class,trim(p_season),p_months,p_weekdays)
  on conflict (id) do nothing;
  if not found then
    if exists (select from public.pilot_seasons where id = new_season_id and class_id = p_class) then
      return new_season_id;
    end if;
    raise exception 'Season unavailable' using errcode = '42501';
  end if;
  insert into public.pilot_sessions (season_id, starts_at, check_in_closes_at)
  select new_season_id, occurrence, occurrence + interval '15 minutes'
  from (
    select local_day at time zone 'Asia/Seoul' as occurrence
    from generate_series(local_start, local_start + make_interval(months => p_months), interval '1 day') local_day
    where local_day < local_start + make_interval(months => p_months)
      and extract(isodow from local_day)::integer = any(p_weekdays)
  ) slots
  on conflict (season_id, starts_at) do nothing;
  return new_season_id;
end;
$$;
revoke all on function public.pilot_open_next_season(uuid,uuid,text,timestamptz,integer[],integer) from public, anon;
grant execute on function public.pilot_open_next_season(uuid,uuid,text,timestamptz,integer[],integer) to authenticated;