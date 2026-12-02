-- Run once in the Supabase SQL editor (eaizxggeubggjzqidmcj), after db/operator_members.sql.
-- Operators make a member a coach, or an operator, from the 회원 page. No invite link, no name to type:
-- find the person (they log in once with Kakao and set a nickname first), then tap.

-- Make a member account a coach, or stop. The coach is the account itself (user_id); the class pages
-- show the coach's own profile nickname and photo. coach_name is only an internal handle the class
-- pages use, taken from the nickname when the coach is made (a renamed nickname still shows correctly).
-- Two coaches with the same nickname get different handles, so they never get mixed up.
drop function if exists public.operator_set_coach(uuid, text);
create or replace function public.operator_set_coach(p_user uuid, p_on boolean)
returns text language plpgsql security definer set search_path = '' as $$
declare base text; handle text; n integer := 1; current_handle text;
begin
  if not admin_private.is_operator() then
    raise exception 'Operator access required' using errcode = '42501';
  end if;
  if not exists (select from auth.users where id = p_user) then
    raise exception 'Member not found' using errcode = 'P0002';
  end if;
  select coach_name into current_handle from public.profiles where user_id = p_user;
  if not p_on then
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

revoke all on function public.operator_set_coach(uuid, boolean), public.operator_set_operator(uuid, boolean), public.operator_is_operator(uuid) from public, anon;
grant execute on function public.operator_set_coach(uuid, boolean), public.operator_set_operator(uuid, boolean), public.operator_is_operator(uuid) to authenticated;
notify pgrst, 'reload schema';
