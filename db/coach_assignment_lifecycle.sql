begin;

create or replace function public.operator_set_coach(p_user uuid, p_on boolean)
returns text language plpgsql security definer set search_path = '' as $$
declare base text; handle text; n integer := 1; current_handle text;
begin
  if not admin_private.is_operator() then
    raise exception 'Operator access required' using errcode = '42501';
  end if;
  if not exists (select from auth.users where id = p_user for update) then
    raise exception 'Member not found' using errcode = 'P0002';
  end if;
  select coach_name into current_handle from public.profiles where user_id = p_user;
  if not p_on then
    if exists (select from public.pilot_classes where coach_id = p_user) then
      raise exception '담당 수업을 다른 코치에게 먼저 이관해 주세요.' using errcode = '23514';
    end if;
    update public.profiles set coach_name = null, updated_at = now() where user_id = p_user;
    return null;
  end if;
  if current_handle is not null then
    return current_handle;
  end if;
  base := left(btrim(regexp_replace(coalesce((select nickname from public.profiles where user_id = p_user), ''), '[[:space:]]*코치$', '')), 18);
  if base = '' then
    raise exception 'Nickname required' using errcode = '22023';
  end if;
  handle := base;
  while exists (select from public.profiles where coach_name = handle) loop
    n := n + 1;
    handle := base || ' ' || n;
  end loop;
  update public.profiles set coach_name = handle, updated_at = now() where user_id = p_user;
  return handle;
end;
$$;


-- 운영자가 기존 수업을 코치로 지정된 계정에 이관해요.
create or replace function public.operator_transfer_classes(p_from uuid, p_to uuid)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  moved integer;
begin
  if not admin_private.is_operator() then
    raise exception '운영자 계정으로 다시 시도해 주세요.' using errcode = '42501';
  end if;
  if p_from is null or p_to is null or p_from = p_to then
    raise exception '수업을 이관할 다른 코치를 선택해 주세요.' using errcode = '22023';
  end if;
  perform 1 from auth.users where id in (p_from,p_to) order by id for update;
  if not exists (select from public.profiles where user_id = p_to and coach_name is not null) then
    raise exception '수업을 받을 회원을 먼저 코치로 지정해 주세요.' using errcode = '23514';
  end if;
  update public.pilot_classes set coach_id = p_to where coach_id = p_from;
  get diagnostics moved = row_count;
  return moved;
end;
$$;
revoke all on function public.operator_transfer_classes(uuid,uuid) from public, anon, authenticated;
grant execute on function public.operator_transfer_classes(uuid,uuid) to authenticated;

-- Serialize assignments with role changes so a concurrent creation cannot
-- leave a newly unassigned coach in charge of a class.
create or replace function admin_private.check_class_coach_assignment()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and new.coach_id is not distinct from old.coach_id then
    return new;
  end if;
  perform 1 from auth.users where id = new.coach_id for update;
  if not exists (select from public.profiles where user_id = new.coach_id and coach_name is not null) then
    raise exception '수업을 맡을 회원을 먼저 코치로 지정해 주세요.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function admin_private.check_class_coach_assignment() from public, anon, authenticated;
drop trigger if exists check_class_coach_assignment on public.pilot_classes;
create trigger check_class_coach_assignment before insert or update of coach_id on public.pilot_classes
  for each row execute function admin_private.check_class_coach_assignment();

notify pgrst, 'reload schema';
commit;
