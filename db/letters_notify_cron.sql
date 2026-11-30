-- Runs letter-notify every 10 minutes. Run once, after letters_notify.sql and after the
-- letter-notify function is deployed with its secrets.
-- Before running: replace PASTE_THE_SAME_SECRET with the LETTER_NOTIFY_SECRET value you set on
-- the function. It is stored in Supabase Vault, not in this file or the repo.
create extension if not exists pg_cron;
create extension if not exists pg_net;

select vault.create_secret('PASTE_THE_SAME_SECRET', 'letter_notify_secret')
where not exists (select 1 from vault.secrets where name = 'letter_notify_secret');

select cron.unschedule('letter-notify') where exists (select 1 from cron.job where jobname = 'letter-notify');
select cron.schedule('letter-notify', '*/10 * * * *', $$
  select net.http_post(
    url := 'https://eaizxggeubggjzqidmcj.supabase.co/functions/v1/letter-notify',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-notify-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'letter_notify_secret')
    ),
    body := '{}'::jsonb
  );
$$);

-- To stop sending: select cron.unschedule('letter-notify');
-- Who got what: select * from letters_private.letter_notifications order by created_at desc;
