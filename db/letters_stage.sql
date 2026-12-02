-- 준코너 stages (1-6) for review letters. Basics letters leave it null.
-- Run once in the Supabase SQL editor after db/letters_access.sql. Safe to run again.
-- Letter bodies are never stored in this repository: coaches import them from a private
-- JSON file on the manage screen (레터 가져오기), straight into letter_contents (RLS).
alter table public.letters add column if not exists stage integer check (stage between 1 and 6);
comment on column public.letters.stage is '준코너 curriculum stage (1-6); null for basics letters.';
notify pgrst, 'reload schema';
