-- Run once in the Supabase SQL editor of the project the site uses (eaizxggeubggjzqidmcj),
-- after db/account_profiles.sql, db/payments.sql and db/letters_access.sql.
-- Operators (오운랩 운영진: 은서, 준) can search every member across all centers and classes
-- and see one member's details, classes, attendance and letter membership.
-- Partner or guest coaches are not operators: they still see only their own class members.
-- Everything goes through security definer functions that check the operator list on the server.

create schema if not exists admin_private;
revoke all on schema admin_private from public, anon, authenticated;

-- Who is an operator. Admin-set with SQL only (no app screen writes it).
create table if not exists admin_private.operators (
  user_id uuid primary key references auth.users(id) on delete cascade,
  added_at timestamptz not null default now()
);

-- Every time an operator opens a member, it is recorded (개인정보 접근 기록).
create table if not exists admin_private.member_views (
  id bigint generated always as identity primary key,
  viewer uuid not null references auth.users(id) on delete cascade,
  member uuid not null references auth.users(id) on delete cascade,
  viewed_at timestamptz not null default now()
);
create index if not exists member_views_viewed_at on admin_private.member_views (viewed_at);

create or replace function admin_private.is_operator()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select from admin_private.operators where user_id = (select auth.uid()))
$$;
revoke all on function admin_private.is_operator() from public, anon;

-- The site asks this to decide whether to show the 회원 tab. It reveals nothing else.
create or replace function public.am_operator()
returns boolean language sql stable security definer set search_path = '' as $$
  select admin_private.is_operator()
$$;
revoke all on function public.am_operator() from public, anon;
grant execute on function public.am_operator() to authenticated;

