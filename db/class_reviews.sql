-- 수업 후기 (class reviews). Run once in the Supabase SQL editor (eaizxggeubggjzqidmcj). Safe to run again.
--
-- When: stage 'first' after the first class (a paid trial whose class has passed, or the first
-- attendance of an enrolled member); stage 'fourth' after four attended classes in the group.
-- What: a 1-5 rating and one line, plus a separate opt-in to show it on the class page.
-- Shown publicly only when the member opted in AND an operator set it to 'shown'.

create table if not exists public.class_reviews (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  season_id uuid not null references public.pilot_seasons(id) on delete cascade,
  stage text not null check (stage in ('first','fourth')),
  rating smallint not null check (rating between 1 and 5),
  body text not null check (char_length(body) between 1 and 300),
  share_ok boolean not null default false,
  status text not null default 'new' check (status in ('new','shown','hidden')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, season_id, stage)
);
alter table public.class_reviews enable row level security;
-- No direct table access: everything goes through the functions below.
revoke all on public.class_reviews from anon, authenticated;

-- Which reviews this member can write now (one row per group: the latest stage reached), with
-- what they already wrote for it.
create or replace function public.my_review_prompts()
returns table (season_id uuid, title text, stage text, rating smallint, body text, share_ok boolean)
language sql stable security definer set search_path = '' as $$
  with reached as (
    select s.id as season_id,
      (select count(*) from public.pilot_attendance a join public.pilot_sessions x on x.id = a.session_id
        where x.season_id = s.id and a.student_id = auth.uid() and a.status = 'present') as attended,
      exists (select from public.orders o where o.user_id = auth.uid() and o.season_id = s.id and o.is_trial and o.status = 'paid'
        and exists (select from public.pilot_sessions x where x.season_id = s.id
          and x.starts_at > o.created_at - interval '1 day' and x.starts_at < now() - interval '40 minutes')) as trial_done
    from public.pilot_seasons s
    where exists (select from public.pilot_enrollments e where e.season_id = s.id and e.student_id = auth.uid())
       or exists (select from public.orders o where o.user_id = auth.uid() and o.season_id = s.id and o.is_trial and o.status = 'paid')
  ), staged as (
    select season_id, case when attended >= 4 then 'fourth' when attended >= 1 or trial_done then 'first' end as stage
    from reached
  )
  select st.season_id, coalesce(r.title, c.name), st.stage, v.rating, v.body, v.share_ok
  from staged st
  join public.pilot_seasons s on s.id = st.season_id
  join public.pilot_classes c on c.id = s.class_id
  left join public.pilot_recruitment r on r.season_id = st.season_id
  left join public.class_reviews v on v.user_id = auth.uid() and v.season_id = st.season_id and v.stage = st.stage
  where st.stage is not null and auth.uid() is not null
$$;
revoke all on function public.my_review_prompts() from public, anon;
grant execute on function public.my_review_prompts() to authenticated;

-- Save or edit a review. An edited text goes back to 'new' so the operator sees it again.
create or replace function public.save_class_review(p_season uuid, p_stage text, p_rating integer, p_body text, p_share boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if not exists (select from public.my_review_prompts() m where m.season_id = p_season and m.stage = p_stage) then
    raise exception 'Review not open yet' using errcode = '22023';
  end if;
  insert into public.class_reviews as v (user_id, season_id, stage, rating, body, share_ok)
  values (auth.uid(), p_season, p_stage, p_rating, btrim(p_body), coalesce(p_share,false))
  on conflict (user_id, season_id, stage) do update set rating = excluded.rating, body = excluded.body,
    share_ok = excluded.share_ok, updated_at = now(),
    status = case when v.body = excluded.body and v.share_ok = excluded.share_ok then v.status else 'new' end;
end;
$$;
revoke all on function public.save_class_review(uuid, text, integer, text, boolean) from public, anon;
grant execute on function public.save_class_review(uuid, text, integer, text, boolean) to authenticated;

-- Operators and coaches: every review, newest first.
create or replace function public.ops_class_reviews()
returns table (id bigint, created_at timestamptz, title text, stage text, rating smallint, body text,
  share_ok boolean, status text, nickname text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (admin_private.is_operator() or exists (select from public.pilot_classes c where c.coach_id = auth.uid())) then
    raise exception 'Operator access required' using errcode = '42501';
  end if;
  return query
  select v.id, v.created_at, coalesce(r.title, c.name), v.stage, v.rating, v.body, v.share_ok, v.status,
    coalesce(nullif(p.nickname,''), '오운랩 회원')
  from public.class_reviews v
  join public.pilot_seasons s on s.id = v.season_id
  join public.pilot_classes c on c.id = s.class_id
  left join public.pilot_recruitment r on r.season_id = v.season_id
  left join public.profiles p on p.user_id = v.user_id
  order by v.created_at desc;
end;
$$;
revoke all on function public.ops_class_reviews() from public, anon;
grant execute on function public.ops_class_reviews() to authenticated;

-- Operators only: show or hide. A review the member did not agree to share can never be shown.
create or replace function public.ops_set_review_status(p_id bigint, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not admin_private.is_operator() then raise exception 'Operator access required' using errcode = '42501'; end if;
  if p_status not in ('shown','hidden') then raise exception 'Bad status' using errcode = '22023'; end if;
  update public.class_reviews set status = p_status
  where id = p_id and (p_status = 'hidden' or share_ok);
  if not found then raise exception 'Review cannot be shown' using errcode = '22023'; end if;
end;
$$;
revoke all on function public.ops_set_review_status(bigint, text) from public, anon;
grant execute on function public.ops_set_review_status(bigint, text) to authenticated;

-- Public: shown reviews for the class pages (nickname only, no ids).
create or replace function public.class_reviews_public()
returns table (title text, stage text, rating smallint, body text, nickname text, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select coalesce(r.title, c.name), v.stage, v.rating, v.body, coalesce(nullif(p.nickname,''), '오운랩 회원'), v.created_at
  from public.class_reviews v
  join public.pilot_seasons s on s.id = v.season_id
  join public.pilot_classes c on c.id = s.class_id
  left join public.pilot_recruitment r on r.season_id = v.season_id
  left join public.profiles p on p.user_id = v.user_id
  where v.status = 'shown' and v.share_ok
  order by v.created_at desc
  limit 30
$$;
grant execute on function public.class_reviews_public() to anon, authenticated;
