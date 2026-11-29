alter table public.pilot_classes
  add column if not exists description text check(char_length(description)<=4000),
  add column if not exists default_poster_url text check(char_length(default_poster_url)<=1000 and default_poster_url ~ '^https://[^[:space:]]+$');
alter table public.pilot_recruitment
  add column if not exists class_description text check(char_length(class_description)<=4000);

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values ('class-posters','class-posters',true,5242880,array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;
drop policy if exists "Coaches upload class posters" on storage.objects;
create policy "Coaches upload class posters" on storage.objects for insert to authenticated
with check (bucket_id='class-posters' and (storage.foldername(name))[1]=(select auth.uid()::text)
  and exists(select from public.pilot_classes where coach_id=(select auth.uid())));

create or replace function public.pilot_recruitment_class_content()
returns trigger language plpgsql security invoker set search_path='' as $$
declare fallback_poster text;
begin
  select c.description,c.default_poster_url into new.class_description,fallback_poster
  from public.pilot_seasons s join public.pilot_classes c on c.id=s.class_id
  where s.id=new.season_id;
  new.poster_url := coalesce(new.poster_url,fallback_poster);
  return new;
end;
$$;
drop trigger if exists pilot_recruitment_class_content on public.pilot_recruitment;
create trigger pilot_recruitment_class_content before insert or update on public.pilot_recruitment
for each row execute function public.pilot_recruitment_class_content();

create or replace function public.pilot_save_class_content(p_class uuid,p_name text,p_venue text,p_description text,p_poster_url text)
returns void language plpgsql security definer set search_path='' as $$
begin
  perform public.pilot_update_class_info(p_class,p_name,p_venue);
  update public.pilot_classes
  set description=nullif(trim(p_description),''),default_poster_url=nullif(trim(p_poster_url),'')
  where id=p_class and coach_id=auth.uid();
  update public.pilot_recruitment r set class_description=p_description
  from public.pilot_seasons s where s.id=r.season_id and s.class_id=p_class;
end;
$$;
revoke all on function public.pilot_save_class_content(uuid,text,text,text,text) from public,anon;
grant execute on function public.pilot_save_class_content(uuid,text,text,text,text) to authenticated;