-- Display name: nickname, else the name used at enrollment, else the Kakao name.
create or replace function admin_private.member_name(p_user uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(
    nullif(btrim((select nickname from public.profiles where user_id = p_user)), ''),
    (select e.display_name from public.pilot_enrollments e where e.student_id = p_user and nullif(btrim(e.display_name), '') is not null limit 1),
    (select coalesce(u.raw_user_meta_data->>'full_name', u.raw_user_meta_data->>'name') from auth.users u where u.id = p_user),
    '이름 없음'
  )
$$;
revoke all on function admin_private.member_name(uuid) from public, anon, authenticated;

-- Search by name (nickname, enrollment name, Kakao name) or phone digits. Empty search lists recent members.
create or replace function public.operator_search_members(p_query text default '')
returns table (user_id uuid, name text, phone text, classes text, present_count integer, active boolean, joined_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
declare q text := btrim(coalesce(p_query, '')); digits text := regexp_replace(coalesce(p_query, ''), '[^0-9]', '', 'g');
begin
  if not admin_private.is_operator() then
    raise exception 'Operator access required' using errcode = '42501';
  end if;
  return query
  with people as (
    select u.id, u.created_at,
      admin_private.member_name(u.id) as name,
      d.phone,
      concat_ws(' ', p.nickname, u.raw_user_meta_data->>'full_name', u.raw_user_meta_data->>'name',
        (select string_agg(e.display_name, ' ') from public.pilot_enrollments e where e.student_id = u.id)) as names
    from auth.users u
    left join public.profiles p on p.user_id = u.id
    left join public.member_details d on d.user_id = u.id
  )
  select pe.id, pe.name, pe.phone,
    (select string_agg(distinct c.name, ', ') from public.pilot_enrollments e
       join public.pilot_seasons s on s.id = e.season_id join public.pilot_classes c on c.id = s.class_id
       where e.student_id = pe.id),
    (select count(*)::integer from public.pilot_attendance a where a.student_id = pe.id and a.status = 'present'),
    exists (select from public.pilot_enrollments e join public.pilot_sessions ss on ss.season_id = e.season_id
       where e.student_id = pe.id and ss.starts_at >= statement_timestamp() - interval '30 days'),
    pe.created_at
  from people pe
  where q = ''
     or pe.names ilike '%' || q || '%'
     or (char_length(digits) >= 3 and pe.phone like '%' || digits || '%')
  order by pe.created_at desc
  limit 50;
end;
$$;
revoke all on function public.operator_search_members(text) from public, anon;
grant execute on function public.operator_search_members(text) to authenticated;

-- One member: details, classes with attendance, recent attendance, letter membership, recent orders, waitlist.
create or replace function public.operator_member(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare result jsonb;
begin
  if not admin_private.is_operator() then
    raise exception 'Operator access required' using errcode = '42501';
  end if;
  if not exists (select from auth.users where id = p_user) then
    return null;
  end if;
  insert into admin_private.member_views (viewer, member) values (auth.uid(), p_user);

  select jsonb_build_object(
    'user_id', u.id,
    'name', admin_private.member_name(u.id),
    'nickname', p.nickname,
    'kakao_name', coalesce(u.raw_user_meta_data->>'full_name', u.raw_user_meta_data->>'name'),
    'avatar_url', p.avatar_url,
    'coach_name', p.coach_name,
    'joined_at', u.created_at,
    'last_sign_in_at', u.last_sign_in_at,
    'phone', d.phone,
    'email', coalesce(d.email, u.email),
    'birth_year', d.birth_year,
    'gender', d.gender,
    'experience', d.experience,
    'health_note', d.health_note,
    'details_at', d.updated_at,
    'present_count', (select count(*) from public.pilot_attendance a where a.student_id = u.id and a.status = 'present'),
    'absent_count', (select count(*) from public.pilot_attendance a where a.student_id = u.id and a.status = 'absent'),
    'classes', coalesce((
      select jsonb_agg(x order by x->>'last_at' desc nulls last) from (
        select jsonb_build_object(
          'season_id', s.id,
          'class_name', coalesce(r.title, c.name),
          'season_name', s.name,
          'venue', coalesce(r.venue, c.organization_name),
          'first_at', min(ss.starts_at),
          'last_at', max(ss.starts_at),
          'held', count(ss.id) filter (where ss.starts_at <= statement_timestamp()),
          'total', count(ss.id),
          'present', count(a.session_id) filter (where a.status = 'present'),
          'absent', count(a.session_id) filter (where a.status = 'absent')
        ) as x
        from public.pilot_enrollments e
        join public.pilot_seasons s on s.id = e.season_id
        join public.pilot_classes c on c.id = s.class_id
        left join public.pilot_recruitment r on r.season_id = s.id
        left join public.pilot_sessions ss on ss.season_id = s.id
        left join public.pilot_attendance a on a.session_id = ss.id and a.student_id = e.student_id
        where e.student_id = u.id
        group by s.id, s.name, c.name, c.organization_name, r.title, r.venue
      ) t), '[]'::jsonb),
    'recent', coalesce((
      select jsonb_agg(x) from (
        select jsonb_build_object('starts_at', ss.starts_at, 'class_name', coalesce(r.title, c.name), 'season_name', s.name, 'status', a.status) as x
        from public.pilot_enrollments e
        join public.pilot_seasons s on s.id = e.season_id
        join public.pilot_classes c on c.id = s.class_id
        left join public.pilot_recruitment r on r.season_id = s.id
        join public.pilot_sessions ss on ss.season_id = s.id and ss.starts_at <= statement_timestamp()
        left join public.pilot_attendance a on a.session_id = ss.id and a.student_id = e.student_id
        where e.student_id = u.id
        order by ss.starts_at desc
        limit 12
      ) t), '[]'::jsonb),
    'membership', (select jsonb_build_object('status', m.status, 'current_period_end', m.current_period_end, 'provider', m.provider)
                   from public.memberships m where m.user_id = u.id),
    'orders', coalesce((
      select jsonb_agg(x) from (
        select jsonb_build_object('item_name', o.item_name, 'amount_krw', o.amount_krw, 'status', o.status, 'method', o.method, 'created_at', o.created_at, 'paid_at', o.paid_at) as x
        from public.orders o where o.user_id = u.id order by o.created_at desc limit 8
      ) t), '[]'::jsonb),
    'waitlist', coalesce((
      select jsonb_agg(jsonb_build_object('program', w.program, 'region', w.region, 'created_at', w.created_at) order by w.created_at desc)
      from public.class_waitlist w where w.member_id = u.id), '[]'::jsonb)
  ) into result
  from auth.users u
  left join public.profiles p on p.user_id = u.id
  left join public.member_details d on d.user_id = u.id
  where u.id = p_user;
  return result;
end;
$$;
revoke all on function public.operator_member(uuid) from public, anon;
grant execute on function public.operator_member(uuid) to authenticated;

-- Seed: the account that runs the classes today, plus the accounts linked as 은서 and 준.
insert into admin_private.operators (user_id)
select distinct coach_id from public.pilot_classes where coach_id is not null
union
select user_id from public.profiles where coach_name in ('은서', '준')
on conflict do nothing;

notify pgrst, 'reload schema';

-- ─────────────────────────────────────────────────────────────
-- Check who is an operator:
--   select o.user_id, p.nickname, p.coach_name, u.raw_user_meta_data->>'full_name' as kakao_name
--   from admin_private.operators o join auth.users u on u.id = o.user_id left join public.profiles p on p.user_id = o.user_id;
-- After 준 (or 은서) links a new account with a coach invite link, add it:
--   insert into admin_private.operators (user_id) select user_id from public.profiles where coach_name in ('은서','준') on conflict do nothing;
-- Remove an operator:
--   delete from admin_private.operators where user_id = '<user_id>';
-- Who opened which member (last 30 days):
--   select viewed_at, admin_private.member_name(viewer) as viewer, admin_private.member_name(member) as member
--   from admin_private.member_views where viewed_at > now() - interval '30 days' order by viewed_at desc;
