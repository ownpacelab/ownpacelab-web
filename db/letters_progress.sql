-- Class takers read only the letters of lessons they have had. Run once in the Supabase
-- SQL editor (after db/letters_access.sql). Safe to run again.
--
-- Rule: in each season you are enrolled in, every session that has started opens one letter
-- of that course: the 1st session opens letter 1, the 2nd opens letter 2, and so on
-- (기본기: week_no, 준코너: issue_no). You must still be an active member
-- (last session of a season at most 30 days ago). Membership and coaches still read everything.

begin;

create or replace function letters_private.lessons_had(p_course text)
returns integer language sql stable security definer set search_path = '' as $$
  select coalesce(max((select count(*) from public.pilot_sessions x
                       where x.season_id = e.season_id and x.starts_at <= now())), 0)::integer
  from public.pilot_enrollments e
  where e.student_id = (select auth.uid()) and letters_private.season_course(e.season_id) = p_course;
$$;

create or replace function letters_private.can_read(p_slug text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.letters l
    where l.slug = p_slug and (
      (l.status = 'published' and l.is_free_preview)
      or letters_private.is_coach()
      or (l.status = 'published' and (select auth.uid()) is not null and (
        letters_private.has_membership()
        or (letters_private.is_active_member()
            and coalesce(l.week_no, l.issue_no) <= letters_private.lessons_had(l.course))
      ))
    )
  );
$$;

-- Slugs the viewer can open right now, so the list labels match the server exactly.
create or replace function public.readable_letters()
returns setof text language sql stable security definer set search_path = '' as $$
  select l.slug from public.letters l where letters_private.can_read(l.slug);
$$;

revoke all on function letters_private.lessons_had(text), public.readable_letters() from public;
grant execute on function letters_private.lessons_had(text) to anon, authenticated;
grant execute on function public.readable_letters() to anon, authenticated;

notify pgrst, 'reload schema';
commit;
