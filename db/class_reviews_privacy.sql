-- Apply after db/class_reviews.sql from feat/first-review-letter.
-- Keep class_reviews RPC-only for browser clients.
begin;

alter table public.class_reviews enable row level security;
revoke all on public.class_reviews from public, anon, authenticated;

drop policy if exists class_reviews_block_direct_reads on public.class_reviews;
create policy class_reviews_block_direct_reads on public.class_reviews
  as restrictive for select to anon, authenticated using (false);

-- The author reads their own review through my_review_prompts().
-- Operators can moderate all reviews. Other coaches only see opted-in reviews
-- for classes they currently coach.
create or replace function public.ops_class_reviews()
returns table (id bigint, created_at timestamptz, title text, stage text, rating smallint, body text,
  share_ok boolean, status text, nickname text)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_user_id uuid := auth.uid();
  v_is_operator boolean := coalesce(admin_private.is_operator(), false);
begin
  if v_user_id is null or not (v_is_operator or exists (
    select from public.pilot_classes c where c.coach_id = v_user_id
  )) then
    raise exception 'Operator or class coach access required' using errcode = '42501';
  end if;

  return query
  select v.id, v.created_at, coalesce(r.title, c.name), v.stage, v.rating, v.body, v.share_ok, v.status,
    coalesce(nullif(p.nickname,''), '오운랩 회원')
  from public.class_reviews v
  join public.pilot_seasons s on s.id = v.season_id
  join public.pilot_classes c on c.id = s.class_id
  left join public.pilot_recruitment r on r.season_id = v.season_id
  left join public.profiles p on p.user_id = v.user_id
  where v_is_operator or (v.share_ok and c.coach_id = v_user_id)
  order by v.created_at desc;
end;
$$;

revoke all on function public.ops_class_reviews() from public, anon, authenticated;
grant execute on function public.ops_class_reviews() to authenticated;

notify pgrst, 'reload schema';
commit;
