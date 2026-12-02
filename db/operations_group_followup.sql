begin;

-- Operator workspaces may read groups and their attendance without inheriting
-- the right to modify class settings from the assigned coach.
drop policy if exists "Operators read classes" on public.pilot_classes;
create policy "Operators read classes" on public.pilot_classes for select to authenticated
  using ((select public.am_operator()));
drop policy if exists "Operators read groups" on public.pilot_seasons;
create policy "Operators read groups" on public.pilot_seasons for select to authenticated
  using ((select public.am_operator()));
drop policy if exists "Operators read sessions" on public.pilot_sessions;
create policy "Operators read sessions" on public.pilot_sessions for select to authenticated
  using ((select public.am_operator()));
drop policy if exists "Operators read attendance" on public.pilot_attendance;
create policy "Operators read attendance" on public.pilot_attendance for select to authenticated
  using ((select public.am_operator()));

create or replace function public.operation_link_makeup_week(p_session uuid,p_week integer)
returns void language plpgsql security definer set search_path='' as $$
begin
  if not admin_private.is_operator() then raise exception '운영자만 보강 회차를 연결할 수 있어요.' using errcode='42501'; end if;
  update public.pilot_sessions x set curriculum_week=p_week
  from public.pilot_seasons g join curriculum_private.weeks w on w.curriculum_id=g.curriculum_id and w.week=p_week
  where x.id=p_session and x.season_id=g.id and g.canceled_at is null and x.curriculum_week is null;
  if not found then raise exception '보강할 회차와 주차를 다시 확인해 주세요.' using errcode='23514'; end if;
end;
$$;
revoke all on function public.operation_link_makeup_week(uuid,integer) from public,anon,authenticated;
grant execute on function public.operation_link_makeup_week(uuid,integer) to authenticated;

create or replace function letters_private.can_edit_curriculum_letter(p_slug text)
returns boolean language sql stable security definer set search_path='' as $$
  select case when exists(select from curriculum_private.weeks w where w.letter_slug=p_slug)
  then exists(select from curriculum_private.weeks w where w.letter_slug=p_slug and curriculum_private.can_edit(w.curriculum_id))
  else letters_private.is_coach() end
$$;
revoke all on function letters_private.can_edit_curriculum_letter(text) from public,anon,authenticated;
grant execute on function letters_private.can_edit_curriculum_letter(text) to anon,authenticated;
drop policy if exists "Read published letters" on public.letters;
create policy "Read published letters" on public.letters for select to anon,authenticated
  using (letters_private.is_live(status,published_at) or letters_private.can_edit_curriculum_letter(slug));
drop policy if exists "Coaches write letters" on public.letters;
create policy "Coaches write letters" on public.letters for all to authenticated
  using (letters_private.can_edit_curriculum_letter(slug)) with check (letters_private.can_edit_curriculum_letter(slug));
drop policy if exists "Coaches write letter bodies" on public.letter_contents;
create policy "Coaches write letter bodies" on public.letter_contents for all to authenticated
  using (letters_private.can_edit_curriculum_letter(slug)) with check (letters_private.can_edit_curriculum_letter(slug));

create or replace function curriculum_private.guard_week_content()
returns trigger language plpgsql security definer set search_path='' as $$
declare item jsonb;
begin
  if jsonb_typeof(new.content->'body') is distinct from 'string' or length(new.content->>'body')>40000
    or jsonb_array_length(new.content->'variations')>40 or jsonb_array_length(new.content->'blocks')>40
    or (new.content ? 'transition_seconds' and
        (coalesce(new.content->>'transition_seconds','') !~ '^[0-9]{1,3}$'
         or (new.content->>'transition_seconds')::integer not between 0 and 600)) then
    raise exception '수업 흐름과 구간 시간을 다시 확인해 주세요.' using errcode='22023';
  end if;
  for item in select value from jsonb_array_elements(new.content->'variations') loop
    if jsonb_typeof(item)<>'object' or length(item::text)>2200 then
      raise exception '대상별 변형 표를 다시 확인해 주세요.' using errcode='22023';
    end if;
  end loop;
  for item in select value from jsonb_array_elements(new.content->'blocks') loop
    if jsonb_typeof(item)<>'object' or coalesce(length(btrim(item->>'name')),0) not between 1 and 100
      or coalesce(length(item->>'memo'),0)>600
      or coalesce(item->>'rounds','') !~ '^[0-9]{1,2}$' or (item->>'rounds')::integer not between 1 and 30
      or coalesce(item->>'work','') !~ '^[0-9]{1,4}$' or (item->>'work')::integer not between 5 and 3600
      or coalesce(item->>'rest','') !~ '^[0-9]{1,3}$' or (item->>'rest')::integer not between 0 and 600 then
      raise exception '타이머 구간 이름과 시간을 확인해 주세요.' using errcode='22023';
    end if;
  end loop;
  return new;
end;
$$;
revoke all on function curriculum_private.guard_week_content() from public,anon,authenticated;
drop trigger if exists curriculum_guard_week_content on curriculum_private.weeks;
create trigger curriculum_guard_week_content before insert or update of content on curriculum_private.weeks
for each row execute function curriculum_private.guard_week_content();

revoke all on function public.letter_notify_due() from public,anon,authenticated;
grant execute on function public.letter_notify_due() to service_role;

notify pgrst,'reload schema';
commit;
