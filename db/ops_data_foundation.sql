-- 운영 데이터 기반 정리 (2026-11-30)
-- Run once in the Supabase SQL editor. Safe to run again.
--
-- 1. When things happened: created_at on classes, groups and sign-ups.
-- 2. Sign-up history: a refunded or removed sign-up is copied to a log before it is deleted.
-- 3. Payment records survive account deletion (the law asks for 5 years); the order keeps
--    the depositor name and amount, only the account link becomes empty.
-- 4. Account deletion works: sign-ups and attendance go with the account, as the privacy policy says.
-- 5. Operator memo per member (operators only).
-- 6. Waitlist: when an operator contacted the person.
-- 7. Retention job that keeps the privacy-policy promises, run daily by pg_cron.

-- 1. created_at ------------------------------------------------------------
alter table public.pilot_classes     add column if not exists created_at timestamptz not null default now();
alter table public.pilot_seasons     add column if not exists created_at timestamptz not null default now();
alter table public.pilot_enrollments add column if not exists created_at timestamptz not null default now();

-- Best guess for sign-ups that already exist: the paid order's time, else the first attendance.
update public.pilot_enrollments e
   set created_at = coalesce(
     (select min(o.paid_at) from public.orders o where o.season_id = e.season_id and o.user_id = e.student_id and o.status = 'paid'),
     (select min(a.checked_in_at) from public.pilot_attendance a join public.pilot_sessions s on s.id = a.session_id
       where s.season_id = e.season_id and a.student_id = e.student_id),
     e.created_at)
 where e.created_at > now() - interval '1 hour';

-- 2. Sign-up history --------------------------------------------------------
create schema if not exists ops_private;
revoke all on schema ops_private from public, anon, authenticated;

create table if not exists ops_private.enrollment_log (
  id bigint generated always as identity primary key,
  season_id uuid not null,
  student_id uuid,
  display_name text not null,
  enrolled_at timestamptz,
  removed_at timestamptz not null default now(),
  removed_by uuid
);

create or replace function ops_private.log_enrollment_removal()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into ops_private.enrollment_log (season_id, student_id, display_name, enrolled_at, removed_by)
  values (old.season_id, old.student_id, old.display_name, old.created_at, (select auth.uid()));
  return old;
end;
$$;

drop trigger if exists log_enrollment_removal on public.pilot_enrollments;
create trigger log_enrollment_removal after delete on public.pilot_enrollments
  for each row execute function ops_private.log_enrollment_removal();

-- 3. Keep payment records when an account is deleted ------------------------
alter table public.orders alter column user_id drop not null;
alter table public.orders drop constraint if exists orders_user_id_fkey;
alter table public.orders add constraint orders_user_id_fkey
  foreign key (user_id) references auth.users(id) on delete set null;

-- 4. Account deletion takes sign-ups and attendance with it -----------------
alter table public.pilot_enrollments drop constraint if exists pilot_enrollments_student_id_fkey;
alter table public.pilot_enrollments add constraint pilot_enrollments_student_id_fkey
  foreign key (student_id) references auth.users(id) on delete cascade;
alter table public.pilot_attendance drop constraint if exists pilot_attendance_student_id_fkey;
alter table public.pilot_attendance add constraint pilot_attendance_student_id_fkey
  foreign key (student_id) references auth.users(id) on delete cascade;
alter table public.pilot_attendance drop constraint if exists pilot_attendance_corrected_by_fkey;
alter table public.pilot_attendance add constraint pilot_attendance_corrected_by_fkey
  foreign key (corrected_by) references auth.users(id) on delete set null;

-- 5. Operator memo ----------------------------------------------------------
create table if not exists public.member_notes (
  id bigint generated always as identity primary key,
  member_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 1000),
  created_by uuid references auth.users(id) on delete set null default (select auth.uid()),
  created_at timestamptz not null default now()
);
create index if not exists member_notes_member_idx on public.member_notes (member_id, created_at desc);
alter table public.member_notes enable row level security;

drop policy if exists "operators read notes" on public.member_notes;
drop policy if exists "operators write notes" on public.member_notes;
drop policy if exists "authors delete notes" on public.member_notes;
create policy "operators read notes" on public.member_notes for select to authenticated
  using ((select admin_private.is_operator()));
create policy "operators write notes" on public.member_notes for insert to authenticated
  with check ((select admin_private.is_operator()) and created_by = (select auth.uid()));
create policy "authors delete notes" on public.member_notes for delete to authenticated
  using ((select admin_private.is_operator()) and created_by = (select auth.uid()));
revoke all on public.member_notes from anon;
grant select, insert, delete on public.member_notes to authenticated;

-- 6. Waitlist contact -------------------------------------------------------
alter table public.class_waitlist add column if not exists contacted_at timestamptz;

-- 7. Retention ---------------------------------------------------------------
-- A member's classes "end" at the last session of their latest group.
create or replace function ops_private.run_retention()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  cutoff timestamptz := now() - interval '1 year';
  n_details integer; n_attendance integer; n_waitlist integer; n_log integer;
begin
  -- Member details: 1 year after the last class ended (or 1 year after consent with no class).
  with last_class as (
    select e.student_id, max(s.starts_at) last_at
      from public.pilot_enrollments e join public.pilot_sessions s on s.season_id = e.season_id
     group by e.student_id)
  delete from public.member_details d
   where d.consented_at < cutoff
     and coalesce((select l.last_at from last_class l where l.student_id = d.user_id), d.consented_at) < cutoff;
  get diagnostics n_details = row_count;

  -- Attendance: kept with the class record, removed 1 year after that member's last class.
  with last_class as (
    select a.student_id, max(s.starts_at) last_at
      from public.pilot_attendance a join public.pilot_sessions s on s.id = a.session_id
     group by a.student_id)
  delete from public.pilot_attendance a
   using last_class l
   where l.student_id = a.student_id and l.last_at < cutoff;
  get diagnostics n_attendance = row_count;

  delete from public.class_waitlist where created_at < cutoff;
  get diagnostics n_waitlist = row_count;

  delete from ops_private.enrollment_log where removed_at < cutoff;
  get diagnostics n_log = row_count;

  perform public.site_events_rollup();

  return jsonb_build_object('member_details', n_details, 'attendance', n_attendance,
                            'waitlist', n_waitlist, 'enrollment_log', n_log);
end;
$$;
revoke all on function ops_private.run_retention() from public, anon, authenticated;

-- Daily at 04:00 KST (19:00 UTC). pg_cron must be on: Database > Extensions > pg_cron.
create extension if not exists pg_cron;
select cron.unschedule('ops-retention') where exists (select 1 from cron.job where jobname = 'ops-retention');
select cron.schedule('ops-retention', '0 19 * * *', 'select ops_private.run_retention()');
