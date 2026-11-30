-- Let a coach stop a group that will not run (e.g. too few sign-ups), and keep it on record.
-- The group is marked 진행 안 함 (canceled_at) and its recruitment closes today.
-- Nothing is deleted: sessions, sign-ups, attendance and orders stay for the record.
-- The site hides canceled groups from the class list and from 운영 > 오늘 수업.
-- Paid orders are refunded by hand in 운영 > 결제.
-- Run once in the Supabase SQL editor. Safe to run again (replaces the earlier version that deleted sessions).

alter table public.pilot_seasons add column if not exists canceled_at timestamptz;

create or replace function public.pilot_cancel_season(p_season uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  today date := (now() at time zone 'Asia/Seoul')::date;
  upcoming integer;
begin
  if not exists (
    select 1 from public.pilot_seasons s
    join public.pilot_classes c on c.id = s.class_id
    where s.id = p_season and c.coach_id = (select auth.uid())
  ) then
    raise exception 'not allowed' using errcode = '42501';
  end if;

  update public.pilot_seasons set canceled_at = coalesce(canceled_at, now()) where id = p_season;

  update public.pilot_recruitment
     set opens_on = least(opens_on, today - 1),
         closes_on = today - 1
   where season_id = p_season;

  select count(*) into upcoming from public.pilot_sessions
   where season_id = p_season and starts_at > now();
  return upcoming;
end;
$$;

-- Undo: run the group again (recruitment stays closed until it is saved again).
create or replace function public.pilot_restore_season(p_season uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.pilot_seasons s
    join public.pilot_classes c on c.id = s.class_id
    where s.id = p_season and c.coach_id = (select auth.uid())
  ) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  update public.pilot_seasons set canceled_at = null where id = p_season;
end;
$$;

revoke all on function public.pilot_cancel_season(uuid) from public, anon;
revoke all on function public.pilot_restore_season(uuid) from public, anon;
grant execute on function public.pilot_cancel_season(uuid) to authenticated;
grant execute on function public.pilot_restore_season(uuid) to authenticated;
