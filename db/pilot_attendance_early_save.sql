-- Let the coach save attendance from 30 minutes before class starts.
-- Same function as 20261129111500_pilot_schedule_edits_and_evergreen_recruitment.sql,
-- with only the time check changed from "starts_at" to "starts_at - 30 minutes".
-- Student self check-in (pilot_check_in) is unchanged: it still opens at starts_at.
create or replace function public.pilot_correct_attendance(p_session uuid,p_student uuid,p_status text)
returns void language plpgsql security definer set search_path='' as $$
begin
  if p_status is null or p_status not in ('present','absent','unknown') then
    raise exception 'Invalid attendance status' using errcode='22023';
  end if;
  insert into public.pilot_attendance(session_id,student_id,status,corrected_at,corrected_by)
  select s.id,e.student_id,nullif(p_status,'unknown'),statement_timestamp(),auth.uid()
  from public.pilot_sessions s
  join public.pilot_enrollments e on e.season_id=s.season_id and e.student_id=p_student
  where s.id=p_session
    and statement_timestamp() >= s.starts_at - interval '30 minutes'
    and attendance_private.is_coach(s.season_id)
  on conflict (session_id,student_id) do update
  set status=excluded.status,corrected_at=excluded.corrected_at,corrected_by=excluded.corrected_by;
  if not found then raise exception 'Correction unavailable' using errcode='42501'; end if;
end;
$$;
