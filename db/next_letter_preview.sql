-- 내 수업 예고 한 줄. Run once in the Supabase SQL editor (after db/letters_schedule.sql).
-- Safe to run again.
--
-- For an upcoming session the caller is enrolled in, returns only the title of the letter
-- that session will open (n-th session of the season -> letter n of its course). No body,
-- no subtitle, and nothing for past sessions or other people's seasons. Drafts never show.
-- Scheduled letters show their title here only, as a preview of the next class.

begin;

create or replace function public.next_letter_preview(p_session uuid)
returns text language sql stable security definer set search_path = '' as $$
  select l.title
  from public.pilot_sessions s
  join public.pilot_enrollments e on e.season_id = s.season_id and e.student_id = (select auth.uid())
  join public.letters l
    on l.course = letters_private.season_course(s.season_id)
   and l.status = 'published'
   and coalesce(l.week_no, l.issue_no) = (
     select count(*) from public.pilot_sessions x
     where x.season_id = s.season_id and x.starts_at <= s.starts_at)
  where s.id = p_session and s.starts_at > now()
  limit 1;
$$;

revoke all on function public.next_letter_preview(uuid) from public;
grant execute on function public.next_letter_preview(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
