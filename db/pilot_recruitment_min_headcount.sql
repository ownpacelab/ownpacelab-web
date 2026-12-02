-- Run once in the Supabase SQL editor of the project the site uses (eaizxggeubggjzqidmcj).
-- Adds the optional minimum headcount a group needs to open; null hides it.
alter table public.pilot_recruitment
  add column if not exists min_headcount integer check (min_headcount is null or min_headcount between 1 and 1000);
comment on column public.pilot_recruitment.min_headcount is 'Minimum participants needed to open the group; shown on the class page and manage dashboard; null hides it.';
grant select (min_headcount) on public.pilot_recruitment to anon, authenticated;
grant insert (min_headcount), update (min_headcount) on public.pilot_recruitment to authenticated;
notify pgrst, 'reload schema';

-- Current groups (2026-11-29): 양재 호신복싱 3명, 언남 복싱피트니스 5명, 송파 내 페이스 복싱 15명.
update public.pilot_recruitment set min_headcount = 3 where replace(title,' ','') like '%호신복싱%' and min_headcount is null;
update public.pilot_recruitment set min_headcount = 5 where replace(title,' ','') like '%복싱피트니스%' and min_headcount is null;
update public.pilot_recruitment set min_headcount = 15 where replace(title,' ','') like '%내페이스복싱%' and min_headcount is null;
