create table public.class_waitlist (
  member_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  program text not null check (program in ('self-defense', 'juns-corner')),
  region text not null check (char_length(btrim(region)) between 1 and 80),
  time_preference text not null check (char_length(btrim(time_preference)) between 1 and 120),
  display_name text not null check (char_length(btrim(display_name)) between 1 and 100),
  created_at timestamptz not null default now(),
  primary key (member_id, program)
);

create index class_waitlist_program_created_idx on public.class_waitlist(program, created_at desc);
alter table public.class_waitlist enable row level security;
revoke all on public.class_waitlist from public, anon, authenticated;
grant select on public.class_waitlist to authenticated;
grant insert (program, region, time_preference, display_name),
      update (program, region, time_preference, display_name)
on public.class_waitlist to authenticated;

create policy "Members read their requests" on public.class_waitlist
  for select to authenticated using (member_id = (select auth.uid()));

create policy "Kakao members submit their requests" on public.class_waitlist
  for insert to authenticated with check (
    member_id = (select auth.uid())
    and (select coalesce((auth.jwt() -> 'app_metadata' -> 'providers') ? 'kakao',
                         auth.jwt() -> 'app_metadata' ->> 'provider' = 'kakao', false))
  );

create policy "Kakao members edit their requests" on public.class_waitlist
  for update to authenticated using (member_id = (select auth.uid()))
  with check (
    member_id = (select auth.uid())
    and (select coalesce((auth.jwt() -> 'app_metadata' -> 'providers') ? 'kakao',
                         auth.jwt() -> 'app_metadata' ->> 'provider' = 'kakao', false))
  );

create policy "Own Pace coaches read requests" on public.class_waitlist
  for select to authenticated using (
    exists (
      select 1 from public.pilot_classes c
      where c.coach_id = (select auth.uid())
        and (regexp_replace(c.name, '[[:space:]]+', '', 'g') like '호신복싱%'
             or regexp_replace(c.name, '[[:space:]]+', '', 'g') like '준코너%')
    )
  );
