begin;

create or replace function public.my_classmates()
returns table (user_id uuid, nickname text, avatar_url text, bio text, is_coach boolean)
language sql stable security definer set search_path = '' as $$
  with mine as (
    select e.season_id from public.pilot_enrollments e where e.student_id = (select auth.uid())
  ), people as (
    select distinct e.student_id as user_id
    from public.pilot_enrollments e join mine on mine.season_id = e.season_id
    where e.student_id <> (select auth.uid())
  )
  select pe.user_id,
         coalesce(nullif(btrim(p.nickname),''), '오운랩 회원'),
         p.avatar_url, p.bio, p.coach_name is not null
  from people pe left join public.profiles p on p.user_id = pe.user_id
  where coalesce(p.show_to_classmates, true)
  order by p.avatar_url is null, 2
$$;
revoke all on function public.my_classmates() from public, anon;
grant execute on function public.my_classmates() to authenticated;

notify pgrst, 'reload schema';
commit;
