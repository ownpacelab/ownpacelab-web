create or replace function public.pilot_connect_student(p_season uuid, p_student uuid, p_name text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists (
    select from public.pilot_seasons s
    join public.pilot_classes c on c.id = s.class_id
    where s.id = p_season and c.coach_id = auth.uid()
  ) then
    raise exception 'Coach access required' using errcode = '42501';
  end if;
  if coalesce(char_length(trim(p_name)),0) not between 1 and 80
    or not exists (select from auth.users where id = p_student) then
    raise exception 'Invalid enrollment details' using errcode = '22023';
  end if;
  insert into public.pilot_enrollments(season_id,student_id,display_name)
  values(p_season,p_student,trim(p_name))
  on conflict (season_id,student_id) do nothing;
end;
$$;
revoke all on function public.pilot_connect_student(uuid,uuid,text) from public, anon;
grant execute on function public.pilot_connect_student(uuid,uuid,text) to authenticated;