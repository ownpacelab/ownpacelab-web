-- Review letters stored in the database, with access enforced on the server.
-- Run once in the Supabase SQL editor of project eaizxggeubggjzqidmcj, AFTER db/payments.sql.
-- Safe to run again.
--
-- Who can read a letter's body:
--   1. Anyone (even signed out): letters marked is_free_preview (the first 기본기 letter).
--   2. Members who took that course AND are active members right now.
--      courses: 'basics' = 호신복싱, 언남 복싱피트니스, 송파 내 페이스 복싱 (same 12-week curriculum)
--               'juns-corner' = 준코너
--      took the course  = enrolled in any season of that course (pilot_enrollments).
--      active member    = enrolled in any season whose last session is in the future
--                         or ended at most 30 days ago (or has no sessions yet).
--   3. Members with an active membership (4,900원/월; see db/payments.sql).
--   4. Coaches (anyone who owns a pilot_classes row).
-- Everyone can see the list (title, subtitle, course, issue number). Only the body is locked.

begin;

create schema if not exists letters_private;
revoke all on schema letters_private from public;
grant usage on schema letters_private to anon, authenticated;

-- 1. Letters ---------------------------------------------------------------

create table if not exists public.letters (
  slug text primary key check (slug ~ '^[a-z0-9-]{3,80}$'),
  course text not null check (course in ('basics','juns-corner')),
  issue_no integer not null check (issue_no between 1 and 999),
  week_no integer check (week_no between 1 and 52),
  title text not null check (char_length(title) between 1 and 150),
  subtitle text check (char_length(subtitle) <= 400),
  read_minutes integer check (read_minutes between 1 and 60),
  author text not null default '오운랩 코치' check (char_length(author) <= 40),
  status text not null default 'draft' check (status in ('draft','published')),
  published_at timestamptz,
  is_free_preview boolean not null default false,
  source text check (source in ('lesson-plan','notion-juns','manual')),
  source_ref text check (char_length(source_ref) <= 200),
  created_at timestamptz not null default now(),
  unique (course, issue_no)
);
comment on table public.letters is 'Review letter index. Public. Body lives in letter_contents and is locked by RLS.';

create table if not exists public.letter_contents (
  slug text primary key references public.letters(slug) on delete cascade on update cascade,
  body_md text not null check (char_length(body_md) <= 20000),
  drills jsonb not null default '[]'::jsonb check (jsonb_typeof(drills) = 'array'),
  videos jsonb not null default '[]'::jsonb check (jsonb_typeof(videos) = 'array')
);
comment on table public.letter_contents is 'Letter body (small Markdown subset), drills [{name,text}], videos [{label,url}]. Readable only when letters_private.can_read(slug).';

-- 2. Membership lives in db/payments.sql (public.memberships, public.orders). Run that file first.

-- 3. Access rules ------------------------------------------------------------

create or replace function letters_private.is_coach()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.pilot_classes c where c.coach_id = (select auth.uid()));
$$;

-- Course of a season: pilot_recruitment.track, else the class name.
create or replace function letters_private.season_course(p_season uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when r.track = 'basics' then 'basics'
    when r.track = 'intermediate' then 'juns-corner'
    when coalesce(r.title, c.name) ~* '(호신|피트니스|내 페이스)' then 'basics'
    when coalesce(r.title, c.name) ~* '(준코너|jun.?s corner)' then 'juns-corner'
  end
  from public.pilot_seasons s
  join public.pilot_classes c on c.id = s.class_id
  left join public.pilot_recruitment r on r.season_id = s.id
  where s.id = p_season;
$$;

create or replace function letters_private.is_active_member()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.pilot_enrollments e
    where e.student_id = (select auth.uid())
      and coalesce((select max(x.starts_at) from public.pilot_sessions x where x.season_id = e.season_id), now())
          >= now() - interval '30 days'
  );
$$;

create or replace function letters_private.took_course(p_course text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.pilot_enrollments e
    where e.student_id = (select auth.uid()) and letters_private.season_course(e.season_id) = p_course
  );
$$;

create or replace function letters_private.has_membership()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.memberships m
    where m.user_id = (select auth.uid()) and m.status = 'active' and m.current_period_end > now()
  );
$$;

create or replace function letters_private.can_read(p_slug text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.letters l
    where l.slug = p_slug and (
      (l.status = 'published' and l.is_free_preview)
      or letters_private.is_coach()
      or (l.status = 'published' and (select auth.uid()) is not null and (
        letters_private.has_membership()
        or (letters_private.took_course(l.course) and letters_private.is_active_member())
      ))
    )
  );
$$;

revoke all on all functions in schema letters_private from public;
grant execute on all functions in schema letters_private to anon, authenticated;

-- 4. Row level security -----------------------------------------------------

alter table public.letters enable row level security;
alter table public.letter_contents enable row level security;

revoke all on public.letters, public.letter_contents from anon, authenticated;
grant select on public.letters, public.letter_contents to anon, authenticated;
grant insert, update, delete on public.letters, public.letter_contents to authenticated;

drop policy if exists "Read published letters" on public.letters;
create policy "Read published letters" on public.letters for select to anon, authenticated
  using (status = 'published' or letters_private.is_coach());
drop policy if exists "Coaches write letters" on public.letters;
create policy "Coaches write letters" on public.letters for all to authenticated
  using (letters_private.is_coach()) with check (letters_private.is_coach());

drop policy if exists "Read unlocked letter bodies" on public.letter_contents;
create policy "Read unlocked letter bodies" on public.letter_contents for select to anon, authenticated
  using (letters_private.can_read(slug));
drop policy if exists "Coaches write letter bodies" on public.letter_contents;
create policy "Coaches write letter bodies" on public.letter_contents for all to authenticated
  using (letters_private.is_coach()) with check (letters_private.is_coach());

-- 5. RPCs -------------------------------------------------------------------

-- What the signed-in viewer can read, so the page can say why a letter is locked.
create or replace function public.letter_viewer()
returns table (signed_in boolean, active_member boolean, courses text[], membership_until timestamptz, pending_request boolean, is_coach boolean)
language sql stable security definer set search_path = '' as $$
  select (select auth.uid()) is not null,
    letters_private.is_active_member(),
    array(select c from unnest(array['basics','juns-corner']) c where letters_private.took_course(c)),
    (select m.current_period_end from public.memberships m
      where m.user_id = (select auth.uid()) and m.status = 'active' and m.current_period_end > now()),
    exists (select 1 from public.orders o where o.user_id = (select auth.uid()) and o.kind = 'membership'
      and o.status = 'pending' and o.expires_at > now()),
    letters_private.is_coach();
$$;

revoke all on function public.letter_viewer() from public;
grant execute on function public.letter_viewer() to anon, authenticated;

-- 6. Seed: the first letter that is already on the site (free preview) -----

insert into public.letters (slug, course, issue_no, week_no, title, subtitle, read_minutes, status, published_at, is_free_preview, source)
values ('straight-week-1', 'basics', 1, 1, '원투를 하고도 다시 움직일 수 있나요?',
  '한 걸음 옮긴 뒤에도 편하게 설 수 있으면, 원투를 하고도 다시 움직일 수 있어요. 이번 수업은 그 자세를 찾는 풋워크부터 시작했어요.',
  3, 'published', '2026-11-24 21:00+09', true, 'manual')
on conflict (slug) do nothing;

commit;
