-- Run once in the Supabase SQL editor (eaizxggeubggjzqidmcj), after db/operator_members.sql.
-- Operators link coaches and give operator access from the 회원 page, no invite link or SQL needed:
-- find the person (they log in once with Kakao first), check their Kakao name and phone, then set it.

-- Coach name (e.g. 준) for a member account. Empty clears it. One account per coach name:
-- giving the name to a new account takes it off the old one (when a coach changes accounts).
create or replace function public.operator_set_coach(p_user uuid, p_coach_name text)
returns text language plpgsql security definer set search_path = '' as $$
declare name text := nullif(btrim(coalesce(p_coach_name, '')), '');
begin
  if not admin_private.is_operator() then
    raise exception 'Operator access required' using errcode = '42501';
  end if;
  if name is not null and name !~ '^[가-힣A-Za-z0-9 ]{1,20}$' then
    raise exception 'Coach name must be 1 to 20 letters' using errcode = '22023';
  end if;
  if not exists (select from auth.users where id = p_user) then
    raise exception 'Member not found' using errcode = 'P0002';
  end if;
  if name is not null then
    update public.profiles set coach_name = null, updated_at = now() where coach_name = name and user_id <> p_user;
  end if;
  insert into public.profiles (user_id, coach_name) values (p_user, name)
  on conflict (user_id) do update set coach_name = excluded.coach_name, updated_at = now();
  return name;
end;
$$;

-- Give or take operator access. An operator cannot take their own access away (no lock-out).
create or replace function public.operator_set_operator(p_user uuid, p_on boolean)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if not admin_private.is_operator() then
    raise exception 'Operator access required' using errcode = '42501';
  end if;
  if not exists (select from auth.users where id = p_user) then
    raise exception 'Member not found' using errcode = 'P0002';
  end if;
  if p_on then
    insert into admin_private.operators (user_id) values (p_user) on conflict do nothing;
  else
    if p_user = auth.uid() then
      raise exception 'Operators cannot remove themselves' using errcode = '42501';
    end if;
    delete from admin_private.operators where user_id = p_user;
  end if;
  return p_on;
end;
$$;

-- Tells the member page whether this person is an operator (operators only).
create or replace function public.operator_is_operator(p_user uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  if not admin_private.is_operator() then
    raise exception 'Operator access required' using errcode = '42501';
  end if;
  return exists (select from admin_private.operators where user_id = p_user);
end;
$$;

revoke all on function public.operator_set_coach(uuid, text), public.operator_set_operator(uuid, boolean), public.operator_is_operator(uuid) from public, anon;
grant execute on function public.operator_set_coach(uuid, text), public.operator_set_operator(uuid, boolean), public.operator_is_operator(uuid) to authenticated;
notify pgrst, 'reload schema';
