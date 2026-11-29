-- Run once in the Supabase SQL editor of the project the site uses (eaizxggeubggjzqidmcj).
-- Adds the coaches who run each group; the class page shows them. Null shows the class's default coaches.
alter table public.pilot_recruitment add column if not exists coach_names text[];
comment on column public.pilot_recruitment.coach_names is 'Coach keys (은서, 준) running this group, in display order; null uses the class default.';
grant select (coach_names) on public.pilot_recruitment to anon, authenticated;
grant insert (coach_names), update (coach_names) on public.pilot_recruitment to authenticated;
notify pgrst, 'reload schema';

-- Current groups (2026-11-29): 양재 호신복싱 은서+준, 언남 복싱피트니스 준+은서, 송파 내 페이스 복싱 은서.
update public.pilot_recruitment set coach_names = array['은서','준'] where replace(title,' ','') like '%호신복싱%' and coach_names is null;
update public.pilot_recruitment set coach_names = array['준','은서'] where replace(title,' ','') like '%복싱피트니스%' and coach_names is null;
update public.pilot_recruitment set coach_names = array['은서'] where replace(title,' ','') like '%내페이스복싱%' and coach_names is null;
