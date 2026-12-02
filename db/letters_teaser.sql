-- First paragraph of a letter, for the lock screen. Run once in the Supabase SQL editor
-- (after db/letters_access.sql). Safe to run again.
--
-- Locked readers get only this paragraph; the rest of the body never leaves the server.
-- Headings (## ...) are skipped so the teaser is real prose.

create or replace function public.letter_teaser(p_slug text)
returns text language sql stable security definer set search_path = '' as $$
  select p.part
  from public.letters l
  join public.letter_contents c on c.slug = l.slug
  cross join lateral regexp_split_to_table(replace(c.body_md, E'\r', ''), E'\n{2,}') with ordinality as p(part, n)
  where l.slug = p_slug and (l.status = 'published' or letters_private.is_coach())
    and btrim(p.part) <> '' and p.part !~ '^\s*#'
  order by p.n
  limit 1;
$$;

revoke all on function public.letter_teaser(text) from public;
grant execute on function public.letter_teaser(text) to anon, authenticated;

notify pgrst, 'reload schema';
