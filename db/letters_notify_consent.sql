-- Members choose to get letter alerts (Kakao 알림톡). Safe to run again.
-- Kakao approves 알림톡 only for messages the recipient asked for, so alerts go only to
-- members who ticked "복습 레터가 열리면 알림톡으로 받을게요" (when they first apply, or on 마이페이지).
-- null = not asked for. The time is kept as the record of when they asked.
alter table public.member_details add column if not exists letter_notify_at timestamptz;
comment on column public.member_details.letter_notify_at is 'When the member asked for letter alerts by Kakao 알림톡; null = no alerts.';
