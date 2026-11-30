-- Scheduled publishing. Run once in the Supabase SQL editor (after db/letters_progress.sql
-- and db/letters_teaser.sql). Safe to run again.
--
-- A letter with status 'published' and a future published_at is "scheduled": nobody but
-- coaches sees it (not even the title) until that moment, then it opens by itself to
-- whoever qualifies (members, class takers who have had that lesson, free preview).

begin;

create or replace function letters_private.is_live(p_status text, p_published_at timestamptz)
returns boolean language sql immutable set search_path = '' as $$
  select p_status = 'published' and (p_published_at is null or p_published_at <= now());
$$;
-- now() makes it stable in practice; declare it so.
alter function letters_private.is_live(text, timestamptz) stable;

create or replace function letters_private.can_read(p_slug text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.letters l
    where l.slug = p_slug and (
      letters_private.is_coach()
      or (letters_private.is_live(l.status, l.published_at) and (
        l.is_free_preview
        or ((select auth.uid()) is not null and (
          letters_private.has_membership()
          or (letters_private.is_active_member()
              and coalesce(l.week_no, l.issue_no) <= letters_private.lessons_had(l.course))
        ))
      ))
    )
  );
$$;

drop policy if exists "Read published letters" on public.letters;
create policy "Read published letters" on public.letters for select to anon, authenticated
  using (letters_private.is_live(status, published_at) or letters_private.is_coach());

create or replace function public.letter_teaser(p_slug text)
returns text language sql stable security definer set search_path = '' as $$
  select p.part
  from public.letters l
  join public.letter_contents c on c.slug = l.slug
  cross join lateral regexp_split_to_table(replace(c.body_md, E'\r', ''), E'\n{2,}') with ordinality as p(part, n)
  where l.slug = p_slug and (letters_private.is_live(l.status, l.published_at) or letters_private.is_coach())
    and btrim(p.part) <> '' and p.part !~ '^\s*[#!]'
  order by p.n
  limit 1;
$$;

grant execute on function letters_private.is_live(text, timestamptz) to anon, authenticated;
notify pgrst, 'reload schema';
commit;
