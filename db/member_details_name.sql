-- 회원 정보에 이름(실명) 추가. 출석부와 입금 확인용. 운영진과 담당 코치만 봐요 (member_details 기존 권한 그대로).
-- Supabase SQL Editor에서 한 번 실행하세요. 실행 전에는 사이트에서 이름 칸이 숨겨져 있어요.
alter table public.member_details add column if not exists real_name text
  check (real_name is null or char_length(btrim(real_name)) between 1 and 40);
comment on column public.member_details.real_name is 'Member real name (typed, or from Kakao when consented); roster and deposit matching only.';
