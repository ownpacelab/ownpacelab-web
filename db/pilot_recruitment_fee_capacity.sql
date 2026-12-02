-- Applied 2026-11-29 to the Supabase project used by the site (eaizxggeubggjzqidmcj).
-- Adds optional fee and capacity to recruitment listings; null hides them on cards.
alter table public.pilot_recruitment
  add column if not exists fee_krw integer check (fee_krw is null or fee_krw between 0 and 10000000),
  add column if not exists capacity integer check (capacity is null or capacity between 1 and 1000);
comment on column public.pilot_recruitment.fee_krw is 'Course fee in KRW shown on recruitment cards; null hides it.';
comment on column public.pilot_recruitment.capacity is 'Maximum participants shown on recruitment cards; null hides it.';
grant select (fee_krw, capacity) on public.pilot_recruitment to anon, authenticated;
grant insert (fee_krw, capacity), update (fee_krw, capacity) on public.pilot_recruitment to authenticated;
