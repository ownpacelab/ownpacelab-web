begin;
create schema if not exists curriculum_private;
revoke all on schema curriculum_private from public,anon,authenticated;

create table if not exists curriculum_private.seasons (
  id uuid primary key default gen_random_uuid(),
  course text not null check (course in ('basics','juns-corner')),
  season_no integer not null check (season_no between 1 and 4),
  title text not null check (char_length(title) between 1 and 100),
  unique(course,season_no)
);
create table if not exists curriculum_private.weeks (
  curriculum_id uuid not null references curriculum_private.seasons(id),
  week integer not null check (week between 1 and 12),
  letter_slug text unique references public.letters(slug) on update cascade,
  content jsonb not null default '{"title":"","body":"","variations":[],"blocks":[]}'::jsonb,
  revision integer not null default 1,
  edited_at timestamptz not null default now(),
  primary key(curriculum_id,week)
);
create table if not exists curriculum_private.versions (
  curriculum_id uuid not null,
  week integer not null,
  revision integer not null,
  letter_slug text,
  content jsonb not null,
  saved_at timestamptz not null default now(),
  saved_by uuid references auth.users(id) on delete set null,
  primary key(curriculum_id,week,revision),
  foreign key(curriculum_id,week) references curriculum_private.weeks(curriculum_id,week)
);
create table if not exists curriculum_private.class_access (
  curriculum_id uuid not null references curriculum_private.seasons(id),
  class_id uuid not null references public.pilot_classes(id) on delete cascade,
  primary key(curriculum_id,class_id)
);
alter table curriculum_private.class_access enable row level security;
alter table public.pilot_seasons add column if not exists curriculum_id uuid references curriculum_private.seasons(id);
alter table public.pilot_sessions add column if not exists curriculum_week integer check (curriculum_week between 1 and 12);
alter table public.pilot_enrollments add column if not exists first_curriculum_week integer not null default 1 check(first_curriculum_week between 1 and 13);
create index if not exists pilot_seasons_curriculum_idx on public.pilot_seasons(curriculum_id);
create index if not exists pilot_sessions_curriculum_week_idx on public.pilot_sessions(season_id,curriculum_week);
create table if not exists curriculum_private.session_notes (
  session_id uuid primary key references public.pilot_sessions(id) on delete cascade,
  good text not null default '',
  stuck text not null default '',
  next text not null default '',
  completed_at timestamptz,
  used_content jsonb,
  used_revision integer,
  editor uuid references auth.users(id) on delete set null,
  check(greatest(length(good),length(stuck),length(next))<=2000)
);
create table if not exists curriculum_private.letter_exceptions (
  season_id uuid not null,
  student_id uuid not null,
  week integer not null check(week between 1 and 12),
  granted_at timestamptz not null default now(),
  granted_by uuid references auth.users(id) on delete set null,
  primary key(season_id,student_id,week),
  foreign key(season_id,student_id) references public.pilot_enrollments(season_id,student_id) on delete cascade
);
alter table curriculum_private.seasons enable row level security;
alter table curriculum_private.weeks enable row level security;
alter table curriculum_private.versions enable row level security;
alter table curriculum_private.session_notes enable row level security;
alter table curriculum_private.letter_exceptions enable row level security;
revoke all on all tables in schema curriculum_private from public,anon,authenticated;

