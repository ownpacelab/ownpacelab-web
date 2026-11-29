create table public.pilot_recruitment (
  season_id uuid primary key references public.pilot_seasons(id) on delete cascade,
  title text not null check (char_length(title) between 1 and 150),
  venue text not null check (char_length(venue) between 1 and 80),
  first_session timestamptz not null,
  opens_on date not null,
  closes_on date not null check (closes_on >= opens_on),
  application_url text not null check (char_length(application_url) <= 1000 and application_url ~ '^https://[^[:space:]]+$')
);
alter table public.pilot_recruitment enable row level security;
revoke all on public.pilot_recruitment from public, anon, authenticated;
grant select on public.pilot_recruitment to anon, authenticated;
grant insert, update on public.pilot_recruitment to authenticated;

create policy "Read open recruitment"
  on public.pilot_recruitment for select to anon, authenticated
  using ((statement_timestamp() at time zone 'Asia/Seoul')::date between opens_on and closes_on);

create policy "Instructors manage recruitment for their seasons"
  on public.pilot_recruitment for all to authenticated
  using (exists (
    select from public.pilot_seasons s
    join public.pilot_classes c on c.id = s.class_id
    where s.id = season_id and c.coach_id = (select auth.uid())
  ))
  with check (exists (
    select from public.pilot_seasons s
    join public.pilot_classes c on c.id = s.class_id
    where s.id = season_id and c.coach_id = (select auth.uid())
  ));
