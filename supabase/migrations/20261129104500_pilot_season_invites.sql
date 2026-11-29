create table if not exists public.pilot_season_invites (
  season_id uuid primary key references public.pilot_seasons(id) on delete cascade,
  token uuid not null unique default gen_random_uuid(),
  expires_at timestamptz not null
);
alter table public.pilot_season_invites enable row level security;
revoke all on public.pilot_season_invites from public, anon, authenticated;

create or replace function public.pilot_season_invite(p_season uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare invite_token uuid;
begin
  if auth.uid() is null or not exists (
    select from public.pilot_seasons s join public.pilot_classes c on c.id=s.class_id
    where s.id=p_season and c.coach_id=auth.uid()
  ) then
    raise exception 'Coach access required' using errcode='42501';
  end if;
  insert into public.pilot_season_invites as i(season_id,expires_at)
  values (p_season,statement_timestamp() + interval '7 days')
  on conflict (season_id) do update set
    token = case when i.expires_at <= statement_timestamp() then excluded.token else i.token end,
    expires_at = case when i.expires_at <= statement_timestamp() then excluded.expires_at else i.expires_at end
  returning token into invite_token;
  return invite_token;
end;
$$;

create or replace function public.pilot_join_invited_season(p_season uuid,p_token uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare actor uuid := auth.uid(); student_name text;
begin
  if actor is null or not exists (
    select from public.pilot_season_invites
    where season_id=p_season and token=p_token and expires_at>statement_timestamp()
  ) then
    raise exception 'Invitation unavailable' using errcode='42501';
  end if;
  select coalesce(nullif(trim(raw_user_meta_data->>'full_name'),''),nullif(trim(raw_user_meta_data->>'name'),''),'오운랩 회원')
  into strict student_name from auth.users where id=actor;
  insert into public.pilot_enrollments(season_id,student_id,display_name)
  values(p_season,actor,left(student_name,80))
  on conflict (season_id,student_id) do nothing;
end;
$$;
revoke all on function public.pilot_season_invite(uuid),public.pilot_join_invited_season(uuid,uuid) from public,anon;
grant execute on function public.pilot_season_invite(uuid),public.pilot_join_invited_season(uuid,uuid) to authenticated;