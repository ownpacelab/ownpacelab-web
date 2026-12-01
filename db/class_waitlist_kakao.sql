-- 오픈 대기: 안내 방법에 '카카오톡'(kakao) 추가. 번호는 휴대전화와 같은 형식.
-- Supabase SQL Editor에서 한 번 실행하세요. 실행 전에는 사이트가 문자(phone)로 저장하고 "(카카오톡 희망)"을 덧붙여요.
alter table public.class_waitlist drop constraint if exists class_waitlist_contact_required;
alter table public.class_waitlist add constraint class_waitlist_contact_required check (
  contact_method is not null and contact_value is not null
  and case contact_method
    when 'email' then char_length(contact_value) <= 254
      and contact_value ~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
    when 'phone' then contact_value ~ '^[+]?[0-9]{8,15}$'
    when 'kakao' then contact_value ~ '^[+]?[0-9]{8,15}$'
    else false
  end
) not valid;
