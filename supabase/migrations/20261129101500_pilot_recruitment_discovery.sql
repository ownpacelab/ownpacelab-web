alter table public.pilot_recruitment
  add column if not exists track text check (track in ('basics','intermediate','other')),
  add column if not exists audience text check (char_length(audience) <= 100),
  add column if not exists application_label text check (char_length(application_label) <= 60),
  add column if not exists weekly_days integer[];

create or replace function public.pilot_recruitment_schedule()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  select schedule_weekdays into new.weekly_days
    from public.pilot_seasons where id = new.season_id;
  if new.weekly_days is null then
    select array_agg(weekday order by weekday) into new.weekly_days
    from (
      select extract(isodow from starts_at at time zone 'Asia/Seoul')::integer as weekday
      from public.pilot_sessions
      where season_id = new.season_id
        and (starts_at at time zone 'Asia/Seoul')::time = (new.first_session at time zone 'Asia/Seoul')::time
      group by 1 having count(*) >= 2
    ) repeated_days;
  end if;
  return new;
end;
$$;
drop trigger if exists pilot_recruitment_schedule on public.pilot_recruitment;
create trigger pilot_recruitment_schedule before insert or update on public.pilot_recruitment
for each row execute function public.pilot_recruitment_schedule();
update public.pilot_recruitment
set track = case
  when title ilike '%호신복싱%' or title ilike '%호신 복싱%' then 'basics'
  when title ilike '%준코너%' or title ilike '%준 코너%' then 'intermediate'
  else null end
where track is null;