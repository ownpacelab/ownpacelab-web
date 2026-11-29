alter table public.pilot_recruitment
add column if not exists poster_url text check (char_length(poster_url) <= 1000 and poster_url ~ '^https://[^[:space:]]+$');

create or replace function public.pilot_update_class_info(p_class uuid,p_name text,p_venue text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists (
    select from public.pilot_classes where id=p_class and coach_id=auth.uid()
  ) then
    raise exception 'Coach access required' using errcode='42501';
  end if;
  if coalesce(char_length(trim(p_name)),0) not between 1 and 70
    or coalesce(char_length(trim(p_venue)),0) not between 1 and 80 then
    raise exception 'Invalid class details' using errcode='22023';
  end if;
  update public.pilot_classes
  set name=trim(p_name), organization_name=trim(p_venue)
  where id=p_class and coach_id=auth.uid();
  if not found then raise exception 'Coach access required' using errcode='42501'; end if;
  update public.pilot_recruitment r
  set title=trim(p_name) || ' / ' || s.name, venue=trim(p_venue)
  from public.pilot_seasons s
  where s.id=r.season_id and s.class_id=p_class;
end;
$$;
revoke all on function public.pilot_update_class_info(uuid,text,text) from public,anon;
grant execute on function public.pilot_update_class_info(uuid,text,text) to authenticated;