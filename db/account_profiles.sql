-- Run once in the Supabase SQL editor of the project the site uses (eaizxggeubggjzqidmcj).
-- Account profiles: every member can set a nickname and a profile photo for their own account.
-- Photos live only in Supabase Storage (bucket "avatars"), never in GitHub.
-- A coach's photo appears on the class page only after an admin links the account to a coach name
-- (see the last section), so no member can pose as a coach by choosing a nickname.

create table if not exists public.profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  nickname text check (nickname is null or char_length(btrim(nickname)) between 1 and 20),
  avatar_url text check (avatar_url is null or avatar_url like 'https://eaizxggeubggjzqidmcj.supabase.co/storage/v1/object/public/avatars/%'),
  coach_name text unique,
  bio text check (bio is null or char_length(bio) <= 400),
  updated_at timestamptz not null default now()
);
alter table public.profiles add column if not exists bio text check (bio is null or char_length(bio) <= 400);
comment on table public.profiles is 'Nickname and photo each member sets on the account page; coach_name is set by an admin only.';
comment on column public.profiles.coach_name is 'Coach key the class pages match (e.g. 은서, 준). Admin-set; members cannot write it.';
comment on column public.profiles.bio is 'Coach introduction shown on every class page the coach teaches; edited on 마이페이지.';

alter table public.profiles enable row level security;

drop policy if exists "Members read their own profile" on public.profiles;
create policy "Members read their own profile" on public.profiles for select to authenticated
using (user_id = (select auth.uid()));
drop policy if exists "Members create their own profile" on public.profiles;
create policy "Members create their own profile" on public.profiles for insert to authenticated
with check (user_id = (select auth.uid()));
drop policy if exists "Members edit their own profile" on public.profiles;
create policy "Members edit their own profile" on public.profiles for update to authenticated
using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

revoke all on public.profiles from anon, authenticated;
grant select (user_id, nickname, avatar_url, coach_name, bio, updated_at) on public.profiles to authenticated;
grant insert (user_id, nickname, avatar_url, bio, updated_at), update (user_id, nickname, avatar_url, bio, updated_at) on public.profiles to authenticated;

-- Public class pages only learn the nickname, photo and introduction of linked coaches, nothing about members.
drop function if exists public.coach_profiles();
create function public.coach_profiles()
returns table (coach_name text, nickname text, avatar_url text, bio text, intro text)
language sql stable security definer set search_path = '' as $$
  select p.coach_name, p.nickname, p.avatar_url, p.bio, p.bio from public.profiles p where p.coach_name is not null
$$;
revoke all on function public.coach_profiles() from public;
grant execute on function public.coach_profiles() to anon, authenticated;

-- Storage: square JPEGs (resized in the browser to 512px), one folder per account.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 1048576, array['image/jpeg','image/webp'])
on conflict (id) do nothing;

drop policy if exists "Members upload their own avatar" on storage.objects;
create policy "Members upload their own avatar" on storage.objects for insert to authenticated
with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = (select auth.uid()::text));
drop policy if exists "Members list their own avatar" on storage.objects;
create policy "Members list their own avatar" on storage.objects for select to authenticated
using (bucket_id = 'avatars' and (storage.foldername(name))[1] = (select auth.uid()::text));
drop policy if exists "Members remove their own avatar" on storage.objects;
create policy "Members remove their own avatar" on storage.objects for delete to authenticated
using (bucket_id = 'avatars' and (storage.foldername(name))[1] = (select auth.uid()::text));

notify pgrst, 'reload schema';

-- ─────────────────────────────────────────────────────────────
-- After each coach logs in and saves a nickname on 마이페이지, link the account to the
-- coach key the class pages use ('은서', '준'). Once linked, 마이페이지 also shows a 코치 소개 field. Check who is who first:
--   select p.user_id, p.nickname, u.raw_user_meta_data->>'full_name' as kakao_name, p.avatar_url is not null as has_photo
--   from public.profiles p join auth.users u on u.id = p.user_id order by p.updated_at desc;
-- Then, with the right user_id:
--   update public.profiles set coach_name = '은서' where user_id = '<은서 코치 user_id>';
--   update public.profiles set coach_name = '준' where user_id = '<준 코치 user_id>';

-- ─────────────────────────────────────────────────────────────
-- Class reference details. Each member fills these in once, before their first application
-- (or on 마이페이지). Only the member and the coaches of classes the member is enrolled in can read them.
create table if not exists public.member_details (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email text check (email is null or (char_length(email) <= 254 and email ~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$')),
  phone text not null check (phone ~ '^[+]?[0-9]{8,15}$'),
  birth_year integer check (birth_year is null or birth_year between 1930 and 2020),
  gender text check (gender is null or gender in ('female','male')),
  experience text not null check (experience in ('none','some','regular')),
  health_note text check (health_note is null or char_length(health_note) <= 300),
  consented_at timestamptz not null,
  health_consented_at timestamptz,
  updated_at timestamptz not null default now(),
  constraint member_details_health_consent check (health_note is null or health_consented_at is not null)
);
comment on table public.member_details is 'Member-entered details coaches use in class: contact, birth year, gender, experience, optional health note (sensitive; separate consent).';

create or replace function attendance_private.coaches_member(p_member uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select from public.pilot_enrollments e
    join public.pilot_seasons s on s.id = e.season_id
    join public.pilot_classes c on c.id = s.class_id
    where e.student_id = p_member and c.coach_id = (select auth.uid())
  )
$$;
revoke all on function attendance_private.coaches_member(uuid) from public;
grant execute on function attendance_private.coaches_member(uuid) to authenticated;

alter table public.member_details enable row level security;
drop policy if exists "Members and their coaches read details" on public.member_details;
create policy "Members and their coaches read details" on public.member_details for select to authenticated
using (user_id = (select auth.uid()) or attendance_private.coaches_member(user_id));
drop policy if exists "Members write their own details" on public.member_details;
create policy "Members write their own details" on public.member_details for insert to authenticated
with check (user_id = (select auth.uid()));
drop policy if exists "Members edit their own details" on public.member_details;
create policy "Members edit their own details" on public.member_details for update to authenticated
using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
drop policy if exists "Members delete their own details" on public.member_details;
create policy "Members delete their own details" on public.member_details for delete to authenticated
using (user_id = (select auth.uid()));
revoke all on public.member_details from anon, authenticated;
grant select, insert, update, delete on public.member_details to authenticated;

notify pgrst, 'reload schema';
