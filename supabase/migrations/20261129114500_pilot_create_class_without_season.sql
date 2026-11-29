create or replace function public.pilot_create_class(p_request uuid,p_name text,p_venue text,p_description text,p_poster_url text)
returns uuid language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();
begin
  if actor is null or not exists(select from public.pilot_classes where coach_id=actor) then
    raise exception 'Coach access required' using errcode='42501';
  end if;
  if p_request is null or coalesce(char_length(trim(p_name)),0) not between 1 and 80
    or coalesce(char_length(trim(p_venue)),0) not between 1 and 80 then
    raise exception 'Invalid class details' using errcode='22023';
  end if;
  insert into public.pilot_classes(id,name,organization_name,coach_id,description,default_poster_url)
  values(p_request,trim(p_name),trim(p_venue),actor,nullif(trim(p_description),''),nullif(trim(p_poster_url),''))
  on conflict(id) do nothing;
  if not found and not exists(select from public.pilot_classes where id=p_request and coach_id=actor) then
    raise exception 'Class unavailable' using errcode='42501';
  end if;
  return p_request;
end;
$$;
revoke all on function public.pilot_create_class(uuid,text,text,text,text) from public,anon;
grant execute on function public.pilot_create_class(uuid,text,text,text,text) to authenticated;