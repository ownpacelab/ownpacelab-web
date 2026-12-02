-- Save letter_notify_secret in Vault before installing this schedule.
begin;
create extension if not exists pg_net;

create table if not exists ops_private.letter_notify_runs (
  request_id bigint primary key,
  queued_at timestamptz not null default now()
);
alter table ops_private.letter_notify_runs enable row level security;
revoke all on ops_private.letter_notify_runs from public,anon,authenticated;

create or replace function ops_private.enqueue_letter_notify()
returns bigint language plpgsql set search_path='' as $$
declare v_secret text;
declare v_request bigint;
begin
  select v.decrypted_secret into v_secret from vault.decrypted_secrets v where v.name='letter_notify_secret';
  if nullif(v_secret,'') is null then raise exception '알림톡 비밀값을 Vault에 저장해 주세요.'; end if;
  select net.http_post(
    url:='https://eaizxggeubggjzqidmcj.supabase.co/functions/v1/letter-notify',
    headers:=jsonb_build_object('Content-Type','application/json','x-notify-secret',v_secret),
    body:='{"scheduled":true}'::jsonb, timeout_milliseconds:=120000
  ) into v_request;
  delete from ops_private.letter_notify_runs where queued_at<now()-interval '7 days';
  insert into ops_private.letter_notify_runs(request_id) values(v_request);
  return v_request;
end;
$$;
revoke all on function ops_private.enqueue_letter_notify() from public,anon,authenticated;
do $$begin
  if not exists(select from vault.secrets where name='letter_notify_secret') then
    raise exception '알림톡 비밀값을 Vault에 저장해 주세요.';
  end if;
end$$;
select cron.schedule('letter-notify','*/10 * * * *','select ops_private.enqueue_letter_notify()');
commit;
