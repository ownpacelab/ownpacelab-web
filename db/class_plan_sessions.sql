-- 수업안을 수업 회차에 직접 연결해요. 회차마다 수업안 하나, 같은 수업안을 여러 회차(예: 18시, 20시)에 쓸 수 있어요.
-- Needs db/class_plans.sql and db/class_plans_editor.sql (class_plans_private.can_view).
create table if not exists public.class_plan_sessions (
  session_id uuid primary key references public.pilot_sessions(id) on delete cascade,
  plan_id text not null references public.class_plans(id) on delete cascade,
  updated_at timestamptz not null default now()
);
create index if not exists class_plan_sessions_plan on public.class_plan_sessions(plan_id);

alter table public.class_plan_sessions enable row level security;
drop policy if exists class_plan_sessions_coach on public.class_plan_sessions;
create policy class_plan_sessions_coach on public.class_plan_sessions
  for all to authenticated using (class_plans_private.can_view()) with check (class_plans_private.can_view());
revoke all on public.class_plan_sessions from anon;
grant select, insert, update, delete on public.class_plan_sessions to authenticated;

-- 이미 수업일로 맞춰 둔 수업안은 그날 회차에 연결해 둬요.
insert into public.class_plan_sessions (session_id, plan_id)
select distinct on (s.id) s.id, p.id
from public.class_plans p
join public.pilot_sessions s on (s.starts_at at time zone 'Asia/Seoul')::date = p.run_on
order by s.id, p.updated_at desc
on conflict (session_id) do nothing;
