create function public.pilot_open_class(
  p_request uuid, p_organization text, p_name text, p_season text, p_starts_at timestamptz
) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  season_id uuid;
begin
  if actor is null or not exists (select 1 from public.pilot_classes where coach_id = actor) then
    raise exception 'Coach access required' using errcode = '42501';
  end if;
  if p_request is null or p_starts_at is null or p_starts_at <= statement_timestamp()
    or coalesce(char_length(trim(p_organization)), 0) not between 1 and 80
    or coalesce(char_length(trim(p_name)), 0) not between 1 and 80
    or coalesce(char_length(trim(p_season)), 0) not between 1 and 60 then
    raise exception 'Invalid class details' using errcode = '22023';
  end if;
  insert into public.pilot_classes (id, organization_name, name, coach_id)
  values (p_request, trim(p_organization), trim(p_name), actor)
  on conflict (id) do nothing;
  if not found then
    if exists (select 1 from public.pilot_classes where id = p_request and coach_id = actor) then
      return p_request;
    end if;
    raise exception 'Class unavailable' using errcode = '42501';
  end if;
  insert into public.pilot_seasons (class_id, name)
  values (p_request, trim(p_season)) returning id into season_id;
  insert into public.pilot_sessions (season_id, starts_at, check_in_closes_at)
  values (season_id, p_starts_at, p_starts_at + interval '15 minutes');
  return p_request;
end;
$$;

revoke execute on function public.pilot_open_class(uuid, text, text, text, timestamptz)
  from public, anon, authenticated;
grant execute on function public.pilot_open_class(uuid, text, text, text, timestamptz) to authenticated;
