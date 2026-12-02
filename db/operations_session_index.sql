begin;

create or replace function public.operation_group_session_index(p_group uuid)
returns table(session_id uuid, curriculum_week integer, title text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (
    select from public.pilot_seasons g
    where g.id = p_group and class_plans_private.can_manage_class(g.class_id)
  ) then
    raise exception '담당 코치나 운영자만 회차 목록을 볼 수 있어요.' using errcode = '42501';
  end if;

  return query
  select s.id, s.curriculum_week,
         nullif(btrim(coalesce(n.used_content, w.content)->>'title'), '')
  from public.pilot_sessions s
  join public.pilot_seasons g on g.id = s.season_id
  left join curriculum_private.weeks w
    on w.curriculum_id = g.curriculum_id and w.week = s.curriculum_week
  left join curriculum_private.session_notes n on n.session_id = s.id
  where s.season_id = p_group
  order by s.starts_at, s.id;
end;
$$;

revoke all on function public.operation_group_session_index(uuid) from public, anon, authenticated;
grant execute on function public.operation_group_session_index(uuid) to authenticated;
notify pgrst, 'reload schema';

commit;