create or replace function curriculum_private.can_edit(p_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select auth.uid() is not null and (admin_private.is_operator() or exists (
    select from public.pilot_seasons s join public.pilot_classes c on c.id=s.class_id
    where s.curriculum_id=p_id and s.canceled_at is null and c.coach_id=auth.uid()
  ))
$$;

create or replace function public.operation_curricula()
returns table(id uuid,course text,season_no integer,title text)
language sql stable security definer set search_path='' as $$
  select s.id,s.course,s.season_no,s.title from curriculum_private.seasons s
  where curriculum_private.can_edit(s.id) or exists (
    select from curriculum_private.class_access a join public.pilot_classes c on c.id=a.class_id
    where a.curriculum_id=s.id and c.coach_id=auth.uid())
  order by s.course,s.season_no
$$;

create or replace function public.operation_allow_curriculum(p_curriculum uuid,p_class uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
  if not admin_private.is_operator() then raise exception '운영자가 연결할 클래스를 선택해 주세요.' using errcode='42501'; end if;
  insert into curriculum_private.class_access(curriculum_id,class_id) values(p_curriculum,p_class)
  on conflict do nothing;
end;
$$;
create or replace function public.operation_class_curricula(p_class uuid)
returns table(id uuid,course text,season_no integer,title text)
language sql stable security definer set search_path='' as $$
  select s.id,s.course,s.season_no,s.title from curriculum_private.seasons s
  where class_plans_private.can_manage_class(p_class) and (admin_private.is_operator() or exists(
    select from curriculum_private.class_access a where a.curriculum_id=s.id and a.class_id=p_class
  )) order by s.course,s.season_no
$$;

create or replace function public.operation_create_curriculum(p_course text,p_season integer,p_title text)
returns uuid language plpgsql security definer set search_path='' as $$
declare id_new uuid;
begin
  if not admin_private.is_operator() then raise exception '운영자만 과정을 만들 수 있어요.' using errcode='42501'; end if;
  insert into curriculum_private.seasons(course,season_no,title)
  values(p_course,p_season,btrim(p_title)) returning id into id_new;
  insert into curriculum_private.weeks(curriculum_id,week,content)
  select id_new,n,jsonb_build_object('title',n||'주차','body','','variations','[]'::jsonb,'blocks','[]'::jsonb)
  from generate_series(1,12) n;
  return id_new;
end;
$$;

create or replace function public.operation_open_curriculum_group(p_request uuid,p_class uuid,p_season text,
  p_starts_at timestamptz,p_curriculum uuid)
returns uuid language plpgsql security definer set search_path='' as $$
begin
  if not class_plans_private.can_manage_class(p_class) then raise exception '담당 코치나 운영자만 그룹을 열 수 있어요.' using errcode='42501'; end if;
  if not admin_private.is_operator() and not exists(
    select from curriculum_private.class_access where curriculum_id=p_curriculum and class_id=p_class
  ) then raise exception '운영진에게 이 클래스의 과정 연결을 요청해 주세요.' using errcode='42501'; end if;
  if p_request is null or p_starts_at is null or p_starts_at<=now() or coalesce(length(btrim(p_season)),0) not between 1 and 60
    or (select count(*) from curriculum_private.weeks where curriculum_id=p_curriculum)<>12 then
    raise exception '12주 과정과 첫 수업 일정을 확인해 주세요.' using errcode='22023';
  end if;
  insert into public.pilot_seasons(id,class_id,name,schedule_months,schedule_weekdays,curriculum_id)
  values(p_request,p_class,btrim(p_season),3,array[extract(isodow from p_starts_at at time zone 'Asia/Seoul')::integer],p_curriculum)
  on conflict(id) do nothing;
  if not found then
    if exists(select from public.pilot_seasons where id=p_request and class_id=p_class and curriculum_id=p_curriculum) then return p_request; end if;
    raise exception '이미 다른 그룹이 있어요. 새로 열어 주세요.' using errcode='23514';
  end if;
  insert into public.pilot_sessions(season_id,starts_at,check_in_closes_at,curriculum_week)
  select p_request, at_time, at_time+interval '15 minutes', n
  from generate_series(1,12) n
  cross join lateral (select ((p_starts_at at time zone 'Asia/Seoul')+make_interval(days=>(n-1)*7)) at time zone 'Asia/Seoul' as at_time) slot;
  return p_request;
end;
$$;

create or replace function public.operation_curriculum_weeks(p_curriculum uuid)
returns table(week integer,letter_slug text,content jsonb,revision integer)
language sql stable security definer set search_path='' as $$
  select w.week,w.letter_slug,w.content,w.revision from curriculum_private.weeks w
  where w.curriculum_id=p_curriculum and curriculum_private.can_edit(p_curriculum) order by w.week
$$;

create or replace function public.operation_curriculum_letters(p_curriculum uuid)
returns table(slug text,title text)
language sql stable security definer set search_path='' as $$
  select l.slug,l.title from public.letters l join curriculum_private.seasons c on c.course=l.course
  where c.id=p_curriculum and curriculum_private.can_edit(c.id) order by l.title,l.slug
$$;

create or replace function public.operation_save_curriculum_week(
  p_curriculum uuid,p_week integer,p_revision integer,p_content jsonb,p_letter text)
returns integer language plpgsql security definer set search_path='' as $$
declare old_week curriculum_private.weeks;
begin
  if not curriculum_private.can_edit(p_curriculum) then raise exception '담당 코치나 운영자만 수업안을 바꿀 수 있어요.' using errcode='42501'; end if;
  select * into old_week from curriculum_private.weeks where curriculum_id=p_curriculum and week=p_week for update;
  if not found or old_week.revision is distinct from p_revision then
    raise exception '다른 사람이 먼저 저장했어요. 새로 열고 다시 확인해 주세요.' using errcode='40001';
  end if;
  if p_content is null or jsonb_typeof(p_content)<>'object' or length(p_content::text)>65000
    or coalesce(length(btrim(p_content->>'title')),0) not between 1 and 120
    or jsonb_typeof(p_content->'variations') is distinct from 'array'
    or jsonb_typeof(p_content->'blocks') is distinct from 'array' then
    raise exception '제목과 변형 표를 확인해 주세요.' using errcode='22023';
  end if;
  if p_letter is not null and (
    not exists(select from public.letters l join curriculum_private.seasons s on l.course=s.course where s.id=p_curriculum and l.slug=p_letter)
    or exists(select from curriculum_private.weeks w where w.letter_slug=p_letter and (w.curriculum_id,w.week)<>(p_curriculum,p_week))
  ) then raise exception '같은 과정에 속하고 다른 주차에 연결되지 않은 레터를 골라 주세요.' using errcode='23514'; end if;
  if old_week.letter_slug is not null and old_week.letter_slug is distinct from p_letter and exists(
    select from public.pilot_seasons g join public.pilot_sessions x on x.season_id=g.id
    join curriculum_private.session_notes n on n.session_id=x.id
    where g.curriculum_id=p_curriculum and x.curriculum_week=p_week and n.completed_at is not null
  ) then raise exception '이미 끝난 회차의 레터 연결은 바꿀 수 없어요.' using errcode='23514'; end if;
  if (old_week.content,old_week.letter_slug) is not distinct from (p_content,p_letter) then return old_week.revision; end if;
  insert into curriculum_private.versions(curriculum_id,week,revision,content,letter_slug,saved_by)
  values(p_curriculum,p_week,p_revision,old_week.content,old_week.letter_slug,auth.uid());
  delete from curriculum_private.versions where curriculum_id=p_curriculum and week=p_week and revision<=p_revision-10;
  update curriculum_private.weeks set content=p_content,letter_slug=p_letter,revision=p_revision+1,edited_at=now()
  where curriculum_id=p_curriculum and week=p_week;
  return p_revision+1;
end;
$$;

create or replace function public.operation_curriculum_versions(p_curriculum uuid,p_week integer)
returns table(revision integer,letter_slug text,content jsonb,saved_at timestamptz)
language sql stable security definer set search_path='' as $$
  select v.revision,v.letter_slug,v.content,v.saved_at from curriculum_private.versions v
  where v.curriculum_id=p_curriculum and v.week=p_week and curriculum_private.can_edit(p_curriculum)
  order by v.revision desc
$$;

create or replace function public.operation_restore_curriculum_week(p_curriculum uuid,p_week integer,p_revision integer,p_version integer)
returns integer language plpgsql security definer set search_path='' as $$
declare v curriculum_private.versions;
begin
  if not curriculum_private.can_edit(p_curriculum) then raise exception '담당 코치나 운영자만 수업안을 복구할 수 있어요.' using errcode='42501'; end if;
  select * into v from curriculum_private.versions where curriculum_id=p_curriculum and week=p_week and revision=p_version;
  if not found then raise exception '이 버전은 이미 보관 기간이 끝났어요.' using errcode='22023'; end if;
  return public.operation_save_curriculum_week(p_curriculum,p_week,p_revision,v.content,v.letter_slug);
end;
$$;

create or replace function public.operation_session_curriculum(p_session uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
  if not class_plans_private.can_manage_session(p_session) then raise exception '담당 코치나 운영자만 회차 준비를 볼 수 있어요.' using errcode='42501'; end if;
  select jsonb_build_object('week',w.week,'curriculum_id',w.curriculum_id,'letter_slug',w.letter_slug,
    'content',coalesce(n.used_content,w.content),'revision',coalesce(n.used_revision,w.revision),
    'good',n.good,'stuck',n.stuck,'next',n.next,'completed_at',n.completed_at,'previous',prior.next)
  into result from public.pilot_sessions x join public.pilot_seasons g on g.id=x.season_id
  join curriculum_private.weeks w on w.curriculum_id=g.curriculum_id and w.week=x.curriculum_week
  left join curriculum_private.session_notes n on n.session_id=x.id
  left join lateral (
    select f.next from curriculum_private.session_notes f join public.pilot_sessions y on y.id=f.session_id
    where y.season_id=x.season_id and y.starts_at<x.starts_at and f.completed_at is not null
    order by y.starts_at desc limit 1
  ) prior on true where x.id=p_session;
  return result;
end;
$$;

create or replace function public.operation_save_session_feedback(p_session uuid,p_good text,p_stuck text,p_next text,p_complete boolean)
returns void language plpgsql security definer set search_path='' as $$
declare week_row curriculum_private.weeks;
declare starts timestamptz;
begin
  if not class_plans_private.can_manage_session(p_session) then raise exception '담당 코치나 운영자만 피드백을 남길 수 있어요.' using errcode='42501'; end if;
  select x.starts_at into starts from public.pilot_sessions x
  where x.id=p_session and x.curriculum_week is not null for update;
  if not found or starts>now() then raise exception '수업이 시작된 뒤에 피드백을 기록해 주세요.' using errcode='23514'; end if;
  select w.* into week_row from public.pilot_sessions x join public.pilot_seasons g on g.id=x.season_id
  join curriculum_private.weeks w on w.curriculum_id=g.curriculum_id and w.week=x.curriculum_week
  where x.id=p_session;
  if not found then raise exception '연결된 수업안을 확인해 주세요.' using errcode='23514'; end if;
  insert into curriculum_private.session_notes as n(session_id,good,stuck,next,completed_at,used_content,used_revision,editor)
  values(p_session,coalesce(p_good,''),coalesce(p_stuck,''),coalesce(p_next,''),case when p_complete then now() end,
    case when p_complete then week_row.content end,case when p_complete then week_row.revision end,auth.uid())
  on conflict(session_id) do update set good=excluded.good,stuck=excluded.stuck,next=excluded.next,
    completed_at=coalesce(n.completed_at,excluded.completed_at),
    used_content=coalesce(n.used_content,excluded.used_content),used_revision=coalesce(n.used_revision,excluded.used_revision),editor=auth.uid();
end;
$$;

create or replace function public.operation_set_join_week(p_group uuid,p_student uuid,p_week integer)
returns void language plpgsql security definer set search_path='' as $$
begin
  if not class_plans_private.can_manage_session(
    (select id from public.pilot_sessions where season_id=p_group and curriculum_week=p_week order by starts_at limit 1)
  ) then raise exception '담당 코치나 운영자가 합류 회차를 정해 주세요.' using errcode='42501'; end if;
  if exists(select from public.pilot_attendance a join public.pilot_sessions s on s.id=a.session_id
     where s.season_id=p_group and s.curriculum_week<p_week and a.student_id=p_student and a.status='present')
  then raise exception '이미 출석한 회차보다 늦게 합류하도록 바꿀 수 없어요.' using errcode='23514'; end if;
  update public.pilot_enrollments e set first_curriculum_week=p_week where e.season_id=p_group and e.student_id=p_student;
  if not found then raise exception '수강 중인 회원을 선택해 주세요.' using errcode='23514'; end if;
end;
$$;

create or replace function public.operation_set_letter_exception(p_group uuid,p_student uuid,p_week integer,p_open boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
  if not admin_private.is_operator() then raise exception '운영자만 이전 주차 레터를 열어줄 수 있어요.' using errcode='42501'; end if;
  if not p_open then
    delete from curriculum_private.letter_exceptions where season_id=p_group and student_id=p_student and week=p_week;
    return;
  end if;
  if not exists(select from public.pilot_enrollments e join public.pilot_seasons g on g.id=e.season_id
    join curriculum_private.weeks w on w.curriculum_id=g.curriculum_id and w.week=p_week
    where e.season_id=p_group and e.student_id=p_student and p_week<e.first_curriculum_week and w.letter_slug is not null)
  then raise exception '합류 전 주차에 레터가 연결돼 있는지 확인해 주세요.' using errcode='23514'; end if;
  insert into curriculum_private.letter_exceptions(season_id,student_id,week,granted_by)
  values(p_group,p_student,p_week,auth.uid()) on conflict do nothing;
end;
$$;

create or replace function curriculum_private.letter_allowed(p_user uuid,p_slug text)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(
    select from curriculum_private.weeks w join public.pilot_seasons g on g.curriculum_id=w.curriculum_id
    join public.pilot_enrollments e on e.season_id=g.id and e.student_id=p_user
    where w.letter_slug=p_slug and g.canceled_at is null
    and exists(select from public.pilot_sessions s where s.season_id=g.id and s.starts_at>=now()-interval '30 days')
    and (exists(select from curriculum_private.letter_exceptions x
                where x.season_id=g.id and x.student_id=p_user and x.week=w.week)
         or (e.first_curriculum_week<=w.week and exists(
          select from public.pilot_sessions x join curriculum_private.session_notes n on n.session_id=x.id
          where x.season_id=g.id and x.curriculum_week=w.week and n.completed_at is not null)))
  )
$$;

create or replace function letters_private.can_read(p_slug text)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(
    select from public.letters l left join curriculum_private.weeks w on w.letter_slug=l.slug
    where l.slug=p_slug and (
      (w.curriculum_id is null and letters_private.is_coach()) or
      (w.curriculum_id is not null and curriculum_private.can_edit(w.curriculum_id)) or
      (letters_private.is_live(l.status,l.published_at) and (
        l.is_free_preview or (auth.uid() is not null and (letters_private.has_membership() or
         case when w.curriculum_id is not null then curriculum_private.letter_allowed(auth.uid(),l.slug)
              else letters_private.is_active_member() and coalesce(l.week_no,l.issue_no)<=letters_private.lessons_had(l.course) end))
      ))
    )
  )
$$;

create or replace function public.operation_session_letter(p_session uuid)
returns text language plpgsql stable security definer set search_path='' as $$
declare result text;
begin
  select w.letter_slug into result
  from public.pilot_sessions x join public.pilot_seasons g on g.id=x.season_id
  join curriculum_private.weeks w on w.curriculum_id=g.curriculum_id and w.week=x.curriculum_week
  where x.id=p_session and (class_plans_private.can_manage_session(x.id) or
    (g.canceled_at is null and letters_private.can_read(w.letter_slug) and exists(
      select from public.pilot_enrollments e where e.season_id=g.id and e.student_id=auth.uid()
      and ((e.first_curriculum_week<=w.week and exists(
              select from curriculum_private.session_notes n where n.session_id=x.id and n.completed_at is not null))
           or exists(select from curriculum_private.letter_exceptions o
              where o.season_id=g.id and o.student_id=e.student_id and o.week=w.week)))));
  return result;
end;
$$;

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
    and (curriculum_private.letter_allowed(p.user_id,l.slug) or
      exists (select 1 from public.memberships m
              where m.user_id = p.user_id and m.status = 'active' and m.current_period_end > now())
      or (not exists(select from curriculum_private.weeks w where w.letter_slug=l.slug)
          and letters_private.is_active_member_by(p.user_id)
          and coalesce(l.week_no, l.issue_no) <= letters_private.lessons_had_by(p.user_id, l.course))
    )
  order by l.published_at, p.user_id;
$$;

create or replace function curriculum_private.initialize_join_week()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if exists(select from public.pilot_seasons where id=new.season_id and curriculum_id is not null) then
    select coalesce(min(curriculum_week),13) into new.first_curriculum_week
    from public.pilot_sessions where season_id=new.season_id and check_in_closes_at>now()
      and curriculum_week is not null;
  end if;
  return new;
end;
$$;
drop trigger if exists curriculum_initialize_join_week on public.pilot_enrollments;
create trigger curriculum_initialize_join_week before insert on public.pilot_enrollments
for each row execute function curriculum_private.initialize_join_week();

create or replace function curriculum_private.guard_attendance()
returns trigger language plpgsql security definer set search_path='' as $$
declare linked_week integer;
declare group_id uuid;
begin
  select s.curriculum_week,s.season_id into linked_week,group_id from public.pilot_sessions s where s.id=new.session_id;
  if linked_week is not null then
    perform 1 from public.pilot_enrollments e
    where e.season_id=group_id and e.student_id=new.student_id and e.first_curriculum_week<=linked_week for key share;
    if not found then raise exception '합류한 회차부터 출석을 기록할 수 있어요.' using errcode='42501'; end if;
  end if;
  return new;
end;
$$;
drop trigger if exists curriculum_attendance_guard on public.pilot_attendance;
create trigger curriculum_attendance_guard before insert or update on public.pilot_attendance
for each row execute function curriculum_private.guard_attendance();

revoke all on all functions in schema curriculum_private from public,anon,authenticated;
do $grants$
declare f record;
begin
  for f in select oid::regprocedure as signature from pg_proc
    where pronamespace='public'::regnamespace and proname in (
      'operation_curricula','operation_class_curricula','operation_allow_curriculum','operation_create_curriculum','operation_open_curriculum_group','operation_curriculum_weeks',
      'operation_curriculum_letters','operation_save_curriculum_week','operation_curriculum_versions',
      'operation_restore_curriculum_week','operation_session_curriculum','operation_save_session_feedback',
      'operation_set_join_week','operation_set_letter_exception','operation_session_letter')
  loop
    execute format('revoke all on function %s from public,anon,authenticated',f.signature);
    execute format('grant execute on function %s to authenticated',f.signature);
  end loop;
end;
$grants$;
notify pgrst,'reload schema';
commit;
