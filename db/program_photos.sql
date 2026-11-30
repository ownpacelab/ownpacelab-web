-- Photos for own classes that have no open group yet (e.g. 준코너, 오픈 대기).
-- The image itself stays in Supabase Storage (class-posters bucket); this table keeps only its address.
-- Run once in the Supabase SQL editor. Safe to run again.

create table if not exists public.program_photos (
  program_id text primary key check (program_id ~ '^[a-z0-9-]{1,40}$'),
  photo_url text not null check (photo_url like 'https://eaizxggeubggjzqidmcj.supabase.co/storage/v1/object/public/class-posters/%'),
  updated_at timestamptz not null default now(),
  updated_by uuid
);

alter table public.program_photos enable row level security;
revoke all on public.program_photos from anon, authenticated;
grant select (program_id, photo_url) on public.program_photos to anon, authenticated;

drop policy if exists "Anyone sees class photos" on public.program_photos;
create policy "Anyone sees class photos" on public.program_photos
  for select to anon, authenticated using (true);

-- Coaches and operators set or clear a photo. Clearing: p_url = null.
create or replace function public.set_program_photo(p_program text, p_url text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (public.am_operator()
          or exists (select 1 from public.pilot_classes c where c.coach_id = (select auth.uid()))) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  if p_url is null then
    delete from public.program_photos where program_id = p_program;
    return;
  end if;
  insert into public.program_photos (program_id, photo_url, updated_at, updated_by)
  values (p_program, p_url, now(), (select auth.uid()))
  on conflict (program_id) do update
    set photo_url = excluded.photo_url, updated_at = now(), updated_by = excluded.updated_by;
end;
$$;

revoke all on function public.set_program_photo(text, text) from public, anon;
grant execute on function public.set_program_photo(text, text) to authenticated;

-- Operators who do not coach a class can upload to the same bucket (own folder only).
drop policy if exists "Operators upload class posters" on storage.objects;
create policy "Operators upload class posters" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'class-posters'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and (select public.am_operator())
  );
