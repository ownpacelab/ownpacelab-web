begin;

alter table letters_private.letter_notifications
  add column if not exists manual_retry_at timestamptz,
  add column if not exists result_at timestamptz;

create index if not exists letter_notifications_activity_idx
  on letters_private.letter_notifications (coalesce(result_at,attempt_at,created_at) desc);

-- The same eligibility rules apply to the queue, operator retries and previews.
-- Future publication previews use today's eligibility and can change before sending.
create or replace function letters_private.notification_recipients(p_future boolean)
returns table(slug text,user_id uuid,name text,phone text,course text,title text,published_at timestamptz)
language sql stable security invoker set search_path='' as $$
  select l.slug,d.user_id,
    coalesce(nullif(btrim(pr.nickname),''),
      (select e.display_name from public.pilot_enrollments e where e.student_id=d.user_id limit 1),'회원'),
    d.phone,case l.course when 'basics' then '기본기' else '준코너' end,l.title,l.published_at
  from public.letters l
  cross join public.member_details d
  left join public.profiles pr on pr.user_id=d.user_id
  where l.status='published'
    and (case when p_future then l.published_at>now()
          else l.published_at<=now() and (l.published_at>now()-interval '24 hours'
            or exists(select from letters_private.letter_notifications n
              where n.slug=l.slug and n.user_id=d.user_id and n.status in ('failed','skipped'))) end)
    and d.letter_notify_at is not null
    and not exists(select from public.pilot_classes c where c.coach_id=d.user_id)
    and not exists(select from letters_private.letter_notify_optout o where o.user_id=d.user_id)
    and (curriculum_private.letter_allowed(d.user_id,l.slug)
      or exists(select from public.memberships m where m.user_id=d.user_id and m.status='active' and m.current_period_end>now())
      or (not exists(select from curriculum_private.weeks w where w.letter_slug=l.slug)
        and letters_private.is_active_member_by(d.user_id)
        and coalesce(l.week_no,l.issue_no)<=letters_private.lessons_had_by(d.user_id,l.course)))
$$;

create or replace function public.letter_notify_due()
returns table(slug text,user_id uuid,name text,phone text,course text,title text)
language sql stable security definer set search_path='' as $$
  select d.slug,d.user_id,d.name,d.phone,d.course,d.title
  from letters_private.notification_recipients(false) d
  left join letters_private.letter_notifications n using(slug,user_id)
  where n.user_id is null or (n.status='retry' and n.attempts<5 and n.next_attempt_at<=now())
    or (n.status in ('failed','skipped') and n.manual_retry_at is not null)
  order by coalesce(n.manual_retry_at,d.published_at),d.slug,d.user_id
$$;

create or replace function public.letter_notify_claim(p_slug text,p_users uuid[])
returns setof uuid language sql volatile security definer set search_path='' as $$
  insert into letters_private.letter_notifications as n (slug,user_id,attempt_at)
  select p_slug,d.user_id,statement_timestamp() from public.letter_notify_due() d
  where d.slug=p_slug and d.user_id=any(p_users)
  on conflict (slug,user_id) do update set status='sending',attempts=n.attempts+1,
    attempt_at=excluded.attempt_at,next_attempt_at=null,error=null,manual_retry_at=null,result_at=null
  where (n.status='retry' and n.attempts<5 and n.next_attempt_at<=statement_timestamp())
    or (n.status in ('failed','skipped') and n.manual_retry_at is not null)
  returning n.user_id
$$;

create or replace function letters_private.stamp_notification_result()
returns trigger language plpgsql set search_path='' as $$
begin
  if old.status='sending' and new.status<>'sending' then new.result_at:=statement_timestamp(); end if;
  return new;
end;
$$;
drop trigger if exists stamp_notification_result on letters_private.letter_notifications;
create trigger stamp_notification_result before update of status on letters_private.letter_notifications
for each row execute function letters_private.stamp_notification_result();

create or replace function public.operation_retry_letter_notification(p_slug text,p_user uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
  if not admin_private.is_operator() then
    raise exception '운영자만 알림톡을 다시 보낼 수 있어요.' using errcode='42501';
  end if;
  update letters_private.letter_notifications n set manual_retry_at=statement_timestamp()
  where n.slug=p_slug and n.user_id=p_user and n.status in ('failed','skipped') and n.manual_retry_at is null
    and exists(select from letters_private.notification_recipients(false) d
      where d.slug=n.slug and d.user_id=n.user_id);
  if not found then raise exception '이미 처리 중이거나 지금은 받을 수 없는 알림톡이에요.' using errcode='23514'; end if;
end;
$$;

create or replace function public.operation_letter_notifications(p_filter text,p_offset integer)
returns table(slug text,user_id uuid,name text,phone text,title text,status text,event_at timestamptz,error text,attempts integer)
language plpgsql stable security definer set search_path='' as $$
begin
  if not admin_private.is_operator() then
    raise exception '운영자만 알림톡 현황을 볼 수 있어요.' using errcode='42501';
  end if;
  return query
  with rows as (
    select n.slug,n.user_id,
      coalesce(nullif(btrim(pr.nickname),''),
        (select e.display_name from public.pilot_enrollments e where e.student_id=n.user_id limit 1),'회원') as name,
      d.phone,l.title,case when n.manual_retry_at is not null then 'manual_retry' else n.status end as status,
      case when n.status='retry' then n.next_attempt_at
        else coalesce(n.manual_retry_at,n.result_at,n.attempt_at,n.created_at) end as event_at,n.error,n.attempts
    from letters_private.letter_notifications n join public.letters l on l.slug=n.slug
    left join public.member_details d on d.user_id=n.user_id
    left join public.profiles pr on pr.user_id=n.user_id
    where p_filter<>'planned' or n.manual_retry_at is not null or n.status in ('retry','sending')
    union all
    select due.slug,due.user_id,due.name,due.phone,due.title,'planned',l.published_at,null,0
    from public.letter_notify_due() due join public.letters l on l.slug=due.slug
    where p_filter='planned' and not exists(select from letters_private.letter_notifications n
      where n.slug=due.slug and n.user_id=due.user_id)
    union all
    select f.slug,f.user_id,f.name,f.phone,f.title,'scheduled',f.published_at,null,0
    from letters_private.notification_recipients(true) f
    where p_filter='planned' and not exists(select from letters_private.letter_notifications n
      where n.slug=f.slug and n.user_id=f.user_id)
  )
  select r.* from rows r where
    case p_filter when 'planned' then r.status in ('planned','scheduled','retry','manual_retry','sending')
      when 'sent' then r.status='sent' when 'failed' then r.status in ('failed','skipped','unknown') else false end
  order by case when p_filter='planned' then r.event_at end asc,
    case when p_filter<>'planned' then r.event_at end desc,r.slug,r.user_id
  limit 51 offset greatest(coalesce(p_offset,0),0);
end;
$$;

revoke all on function letters_private.notification_recipients(boolean),letters_private.stamp_notification_result(),
  public.letter_notify_due(),public.letter_notify_claim(text,uuid[]),
  public.operation_letter_notifications(text,integer),public.operation_retry_letter_notification(text,uuid)
  from public,anon,authenticated;
grant execute on function public.letter_notify_due(),public.letter_notify_claim(text,uuid[]) to service_role;
grant execute on function public.operation_letter_notifications(text,integer),public.operation_retry_letter_notification(text,uuid) to authenticated;

notify pgrst,'reload schema';
commit;
