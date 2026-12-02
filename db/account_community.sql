-- Run once in the Supabase SQL editor of the project the site uses (eaizxggeubggjzqidmcj),
-- after db/account_profiles.sql.
-- 마이페이지 community: members see the profiles (nickname, photo, one-line intro) of people
-- enrolled in the same group. Each member can hide their own profile on 마이페이지.

alter table public.profiles add column if not exists show_to_classmates boolean not null default true;
comment on column public.profiles.show_to_classmates is 'Show nickname, photo and one-line intro to members of the same group; members switch it on 마이페이지.';
grant select (show_to_classmates), insert (show_to_classmates), update (show_to_classmates) on public.profiles to authenticated;

-- People in the caller's groups, without the caller. Only profile fields, never contact details.
create or replace function public.my_classmates()
returns table (user_id uuid, nickname text, avatar_url text, bio text, is_coach boolean)
language sql stable security definer set search_path = '' as $$
  with mine as (
    select e.season_id from public.pilot_enrollments e where e.student_id = (select auth.uid())
  ), people as (
    select distinct on (e.student_id) e.student_id as user_id, e.display_name
    from public.pilot_enrollments e join mine on mine.season_id = e.season_id
    where e.student_id <> (select auth.uid())
  )
  select pe.user_id,
         coalesce(nullif(btrim(p.nickname),''), pe.display_name),
         p.avatar_url, p.bio, p.coach_name is not null
  from people pe left join public.profiles p on p.user_id = pe.user_id
  where coalesce(p.show_to_classmates, true)
  order by p.avatar_url is null, 2
$$;
revoke all on function public.my_classmates() from public, anon;
grant execute on function public.my_classmates() to authenticated;
notify pgrst, 'reload schema';
