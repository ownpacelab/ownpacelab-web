-- Coach memo per letter (for the AI editor). Run once in the Supabase SQL editor
-- (after db/letters_access.sql). Safe to run again.
--
-- Memos are coach-only: what happened in class, common mistakes, member questions.
-- Members never see them; the AI editor uses them to write "수업에서 있었던 일".

create table if not exists public.letter_notes (
  slug text primary key references public.letters(slug) on delete cascade on update cascade,
  memo text not null default '' check (char_length(memo) <= 4000),
  updated_at timestamptz not null default now()
);
comment on table public.letter_notes is 'Coach-only memo per letter, input for the AI editor. Never shown to members.';

alter table public.letter_notes enable row level security;
revoke all on public.letter_notes from anon, authenticated;
grant select, insert, update, delete on public.letter_notes to authenticated;

drop policy if exists "Coaches manage letter notes" on public.letter_notes;
create policy "Coaches manage letter notes" on public.letter_notes for all to authenticated
  using (letters_private.is_coach()) with check (letters_private.is_coach());

notify pgrst, 'reload schema';
