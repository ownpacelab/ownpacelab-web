-- Run once in the Supabase SQL editor of the project the site uses (eaizxggeubggjzqidmcj),
-- after db/account_profiles.sql.
-- Coach invite links: a class coach makes a one-time link for a coach name (e.g. 은서),
-- and whoever opens it while logged in becomes that coach. No nickname lookup, so
-- members with the same name never get mixed up.

create table if not exists public.coach_invites (
  token uuid primary key default gen_random_uuid(),
  coach_name text not null check (coach_name ~ '^[가-힣A-Za-z0-9 ]{1,20}$'),
  created_by uuid not null references auth.users(id) on delete cascade,
  expires_at timestamptz not null default statement_timestamp() + interval '7 days',
  used_by uuid references auth.users(id) on delete set null,
  used_at timestamptz
);
alter table public.coach_invites enable row level security;
revoke all on public.coach_invites from public, anon, authenticated;

create or replace function public.create_coach_invite(p_coach_name text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare invite_token uuid;
begin
  if auth.uid() is null or not exists (select from public.pilot_classes where coach_id = auth.uid()) then
    raise exception 'Coach access required' using errcode = '42501';
  end if;
  insert into public.coach_invites (coach_name, created_by)
  values (btrim(p_coach_name), auth.uid())
  returning token into invite_token;
  return invite_token;
end;
$$;

create or replace function public.claim_coach_invite(p_token uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare actor uuid := auth.uid(); invite public.coach_invites;
begin
  select * into invite from public.coach_invites
  where token = p_token and used_at is null and expires_at > statement_timestamp()
  for update;
  if actor is null or invite.token is null then
    raise exception 'Invitation unavailable' using errcode = '42501';
  end if;
  -- One account per coach name: a new link moves the name (e.g. when a coach changes accounts).
  update public.profiles set coach_name = null where coach_name = invite.coach_name and user_id <> actor;
  insert into public.profiles (user_id, coach_name) values (actor, invite.coach_name)
  on conflict (user_id) do update set coach_name = excluded.coach_name, updated_at = now();
  update public.coach_invites set used_by = actor, used_at = statement_timestamp() where token = invite.token;
  return invite.coach_name;
end;
$$;

revoke all on function public.create_coach_invite(text), public.claim_coach_invite(uuid) from public, anon;
grant execute on function public.create_coach_invite(text), public.claim_coach_invite(uuid) to authenticated;
notify pgrst, 'reload schema';
