begin;

-- Existing plans without an explicit owner stay visible to operators for review.
-- In particular, do not infer a class from a date or a previously inferred link.
alter table public.class_plans add column if not exists class_id uuid references public.pilot_classes(id);
create index if not exists class_plans_class_id_idx on public.class_plans(class_id);

create or replace function class_plans_private.can_manage_class(p_class uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (select auth.uid()) is not null and (
    admin_private.is_operator() or exists (
      select from public.pilot_classes c where c.id = p_class and c.coach_id = (select auth.uid())
    )
  )
$$;
revoke all on function class_plans_private.can_manage_class(uuid) from public, anon, authenticated;
grant execute on function class_plans_private.can_manage_class(uuid) to authenticated;

create or replace function class_plans_private.can_manage_session(p_session uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select from public.pilot_sessions s join public.pilot_seasons g on g.id=s.season_id
    where s.id=p_session and class_plans_private.can_manage_class(g.class_id)
  )
$$;
revoke all on function class_plans_private.can_manage_session(uuid) from public, anon, authenticated;
grant execute on function class_plans_private.can_manage_session(uuid) to authenticated;

drop policy if exists class_plans_coach_read on public.class_plans;
create policy class_plans_coach_read on public.class_plans
  for select to authenticated using (class_plans_private.can_manage_class(class_id));
drop policy if exists class_plans_coach_insert on public.class_plans;
create policy class_plans_coach_insert on public.class_plans
  for insert to authenticated with check (class_plans_private.can_manage_class(class_id));
drop policy if exists class_plans_coach_update on public.class_plans;
create policy class_plans_coach_update on public.class_plans
  for update to authenticated using (class_plans_private.can_manage_class(class_id))
  with check (class_plans_private.can_manage_class(class_id));
drop policy if exists class_plans_coach_delete on public.class_plans;
create policy class_plans_coach_delete on public.class_plans
  for delete to authenticated using (class_plans_private.can_manage_class(class_id) and status='draft');

drop policy if exists class_plan_sessions_coach on public.class_plan_sessions;
create policy class_plan_sessions_coach on public.class_plan_sessions
  for all to authenticated using (class_plans_private.can_manage_session(session_id))
  with check (class_plans_private.can_manage_session(session_id));

create or replace function class_plans_private.check_session_link()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_plan_class uuid;
  v_session_class uuid;
begin
  select p.class_id into v_plan_class from public.class_plans p where p.id=new.plan_id for update;
  select g.class_id into v_session_class
  from public.pilot_sessions s join public.pilot_seasons g on g.id=s.season_id where s.id=new.session_id;
  if v_plan_class is null or v_plan_class is distinct from v_session_class then
    raise exception '이 수업에 속한 수업안을 골라 주세요.' using errcode='23514';
  end if;
  return new;
end;
$$;
revoke all on function class_plans_private.check_session_link() from public, anon, authenticated;
drop trigger if exists check_session_link on public.class_plan_sessions;
create trigger check_session_link before insert or update of session_id,plan_id on public.class_plan_sessions
  for each row execute function class_plans_private.check_session_link();

create or replace function class_plans_private.check_plan_class_change()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.class_id is distinct from old.class_id and exists (
    select from public.class_plan_sessions l
    join public.pilot_sessions s on s.id=l.session_id
    join public.pilot_seasons g on g.id=s.season_id
    where l.plan_id=old.id and g.class_id is distinct from new.class_id
  ) then
    raise exception '기존 회차 연결을 먼저 해제한 뒤 수업을 바꿔 주세요.' using errcode='23514';
  end if;
  return new;
end;
$$;
revoke all on function class_plans_private.check_plan_class_change() from public, anon, authenticated;
drop trigger if exists check_plan_class_change on public.class_plans;
create trigger check_plan_class_change before update of class_id on public.class_plans
  for each row execute function class_plans_private.check_plan_class_change();

create or replace function public.class_plan_class_choices()
returns table (id uuid, name text, organization_name text)
language sql stable security definer set search_path = '' as $$
  select c.id, c.name, c.organization_name from public.pilot_classes c
  where class_plans_private.can_manage_class(c.id)
  order by c.name, c.organization_name, c.id
$$;
revoke all on function public.class_plan_class_choices() from public, anon, authenticated;
grant execute on function public.class_plan_class_choices() to authenticated;

notify pgrst, 'reload schema';
commit;
