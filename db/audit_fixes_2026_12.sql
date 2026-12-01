-- 배포 전 감사 후속 조치 (2026-12-01). Supabase SQL 편집기(eaizxggeubggjzqidmcj)에서 한 번 실행.
-- 지금 동작은 바뀌지 않아요: 은서 계정이 운영자이면서 수업 담당이라 지금 보이는 화면은 그대로예요.
-- 앞으로 수업을 맡는 코치가 늘어도 멤버십 결제와 주문은 운영자만 보도록 미리 좁혀 둡니다.

-- 1. 멤버십 주문, 멤버십 목록, 입금 확인, 환불 처리: "수업을 맡은 코치 누구나" → "운영자만"
--    (orders/memberships RLS, confirm_order, close_order, coach_orders 가 모두 이 함수를 씁니다.
--     수업료 주문은 그대로 해당 수업 담당 코치가 확인합니다.)
create or replace function payments_private.is_coach()
returns boolean language sql stable security definer set search_path = '' as $$
  select admin_private.is_operator();
$$;

-- 2. 예전 코치 초대 링크(PR #27, 화면에서 숨김)를 닫습니다. 코치 지정은 운영 > 회원에서 계정으로 합니다.
revoke execute on function public.create_coach_invite(text) from public, anon, authenticated;
revoke execute on function public.claim_coach_invite(uuid) from public, anon, authenticated;

-- 3. 체험 신청 클릭(trial_click)이 지금까지 DB에서 거절돼 집계에 빠지고 있었어요.
alter table public.site_events drop constraint if exists site_events_event_check;
alter table public.site_events add constraint site_events_event_check
  check (event in ('page_view','class_card_click','apply_click','trial_click','waitlist_submit','letter_view','timer_start','kakao_click'));
create or replace function public.site_event_sources(p_days integer default 7)
returns table (source text, sessions bigint, applies bigint)
language sql stable security invoker set search_path = public as $$
  select coalesce(nullif(e.utm_source,''), nullif(e.referrer_host,''), '직접 방문') as source,
         count(distinct e.session_id),
         count(distinct e.session_id) filter (where e.event in ('apply_click','trial_click'))
  from public.site_events e
  where e.created_at >= now() - make_interval(days => least(greatest(p_days,1),90))
  group by 1 order by 2 desc limit 8
$$;

notify pgrst, 'reload schema';

-- 확인: 운영자는 은서 계정 1개여야 합니다.
select o.user_id, p.nickname from admin_private.operators o left join public.profiles p using (user_id);
