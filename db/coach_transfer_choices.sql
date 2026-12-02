begin;

create or replace function public.operator_coach_choices(p_exclude uuid)
returns table (id uuid, name text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not admin_private.is_operator() then
    raise exception '운영자 계정으로 다시 시도해 주세요.' using errcode='42501';
  end if;
  return query select p.user_id, coalesce(nullif(btrim(p.nickname),''),p.coach_name)
  from public.profiles p where p.coach_name is not null and p.user_id is distinct from p_exclude
  order by 2,1;
end;
$$;
revoke all on function public.operator_coach_choices(uuid) from public, anon, authenticated;
grant execute on function public.operator_coach_choices(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
