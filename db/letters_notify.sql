-- Kakao 알림톡 when a review letter opens.
-- Run after letters_schedule.sql. Safe to run again.
-- Who gets it: members who asked for letter alerts (member_details.letter_notify_at, see
-- letters_notify_consent.sql) and can read the letter when it opens, minus coaches:
--   members with an active 4,900 membership, and
--   class takers who are active (class within 30 days) and have had that lesson.
-- Only letters that opened in the last 24 hours are picked up, so turning this on never
-- messages people about old letters. Each person gets one message per letter (log below).
begin;

alter table public.member_details add column if not exists letter_notify_at timestamptz;

create table if not exists letters_private.letter_notifications (
  slug text not null references public.letters(slug) on delete cascade on update cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'sending' check (status in ('sending','sent','failed','skipped')),
  error text check (char_length(error) <= 300),
  created_at timestamptz not null default now(),
  primary key (slug, user_id)
);
alter table letters_private.letter_notifications enable row level security;
revoke all on letters_private.letter_notifications from public, anon, authenticated;

-- People who asked not to get letter alerts (by Kakao channel). Add with:
--   insert into letters_private.letter_notify_optout (user_id) values ('<uuid>');
create table if not exists letters_private.letter_notify_optout (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table letters_private.letter_notify_optout enable row level security;
revoke all on letters_private.letter_notify_optout from public, anon, authenticated;

-- Lessons a given person has had in a course (lessons_had() is the same for the signed-in user).
create or replace function letters_private.lessons_had_by(p_user uuid, p_course text)
returns integer language sql stable security definer set search_path = '' as $$
  select coalesce(max((select count(*) from public.pilot_sessions x
                       where x.season_id = e.season_id and x.starts_at <= now())), 0)::integer
  from public.pilot_enrollments e
  where e.student_id = p_user and letters_private.season_course(e.season_id) = p_course;
$$;

create or replace function letters_private.is_active_member_by(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.pilot_enrollments e
    where e.student_id = p_user
      and coalesce((select max(x.starts_at) from public.pilot_sessions x where x.season_id = e.season_id), now())
          >= now() - interval '30 days'
  );
$$;

-- Messages owed right now: one row per (letter, person) not yet in the log.
-- Called only by the letter-notify Edge Function with the service role.
create or replace function public.letter_notify_due()
returns table (slug text, user_id uuid, name text, phone text, course text, title text)
language sql stable security definer set search_path = '' as $$
  with live as (
    select l.* from public.letters l
    where letters_private.is_live(l.status, l.published_at)
      and l.published_at > now() - interval '24 hours'
  ), people as (
    select d.user_id, d.phone from public.member_details d
    where d.letter_notify_at is not null
      and not exists (select 1 from public.pilot_classes c where c.coach_id = d.user_id)
      and not exists (select 1 from letters_private.letter_notify_optout o where o.user_id = d.user_id)
  )
  select l.slug, p.user_id,
         coalesce(nullif(btrim(pr.nickname), ''),
                  (select e.display_name from public.pilot_enrollments e where e.student_id = p.user_id limit 1), '회원'),
         p.phone,
         case l.course when 'basics' then '기본기' else '준코너' end,
         l.title
  from live l
  cross join people p
  left join public.profiles pr on pr.user_id = p.user_id
  where not exists (select 1 from letters_private.letter_notifications n
                    where n.slug = l.slug and n.user_id = p.user_id)
    and (
      exists (select 1 from public.memberships m
              where m.user_id = p.user_id and m.status = 'active' and m.current_period_end > now())
      or (letters_private.is_active_member_by(p.user_id)
          and coalesce(l.week_no, l.issue_no) <= letters_private.lessons_had_by(p.user_id, l.course))
    )
  order by l.published_at, p.user_id;
$$;

-- Claim before sending, so a retry or a second run never sends twice. Returns who was claimed.
create or replace function public.letter_notify_claim(p_slug text, p_users uuid[])
returns setof uuid language sql volatile security definer set search_path = '' as $$
  insert into letters_private.letter_notifications (slug, user_id)
  select p_slug, u from unnest(p_users) u
  on conflict (slug, user_id) do nothing
  returning user_id;
$$;

create or replace function public.letter_notify_done(p_slug text, p_users uuid[], p_status text, p_error text default null)
returns void language sql volatile security definer set search_path = '' as $$
  update letters_private.letter_notifications
  set status = p_status, error = left(p_error, 300)
  where slug = p_slug and user_id = any(p_users) and status = 'sending';
$$;

revoke all on function letters_private.lessons_had_by(uuid, text), letters_private.is_active_member_by(uuid),
  public.letter_notify_due(), public.letter_notify_claim(text, uuid[]),
  public.letter_notify_done(text, uuid[], text, text) from public, anon, authenticated;
grant execute on function public.letter_notify_due(), public.letter_notify_claim(text, uuid[]),
  public.letter_notify_done(text, uuid[], text, text) to service_role;
grant usage on schema letters_private to service_role;
grant execute on function letters_private.lessons_had_by(uuid, text), letters_private.is_active_member_by(uuid) to service_role;

notify pgrst, 'reload schema';
commit;
