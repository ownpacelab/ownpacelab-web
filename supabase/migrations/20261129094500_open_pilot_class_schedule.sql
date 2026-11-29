create function public.pilot_open_class_schedule(
  p_request uuid, p_organization text, p_name text, p_season text,
  p_starts_at timestamptz, p_weekdays integer[], p_months integer
) returns uuid
language plpgsql security definer set search_path = ''
as $$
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
  select id into strict new_season_id from public.pilot_seasons where class_id = new_class_id;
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
$$;

revoke execute on function public.pilot_open_class_schedule(uuid, text, text, text, timestamptz, integer[], integer)
  from public, anon, authenticated;
grant execute on function public.pilot_open_class_schedule(uuid, text, text, text, timestamptz, integer[], integer)
  to authenticated;
