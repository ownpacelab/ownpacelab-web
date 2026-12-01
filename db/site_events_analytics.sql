-- Anonymous funnel events for the operations dashboard (no personal data).
-- Run once in the Supabase SQL editor of project eaizxggeubggjzqidmcj.
create table if not exists public.site_events (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  event text not null check (event in ('page_view','class_card_click','apply_click','trial_click','waitlist_submit','letter_view','timer_start','kakao_click')),
  page text check (char_length(page) <= 40),
  target text check (char_length(target) <= 120),
  session_id uuid,
  utm_source text check (char_length(utm_source) <= 60),
  utm_medium text check (char_length(utm_medium) <= 60),
  utm_campaign text check (char_length(utm_campaign) <= 80),
  referrer_host text check (char_length(referrer_host) <= 120)
);
comment on table public.site_events is 'Anonymous funnel events from the public site. No personal data. Raw rows older than 180 days are rolled up into site_events_weekly.';
create index if not exists site_events_created_at_idx on public.site_events (created_at);
alter table public.site_events enable row level security;

create table if not exists public.site_events_weekly (
  week date not null,
  event text not null,
  page text not null default '',
  utm_source text not null default '',
  events bigint not null,
  sessions bigint not null,
  primary key (week, event, page, utm_source)
);
alter table public.site_events_weekly enable row level security;

-- Anyone can append an event; only coaches can read raw rows.
revoke all on public.site_events from anon, authenticated;
grant insert (event, page, target, session_id, utm_source, utm_medium, utm_campaign, referrer_host) on public.site_events to anon, authenticated;
drop policy if exists "Anyone can record a site event" on public.site_events;
create policy "Anyone can record a site event" on public.site_events for insert to anon, authenticated with check (created_at > now() - interval '1 minute');
drop policy if exists "Coaches read site events" on public.site_events;
create policy "Coaches read site events" on public.site_events for select to authenticated
  using (exists (select 1 from public.pilot_classes c where c.coach_id = (select auth.uid())));
grant select on public.site_events to authenticated;
revoke all on public.site_events_weekly from anon, authenticated;

-- Summaries for the operations screen.
create or replace function public.site_event_summary(p_days integer default 7)
returns table (event text, events bigint, sessions bigint)
language sql stable security invoker set search_path = public as $$
  select e.event, count(*), count(distinct e.session_id)
  from public.site_events e
  where e.created_at >= now() - make_interval(days => least(greatest(p_days,1),90))
  group by e.event
$$;
create or replace function public.site_event_sources(p_days integer default 7)
returns table (source text, sessions bigint, applies bigint)
language sql stable security invoker set search_path = public as $$
  select coalesce(nullif(e.utm_source,''), nullif(e.referrer_host,''), '직접 방문') as source,
         count(distinct e.session_id),
         count(distinct e.session_id) filter (where e.event in ('apply_click','trial_click'))
  from public.site_events e
  where e.created_at >= now() - make_interval(days => least(greatest(p_days,1),90))
  group by 1 order by 2 desc limit 8
$$;
revoke all on function public.site_event_summary(integer), public.site_event_sources(integer) from public, anon;
grant execute on function public.site_event_summary(integer), public.site_event_sources(integer) to authenticated;

-- Retention: roll raw events older than 180 days into weekly totals, then delete them.
create or replace function public.site_events_rollup()
returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.site_events_weekly (week, event, page, utm_source, events, sessions)
  select date_trunc('week', created_at)::date, event, coalesce(page,''), coalesce(utm_source,''), count(*), count(distinct session_id)
  from public.site_events where created_at < now() - interval '180 days'
  group by 1,2,3,4
  on conflict (week, event, page, utm_source) do update
    set events = site_events_weekly.events + excluded.events, sessions = site_events_weekly.sessions + excluded.sessions;
  delete from public.site_events where created_at < now() - interval '180 days';
end $$;
revoke all on function public.site_events_rollup() from public, anon, authenticated;
