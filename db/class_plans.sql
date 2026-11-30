-- Class plans (수업안) that coaches actually ran, readable only by coaches and operators.
-- The plans are curriculum, a paid asset: their text lives only in this table, never in a public repository.
-- Rows are added in the Supabase SQL editor (the content file is kept outside GitHub).
-- Needs db/operator_members.sql (admin_private.is_operator) and db/account_profiles.sql (profiles.coach_name).

create table if not exists public.class_plans (
  id text primary key check (id ~ '^[a-z0-9-]{3,80}$'),
  title text not null,
  course text not null,               -- 예: '기본기 12주', '체험 수업', 'Flow (이전 프로그램)'
  week_label text,                    -- 예: '1주 스트레이트'
  run_on date,                        -- first day it was actually run
  run_note text,                      -- 예: '언남 시범 수업'
  body_md text not null,              -- small Markdown subset: #, -, 1., |table|, >, **bold**
  source_url text,                    -- Notion page the plan was copied from
  updated_at timestamptz not null default now()
);
comment on table public.class_plans is 'Final class plans that were actually run. Coaches and operators read them on the 운영 screen.';

create schema if not exists class_plans_private;
revoke all on schema class_plans_private from public, anon;
grant usage on schema class_plans_private to authenticated;

create or replace function class_plans_private.can_view()
returns boolean language sql stable security definer set search_path = '' as $$
  select (select auth.uid()) is not null and (
    exists (select from public.pilot_classes c where c.coach_id = (select auth.uid()))
    or exists (select from public.profiles p where p.user_id = (select auth.uid()) and p.coach_name is not null)
    or admin_private.is_operator()
  );
$$;
revoke all on function class_plans_private.can_view() from public, anon;
grant execute on function class_plans_private.can_view() to authenticated;

alter table public.class_plans enable row level security;
drop policy if exists class_plans_coach_read on public.class_plans;
create policy class_plans_coach_read on public.class_plans
  for select to authenticated using (class_plans_private.can_view());
revoke all on public.class_plans from anon;
grant select on public.class_plans to authenticated;

notify pgrst, 'reload schema';
