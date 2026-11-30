-- Let a coach stop a group that will not run (e.g. too few sign-ups).
-- Closes its recruitment today and removes the sessions that have not started yet,
-- so the group disappears from the class list and from 운영 > 다음 수업.
-- Past sessions and attendance stay. Paid orders are refunded by hand in 운영 > 결제.
-- Run once in the Supabase SQL editor. Safe to run again.

create or replace function public.pilot_cancel_season(p_season uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  removed integer;
  today date := (now() at time zone 'Asia/Seoul')::date;
begin
  if not exists (
    select 1 from public.pilot_seasons s
    join public.pilot_classes c on c.id = s.class_id
    where s.id = p_season and c.coach_id = (select auth.uid())
  ) then
    raise exception 'not allowed' using errcode = '42501';
  end if;

  update public.pilot_recruitment
     set opens_on = least(opens_on, today - 1),
         closes_on = today - 1
   where season_id = p_season;

  -- Only RSVPs can exist for sessions that have not started.
  delete from public.pilot_attendance a
   using public.pilot_sessions s
   where a.session_id = s.id and s.season_id = p_season and s.starts_at > now();

  delete from public.pilot_sessions
   where season_id = p_season and starts_at > now();
  get diagnostics removed = row_count;
  return removed;
end;
$$;

revoke all on function public.pilot_cancel_season(uuid) from public, anon;
grant execute on function public.pilot_cancel_season(uuid) to authenticated;
