begin;

create schema if not exists attendance_private;
revoke all on schema attendance_private from public;
grant usage on schema attendance_private to authenticated;

create table public.pilot_classes (
  id uuid primary key default gen_random_uuid(),
  organization_name text not null,
  name text not null,
  coach_id uuid not null references auth.users(id)
);

create table public.pilot_seasons (
  id uuid primary key default gen_random_uuid(),
  class_id uuid not null references public.pilot_classes(id),
  name text not null
);

create table public.pilot_enrollments (
  season_id uuid not null references public.pilot_seasons(id),
  student_id uuid not null references auth.users(id),
  display_name text not null,
  primary key (season_id, student_id)
);

create table public.pilot_sessions (
  id uuid primary key default gen_random_uuid(),
  season_id uuid not null references public.pilot_seasons(id),
  starts_at timestamptz not null,
  check_in_closes_at timestamptz not null,
  letter_path text,
  unique (season_id, starts_at),
  check (check_in_closes_at > starts_at)
);

create table public.pilot_attendance (
  session_id uuid not null references public.pilot_sessions(id),
  student_id uuid not null references auth.users(id),
  rsvp text check (rsvp in ('yes', 'no')),
  reason text check (reason is null or (rsvp is not distinct from 'no' and char_length(reason) <= 160)),
  status text check (status in ('present', 'absent')),
  checked_in_at timestamptz,
  corrected_at timestamptz,
  corrected_by uuid references auth.users(id),
  primary key (session_id, student_id)
);

create index on public.pilot_classes (coach_id);
create index on public.pilot_seasons (class_id);
create index on public.pilot_enrollments (student_id);
create index on public.pilot_attendance (student_id);

alter table public.pilot_classes enable row level security;
alter table public.pilot_seasons enable row level security;
alter table public.pilot_enrollments enable row level security;
alter table public.pilot_sessions enable row level security;
alter table public.pilot_attendance enable row level security;

revoke all on public.pilot_classes, public.pilot_seasons, public.pilot_enrollments,
  public.pilot_sessions, public.pilot_attendance from public, anon, authenticated;
grant select on public.pilot_classes, public.pilot_seasons, public.pilot_enrollments,
  public.pilot_sessions, public.pilot_attendance to authenticated;

create function attendance_private.is_coach(p_season uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.pilot_seasons s
    join public.pilot_classes c on c.id = s.class_id
    where s.id = p_season and c.coach_id = (select auth.uid())
  );
$$;

create function attendance_private.is_enrolled(p_season uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.pilot_enrollments e
    where e.season_id = p_season and e.student_id = (select auth.uid())
  );
$$;

revoke execute on function attendance_private.is_coach(uuid), attendance_private.is_enrolled(uuid)
  from public, anon, authenticated;
grant execute on function attendance_private.is_coach(uuid), attendance_private.is_enrolled(uuid)
  to authenticated;

create policy pilot_class_read on public.pilot_classes for select to authenticated
using (
  coach_id = (select auth.uid()) or exists (
    select 1 from public.pilot_seasons s
    where s.class_id = pilot_classes.id and attendance_private.is_enrolled(s.id)
  )
);

create policy pilot_season_read on public.pilot_seasons for select to authenticated
using (attendance_private.is_coach(id) or attendance_private.is_enrolled(id));

create policy pilot_enrollment_read on public.pilot_enrollments for select to authenticated
using (student_id = (select auth.uid()) or attendance_private.is_coach(season_id));

create policy pilot_session_read on public.pilot_sessions for select to authenticated
using (attendance_private.is_coach(season_id) or attendance_private.is_enrolled(season_id));

create policy pilot_attendance_read on public.pilot_attendance for select to authenticated
using (exists (
  select 1 from public.pilot_sessions s
  where s.id = pilot_attendance.session_id and (
    attendance_private.is_coach(s.season_id) or (
      pilot_attendance.student_id = (select auth.uid()) and attendance_private.is_enrolled(s.season_id)
    )
  )
));

create function public.pilot_save_rsvp(p_session uuid, p_plan text, p_reason text default null)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if p_plan is null or p_plan not in ('yes', 'no') then
    raise exception 'Invalid RSVP' using errcode = '22023';
  end if;
  insert into public.pilot_attendance (session_id, student_id, rsvp, reason)
  select s.id, auth.uid(), p_plan, case when p_plan = 'no' then nullif(trim(p_reason), '') end
  from public.pilot_sessions s
  where s.id = p_session and statement_timestamp() < s.starts_at
    and attendance_private.is_enrolled(s.season_id)
  on conflict (session_id, student_id) do update
  set rsvp = excluded.rsvp, reason = excluded.reason;
  if not found then
    raise exception 'RSVP unavailable' using errcode = '42501';
  end if;
end;
$$;

create function public.pilot_check_in(p_session uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.pilot_attendance (session_id, student_id, status, checked_in_at)
  select s.id, auth.uid(), 'present', statement_timestamp()
  from public.pilot_sessions s
  where s.id = p_session and statement_timestamp() >= s.starts_at
    and statement_timestamp() < s.check_in_closes_at
    and attendance_private.is_enrolled(s.season_id)
  on conflict (session_id, student_id) do update
  set status = 'present', checked_in_at = excluded.checked_in_at
  where pilot_attendance.status is null;
  if not found and not exists (
    select 1 from public.pilot_attendance a
    join public.pilot_sessions s on s.id = a.session_id
    where a.session_id = p_session and a.student_id = auth.uid()
      and a.status = 'present' and attendance_private.is_enrolled(s.season_id)
  ) then
    raise exception 'Check-in unavailable' using errcode = '42501';
  end if;
end;
$$;

create function public.pilot_correct_attendance(p_session uuid, p_student uuid, p_status text)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if p_status is null or p_status not in ('present', 'absent') then
    raise exception 'Invalid attendance status' using errcode = '22023';
  end if;
  insert into public.pilot_attendance (session_id, student_id, status, corrected_at, corrected_by)
  select s.id, e.student_id, p_status, statement_timestamp(), auth.uid()
  from public.pilot_sessions s
  join public.pilot_enrollments e on e.season_id = s.season_id and e.student_id = p_student
  where s.id = p_session and statement_timestamp() >= s.starts_at and attendance_private.is_coach(s.season_id)
  on conflict (session_id, student_id) do update
  set status = excluded.status, corrected_at = excluded.corrected_at, corrected_by = excluded.corrected_by;
  if not found then
    raise exception 'Correction unavailable' using errcode = '42501';
  end if;
end;
$$;

revoke execute on function public.pilot_save_rsvp(uuid, text, text),
  public.pilot_check_in(uuid), public.pilot_correct_attendance(uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function public.pilot_save_rsvp(uuid, text, text),
  public.pilot_check_in(uuid), public.pilot_correct_attendance(uuid, uuid, text)
  to authenticated;

commit;
