begin;

alter table letters_private.letter_notifications
  add column if not exists attempts integer not null default 1,
  add column if not exists attempt_at timestamptz,
  add column if not exists next_attempt_at timestamptz;
alter table letters_private.letter_notifications drop constraint if exists letter_notifications_status_check;
alter table letters_private.letter_notifications add constraint letter_notifications_status_check
  check (status in ('sending','sent','failed','skipped','retry','unknown'));

create or replace function public.letter_notify_due()
returns table (slug text, user_id uuid, name text, phone text, course text, title text)
language sql stable security definer set search_path = '' as $$
  with live as (
    select l.* from public.letters l
    where letters_private.is_live(l.status, l.published_at)
      and l.published_at > now() - interval '24 hours'
  ), people as (
    select d.user_id, d.phone from public.member_details d
    where d.letter_notify_at is not null
      and not exists (select 1 from public.pilot_classes c where c.coach_id = d.user_id)
      and not exists (select 1 from letters_private.letter_notify_optout o where o.user_id = d.user_id)
  )
  select l.slug, p.user_id,
         coalesce(nullif(btrim(pr.nickname), ''),
                  (select e.display_name from public.pilot_enrollments e where e.student_id = p.user_id limit 1), '회원'),
         p.phone,
         case l.course when 'basics' then '기본기' else '준코너' end,
         l.title
  from live l
  cross join people p
  left join public.profiles pr on pr.user_id = p.user_id
  where not exists (select 1 from letters_private.letter_notifications n
                    where n.slug = l.slug and n.user_id = p.user_id
                    and not (n.status='retry' and n.attempts < 5 and n.next_attempt_at <= now()))
    and (
      exists (select 1 from public.memberships m
              where m.user_id = p.user_id and m.status = 'active' and m.current_period_end > now())
      or (letters_private.is_active_member_by(p.user_id)
          and coalesce(l.week_no, l.issue_no) <= letters_private.lessons_had_by(p.user_id, l.course))
    )
  order by l.published_at, p.user_id;
$$;

-- Only reclaim explicitly retryable rejections. A timeout might already
-- have been accepted by the provider and must be reconciled first.
create or replace function public.letter_notify_claim(p_slug text, p_users uuid[])
returns setof uuid language sql volatile security definer set search_path = '' as $$
  insert into letters_private.letter_notifications as n (slug,user_id,attempt_at)
  select p_slug, due.user_id, statement_timestamp()
  from public.letter_notify_due() due
  where due.slug=p_slug and due.user_id=any(p_users)
  on conflict (slug,user_id) do update
    set status='sending', attempts=n.attempts+1, attempt_at=excluded.attempt_at,
        next_attempt_at=null, error=null
    where n.status='retry' and n.attempts<5 and n.next_attempt_at<=statement_timestamp()
  returning n.user_id
$$;

create or replace function public.letter_notify_done(p_slug text,p_users uuid[],p_status text,p_error text default null)
returns void language sql volatile security definer set search_path = '' as $$
  update letters_private.letter_notifications n
  set status=case when p_status='retry' and n.attempts>=5 then 'failed' else p_status end,
      error=left(p_error,300),
      next_attempt_at=case when p_status='retry' and n.attempts<5
        then statement_timestamp()+make_interval(mins=>10*n.attempts) end
  where slug=p_slug and user_id=any(p_users) and status='sending'
    and p_status in ('sent','failed','skipped','retry','unknown')
$$;

create or replace function public.letter_notify_mark_stale()
returns void language sql volatile security definer set search_path = '' as $$
  update letters_private.letter_notifications
  set status='unknown',error='provider acceptance not confirmed'
  where status='sending' and coalesce(attempt_at,created_at)<statement_timestamp()-interval '15 minutes'
$$;
revoke all on function public.letter_notify_due(),public.letter_notify_claim(text,uuid[]),
  public.letter_notify_done(text,uuid[],text,text),public.letter_notify_mark_stale() from public,anon,authenticated;
grant execute on function public.letter_notify_due(),public.letter_notify_claim(text,uuid[]),
  public.letter_notify_done(text,uuid[],text,text),public.letter_notify_mark_stale() to service_role;

notify pgrst, 'reload schema';
commit;
