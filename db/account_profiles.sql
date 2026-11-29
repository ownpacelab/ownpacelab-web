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
  updated_at timestamptz not null default now()
);
comment on table public.profiles is 'Nickname and photo each member sets on the account page; coach_name is set by an admin only.';
comment on column public.profiles.coach_name is 'Coach name exactly as the class page shows it (e.g. 은서 코치). Admin-set; members cannot write it.';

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
grant select (user_id, nickname, avatar_url, coach_name, updated_at) on public.profiles to authenticated;
grant insert (user_id, nickname, avatar_url, updated_at), update (user_id, nickname, avatar_url, updated_at) on public.profiles to authenticated;

-- Public class pages only learn the photo and name of linked coaches, nothing about members.
create or replace function public.coach_profiles()
returns table (coach_name text, nickname text, avatar_url text)
language sql stable security definer set search_path = '' as $$
  select p.coach_name, p.nickname, p.avatar_url from public.profiles p where p.coach_name is not null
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
-- coach name the class page uses. Check who is who first:
--   select p.user_id, p.nickname, u.raw_user_meta_data->>'full_name' as kakao_name, p.avatar_url is not null as has_photo
--   from public.profiles p join auth.users u on u.id = p.user_id order by p.updated_at desc;
-- Then, with the right user_id:
--   update public.profiles set coach_name = '은서 코치' where user_id = '<은서 코치 user_id>';
--   update public.profiles set coach_name = '준 코치' where user_id = '<준 코치 user_id>';
