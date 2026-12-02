-- 수업안 관리: coaches write, edit and run class plans on the site (운영 > 수업안).
-- Run after db/class_plans.sql. Safe to run again.
-- Plan text stays in this table only; it never goes into a public repository.

alter table public.class_plans
  add column if not exists status text not null default 'draft',
  add column if not exists blocks jsonb not null default '[]'::jsonb,
  add column if not exists transition_seconds integer not null default 30,
  add column if not exists after_note text,
  add column if not exists created_by uuid default auth.uid(),
  add column if not exists created_at timestamptz not null default now();

-- Plans that were already copied in were all run.
update public.class_plans set status = 'done' where status = 'draft' and run_on is not null and run_on < current_date and created_by is null;

alter table public.class_plans alter column body_md set default '';
alter table public.class_plans drop constraint if exists class_plans_status_check;
alter table public.class_plans add constraint class_plans_status_check check (status in ('draft','done'));
alter table public.class_plans drop constraint if exists class_plans_blocks_check;
-- Blocks: [{name, rounds, work (seconds), rest (seconds between rounds), memo}], at most 40.
alter table public.class_plans add constraint class_plans_blocks_check
  check (jsonb_typeof(blocks) = 'array' and jsonb_array_length(blocks) <= 40);
alter table public.class_plans drop constraint if exists class_plans_transition_check;
alter table public.class_plans add constraint class_plans_transition_check check (transition_seconds between 0 and 600);
alter table public.class_plans drop constraint if exists class_plans_size_check;
alter table public.class_plans add constraint class_plans_size_check
  check (length(title) <= 120 and length(course) <= 60 and length(body_md) <= 40000 and coalesce(length(after_note),0) <= 8000);

create or replace function class_plans_private.touch()
returns trigger language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end;
$$;
drop trigger if exists class_plans_touch on public.class_plans;
create trigger class_plans_touch before update on public.class_plans
  for each row execute function class_plans_private.touch();

drop policy if exists class_plans_coach_insert on public.class_plans;
create policy class_plans_coach_insert on public.class_plans
  for insert to authenticated with check (class_plans_private.can_view());
drop policy if exists class_plans_coach_update on public.class_plans;
create policy class_plans_coach_update on public.class_plans
  for update to authenticated using (class_plans_private.can_view()) with check (class_plans_private.can_view());
-- Only drafts can be deleted, so a record of a class that was run is never lost by a stray tap.
drop policy if exists class_plans_coach_delete on public.class_plans;
create policy class_plans_coach_delete on public.class_plans
  for delete to authenticated using (class_plans_private.can_view() and status = 'draft');
grant insert, update, delete on public.class_plans to authenticated;

notify pgrst, 'reload schema';
