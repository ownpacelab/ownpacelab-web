alter table public.pilot_recruitment alter column closes_on drop not null;
alter policy "Read open recruitment" on public.pilot_recruitment
using ((statement_timestamp() at time zone 'Asia/Seoul')::date >= opens_on
  and (closes_on is null or (statement_timestamp() at time zone 'Asia/Seoul')::date <= closes_on));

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
  where s.id=p_session and statement_timestamp()>=s.starts_at and attendance_private.is_coach(s.season_id)
  on conflict (session_id,student_id) do update
  set status=excluded.status,corrected_at=excluded.corrected_at,corrected_by=excluded.corrected_by;
  if not found then raise exception 'Correction unavailable' using errcode='42501'; end if;
end;
$$;

create or replace function public.pilot_reschedule_session(p_session uuid,p_starts_at timestamptz)
returns void language plpgsql security definer set search_path='' as $$
declare affected_season uuid;
begin
  if auth.uid() is null or p_starts_at is null or p_starts_at <= statement_timestamp() then
    raise exception 'Choose a future time' using errcode='22023';
  end if;
  update public.pilot_sessions
  set starts_at=p_starts_at,check_in_closes_at=p_starts_at+interval '15 minutes'
  where id=p_session and starts_at>statement_timestamp() and attendance_private.is_coach(season_id)
  returning season_id into affected_season;
  if not found then raise exception 'Schedule change unavailable' using errcode='42501'; end if;
  update public.pilot_recruitment
  set first_session=(select min(starts_at) from public.pilot_sessions where season_id=affected_season)
  where season_id=affected_season;
end;
$$;
revoke all on function public.pilot_reschedule_session(uuid,timestamptz) from public,anon;
grant execute on function public.pilot_reschedule_session(uuid,timestamptz) to authenticated;